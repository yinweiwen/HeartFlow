import Foundation

/// Extensible AI Agent kind (Codex, Antigravity, Claude Code, Gemini CLI, or future custom agents).
enum AgentKind: Codable, Equatable, Hashable {
    case codex
    case antigravity
    case claudeCode
    case geminiCLI
    case custom(String)

    static let builtInCases: [AgentKind] = [.codex, .antigravity, .claudeCode, .geminiCLI]

    var rawKey: String {
        switch self {
        case .codex: return "codex"
        case .antigravity: return "antigravity"
        case .claudeCode: return "claude-code"
        case .geminiCLI: return "gemini-cli"
        case .custom(let name): return name
        }
    }

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .claudeCode: return "Claude Code"
        case .geminiCLI: return "Gemini CLI"
        case .custom(let name): return name.isEmpty ? "AI Agent" : name
        }
    }

    var defaultIcon: String {
        switch self {
        case .codex: return "⚡"
        case .antigravity: return "🚀"
        case .claudeCode: return "🧠"
        case .geminiCLI: return "✨"
        case .custom: return "🤖"
        }
    }

    var processKeywords: [String] {
        switch self {
        case .codex: return ["codex"]
        case .antigravity: return ["agy", "antigravity"]
        case .claudeCode: return ["claude"]
        case .geminiCLI: return ["gemini"]
        case .custom(let s): return [s.lowercased()]
        }
    }

    static func from(source: String) -> AgentKind {
        let lower = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("codex") { return .codex }
        if lower.contains("antigravity") || lower == "agy" { return .antigravity }
        if lower.contains("claude") { return .claudeCode }
        if lower.contains("gemini") { return .geminiCLI }
        return .custom(source.isEmpty ? "AI" : source)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = Self.from(source: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawKey)
    }
}

enum AgentSessionSort: String, Codable, CaseIterable, Hashable {
    case lastActive
    case turnCount
    case openCount
    case lastOpened
    case createdAt

    var displayName: String {
        switch self {
        case .lastActive: return "最新活跃"
        case .turnCount: return "对话次数"
        case .openCount: return "使用频率"
        case .lastOpened: return "最近进入"
        case .createdAt: return "创建时间"
        }
    }
}

struct AgentSession: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var agent: AgentKind
    /// External agent session/conversation UUID (used for `codex resume <id>` / `agy --resume <id>`).
    var externalSessionId: String
    var title: String
    var icon: String
    var tags: [String] = []
    var group: String = "工作"
    var isFavorite: Bool = false
    var cwd: String?
    var lastMessagePreview: String?
    var modelName: String?

    var turnCount: Int = 1
    var openCount: Int = 0
    var createdAt: Date = Date()
    var lastActiveAt: Date = Date()
    var lastOpenedAt: Date?

    // Live runtime location bindings (updated via hooks or launcher)
    var lastApp: String? // "Terminal" or "NeonSVN"
    var lastTty: String?
    var lastTerminalWindowTitle: String?
    var lastNeonSVNTerminalId: String?
    var lastNeonSVNProjectId: String?

    /// Optional custom command override when launching in Terminal.
    var customResumeCommand: String?

    var folderName: String {
        guard let cwd, !cwd.isEmpty else { return "" }
        let name = (cwd as NSString).lastPathComponent
        return name == "/" ? cwd : name
    }

    func defaultResumeCommand() -> String {
        if let custom = customResumeCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let sid = externalSessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cdPrefix: String = {
            guard let cwd, !cwd.isEmpty else { return "" }
            return "cd \(Self.shellQuote(cwd)) && "
        }()

        switch agent {
        case .codex:
            if sid.isEmpty {
                return "\(cdPrefix)codex resume --last"
            }
            return "\(cdPrefix)codex resume \(Self.shellQuote(sid))"
        case .antigravity:
            if sid.isEmpty {
                return "\(cdPrefix)agy --continue"
            }
            return "\(cdPrefix)agy --resume \(Self.shellQuote(sid))"
        case .claudeCode:
            if sid.isEmpty {
                return "\(cdPrefix)claude --continue"
            }
            return "\(cdPrefix)claude --resume \(Self.shellQuote(sid))"
        case .geminiCLI:
            if sid.isEmpty {
                return "\(cdPrefix)gemini --resume latest"
            }
            return "\(cdPrefix)gemini --resume \(Self.shellQuote(sid))"
        case .custom(let cmd):
            let bin = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            if bin.isEmpty { return cdPrefix.isEmpty ? "zsh" : "cd \(Self.shellQuote(cwd ?? "~"))" }
            return "\(cdPrefix)\(bin)"
        }
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static let presetIcons: [String] = [
        "⚡", "🚀", "🧠", "✨", "🛠️", "🐛", "📊", "🌐",
        "📦", "🎯", "🔒", "🧪", "📝", "💡", "🔥", "🎮",
        "📁", "🔍", "⚙️", "📡", "🤖", "💎", "🧭", "📌"
    ]
}
