import AppKit
import SwiftUI

enum AgentSidebarScope: Hashable {
    case all
    case favorites
    case liveOpen
    case agent(AgentKind)
    case group(String)
}

struct AgentSessionManagerView: View {
    @ObservedObject var agentStore: AgentSessionStore
    @ObservedObject var flowStore: SessionStore
    @ObservedObject var server: NotificationServer

    @State private var scope: AgentSidebarScope = .all
    @State private var selectedTag: String? = nil
    @State private var searchText: String = ""
    @State private var sortBy: AgentSessionSort = .lastActive
    @State private var pinFavoritesFirst: Bool = true
    @State private var selectedSessionId: UUID? = nil

    init(
        agentStore: AgentSessionStore,
        flowStore: SessionStore,
        server: NotificationServer,
        initialSelectedId: UUID? = nil
    ) {
        self.agentStore = agentStore
        self.flowStore = flowStore
        self.server = server
        self._selectedSessionId = State(initialValue: initialSelectedId)
    }

    @State private var showNewGroupSheet = false
    @State private var newGroupName = ""
    @State private var showHooksPopover = false
    @State private var hookFeedback: String?
    @State private var actionBanner: String?

    @State private var newTagInput = ""
    @State private var customGroupDraft = ""

    private var filteredSessions: [AgentSession] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let base = agentStore.sessions.filter { session in
            switch scope {
            case .all:
                break
            case .favorites:
                if !session.isFavorite { return false }
            case .liveOpen:
                if !agentStore.liveOpenSessionIds.contains(session.id) { return false }
            case .agent(let kind):
                if session.agent != kind { return false }
            case .group(let grp):
                if session.group != grp { return false }
            }

            if let tag = selectedTag, !session.tags.contains(tag) {
                return false
            }

            if !query.isEmpty {
                let tokens = query.split(separator: " ").map(String.init)
                let haystack = [
                    session.title,
                    session.agent.displayName,
                    session.group,
                    session.tags.joined(separator: " "),
                    session.cwd ?? "",
                    session.externalSessionId,
                    session.lastMessagePreview ?? ""
                ].joined(separator: " ").lowercased()
                for token in tokens {
                    if token.hasPrefix("#") {
                        let tagToken = String(token.dropFirst())
                        if !session.tags.contains(where: { $0.lowercased().contains(tagToken) }) {
                            return false
                        }
                    } else if !haystack.contains(token) {
                        return false
                    }
                }
            }
            return true
        }

        return base.sorted { a, b in
            if pinFavoritesFirst && a.isFavorite != b.isFavorite {
                return a.isFavorite && !b.isFavorite
            }
            switch sortBy {
            case .lastActive:
                return a.lastActiveAt > b.lastActiveAt
            case .turnCount:
                if a.turnCount != b.turnCount { return a.turnCount > b.turnCount }
                return a.lastActiveAt > b.lastActiveAt
            case .openCount:
                if a.openCount != b.openCount { return a.openCount > b.openCount }
                return a.lastActiveAt > b.lastActiveAt
            case .lastOpened:
                let da = a.lastOpenedAt ?? .distantPast
                let db = b.lastOpenedAt ?? .distantPast
                if da != db { return da > db }
                return a.lastActiveAt > b.lastActiveAt
            case .createdAt:
                return a.createdAt > b.createdAt
            }
        }
    }

    private var selectedSession: AgentSession? {
        guard let id = selectedSessionId else { return nil }
        return agentStore.sessions.first(where: { $0.id == id })
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarView
                .frame(width: 206)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))

            Divider()

            VStack(spacing: 0) {
                topToolbar
                if let banner = actionBanner ?? agentStore.statusMessage {
                    bannerBar(banner)
                }
                if selectedTag != nil || !searchText.isEmpty || scope != .all {
                    activeFiltersBar
                }
                Divider()
                sessionListView
            }
            .frame(minWidth: 460, maxWidth: .infinity)

            if let session = selectedSession {
                Divider()
                inspectorView(for: session)
                    .frame(width: 286)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
            }
        }
        .frame(minWidth: 940, minHeight: 620)
        .task {
            if agentStore.sessions.isEmpty {
                await agentStore.importExistingSessions()
            } else {
                await agentStore.refreshLiveStatus()
            }
        }
        .alert("新建分组", isPresented: $showNewGroupSheet) {
            TextField("例如：后端重构 / 客户交付", text: $newGroupName)
            Button("取消", role: .cancel) { newGroupName = "" }
            Button("创建") {
                agentStore.addGroup(newGroupName)
                newGroupName = ""
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Quick Views
                VStack(alignment: .leading, spacing: 3) {
                    sidebarHeader("快捷视图")
                    sidebarRow(title: "全部会话", icon: "tray.full", count: agentStore.sessions.count, isSelected: scope == .all) {
                        scope = .all
                    }
                    sidebarRow(
                        title: "我的收藏",
                        icon: "star.fill",
                        iconColor: .orange,
                        count: agentStore.sessions.filter(\.isFavorite).count,
                        isSelected: scope == .favorites
                    ) {
                        scope = .favorites
                    }
                    sidebarRow(
                        title: "终端运行中",
                        icon: "circle.fill",
                        iconColor: .green,
                        count: agentStore.liveOpenSessionIds.count,
                        isSelected: scope == .liveOpen
                    ) {
                        scope = .liveOpen
                    }
                }

                // Agents
                VStack(alignment: .leading, spacing: 3) {
                    sidebarHeader("AI Agent")
                    ForEach(AgentKind.builtInCases, id: \.self) { kind in
                        let cnt = agentStore.sessions.filter { $0.agent == kind }.count
                        sidebarRow(
                            title: kind.displayName,
                            emoji: kind.defaultIcon,
                            count: cnt,
                            isSelected: scope == .agent(kind)
                        ) {
                            scope = (scope == .agent(kind)) ? .all : .agent(kind)
                        }
                    }
                }

                // Groups
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        sidebarHeader("分组")
                        Spacer()
                        Button {
                            showNewGroupSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("新建分组")
                    }

                    ForEach(agentStore.allGroups, id: \.self) { grp in
                        let cnt = agentStore.sessions.filter { $0.group == grp }.count
                        sidebarRow(
                            title: grp,
                            icon: "folder",
                            count: cnt,
                            isSelected: scope == .group(grp)
                        ) {
                            scope = (scope == .group(grp)) ? .all : .group(grp)
                        }
                        .contextMenu {
                            if grp != "工作" {
                                Button("删除分组（会话归入「工作」）", role: .destructive) {
                                    if scope == .group(grp) { scope = .all }
                                    agentStore.removeGroup(grp)
                                }
                            }
                        }
                    }
                }

                // Tags
                let tags = agentStore.allTagsWithCounts
                if !tags.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            sidebarHeader("标签")
                            Spacer()
                            if selectedTag != nil {
                                Button("清除") { selectedTag = nil }
                                    .font(.system(size: 10))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        FlexibleTagGrid(tags: tags.prefix(24).map(\.tag), selectedTag: selectedTag) { tag in
                            selectedTag = (selectedTag == tag) ? nil : tag
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func sidebarHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.bottom, 2)
    }

    private func sidebarRow(
        title: String,
        icon: String? = nil,
        emoji: String? = nil,
        iconColor: Color = .secondary,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let emoji {
                    Text(emoji).font(.system(size: 12))
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.accentColor : iconColor)
                        .frame(width: 14)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Top Toolbar

    private var topToolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                // Search field
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("搜索标题、#标签、目录、Session ID…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                // Sort Picker
                Picker("排序", selection: $sortBy) {
                    ForEach(AgentSessionSort.allCases, id: \.self) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 98)
                .help("排序方式")

                // Pin favorites toggle
                Button {
                    pinFavoritesFirst.toggle()
                } label: {
                    Image(systemName: pinFavoritesFirst ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundStyle(pinFavoritesFirst ? .orange : .secondary)
                        .frame(width: 28, height: 26)
                        .background(pinFavoritesFirst ? Color.orange.opacity(0.14) : Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(pinFavoritesFirst ? "收藏已置顶（点击关闭）" : "点击开启收藏置顶")

                // Hooks setup popover
                Button {
                    showHooksPopover.toggle()
                } label: {
                    Label("Hooks", systemImage: "link.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("配置 Codex / Antigravity 自动接入 Hook")
                .popover(isPresented: $showHooksPopover) {
                    hooksPopoverContent
                }

                // Import existing sessions
                Button {
                    Task { await agentStore.importExistingSessions() }
                } label: {
                    if agentStore.isImporting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("扫描导入", systemImage: "arrow.down.doc")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(agentStore.isImporting)
                .help("扫描并导入本地已有的 Codex 与 Antigravity 历史会话")

                // Refresh live status
                Button {
                    Task {
                        await agentStore.refreshLiveStatus()
                        showBanner("已刷新运行状态：\(agentStore.liveOpenSessionIds.count) 个会话在终端中活跃")
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("刷新哪些会话当前已在终端中打开")

                // Manual add session
                Button {
                    let created = AgentSession(
                        agent: .codex,
                        externalSessionId: "",
                        title: "新建 AI 会话",
                        icon: "⚡",
                        tags: [],
                        group: currentDefaultGroup
                    )
                    agentStore.upsertManual(created)
                    selectedSessionId = created.id
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("手动新增一条 AI 会话记录")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var currentDefaultGroup: String {
        if case .group(let grp) = scope { return grp }
        return "工作"
    }

    private var hooksPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自动接入 AI Agent 会话 (Hooks)")
                .font(.system(size: 13, weight: .semibold))
            Text("安装后，每次在 Codex 或 Antigravity 创建新会话或完成对话，都会自动登记并更新对话次数。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 7) {
                hookInstallRow(
                    name: "Codex CLI",
                    detail: "~/.codex/hooks.json (SessionStart + Prompt + Stop)",
                    installed: HookInstaller.isCodexHooksInstalled
                ) {
                    do {
                        let p = try HookInstaller.installCodexHooks(port: server.listenPort)
                        hookFeedback = "✓ 已安装 Codex Hooks：\(p)"
                    } catch {
                        hookFeedback = "失败：\(error.localizedDescription)"
                    }
                }

                hookInstallRow(
                    name: "Antigravity CLI (agy)",
                    detail: "~/.gemini/config/hooks.json (SessionStart + Stop)",
                    installed: HookInstaller.isAntigravityHooksInstalled
                ) {
                    do {
                        let p = try HookInstaller.installAntigravityHooks(port: server.listenPort)
                        hookFeedback = "✓ 已安装 Antigravity Hooks：\(p)"
                    } catch {
                        hookFeedback = "失败：\(error.localizedDescription)"
                    }
                }

                hookInstallRow(
                    name: "Claude Code",
                    detail: "~/.claude/settings.json",
                    installed: HookInstaller.isClaudeHooksInstalled
                ) {
                    do {
                        let p = try HookInstaller.installClaudeCodeHooks(port: server.listenPort)
                        hookFeedback = "✓ 已安装 Claude Code Hooks：\(p)"
                    } catch {
                        hookFeedback = "失败：\(error.localizedDescription)"
                    }
                }
            }

            if let fb = hookFeedback {
                Text(fb)
                    .font(.system(size: 11))
                    .foregroundStyle(fb.hasPrefix("✓") ? .green : .red)
            }
        }
        .padding(14)
        .frame(width: 390)
    }

    private func hookInstallRow(name: String, detail: String, installed: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer()
            Button(installed ? "重新写入" : "一键安装", action: action)
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
        }
        .padding(8)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func bannerBar(_ text: String) -> some View {
        HStack {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
            Spacer()
            Button {
                actionBanner = nil
                agentStore.statusMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12))
    }

    private var activeFiltersBar: some View {
        HStack(spacing: 8) {
            Text("显示 \(filteredSessions.count) / \(agentStore.sessions.count) 个会话")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            if let tag = selectedTag {
                HStack(spacing: 4) {
                    Text("#\(tag)")
                        .font(.system(size: 11, weight: .medium))
                    Button { selectedTag = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 8.5))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.16))
                .foregroundStyle(Color.accentColor)
                .clipShape(Capsule())
            }

            Spacer()

            Button("重置筛选") {
                scope = .all
                selectedTag = nil
                searchText = ""
            }
            .font(.system(size: 11))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    // MARK: - Session List

    private var sessionListView: some View {
        let items = filteredSessions
        return Group {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(agentStore.sessions.isEmpty ? "尚未收录 AI Agent 会话" : "没有符合当前筛选条件的会话")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    if agentStore.sessions.isEmpty {
                        HStack(spacing: 10) {
                            Button("扫描导入已有 Codex / Antigravity 会话") {
                                Task { await agentStore.importExistingSessions() }
                            }
                            .buttonStyle(.borderedProminent)
                            Button("配置自动 Hook") {
                                showHooksPopover = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { session in
                            sessionCard(session)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func sessionCard(_ session: AgentSession) -> some View {
        let isSelected = selectedSessionId == session.id
        let isLive = agentStore.liveOpenSessionIds.contains(session.id)

        return HStack(spacing: 10) {
            // Custom Icon + Live indicator
            ZStack(alignment: .bottomTrailing) {
                Text(session.icon.isEmpty ? session.agent.defaultIcon : session.icon)
                    .font(.system(size: 20))
                    .frame(width: 38, height: 38)
                    .background(agentTint(session.agent).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                if isLive {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }
            }

            // Main content
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(session.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(session.agent.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(agentTint(session.agent).opacity(0.16))
                        .foregroundStyle(agentTint(session.agent))
                        .clipShape(Capsule())

                    Text(session.group)
                        .font(.system(size: 10))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())

                    if isLive {
                        Text("运行中")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.18))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
                    }
                }

                // Tags + CWD
                HStack(spacing: 6) {
                    ForEach(session.tags.prefix(4), id: \.self) { tag in
                        Button {
                            selectedTag = (selectedTag == tag) ? nil : tag
                        } label: {
                            Text("#\(tag)")
                                .font(.system(size: 10))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(selectedTag == tag ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
                                .foregroundStyle(selectedTag == tag ? Color.accentColor : .secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }

                    if let cwd = session.cwd, !cwd.isEmpty {
                        Text(shortenHome(cwd))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                // Stats & preview
                HStack(spacing: 10) {
                    Label("\(session.turnCount) 轮对话", systemImage: "bubble.left")
                    Label("\(session.openCount) 次进入", systemImage: "arrow.up.right.square")
                    Text(relativeTime(session.lastActiveAt))
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            // Quick Actions
            HStack(spacing: 6) {
                Button {
                    agentStore.toggleFavorite(id: session.id)
                } label: {
                    Image(systemName: session.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 13))
                        .foregroundStyle(session.isFavorite ? .orange : .secondary)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .help(session.isFavorite ? "取消收藏" : "收藏会话")

                Button {
                    enterSession(session)
                } label: {
                    Label(isLive ? "聚焦" : "进入", systemImage: isLive ? "scope" : "terminal")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(isLive ? .green : .accentColor)
                .controlSize(.small)
                .help(isLive ? "该会话已在终端打开，点击直接聚焦" : "在终端窗口中恢复此会话")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.2 : 0.6)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            enterSession(session)
        }
        .onTapGesture {
            selectedSessionId = session.id
        }
        .contextMenu {
            Button(isLive ? "聚焦到正在运行的终端" : "在终端中恢复进入") { enterSession(session) }
            Button(session.isFavorite ? "取消收藏" : "收藏") { agentStore.toggleFavorite(id: session.id) }
            Button("固定到心流边缘悬浮条") { pinToEdgeDock(session) }
            if !session.externalSessionId.isEmpty {
                Button("复制 Session ID") { copyText(session.externalSessionId) }
            }
            Button("复制恢复命令") { copyText(session.defaultResumeCommand()) }
            Divider()
            Button("删除记录", role: .destructive) {
                if selectedSessionId == session.id { selectedSessionId = nil }
                agentStore.deleteSession(id: session.id)
            }
        }
    }

    // MARK: - Right Inspector / Editor

    private func inspectorView(for session: AgentSession) -> some View {
        let isLive = agentStore.liveOpenSessionIds.contains(session.id)

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("编辑会话")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    Button {
                        selectedSessionId = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                // Icon Picker
                VStack(alignment: .leading, spacing: 6) {
                    Text("图标").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("Emoji", text: binding(for: session, keyPath: \.icon))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 58)
                        Text("点击下方快速选择")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                        ForEach(AgentSession.presetIcons, id: \.self) { emoji in
                            Button {
                                var updated = session
                                updated.icon = emoji
                                agentStore.updateSession(updated)
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 15))
                                    .frame(width: 26, height: 26)
                                    .background(session.icon == emoji ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.05))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Title
                VStack(alignment: .leading, spacing: 4) {
                    Text("标题").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    TextField("简明标题", text: binding(for: session, keyPath: \.title))
                        .textFieldStyle(.roundedBorder)
                }

                // Agent & Favorite
                HStack {
                    Picker("Agent", selection: Binding(
                        get: { session.agent },
                        set: { newAgent in
                            var updated = session
                            updated.agent = newAgent
                            agentStore.updateSession(updated)
                        }
                    )) {
                        ForEach(AgentKind.builtInCases, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)

                    Spacer()

                    Toggle("收藏", isOn: binding(for: session, keyPath: \.isFavorite))
                        .toggleStyle(.checkbox)
                }

                // Group
                VStack(alignment: .leading, spacing: 5) {
                    Text("分组").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Picker("分组", selection: binding(for: session, keyPath: \.group)) {
                        ForEach(agentStore.allGroups, id: \.self) { grp in
                            Text(grp).tag(grp)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)

                    HStack(spacing: 6) {
                        TextField("新分组名…", text: $customGroupDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                            .onSubmit { addAndAssignCustomGroup(to: session) }
                        Button("添加") { addAndAssignCustomGroup(to: session) }
                            .controlSize(.small)
                            .disabled(customGroupDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                // Tags
                VStack(alignment: .leading, spacing: 6) {
                    Text("标签 (Tags)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    if !session.tags.isEmpty {
                        FlexibleEditableTagGrid(tags: session.tags) { tagToRemove in
                            var updated = session
                            updated.tags.removeAll { $0 == tagToRemove }
                            agentStore.updateSession(updated)
                        }
                    }
                    HStack(spacing: 6) {
                        TextField("输入标签，逗号分隔后回车…", text: $newTagInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                            .onSubmit { appendTags(to: session) }
                        Button("添加") { appendTags(to: session) }
                            .controlSize(.small)
                            .disabled(newTagInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                // Working directory
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("工作目录").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer()
                        if let cwd = session.cwd, !cwd.isEmpty {
                            Button("在 Finder 显示") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: cwd)
                            }
                            .font(.system(size: 10.5))
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                    TextField("/Users/…", text: Binding(
                        get: { session.cwd ?? "" },
                        set: { val in
                            var updated = session
                            updated.cwd = val.isEmpty ? nil : val
                            agentStore.updateSession(updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                }

                // External Session ID
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Session ID").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer()
                        if !session.externalSessionId.isEmpty {
                            Button("复制") { copyText(session.externalSessionId) }
                                .font(.system(size: 10.5))
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    TextField("Codex / Antigravity UUID", text: binding(for: session, keyPath: \.externalSessionId))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                }

                // Custom resume command
                VStack(alignment: .leading, spacing: 4) {
                    Text("终端恢复命令（留空自动生成）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField(session.defaultResumeCommand(), text: Binding(
                        get: { session.customResumeCommand ?? "" },
                        set: { val in
                            var updated = session
                            updated.customResumeCommand = val.isEmpty ? nil : val
                            agentStore.updateSession(updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10.5, design: .monospaced))
                }

                Divider()

                // Action Buttons
                VStack(spacing: 8) {
                    Button {
                        enterSession(session)
                    } label: {
                        Label(isLive ? "聚焦到正在运行的终端" : "在终端窗口中进入会话", systemImage: isLive ? "scope" : "terminal")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isLive ? .green : .accentColor)

                    HStack(spacing: 8) {
                        Button {
                            pinToEdgeDock(session)
                        } label: {
                            Label("固定到悬浮条", systemImage: "pin")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            selectedSessionId = nil
                            agentStore.deleteSession(id: session.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .help("删除此会话记录")
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: - Helpers

    private func binding<T>(for session: AgentSession, keyPath: WritableKeyPath<AgentSession, T>) -> Binding<T> {
        Binding(
            get: {
                agentStore.sessions.first(where: { $0.id == session.id })?[keyPath: keyPath] ?? session[keyPath: keyPath]
            },
            set: { newValue in
                guard var current = agentStore.sessions.first(where: { $0.id == session.id }) else { return }
                current[keyPath: keyPath] = newValue
                agentStore.updateSession(current)
            }
        )
    }

    private func addAndAssignCustomGroup(to session: AgentSession) {
        let trimmed = customGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        agentStore.addGroup(trimmed)
        if var current = agentStore.sessions.first(where: { $0.id == session.id }) {
            current.group = trimmed
            agentStore.updateSession(current)
        }
        customGroupDraft = ""
    }

    private func appendTags(to session: AgentSession) {
        let parts = newTagInput
            .components(separatedBy: CharacterSet(charactersIn: ",， "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^#", with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty, var current = agentStore.sessions.first(where: { $0.id == session.id }) else { return }
        for tag in parts where !current.tags.contains(tag) {
            current.tags.append(tag)
        }
        agentStore.updateSession(current)
        newTagInput = ""
    }

    private func enterSession(_ session: AgentSession) {
        Task {
            let msg = await AgentSessionLauncher.shared.enter(session: session, store: agentStore)
            showBanner(msg)
        }
    }

    private func pinToEdgeDock(_ session: AgentSession) {
        let target: SessionTarget
        if let tid = session.lastNeonSVNTerminalId, !tid.isEmpty {
            target = .neonSVN(NeonSVNContext(
                projectId: session.lastNeonSVNProjectId,
                projectName: session.folderName.isEmpty ? session.title : session.folderName,
                projectPath: session.cwd,
                view: "terminal",
                terminalId: tid,
                terminalNumber: nil,
                cwd: session.cwd
            ))
        } else {
            target = .terminalTab(TerminalTabContext(
                tty: session.lastTty,
                windowId: nil,
                tabIndex: nil,
                customTitle: session.title,
                windowTitle: session.lastTerminalWindowTitle,
                axTabTitle: nil,
                axTabIndex: nil,
                workingDirectory: session.cwd,
                foregroundProcess: session.agent.processKeywords.first
            ))
        }
        let flow = FlowSession(
            title: ContextCaptureService.truncate(session.title, limit: 20),
            target: target,
            group: session.group == "其他" ? .other : .work,
            customIcon: session.icon.isEmpty ? nil : session.icon
        )
        flowStore.upsertCapturedSession(flow)
        showBanner("已固定到心流边缘悬浮条：\(session.title)")
    }

    private func showBanner(_ text: String) {
        actionBanner = text
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if actionBanner == text { actionBanner = nil }
        }
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showBanner("已复制到剪贴板")
    }

    private func agentTint(_ kind: AgentKind) -> Color {
        switch kind {
        case .codex: return .blue
        case .antigravity: return .purple
        case .claudeCode: return .orange
        case .geminiCLI: return .teal
        case .custom: return .gray
        }
    }

    private func shortenHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// Simple wrapping tag cloud for Sidebar filtering.
private struct FlexibleTagGrid: View {
    let tags: [String]
    let selectedTag: String?
    let onTap: (String) -> Void

    var body: some View {
        let rows = chunkedRows(tags, maxCharsPerRow: 20)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { tag in
                        let active = selectedTag == tag
                        Button {
                            onTap(tag)
                        } label: {
                            Text("#\(tag)")
                                .font(.system(size: 10.5))
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
                                .foregroundStyle(active ? Color.accentColor : .secondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func chunkedRows(_ items: [String], maxCharsPerRow: Int) -> [[String]] {
        var rows: [[String]] = []
        var cur: [String] = []
        var chars = 0
        for item in items {
            let len = item.count + 3
            if !cur.isEmpty && chars + len > maxCharsPerRow {
                rows.append(cur)
                cur = [item]
                chars = len
            } else {
                cur.append(item)
                chars += len
            }
        }
        if !cur.isEmpty { rows.append(cur) }
        return rows
    }
}

/// Wrapping editable tag chips with delete button for the Inspector.
private struct FlexibleEditableTagGrid: View {
    let tags: [String]
    let onRemove: (String) -> Void

    var body: some View {
        let rows = chunkedRows(tags, maxCharsPerRow: 24)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 5) {
                    ForEach(row, id: \.self) { tag in
                        HStack(spacing: 3) {
                            Text("#\(tag)")
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Button {
                                onRemove(tag)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private func chunkedRows(_ items: [String], maxCharsPerRow: Int) -> [[String]] {
        var rows: [[String]] = []
        var cur: [String] = []
        var chars = 0
        for item in items {
            let len = item.count + 4
            if !cur.isEmpty && chars + len > maxCharsPerRow {
                rows.append(cur)
                cur = [item]
                chars = len
            } else {
                cur.append(item)
                chars += len
            }
        }
        if !cur.isEmpty { rows.append(cur) }
        return rows
    }
}
