import AppKit
import Foundation

struct LiveTerminalTabSnapshot {
    let tty: String
    let windowTitle: String
    let customTitle: String
    let processArgs: String
    let cwd: String?
}

struct LiveNeonSVNTerminalSnapshot {
    let terminalId: String
    let projectId: String?
    let projectName: String?
    let cwd: String?
    let number: Int?
}

struct LiveTerminalSnapshot {
    let terminalTabs: [LiveTerminalTabSnapshot]
    let neonSVNTerminals: [LiveNeonSVNTerminalSnapshot]
}

enum LiveSessionMatch {
    case terminal(LiveTerminalTabSnapshot)
    case neonSVN(LiveNeonSVNTerminalSnapshot)
}

@MainActor
final class AgentSessionLauncher {
    static let shared = AgentSessionLauncher()

    private init() {}

    /// Enters an AI Agent session:
    /// 1. If already open in Terminal.app or NeonSVN, focuses directly to that live tab/window.
    /// 2. Otherwise opens a new macOS Terminal.app window running the agent's resume command and binds its new TTY.
    func enter(session: AgentSession, store: AgentSessionStore) async -> String {
        let snapshot = await snapshotLiveOpenTerminals()

        if let match = findLiveMatch(for: session, in: snapshot) {
            switch match {
            case .neonSVN(let term):
                let flow = FlowSession(
                    title: session.title,
                    target: .neonSVN(NeonSVNContext(
                        projectId: term.projectId ?? session.lastNeonSVNProjectId,
                        projectName: term.projectName,
                        projectPath: term.cwd ?? session.cwd,
                        view: "terminal",
                        terminalId: term.terminalId,
                        terminalNumber: term.number,
                        cwd: term.cwd ?? session.cwd
                    ))
                )
                let outcome = await ContextSwitchService.shared.switchTo(session: flow)
                store.recordOpened(id: session.id)
                switch outcome {
                case .focused: return "已聚焦到正在运行的 NeonSVN 终端"
                case .reopened(let note): return note
                case .failed(let err): return err
                }

            case .terminal(let tab):
                let flow = FlowSession(
                    title: session.title,
                    target: .terminalTab(TerminalTabContext(
                        tty: tab.tty,
                        windowId: nil,
                        tabIndex: nil,
                        customTitle: tab.customTitle.isEmpty ? nil : tab.customTitle,
                        windowTitle: tab.windowTitle.isEmpty ? nil : tab.windowTitle,
                        axTabTitle: nil,
                        axTabIndex: nil,
                        workingDirectory: tab.cwd ?? session.cwd,
                        foregroundProcess: session.agent.processKeywords.first
                    ))
                )
                let outcome = await ContextSwitchService.shared.switchTo(session: flow)
                store.recordOpened(id: session.id, newTty: tab.tty)
                switch outcome {
                case .focused: return "会话已打开，已直接聚焦到对应终端"
                case .reopened(let note): return note
                case .failed(let err): return err
                }
            }
        }

        // Not currently open -> Launch in a new macOS Terminal.app window using the resume command
        let command = session.defaultResumeCommand()
        let escapedCmd = AppleScriptRunner.escape(command)
        let script = """
        tell application "Terminal"
            activate
            set newTab to do script "\(escapedCmd)"
            set newTty to ""
            try
                set newTty to tty of newTab
            end try
            return newTty
        end tell
        """

        do {
            let newTty = try await AppleScriptRunner.shared.run(script)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            store.recordOpened(id: session.id, newTty: newTty.isEmpty ? nil : newTty)
            return "已通过终端恢复会话：\(session.title)"
        } catch {
            return "打开终端失败：\(error.localizedDescription)"
        }
    }

    func snapshotLiveOpenTerminals() async -> LiveTerminalSnapshot {
        async let termTabs = readLiveTerminalAppTabs()
        async let neonTabs = readLiveNeonSVNTerminals()
        let (t, n) = await (termTabs, neonTabs)
        return LiveTerminalSnapshot(terminalTabs: t, neonSVNTerminals: n)
    }

    func findLiveMatch(for session: AgentSession, in snapshot: LiveTerminalSnapshot) -> LiveSessionMatch? {
        // 1. Exact NeonSVN terminal ID match
        if let tid = session.lastNeonSVNTerminalId, !tid.isEmpty,
           let match = snapshot.neonSVNTerminals.first(where: { $0.terminalId == tid }) {
            return .neonSVN(match)
        }

        let keywords = session.agent.processKeywords
        let hasAgentProcess: (LiveTerminalTabSnapshot) -> Bool = { tab in
            let lowerArgs = tab.processArgs.lowercased()
            let lowerTitle = tab.windowTitle.lowercased()
            return keywords.contains { kw in
                !kw.isEmpty && (lowerArgs.contains(kw) || lowerTitle.contains(kw))
            }
        }

        // 2. Exact TTY match (only if the agent is still running or TTY matches same working directory)
        if let savedTty = session.lastTty, !savedTty.isEmpty,
           let match = snapshot.terminalTabs.first(where: { $0.tty == savedTty }) {
            if hasAgentProcess(match) || (session.cwd != nil && match.cwd == session.cwd) {
                return .terminal(match)
            }
        }

        // 3. Process command line explicitly contains externalSessionId (e.g. `codex resume <uuid>` / `agy --resume <uuid>`)
        let sid = session.externalSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        if sid.count >= 8,
           let match = snapshot.terminalTabs.first(where: { $0.processArgs.contains(sid) }) {
            return .terminal(match)
        }

        // 4. Title match on an active agent terminal tab (Antigravity & Codex both put session title into Terminal custom/window title!)
        let cleanTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.count >= 4 {
            let prefix = String(cleanTitle.prefix(24))
            if let match = snapshot.terminalTabs.first(where: { tab in
                hasAgentProcess(tab) && (tab.customTitle.contains(prefix) || tab.windowTitle.contains(prefix))
            }) {
                return .terminal(match)
            }
        }

        // 5. Unique working directory + matching agent process
        if let cwd = session.cwd, !cwd.isEmpty {
            let dirMatches = snapshot.terminalTabs.filter { tab in
                hasAgentProcess(tab) && tab.cwd == cwd
            }
            if dirMatches.count == 1, let only = dirMatches.first {
                return .terminal(only)
            }
        }

        return nil
    }

    private func readLiveTerminalAppTabs() async -> [LiveTerminalTabSnapshot] {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").isEmpty else {
            return []
        }

        let fieldSep = "<<<F>>>"
        let rowSep = "<<<R>>>"
        let script = """
        tell application "Terminal"
            set outList to {}
            repeat with w in windows
                try
                    set wName to ""
                    try
                        set wName to (name of w) as text
                    end try
                    repeat with t in tabs of w
                        try
                            set tTty to tty of t
                            set ct to ""
                            try
                                set ct to custom title of t
                            end try
                            set end of outList to (tTty & "\(fieldSep)" & wName & "\(fieldSep)" & ct)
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

        // Batch read all process args grouped by TTY in a single `ps` call (fast!)
        let psOut = await ShellInspector.run(executable: "/bin/ps", arguments: ["-eo", "tty=,args="])
        var argsByShortTty: [String: String] = [:]
        for line in psOut.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { continue }
            let tty = String(parts[0])
            guard tty != "??" && tty != "?" else { continue }
            argsByShortTty[tty, default: ""] += " " + String(parts[1])
        }

        var results: [LiveTerminalTabSnapshot] = []
        var seenTty = Set<String>()
        for row in output.components(separatedBy: rowSep) {
            let parts = row.components(separatedBy: fieldSep)
            guard parts.count >= 3 else { continue }
            let tty = parts[0]
            guard !tty.isEmpty, !seenTty.contains(tty) else { continue }
            seenTty.insert(tty)
            let shortTty = tty.replacingOccurrences(of: "/dev/", with: "")
            let wName = parts[1]
            let ct = (parts[2] == "终端" || parts[2] == "Terminal") ? "" : parts[2]
            let procArgs = argsByShortTty[shortTty] ?? ""
            let inspected = await ShellInspector.inspectTTY(tty)
            results.append(LiveTerminalTabSnapshot(
                tty: tty,
                windowTitle: wName,
                customTitle: ct,
                processArgs: procArgs,
                cwd: inspected.cwd
            ))
        }
        return results
    }

    private func readLiveNeonSVNTerminals() async -> [LiveNeonSVNTerminalSnapshot] {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.neonsvn.app").isEmpty,
              let url = URL(string: "http://127.0.0.1:47891/api/xinliu/sessions") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return []
        }

        struct Resp: Decodable {
            struct Term: Decodable {
                var id: String
                var number: Int?
                var projectId: String?
                var projectName: String?
                var cwd: String?
                var status: String?
            }
            var terminals: [Term]?
        }
        guard let decoded = try? JSONDecoder().decode(Resp.self, from: data),
              let terms = decoded.terminals else {
            return []
        }
        return terms
            .filter { ($0.status ?? "running") == "running" }
            .map {
                LiveNeonSVNTerminalSnapshot(
                    terminalId: $0.id,
                    projectId: $0.projectId,
                    projectName: $0.projectName,
                    cwd: $0.cwd,
                    number: $0.number
                )
            }
    }
}
