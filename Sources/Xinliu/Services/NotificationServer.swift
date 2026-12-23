import AppKit
import Foundation
import Network
import UserNotifications

struct AINotifyPayload: Codable {
    var source: String?
    var event: String?
    var title: String?
    var message: String?
    var tty: String?
    var cwd: String?
    var sessionId: String?
    var modelName: String?
    var app: String?
    var terminalId: String?
    var projectId: String?
    var projectName: String?
    var terminalNumber: Int?
}

struct PinSessionPayload: Codable {
    var app: String?
    var title: String?
    var view: String?
    var projectId: String?
    var projectName: String?
    var projectPath: String?
    var terminalId: String?
    var terminalNumber: Int?
    var cwd: String?
}

@MainActor
final class NotificationServer: NSObject, ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var listenPort: UInt16 = 47890
    @Published private(set) var lastError: String?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.xinliu.httpserver", qos: .utility)
    private weak var store: SessionStore?
    private weak var agentStore: AgentSessionStore?
    private var onNotificationClick: ((UUID) -> Void)?
    private var userNotificationAvailable = false

    func configure(
        store: SessionStore,
        agentStore: AgentSessionStore,
        onNotificationClick: @escaping (UUID) -> Void
    ) {
        self.store = store
        self.agentStore = agentStore
        self.onNotificationClick = onNotificationClick
        setupUserNotificationsIfPossible()
    }

    private func setupUserNotificationsIfPossible() {
        // UNUserNotificationCenter crashes if called outside a bundled .app with a bundle identifier.
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            userNotificationAvailable = false
            return
        }
        userNotificationAvailable = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func start(port: UInt16 = 47890) {
        stop()
        listenPort = port
        lastError = nil

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            lastError = "无效端口 \(port)"
            return
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        do {
            let listener = try NWListener(using: params)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        self?.isRunning = true
                        self?.lastError = nil
                    case .failed(let err):
                        self?.isRunning = false
                        self?.lastError = err.localizedDescription
                    case .cancelled:
                        self?.isRunning = false
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            lastError = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    private nonisolated func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveBuffer(connection: connection, accumulated: Data())
    }

    private nonisolated func receiveBuffer(connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let data {
                buffer.append(data)
            }

            if let parsed = Self.parseHTTPRequestIfComplete(buffer) {
                Task { @MainActor in
                    let (status, body) = self.routeRequest(
                        method: parsed.method,
                        path: parsed.path,
                        body: parsed.body
                    )
                    self.sendResponse(connection: connection, status: status, jsonBody: body)
                }
                return
            }

            if isComplete || error != nil || buffer.count > 262_144 {
                self.sendResponse(connection: connection, status: "400 Bad Request", jsonBody: #"{"error":"invalid request"}"#)
                return
            }

            self.receiveBuffer(connection: connection, accumulated: buffer)
        }
    }

    private nonisolated static func parseHTTPRequestIfComplete(_ data: Data) -> (method: String, path: String, body: Data)? {
        let delimiter = Data("\r\n\r\n".utf8)
        guard let headerEndRange = data.range(of: delimiter) else { return nil }

        let headerData = data[..<headerEndRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let reqParts = requestLine.split(separator: " ")
        guard reqParts.count >= 2 else { return nil }

        let method = String(reqParts[0])
        let path = String(reqParts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                contentLength = Int(val) ?? 0
            }
        }

        let bodyStart = headerEndRange.upperBound
        let availableBodyCount = data.count - bodyStart
        guard availableBodyCount >= contentLength else { return nil }
        let body = data[bodyStart..<(bodyStart + contentLength)]
        return (method, path, Data(body))
    }

    private nonisolated func sendResponse(connection: NWConnection, status: String, jsonBody: String) {
        let bodyData = Data(jsonBody.utf8)
        let header = """
        HTTP/1.1 \(status)\r
        Content-Type: application/json; charset=utf-8\r
        Content-Length: \(bodyData.count)\r
        Connection: close\r
        \r\n
        """
        var responseData = Data(header.utf8)
        responseData.append(bodyData)

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func routeRequest(method: String, path: String, body: Data) -> (String, String) {
        let cleanPath = path.components(separatedBy: "?").first ?? path

        if method == "GET" && cleanPath == "/api/health" {
            return ("200 OK", #"{"status":"ok","app":"xinliu"}"#)
        }

        if method == "GET" && cleanPath == "/api/sessions" {
            guard let store else { return ("200 OK", "[]") }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(store.sessions),
               let json = String(data: data, encoding: .utf8) {
                return ("200 OK", json)
            }
            return ("200 OK", "[]")
        }

        if method == "POST" && cleanPath == "/api/notify" {
            guard let store else {
                return ("503 Service Unavailable", #"{"error":"store unavailable"}"#)
            }
            let payload: AINotifyPayload
            if body.isEmpty {
                payload = AINotifyPayload()
            } else if let decoded = try? JSONDecoder().decode(AINotifyPayload.self, from: body) {
                payload = decoded
            } else {
                return ("400 Bad Request", #"{"error":"invalid json"}"#)
            }

            let source = payload.source ?? "ai-cli"
            let rawEvent = (payload.event ?? "done").lowercased()
            let message = payload.message?.trimmingCharacters(in: .whitespacesAndNewlines)

            // Always register/update in AI Agent Session Manager for lifecycle hooks (SessionStart / Prompt / Stop / Notification)
            let managedAgentSession = agentStore?.recordHookEvent(
                source: source,
                event: rawEvent,
                externalSessionId: payload.sessionId,
                title: payload.title,
                message: message,
                cwd: payload.cwd,
                tty: payload.tty,
                app: payload.app,
                terminalId: payload.terminalId,
                projectId: payload.projectId,
                projectName: payload.projectName,
                modelName: payload.modelName
            )

            // Silent session lifecycle events (SessionStart / UserPromptSubmit) only register/update the Agent Manager,
            // without popping up completion alerts on the edge dock.
            if ["session_start", "sessionstart", "prompt", "user_prompt", "userpromptsubmit"].contains(rawEvent) {
                let agentIdStr = managedAgentSession?.id.uuidString ?? ""
                return ("200 OK", #"{"ok":true,"agentSessionId":"\#(agentIdStr)"}"#)
            }

            let state = Self.mapEventToState(payload.event)
            let defaultMessage: String = {
                if let message, !message.isEmpty { return message }
                switch state {
                case .completed: return "AI 任务已完成"
                case .needsInput: return "需要你的确认或输入"
                case .running: return "正在执行任务"
                case .error: return "任务执行遇到错误"
                case .idle: return ""
                }
            }()

            let session = store.applyAINotification(
                source: source,
                state: state,
                title: payload.title,
                message: defaultMessage,
                tty: payload.tty,
                cwd: payload.cwd,
                app: payload.app,
                terminalId: payload.terminalId,
                projectId: payload.projectId,
                projectName: payload.projectName,
                terminalNumber: payload.terminalNumber
            )

            if state == .completed || state == .needsInput || state == .error {
                triggerAlerts(session: session, message: defaultMessage, state: state, store: store)
            }

            let idStr = session?.id.uuidString ?? ""
            return ("200 OK", #"{"ok":true,"sessionId":"\#(idStr)"}"#)
        }

        if method == "POST" && cleanPath == "/api/pin" {
            guard let store else {
                return ("503 Service Unavailable", #"{"error":"store unavailable"}"#)
            }
            guard let payload = try? JSONDecoder().decode(PinSessionPayload.self, from: body) else {
                return ("400 Bad Request", #"{"error":"invalid json"}"#)
            }
            if payload.app?.lowercased() == "neonsvn" {
                let projName = payload.projectName ?? "NeonSVN"
                let defaultTitle: String
                if let t = payload.title, !t.isEmpty {
                    defaultTitle = t
                } else if let num = payload.terminalNumber {
                    defaultTitle = "\(projName) #\(num)"
                } else {
                    defaultTitle = projName
                }
                let session = FlowSession(
                    title: ContextCaptureService.truncate(defaultTitle, limit: 20),
                    target: .neonSVN(NeonSVNContext(
                        projectId: payload.projectId,
                        projectName: projName,
                        projectPath: payload.projectPath ?? payload.cwd,
                        view: payload.view ?? (payload.terminalId != nil ? "terminal" : "status"),
                        terminalId: payload.terminalId,
                        terminalNumber: payload.terminalNumber,
                        cwd: payload.cwd ?? payload.projectPath
                    ))
                )
                let saved = store.upsertCapturedSession(session)
                return ("200 OK", #"{"ok":true,"sessionId":"\#(saved.id.uuidString)"}"#)
            }
            return ("400 Bad Request", #"{"error":"unsupported app"}"#)
        }

        return ("404 Not Found", #"{"error":"not found"}"#)
    }

    private static func mapEventToState(_ event: String?) -> AITaskState {
        switch (event ?? "done").lowercased() {
        case "running", "start", "working", "pretooluse":
            return .running
        case "notification", "permission", "input", "needs_input", "ask":
            return .needsInput
        case "error", "failed":
            return .error
        case "idle", "clear":
            return .idle
        default:
            // "stop", "afteragent", "agent-turn-complete", "done", "completed"
            return .completed
        }
    }

    private func triggerAlerts(session: FlowSession?, message: String, state: AITaskState, store: SessionStore) {
        if store.preferences.enableSound {
            let soundName = (state == .needsInput) ? NSSound.Name("Ping") : NSSound.Name("Glass")
            NSSound(named: soundName)?.play()
        }

        if let session {
            store.showToast("\(session.title)：\(message)", duration: 3.5)
        } else {
            store.showToast("AI 通知：\(message)", duration: 3.5)
        }

        guard store.preferences.enableSystemNotification, userNotificationAvailable else { return }

        let content = UNMutableNotificationContent()
        content.title = session?.title ?? "心流 · AI 任务通知"
        content.subtitle = state.label
        content.body = message
        content.sound = nil // We already control sound explicitly above
        if let id = session?.id.uuidString {
            content.userInfo = ["sessionId": id]
        }

        let request = UNNotificationRequest(
            identifier: "xinliu-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}

extension NotificationServer: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let idStr = response.notification.request.content.userInfo["sessionId"] as? String,
              let uuid = UUID(uuidString: idStr) else {
            return
        }
        await MainActor.run { [weak self] in
            self?.onNotificationClick?(uuid)
        }
    }
}
