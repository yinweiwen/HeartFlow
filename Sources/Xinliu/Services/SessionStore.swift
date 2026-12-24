import Foundation
import Combine

@MainActor
final class SessionStore: ObservableObject {
    @Published var sessions: [FlowSession] = []
    @Published var preferences: AppPreferences = AppPreferences()
    @Published var activeSessionId: UUID?
    @Published var statusToast: String?
    /// Live visual state driven by EdgeDockPanel when `preferences.autoHideAtEdge` is enabled.
    @Published var isEdgeTucked: Bool = false

    private let configDir: URL
    private let sessionsURL: URL
    private let prefsURL: URL
    private let inMemoryOnly: Bool
    private var toastTask: Task<Void, Never>?

    init(inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.configDir = home.appendingPathComponent(".config/xinliu", isDirectory: true)
        self.sessionsURL = configDir.appendingPathComponent("sessions.json")
        self.prefsURL = configDir.appendingPathComponent("preferences.json")
        if !inMemoryOnly {
            try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            load()
        }
    }

    func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: sessionsURL),
           let loaded = try? decoder.decode([FlowSession].self, from: data) {
            self.sessions = loaded
        }
        if let data = try? Data(contentsOf: prefsURL),
           let loaded = try? decoder.decode(AppPreferences.self, from: data) {
            self.preferences = loaded
        }
    }

    func saveSessions() {
        guard !inMemoryOnly else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(sessions) {
            try? data.write(to: sessionsURL, options: .atomic)
        }
    }

    func savePreferences() {
        guard !inMemoryOnly else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(preferences) {
            try? data.write(to: prefsURL, options: .atomic)
        }
    }

    func showToast(_ message: String, duration: TimeInterval = 2.4) {
        statusToast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }

    /// All sessions in unified display order: Work group first, then Other group (pinned first within each).
    var orderedSessions: [FlowSession] {
        let work = sessions.filter { $0.group == .work }
        let other = sessions.filter { $0.group == .other }
        return work + other
    }

    func hasBothGroups() -> Bool {
        sessions.contains(where: { $0.group == .work }) && sessions.contains(where: { $0.group == .other })
    }

    /// Adds a captured session or refreshes an existing matching one.
    @discardableResult
    func upsertCapturedSession(_ incoming: FlowSession, group: SessionGroup? = nil) -> FlowSession {
        if let existingIndex = findMatchingSessionIndex(for: incoming.target) {
            var existing = sessions[existingIndex]
            existing.target = incoming.target
            existing.lastAccessedAt = Date()
            if let explicitGroup = group {
                existing.group = explicitGroup
            }
            sessions[existingIndex] = existing
            saveSessions()
            activeSessionId = existing.id
            showToast("已更新：\(existing.title)")
            return existing
        }

        var sessionToInsert = incoming
        sessionToInsert.group = group ?? .work

        // Insert after pinned sessions
        let insertIndex = sessions.firstIndex(where: { !$0.isPinned }) ?? sessions.endIndex
        sessions.insert(sessionToInsert, at: insertIndex)
        saveSessions()
        activeSessionId = sessionToInsert.id
        showToast("已固定：\(sessionToInsert.title)")
        return sessionToInsert
    }

    func moveSession(id: UUID, to group: SessionGroup) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].group = group
        saveSessions()
        showToast("已移至「\(group.displayName)」")
    }

    /// Reorders `draggingId` onto `targetId`'s visual position (adopting target's group if dragged across the divider).
    func reorderSession(draggingId: UUID, targetId: UUID) {
        guard draggingId != targetId else { return }
        var ordered = orderedSessions
        guard let fromIdx = ordered.firstIndex(where: { $0.id == draggingId }),
              let toIdx = ordered.firstIndex(where: { $0.id == targetId }) else {
            return
        }
        let targetGroup = ordered[toIdx].group
        var moving = ordered.remove(at: fromIdx)
        moving.group = targetGroup
        ordered.insert(moving, at: toIdx)
        sessions = ordered
        saveSessions()
    }

    func updateAppearance(id: UUID, customIcon: String?, customColor: String?) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let trimmedIcon = customIcon?.trimmingCharacters(in: .whitespacesAndNewlines)
        sessions[idx].customIcon = (trimmedIcon?.isEmpty == false) ? trimmedIcon : nil
        sessions[idx].customColor = customColor
        saveSessions()
    }

    func removeSession(id: UUID) {
        sessions.removeAll { $0.id == id }
        if activeSessionId == id { activeSessionId = nil }
        saveSessions()
    }

    func renameSession(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = trimmed
        saveSessions()
    }

    func togglePin(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isPinned.toggle()
        sortPinnedFirst()
        saveSessions()
    }

    func markActivated(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].lastAccessedAt = Date()
        sessions[idx].hasUnreadAlert = false
        if sessions[idx].aiState == .completed || sessions[idx].aiState == .needsInput || sessions[idx].aiState == .error {
            sessions[idx].aiState = .idle
            sessions[idx].aiMessage = nil
        }
        activeSessionId = id
        saveSessions()
    }

    func clearAllAlerts() {
        for idx in sessions.indices {
            sessions[idx].hasUnreadAlert = false
            if sessions[idx].aiState != .running {
                sessions[idx].aiState = .idle
                sessions[idx].aiMessage = nil
            }
        }
        saveSessions()
    }

    /// Handles an incoming AI hook notification from Terminal.app or NeonSVN embedded terminals.
    @discardableResult
    func applyAINotification(
        source: String,
        state: AITaskState,
        title: String?,
        message: String?,
        tty: String?,
        cwd: String?,
        app: String? = nil,
        terminalId: String? = nil,
        projectId: String? = nil,
        projectName: String? = nil,
        terminalNumber: Int? = nil
    ) -> FlowSession? {
        let isNeonSVN = (app?.lowercased() == "neonsvn") || (terminalId != nil && !(terminalId ?? "").isEmpty)
        if isNeonSVN {
            return applyNeonSVNAINotification(
                source: source,
                state: state,
                title: title,
                message: message,
                cwd: cwd,
                terminalId: terminalId,
                projectId: projectId,
                projectName: projectName,
                terminalNumber: terminalNumber
            )
        }

        let normalizedTty = normalizeTTY(tty)

        // 1. Try matching by TTY (exact Terminal.app sheet)
        var matchIndex: Int? = nil
        if let tty = normalizedTty {
            matchIndex = sessions.firstIndex { session in
                if case .terminalTab(let ctx) = session.target {
                    return normalizeTTY(ctx.tty) == tty
                }
                return false
            }
        }

        // 2. Fallback: match Terminal session by working directory ONLY when:
        //    - it doesn't already belong to a different TTY, AND
        //    - it isn't owned by a different AI agent (e.g., don't let antigravity hijack a codex card in the same folder!)
        if matchIndex == nil, let cwd = cwd, !cwd.isEmpty {
            let incomingAgent = canonicalAgentTag(source)
            matchIndex = sessions.firstIndex { session in
                guard case .terminalTab(let ctx) = session.target else { return false }
                guard ctx.workingDirectory == cwd else { return false }
                if let existingTty = normalizeTTY(ctx.tty), let incomingTty = normalizedTty, existingTty != incomingTty {
                    return false
                }
                let existingAgent = canonicalAgentTag(session.aiSource ?? ctx.foregroundProcess)
                if let a = existingAgent, let b = incomingAgent, a != b {
                    return false
                }
                return true
            }
        }

        let isAlert = (state == .completed || state == .needsInput || state == .error)

        if let idx = matchIndex {
            sessions[idx].aiState = state
            sessions[idx].aiSource = source
            sessions[idx].aiMessage = message
            sessions[idx].lastNotifiedAt = Date()
            if isAlert {
                sessions[idx].hasUnreadAlert = true
            }
            if case .terminalTab(var ctx) = sessions[idx].target {
                if ctx.tty == nil, let tty = normalizedTty { ctx.tty = tty }
                if let cwd = cwd, !cwd.isEmpty { ctx.workingDirectory = cwd }
                sessions[idx].target = .terminalTab(ctx)
            }
            saveSessions()
            return sessions[idx]
        }

        // 3. Auto-create a session card if enabled so the user never misses an AI completion
        guard preferences.autoCreateOnAINotify else { return nil }

        let folderName = cwd.flatMap { path -> String? in
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? nil : name
        }
        let defaultTitle: String
        if let customTitle = title, !customTitle.isEmpty {
            defaultTitle = customTitle
        } else if let folder = folderName {
            defaultTitle = "\(shortSourceName(source)) · \(folder)"
        } else {
            defaultTitle = "\(shortSourceName(source)) 终端"
        }

        let newSession = FlowSession(
            title: defaultTitle,
            target: .terminalTab(TerminalTabContext(
                tty: normalizedTty,
                windowId: nil,
                tabIndex: nil,
                customTitle: nil,
                workingDirectory: cwd,
                foregroundProcess: source
            )),
            aiState: state,
            aiMessage: message,
            aiSource: source,
            hasUnreadAlert: isAlert,
            lastNotifiedAt: Date()
        )
        let insertIndex = sessions.firstIndex(where: { !$0.isPinned }) ?? sessions.endIndex
        sessions.insert(newSession, at: insertIndex)
        saveSessions()
        return newSession
    }

    private func applyNeonSVNAINotification(
        source: String,
        state: AITaskState,
        title: String?,
        message: String?,
        cwd: String?,
        terminalId: String?,
        projectId: String?,
        projectName: String?,
        terminalNumber: Int?
    ) -> FlowSession? {
        var matchIndex: Int? = nil

        // 1. Exact NeonSVN embedded terminal ID match
        if let tid = terminalId, !tid.isEmpty {
            matchIndex = sessions.firstIndex { session in
                if case .neonSVN(let ctx) = session.target {
                    return ctx.terminalId == tid
                }
                return false
            }
        }

        // 2. Fallback: match NeonSVN session by projectId or cwd
        if matchIndex == nil, let pid = projectId, !pid.isEmpty {
            matchIndex = sessions.firstIndex { session in
                if case .neonSVN(let ctx) = session.target {
                    return ctx.projectId == pid && ctx.view == "terminal"
                }
                return false
            }
        }
        if matchIndex == nil, let cwd = cwd, !cwd.isEmpty {
            matchIndex = sessions.firstIndex { session in
                if case .neonSVN(let ctx) = session.target {
                    return ctx.cwd == cwd || ctx.projectPath == cwd
                }
                return false
            }
        }

        let isAlert = (state == .completed || state == .needsInput || state == .error)

        if let idx = matchIndex {
            sessions[idx].aiState = state
            sessions[idx].aiSource = source
            sessions[idx].aiMessage = message
            sessions[idx].lastNotifiedAt = Date()
            if isAlert {
                sessions[idx].hasUnreadAlert = true
            }
            if case .neonSVN(var ctx) = sessions[idx].target {
                if let tid = terminalId, !tid.isEmpty { ctx.terminalId = tid }
                if let pid = projectId, !pid.isEmpty { ctx.projectId = pid }
                if let pname = projectName, !pname.isEmpty { ctx.projectName = pname }
                if let num = terminalNumber { ctx.terminalNumber = num }
                if let cwd = cwd, !cwd.isEmpty { ctx.cwd = cwd }
                ctx.view = "terminal"
                sessions[idx].target = .neonSVN(ctx)
            }
            saveSessions()
            return sessions[idx]
        }

        guard preferences.autoCreateOnAINotify else { return nil }

        let folderName = cwd.flatMap { path -> String? in
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? nil : name
        }
        let projLabel = (projectName?.isEmpty == false ? projectName : nil) ?? folderName ?? "NeonSVN"
        let defaultTitle: String
        if let customTitle = title, !customTitle.isEmpty {
            defaultTitle = customTitle
        } else {
            defaultTitle = "\(shortSourceName(source)) · \(projLabel)"
        }

        let newSession = FlowSession(
            title: defaultTitle,
            target: .neonSVN(NeonSVNContext(
                projectId: projectId,
                projectName: projLabel,
                projectPath: cwd,
                view: "terminal",
                terminalId: terminalId,
                terminalNumber: terminalNumber,
                cwd: cwd
            )),
            aiState: state,
            aiMessage: message,
            aiSource: source,
            hasUnreadAlert: isAlert,
            lastNotifiedAt: Date()
        )
        let insertIndex = sessions.firstIndex(where: { !$0.isPinned }) ?? sessions.endIndex
        sessions.insert(newSession, at: insertIndex)
        saveSessions()
        return newSession
    }

    private func sortPinnedFirst() {
        let pinned = sessions.filter { $0.isPinned }
        let unpinned = sessions.filter { !$0.isPinned }
        sessions = pinned + unpinned
    }

    private func findMatchingSessionIndex(for target: SessionTarget) -> Int? {
        sessions.firstIndex { existing in
            switch (existing.target, target) {
            case (.chromeTab(let a), .chromeTab(let b)):
                if let idA = a.tabId, let idB = b.tabId, idA == idB { return true }
                return normalizeURL(a.url) == normalizeURL(b.url)
            case (.safariTab(let a), .safariTab(let b)):
                if !a.url.isEmpty && !b.url.isEmpty {
                    return normalizeURL(a.url) == normalizeURL(b.url)
                }
                return a.windowId == b.windowId && a.tabIndex == b.tabIndex && a.pageTitle == b.pageTitle
            case (.terminalTab(let a), .terminalTab(let b)):
                if let ttyA = normalizeTTY(a.tty), let ttyB = normalizeTTY(b.tty) {
                    return ttyA == ttyB
                }
                if let wA = a.windowId, let wB = b.windowId, let tA = a.tabIndex, let tB = b.tabIndex {
                    return wA == wB && tA == tB
                }
                return false
            case (.neonSVN(let a), .neonSVN(let b)):
                if let tA = a.terminalId, let tB = b.terminalId, !tA.isEmpty, !tB.isEmpty {
                    return tA == tB
                }
                return a.projectId == b.projectId && a.view == b.view && a.terminalId == b.terminalId
            case (.genericApp(let a), .genericApp(let b)):
                return a.bundleIdentifier == b.bundleIdentifier && a.windowTitle == b.windowTitle
            default:
                return false
            }
        }
    }

    private func normalizeTTY(_ tty: String?) -> String? {
        guard let raw = tty?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw != "??", raw != "not a tty" else {
            return nil
        }
        return raw.hasPrefix("/dev/") ? raw : "/dev/\(raw)"
    }

    private func normalizeURL(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/$", with: "", options: .regularExpression)
    }

    private func shortSourceName(_ source: String) -> String {
        switch source.lowercased() {
        case "claude", "claude-code": return "Claude"
        case "gemini", "gemini-cli": return "Gemini"
        case "codex", "openai-codex": return "Codex"
        case "antigravity", "agy": return "Antigravity"
        default: return source.isEmpty ? "AI" : source
        }
    }

    private func canonicalAgentTag(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else {
            return nil
        }
        if s.contains("codex") { return "codex" }
        if s.contains("antigravity") || s == "agy" { return "antigravity" }
        if s.contains("claude") { return "claude" }
        if s.contains("gemini") { return "gemini" }
        return nil
    }
}
