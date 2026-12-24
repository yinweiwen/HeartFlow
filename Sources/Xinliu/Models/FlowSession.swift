import Foundation

/// The kind of workspace context represented by a FlowSession.
enum SessionTarget: Codable, Equatable, Hashable {
    case chromeTab(ChromeTabContext)
    case safariTab(SafariTabContext)
    case terminalTab(TerminalTabContext)
    case neonSVN(NeonSVNContext)
    case genericApp(GenericAppContext)

    var bundleIdentifier: String {
        switch self {
        case .chromeTab:
            return "com.google.Chrome"
        case .safariTab:
            return "com.apple.Safari"
        case .terminalTab:
            return "com.apple.Terminal"
        case .neonSVN:
            return "com.neonsvn.app"
        case .genericApp(let ctx):
            return ctx.bundleIdentifier
        }
    }

    var badgeSymbol: String {
        switch self {
        case .chromeTab:
            return "globe"
        case .safariTab:
            return "safari"
        case .terminalTab:
            return "terminal.fill"
        case .neonSVN:
            return "terminal.fill"
        case .genericApp:
            return "macwindow"
        }
    }

    var subtitle: String {
        switch self {
        case .chromeTab(let ctx):
            if let host = URL(string: ctx.url)?.host, !host.isEmpty {
                return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
            }
            return "Chrome"
        case .safariTab(let ctx):
            if let host = URL(string: ctx.url)?.host, !host.isEmpty {
                return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
            }
            return "Safari"
        case .terminalTab(let ctx):
            if let dir = ctx.workingDirectory, !dir.isEmpty {
                return (dir as NSString).lastPathComponent
            }
            if let tty = ctx.tty {
                return tty.replacingOccurrences(of: "/dev/", with: "")
            }
            return "Terminal"
        case .neonSVN(let ctx):
            if ctx.view == "terminal" || ctx.terminalId != nil {
                if let num = ctx.terminalNumber {
                    return "NeonSVN · 终端 #\(num)"
                }
                return "NeonSVN · 终端"
            }
            let viewLabel: String
            switch ctx.view {
            case "log": viewLabel = "历史"
            case "diff": viewLabel = "对比"
            case "ignore": viewLabel = "忽略"
            default: viewLabel = "状态"
            }
            return "NeonSVN · \(viewLabel)"
        case .genericApp(let ctx):
            return ctx.appName
        }
    }
}

struct NeonSVNContext: Codable, Equatable, Hashable {
    var projectId: String?
    var projectName: String?
    var projectPath: String?
    var view: String
    var terminalId: String?
    var terminalNumber: Int?
    var cwd: String?
}

struct ChromeTabContext: Codable, Equatable, Hashable {
    var url: String
    var pageTitle: String
    var windowId: Int?
    var tabId: Int?
}

struct SafariTabContext: Codable, Equatable, Hashable {
    var url: String
    var pageTitle: String
    var windowId: Int?
    var tabIndex: Int?
}

struct TerminalTabContext: Codable, Equatable, Hashable {
    /// Unique TTY device path for this Terminal.app sheet (e.g. "/dev/ttys004").
    var tty: String?
    var windowId: Int?
    var tabIndex: Int?
    var customTitle: String?
    /// Full Terminal window title (e.g. "es2influx — agy --dangerously-skip-permissions — 161×49").
    var windowTitle: String?
    /// Exact AXRadioButton title from macOS native AXTabGroup (e.g. "~/code/.../es2influx — agy ...").
    var axTabTitle: String?
    /// 1-based position inside native AXTabGroup (tie-breaker for identical directories).
    var axTabIndex: Int?
    var workingDirectory: String?
    var foregroundProcess: String?
}

struct GenericAppContext: Codable, Equatable, Hashable {
    var bundleIdentifier: String
    var appName: String
    var windowTitle: String?
}

enum AITaskState: String, Codable, Equatable, Hashable {
    case idle
    case running
    case completed
    case needsInput
    case error

    var label: String {
        switch self {
        case .idle: return ""
        case .running: return "运行中"
        case .completed: return "已完成"
        case .needsInput: return "待确认"
        case .error: return "出错"
        }
    }
}

enum SessionGroup: String, Codable, CaseIterable, Hashable {
    case work
    case other

    var displayName: String {
        switch self {
        case .work: return "工作"
        case .other: return "其他"
        }
    }

    var systemImage: String {
        switch self {
        case .work: return "briefcase.fill"
        case .other: return "sparkles"
        }
    }

    var opposite: SessionGroup {
        self == .work ? .other : .work
    }
}

enum SessionGroupFilter: String, Codable, CaseIterable, Hashable {
    case all
    case work
    case other

    var displayName: String {
        switch self {
        case .all: return "全部"
        case .work: return "工作"
        case .other: return "其他"
        }
    }

    var correspondingGroup: SessionGroup? {
        switch self {
        case .all: return nil
        case .work: return .work
        case .other: return .other
        }
    }
}

struct FlowSession: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    /// User-facing concise short description shown in the edge dock.
    var title: String
    var target: SessionTarget
    var group: SessionGroup = .work
    /// Optional custom icon (Emoji or 1-2 custom chars) displayed in collapsed mode (and expanded when set).
    var customIcon: String? = nil
    /// Optional named color theme key ("blue", "purple", "teal", "green", "orange", "pink", "indigo", "slate").
    var customColor: String? = nil
    var aiState: AITaskState = .idle
    var aiMessage: String?
    var aiSource: String?
    var hasUnreadAlert: Bool = false
    var isPinned: Bool = false
    var createdAt: Date = Date()
    var lastAccessedAt: Date = Date()
    var lastNotifiedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, title, target, group, customIcon, customColor, aiState, aiMessage, aiSource
        case hasUnreadAlert, isPinned, createdAt, lastAccessedAt, lastNotifiedAt
    }

    init(
        id: UUID = UUID(),
        title: String,
        target: SessionTarget,
        group: SessionGroup = .work,
        customIcon: String? = nil,
        customColor: String? = nil,
        aiState: AITaskState = .idle,
        aiMessage: String? = nil,
        aiSource: String? = nil,
        hasUnreadAlert: Bool = false,
        isPinned: Bool = false,
        createdAt: Date = Date(),
        lastAccessedAt: Date = Date(),
        lastNotifiedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.target = target
        self.group = group
        self.customIcon = customIcon
        self.customColor = customColor
        self.aiState = aiState
        self.aiMessage = aiMessage
        self.aiSource = aiSource
        self.hasUnreadAlert = hasUnreadAlert
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
        self.lastNotifiedAt = lastNotifiedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        target = try c.decode(SessionTarget.self, forKey: .target)
        group = try c.decodeIfPresent(SessionGroup.self, forKey: .group) ?? .work
        customIcon = try c.decodeIfPresent(String.self, forKey: .customIcon)
        customColor = try c.decodeIfPresent(String.self, forKey: .customColor)
        aiState = try c.decodeIfPresent(AITaskState.self, forKey: .aiState) ?? .idle
        aiMessage = try c.decodeIfPresent(String.self, forKey: .aiMessage)
        aiSource = try c.decodeIfPresent(String.self, forKey: .aiSource)
        hasUnreadAlert = try c.decodeIfPresent(Bool.self, forKey: .hasUnreadAlert) ?? false
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastAccessedAt = try c.decodeIfPresent(Date.self, forKey: .lastAccessedAt) ?? Date()
        lastNotifiedAt = try c.decodeIfPresent(Date.self, forKey: .lastNotifiedAt)
    }

    /// Generates a concise 1–2 char text monogram from the title (stripping generic AI prefixes like "Codex · ").
    var autoMonogram: String {
        var cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading agent prefixes like "Codex · ", "antigravity · ", "Claude · ", "agy · "
        let prefixes = ["codex · ", "antigravity · ", "claude · ", "gemini · ", "agy · ", "ai · "]
        let lower = cleaned.lowercased()
        for p in prefixes where lower.hasPrefix(p) {
            cleaned = String(cleaned.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        // Strip leading punctuation / symbols
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.alphanumerics.inverted.subtracting(.init(charactersIn: "\u{4E00}"..."\u{9FFF}")))
        if cleaned.isEmpty { cleaned = title }

        // Check if starts with CJK (Chinese/Japanese/Korean) -> take up to 2 CJK chars
        let scalars = Array(cleaned.unicodeScalars)
        if let first = scalars.first, first.value >= 0x4E00 && first.value <= 0x9FFF {
            let cjk = cleaned.filter { ch in
                ch.unicodeScalars.first.map { $0.value >= 0x4E00 && $0.value <= 0x9FFF } ?? false
            }
            return String(cjk.prefix(2))
        }

        // For ASCII / mixed names like "API-Server #2", "WebConsole #1", "data_loader", "heartflow"
        let words = cleaned
            .components(separatedBy: CharacterSet(charactersIn: " -_·|/:#"))
            .filter { !$0.isEmpty }
        if words.count >= 2 {
            // If first word is 2 uppercase letters (like "FS"), use it; else take first char of first 2 words
            if words[0].count == 2 && words[0] == words[0].uppercased() {
                return words[0]
            }
            let initials = words.prefix(2).compactMap { $0.first.map(String.init) }.joined()
            return initials.uppercased()
        }
        if let only = words.first {
            if only.count <= 2 { return only.uppercased() }
            // CamelCase initials (e.g. "PyRpcService" -> "PR")
            let uppers = only.filter { $0.isUppercase }
            if uppers.count >= 2 && uppers.count <= 3 {
                return String(uppers.prefix(2))
            }
            return String(only.prefix(2)).uppercased()
        }
        return String(cleaned.prefix(2)).uppercased()
    }

    var effectiveCollapsedGlyph: String {
        if let custom = customIcon?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return String(custom.prefix(2))
        }
        return autoMonogram
    }

    var hasCustomIcon: Bool {
        guard let custom = customIcon?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !custom.isEmpty
    }

    var displaySubtitle: String {
        if hasUnreadAlert, let msg = aiMessage, !msg.isEmpty {
            return msg
        }
        if aiState != .idle {
            if let msg = aiMessage, !msg.isEmpty {
                return "\(aiState.label) · \(msg)"
            }
            return aiState.label
        }
        return target.subtitle
    }
}

enum DockEdge: String, Codable, CaseIterable {
    case left
    case right

    var displayName: String {
        switch self {
        case .left: return "屏幕左侧"
        case .right: return "屏幕右侧"
        }
    }
}

struct AppPreferences: Codable, Equatable {
    var dockEdge: DockEdge = .right
    var verticalOffsetRatio: Double = 0.25
    var isCollapsed: Bool = false
    var autoHideAtEdge: Bool = false
    var selectedGroupFilter: SessionGroupFilter = .all
    var serverPort: UInt16 = 47890
    var enableSound: Bool = true
    var enableSystemNotification: Bool = true
    var autoCreateOnAINotify: Bool = true

    enum CodingKeys: String, CodingKey {
        case dockEdge, verticalOffsetRatio, isCollapsed, autoHideAtEdge, selectedGroupFilter
        case serverPort, enableSound, enableSystemNotification, autoCreateOnAINotify
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dockEdge = try c.decodeIfPresent(DockEdge.self, forKey: .dockEdge) ?? .right
        verticalOffsetRatio = try c.decodeIfPresent(Double.self, forKey: .verticalOffsetRatio) ?? 0.25
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        autoHideAtEdge = try c.decodeIfPresent(Bool.self, forKey: .autoHideAtEdge) ?? false
        selectedGroupFilter = try c.decodeIfPresent(SessionGroupFilter.self, forKey: .selectedGroupFilter) ?? .all
        serverPort = try c.decodeIfPresent(UInt16.self, forKey: .serverPort) ?? 47890
        enableSound = try c.decodeIfPresent(Bool.self, forKey: .enableSound) ?? true
        enableSystemNotification = try c.decodeIfPresent(Bool.self, forKey: .enableSystemNotification) ?? true
        autoCreateOnAINotify = try c.decodeIfPresent(Bool.self, forKey: .autoCreateOnAINotify) ?? true
    }
}
