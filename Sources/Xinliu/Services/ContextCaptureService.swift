import AppKit
import ApplicationServices
import Foundation

@MainActor
final class ContextCaptureService: ObservableObject {
    static let shared = ContextCaptureService()

    /// Tracks the last non-Xinliu frontmost application so clicking our floating dock still knows your active context.
    @Published private(set) var lastExternalApp: NSRunningApplication?

    private var workspaceObserver: NSObjectProtocol?

    private init() {
        refreshCurrentExternalApp()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor in
                self?.recordIfExternal(app)
            }
        }
    }

    private func recordIfExternal(_ app: NSRunningApplication) {
        let myBundleId = Bundle.main.bundleIdentifier ?? "com.xinliu.app"
        guard app.bundleIdentifier != myBundleId else { return }
        lastExternalApp = app
    }

    func refreshCurrentExternalApp() {
        if let front = NSWorkspace.shared.frontmostApplication {
            recordIfExternal(front)
        }
    }

    /// Captures the currently active external workspace (Chrome tab, Terminal.app sheet, or generic macOS app window).
    func captureCurrentContext() async -> Result<FlowSession, Error> {
        refreshCurrentExternalApp()
        guard let app = lastExternalApp else {
            return .failure(AppleScriptError.executionFailed("未检测到活跃的工作窗口"))
        }

        let bundleId = app.bundleIdentifier ?? ""
        switch bundleId {
        case "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta":
            do {
                let session = try await captureActiveChromeTab()
                return .success(session)
            } catch {
                // Fallback to generic app capture if Automation permission is denied
                return .success(captureGenericApp(app))
            }

        case "com.apple.Safari":
            do {
                let session = try await captureActiveSafariTab()
                return .success(session)
            } catch {
                return .success(captureGenericApp(app))
            }

        case "com.apple.Terminal":
            do {
                let session = try await captureActiveTerminalTab()
                return .success(session)
            } catch {
                return .success(captureGenericApp(app))
            }

        case "com.neonsvn.app":
            do {
                let session = try await captureActiveNeonSVN()
                return .success(session)
            } catch {
                return .success(captureGenericApp(app))
            }

        default:
            if app.localizedName == "NeonSVN" {
                if let session = try? await captureActiveNeonSVN() {
                    return .success(session)
                }
            }
            return .success(captureGenericApp(app))
        }
    }

    func captureActiveChromeTab() async throws -> FlowSession {
        let sep = "<<<XL>>>"
        let script = """
        tell application "Google Chrome"
            if (count of windows) is 0 then error "Chrome 没有打开的窗口"
            set w to front window
            set t to active tab of w
            set wId to id of w
            set tId to id of t
            set tUrl to URL of t
            set tTitle to title of t
            return (wId as text) & "\(sep)" & (tId as text) & "\(sep)" & tUrl & "\(sep)" & tTitle
        end tell
        """
        let output = try await AppleScriptRunner.shared.run(script)
        let parts = output.components(separatedBy: sep)
        guard parts.count >= 4 else {
            throw AppleScriptError.executionFailed("无法读取 Chrome 当前标签页信息")
        }

        let windowId = Int(parts[0])
        let tabId = Int(parts[1])
        let url = parts[2]
        let pageTitle = parts[3]

        let shortTitle = Self.makeConciseChromeTitle(pageTitle: pageTitle, url: url)
        return FlowSession(
            title: shortTitle,
            target: .chromeTab(ChromeTabContext(
                url: url,
                pageTitle: pageTitle,
                windowId: windowId,
                tabId: tabId
            ))
        )
    }

    func captureActiveSafariTab() async throws -> FlowSession {
        let sep = "<<<XL>>>"
        let script = """
        tell application "Safari"
            if (count of windows) is 0 then error "Safari 没有打开的窗口"
            repeat with w in windows
                try
                    set t to current tab of w
                    set wId to id of w
                    set tIdx to index of t
                    set tUrl to ""
                    try
                        set u to URL of t
                        if u is not missing value then set tUrl to u as text
                    end try
                    set tTitle to ""
                    try
                        set nm to name of t
                        if nm is not missing value then set tTitle to nm as text
                    end try
                    return (wId as text) & "\(sep)" & (tIdx as text) & "\(sep)" & tUrl & "\(sep)" & tTitle
                end try
            end repeat
            error "无法读取 Safari 当前标签页信息"
        end tell
        """
        let output = try await AppleScriptRunner.shared.run(script)
        let parts = output.components(separatedBy: sep)
        guard parts.count >= 4 else {
            throw AppleScriptError.executionFailed("无法读取 Safari 当前标签页信息")
        }

        let windowId = Int(parts[0])
        let tabIndex = Int(parts[1])
        let url = parts[2]
        let pageTitle = parts[3]

        let shortTitle = Self.makeConciseBrowserTitle(pageTitle: pageTitle, url: url, fallback: "Safari 标签页")
        return FlowSession(
            title: shortTitle,
            target: .safariTab(SafariTabContext(
                url: url,
                pageTitle: pageTitle,
                windowId: windowId,
                tabIndex: tabIndex
            ))
        )
    }

    /// Lists all currently open Safari tabs so users can pin any tab from the quick picker.
    func listOpenSafariTabs() async -> [FlowSession] {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty == false else {
            return []
        }
        let fieldSep = "<<<F>>>"
        let rowSep = "<<<R>>>"
        let script = """
        tell application "Safari"
            set outList to {}
            repeat with w in windows
                try
                    set wId to id of w
                    repeat with t in tabs of w
                        try
                            set tIdx to index of t
                            set tUrl to ""
                            try
                                set u to URL of t
                                if u is not missing value then set tUrl to u as text
                            end try
                            set tTitle to ""
                            try
                                set nm to name of t
                                if nm is not missing value then set tTitle to nm as text
                            end try
                            if tUrl is not "" or tTitle is not "" then
                                set end of outList to ((wId as text) & "\(fieldSep)" & (tIdx as text) & "\(fieldSep)" & tUrl & "\(fieldSep)" & tTitle)
                            end if
                        end try
                    end repeat
                end try
            end repeat
            set AppleScript's text item delimiters to "\(rowSep)"
            return outList as text
        end tell
        """
        guard let output = try? await AppleScriptRunner.shared.run(script), !output.isEmpty else {
            return []
        }
        return output.components(separatedBy: rowSep).compactMap { row in
            let parts = row.components(separatedBy: fieldSep)
            guard parts.count >= 4 else { return nil }
            let url = parts[2]
            let pageTitle = parts[3]
            guard !url.isEmpty || !pageTitle.isEmpty else { return nil }
            return FlowSession(
                title: Self.makeConciseBrowserTitle(pageTitle: pageTitle, url: url, fallback: "Safari 标签页"),
                target: .safariTab(SafariTabContext(
                    url: url,
                    pageTitle: pageTitle,
                    windowId: Int(parts[0]),
                    tabIndex: Int(parts[1])
                ))
            )
        }
    }

    func captureActiveTerminalTab() async throws -> FlowSession {
        let sep = "<<<XL>>>"
        let axInfo = Self.readActiveTerminalAXTab()
        let escapedExpectedWinTitle = AppleScriptRunner.escape(axInfo?.windowTitle ?? "")

        // Prefer matching the exact visible AXFocusedWindow title (reliable under macOS NSWindowTabGroup),
        // falling back to AppleScript's `front window`.
        let script = """
        tell application "Terminal"
            if (count of windows) is 0 then error "终端没有打开的窗口"
            set expectedName to "\(escapedExpectedWinTitle)"
            set targetWin to missing value
            if expectedName is not "" then
                repeat with w in windows
                    try
                        if ((name of w) as text) is expectedName then
                            if (count of tabs of w) > 0 then
                                set targetWin to w
                                exit repeat
                            end if
                        end if
                    end try
                end repeat
            end if
            if targetWin is missing value then
                set targetWin to front window
            end if
            set w to targetWin
            set t to selected tab of w
            set wId to id of w
            set wName to ""
            try
                set wName to (name of w) as text
            end try
            set tTty to tty of t
            set tCustomTitle to ""
            try
                set tCustomTitle to custom title of t
            end try
            set tIdx to 1
            repeat with i from 1 to (count of tabs of w)
                try
                    if (tty of tab i of w) is tTty then
                        set tIdx to i
                        exit repeat
                    end if
                end try
            end repeat
            return (wId as text) & "\(sep)" & (tIdx as text) & "\(sep)" & tTty & "\(sep)" & tCustomTitle & "\(sep)" & wName
        end tell
        """
        let output = try await AppleScriptRunner.shared.run(script)
        let parts = output.components(separatedBy: sep)
        guard parts.count >= 3 else {
            throw AppleScriptError.executionFailed("无法读取终端当前标签页信息")
        }

        let windowId = Int(parts[0])
        let tabIndex = Int(parts[1])
        let tty = parts[2]
        let rawCustom = parts.count >= 4 ? parts[3] : ""
        let customTitle = (!rawCustom.isEmpty && rawCustom != "终端" && rawCustom != "Terminal") ? rawCustom : nil
        let windowTitle = parts.count >= 5 && !parts[4].isEmpty ? parts[4] : nil

        let inspection = await ShellInspector.inspectTTY(tty)
        let shortTitle = Self.makeConciseTerminalTitle(
            customTitle: customTitle,
            cwd: inspection.cwd,
            process: inspection.foregroundProcess,
            tty: tty
        )

        return FlowSession(
            title: shortTitle,
            target: .terminalTab(TerminalTabContext(
                tty: tty,
                windowId: windowId,
                tabIndex: tabIndex,
                customTitle: customTitle,
                windowTitle: windowTitle ?? axInfo?.windowTitle,
                axTabTitle: axInfo?.tabTitle,
                axTabIndex: axInfo?.tabIndex,
                workingDirectory: inspection.cwd,
                foregroundProcess: inspection.foregroundProcess
            ))
        )
    }

    /// Reads the currently active Terminal.app AXWindow title and selected AXTabGroup radio button (if tabbed).
    static func readActiveTerminalAXTab() -> (windowTitle: String?, tabTitle: String?, tabIndex: Int?)? {
        guard AXIsProcessTrusted(),
              let termApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(termApp.processIdentifier)

        var targetWindow: AXUIElement?
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focusedRef {
            targetWindow = (focusedRef as! AXUIElement)
        } else {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement], let first = wins.first {
                targetWindow = first
            }
        }

        guard let win = targetWindow else { return nil }
        var titleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef)
        let winTitle = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return (winTitle, nil, nil)
        }

        for child in children {
            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef)
            guard (roleRef as? String) == "AXTabGroup" else { continue }

            var tgChildrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &tgChildrenRef) == .success,
                  let tgChildren = tgChildrenRef as? [AXUIElement] else {
                continue
            }

            var tabIdx = 0
            for item in tgChildren {
                var itemRoleRef: CFTypeRef?
                AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &itemRoleRef)
                guard (itemRoleRef as? String) == "AXRadioButton" else { continue }
                tabIdx += 1

                var valRef: CFTypeRef?
                AXUIElementCopyAttributeValue(item, kAXValueAttribute as CFString, &valRef)
                if (valRef as? Int) == 1 {
                    var tabTitleRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &tabTitleRef)
                    let tabTitle = (tabTitleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (winTitle, tabTitle, tabIdx)
                }
            }
        }
        return (winTitle, nil, nil)
    }

    /// Lists all currently open Chrome tabs so users can pin any tab from the quick picker.
    func listOpenChromeTabs() async -> [FlowSession] {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty == false else {
            return []
        }
        let fieldSep = "<<<F>>>"
        let rowSep = "<<<R>>>"
        let script = """
        tell application "Google Chrome"
            set outList to {}
            repeat with w in windows
                try
                    set wId to id of w
                    repeat with t in tabs of w
                        try
                            set tId to id of t
                            set tUrl to URL of t
                            set tTitle to title of t
                            set end of outList to ((wId as text) & "\(fieldSep)" & (tId as text) & "\(fieldSep)" & tUrl & "\(fieldSep)" & tTitle)
                        end try
                    end repeat
                end try
            end repeat
            set AppleScript's text item delimiters to "\(rowSep)"
            return outList as text
        end tell
        """
        guard let output = try? await AppleScriptRunner.shared.run(script), !output.isEmpty else {
            return []
        }
        return output.components(separatedBy: rowSep).compactMap { row in
            let parts = row.components(separatedBy: fieldSep)
            guard parts.count >= 4 else { return nil }
            let url = parts[2]
            guard !url.isEmpty else { return nil }
            let pageTitle = parts[3]
            return FlowSession(
                title: Self.makeConciseChromeTitle(pageTitle: pageTitle, url: url),
                target: .chromeTab(ChromeTabContext(
                    url: url,
                    pageTitle: pageTitle,
                    windowId: Int(parts[0]),
                    tabId: Int(parts[1])
                ))
            )
        }
    }

    /// Lists all currently open Terminal.app sheets/tabs.
    func listOpenTerminalTabs() async -> [FlowSession] {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").isEmpty == false else {
            return []
        }
        let fieldSep = "<<<F>>>"
        let rowSep = "<<<R>>>"
        let script = """
        tell application "Terminal"
            set outList to {}
            repeat with w in windows
                try
                    set wId to id of w
                    set wName to ""
                    try
                        set wName to (name of w) as text
                    end try
                    set tabList to tabs of w
                    set tabCount to count of tabList
                    repeat with i from 1 to tabCount
                        try
                            set t to item i of tabList
                            set tTty to tty of t
                            set tTitle to ""
                            try
                                set tTitle to custom title of t
                            end try
                            set end of outList to ((wId as text) & "\(fieldSep)" & (i as text) & "\(fieldSep)" & tTty & "\(fieldSep)" & tTitle & "\(fieldSep)" & wName)
                        end try
                    end repeat
                end try
            end repeat
            set AppleScript's text item delimiters to "\(rowSep)"
            return outList as text
        end tell
        """
        guard let output = try? await AppleScriptRunner.shared.run(script), !output.isEmpty else {
            return []
        }
        var results: [FlowSession] = []
        for row in output.components(separatedBy: rowSep) {
            let parts = row.components(separatedBy: fieldSep)
            guard parts.count >= 3 else { continue }
            let windowId = Int(parts[0])
            let tabIndex = Int(parts[1])
            let tty = parts[2]
            let rawCustom = parts.count >= 4 ? parts[3] : ""
            let customTitle = (!rawCustom.isEmpty && rawCustom != "终端" && rawCustom != "Terminal") ? rawCustom : nil
            let windowTitle = parts.count >= 5 && !parts[4].isEmpty ? parts[4] : nil
            let info = await ShellInspector.inspectTTY(tty)
            results.append(FlowSession(
                title: Self.makeConciseTerminalTitle(
                    customTitle: customTitle,
                    cwd: info.cwd,
                    process: info.foregroundProcess,
                    tty: tty
                ),
                target: .terminalTab(TerminalTabContext(
                    tty: tty,
                    windowId: windowId,
                    tabIndex: tabIndex,
                    customTitle: customTitle,
                    windowTitle: windowTitle,
                    axTabTitle: nil,
                    axTabIndex: nil,
                    workingDirectory: info.cwd,
                    foregroundProcess: info.foregroundProcess
                ))
            ))
        }
        return results
    }

    // MARK: - NeonSVN Bridge (127.0.0.1:47891)

    private struct NeonSVNContextResponse: Decodable {
        struct ProjectInfo: Decodable {
            var id: String?
            var name: String?
            var path: String?
        }
        struct TerminalInfo: Decodable {
            var id: String
            var number: Int?
            var projectId: String?
            var projectName: String?
            var cwd: String?
            var status: String?
        }
        var view: String?
        var project: ProjectInfo?
        var activeTerminal: TerminalInfo?
    }

    private struct NeonSVNSessionsResponse: Decodable {
        var terminals: [NeonSVNContextResponse.TerminalInfo]?
    }

    func captureActiveNeonSVN() async throws -> FlowSession {
        guard let url = URL(string: "http://127.0.0.1:47891/api/xinliu/context") else {
            throw AppleScriptError.executionFailed("无效的 NeonSVN 桥接地址")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw AppleScriptError.executionFailed("无法读取 NeonSVN 当前上下文")
        }
        let decoded = try JSONDecoder().decode(NeonSVNContextResponse.self, from: data)
        let view = decoded.view ?? "status"

        if view == "terminal", let term = decoded.activeTerminal {
            let projName = term.projectName ?? decoded.project?.name ?? "NeonSVN"
            let numSuffix = term.number.map { " #\($0)" } ?? ""
            return FlowSession(
                title: Self.truncate("\(projName)\(numSuffix)", limit: 20),
                target: .neonSVN(NeonSVNContext(
                    projectId: term.projectId ?? decoded.project?.id,
                    projectName: projName,
                    projectPath: decoded.project?.path ?? term.cwd,
                    view: "terminal",
                    terminalId: term.id,
                    terminalNumber: term.number,
                    cwd: term.cwd ?? decoded.project?.path
                ))
            )
        }

        let projName = decoded.project?.name ?? "NeonSVN"
        return FlowSession(
            title: Self.truncate(projName, limit: 20),
            target: .neonSVN(NeonSVNContext(
                projectId: decoded.project?.id,
                projectName: projName,
                projectPath: decoded.project?.path,
                view: view,
                terminalId: nil,
                terminalNumber: nil,
                cwd: decoded.project?.path
            ))
        )
    }

    /// Lists all currently open embedded terminals inside NeonSVN.
    func listOpenNeonSVNSessions() async -> [FlowSession] {
        guard let url = URL(string: "http://127.0.0.1:47891/api/xinliu/sessions") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.2
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(NeonSVNSessionsResponse.self, from: data),
              let terminals = decoded.terminals else {
            return []
        }

        return terminals.map { term in
            let projName = term.projectName ?? "NeonSVN"
            let numSuffix = term.number.map { " #\($0)" } ?? ""
            return FlowSession(
                title: Self.truncate("\(projName)\(numSuffix)", limit: 20),
                target: .neonSVN(NeonSVNContext(
                    projectId: term.projectId,
                    projectName: projName,
                    projectPath: term.cwd,
                    view: "terminal",
                    terminalId: term.id,
                    terminalNumber: term.number,
                    cwd: term.cwd
                ))
            )
        }
    }

    func captureGenericApp(_ app: NSRunningApplication) -> FlowSession {
        let appName = app.localizedName ?? "未知应用"
        let bundleId = app.bundleIdentifier ?? ""
        let windowTitle = Self.readFocusedWindowTitle(pid: app.processIdentifier)

        let shortTitle: String
        if let wt = windowTitle, !wt.isEmpty, wt != appName {
            shortTitle = Self.truncate(wt, limit: 22)
        } else {
            shortTitle = appName
        }

        return FlowSession(
            title: shortTitle,
            target: .genericApp(GenericAppContext(
                bundleIdentifier: bundleId,
                appName: appName,
                windowTitle: windowTitle
            ))
        )
    }

    static func readFocusedWindowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindow: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        guard err == .success, let windowElement = focusedWindow else { return nil }

        var titleValue: CFTypeRef?
        let titleErr = AXUIElementCopyAttributeValue(windowElement as! AXUIElement, kAXTitleAttribute as CFString, &titleValue)
        guard titleErr == .success, let title = titleValue as? String else { return nil }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func makeConciseChromeTitle(pageTitle: String, url: String) -> String {
        makeConciseBrowserTitle(pageTitle: pageTitle, url: url, fallback: "Chrome 标签页")
    }

    static func makeConciseBrowserTitle(pageTitle: String, url: String, fallback: String) -> String {
        let cleaned = pageTitle
            .replacingOccurrences(of: " - Google Chrome", with: "")
            .replacingOccurrences(of: " — Safari", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            return truncate(cleaned, limit: 20)
        }
        if let host = URL(string: url)?.host, !host.isEmpty {
            return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        }
        return fallback
    }

    static func makeConciseTerminalTitle(
        customTitle: String?,
        cwd: String?,
        process: String?,
        tty: String
    ) -> String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty,
           custom != "终端",
           custom != "Terminal" {
            return truncate(custom, limit: 20)
        }
        let folder = cwd.flatMap { path -> String? in
            let name = (path as NSString).lastPathComponent
            return (name.isEmpty || name == "/") ? nil : name
        }
        let niceProc: String? = {
            guard let p = process?.lowercased(), !p.isEmpty else { return nil }
            if ["zsh", "bash", "sh", "fish"].contains(p) { return nil }
            if p.contains("claude") { return "Claude" }
            if p.contains("gemini") { return "Gemini" }
            if p.contains("codex") { return "Codex" }
            return process
        }()

        switch (niceProc, folder) {
        case let (p?, f?):
            return truncate("\(p) · \(f)", limit: 20)
        case let (nil, f?):
            return truncate(f, limit: 20)
        case let (p?, nil):
            return truncate(p, limit: 20)
        case (nil, nil):
            return "终端 \(tty.replacingOccurrences(of: "/dev/", with: ""))"
        }
    }

    static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }
}
