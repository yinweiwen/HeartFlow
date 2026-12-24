import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

struct EdgeDockView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var server: NotificationServer
    @ObservedObject var iconProvider = IconProvider.shared

    let onCaptureCurrent: () -> Void
    let onSelectSession: (FlowSession) -> Void
    let onOpenAgentManager: () -> Void
    let onOpenSettings: () -> Void
    let onDragChanged: (CGSize) -> Void
    let onDragEnded: () -> Void

    @State private var hoveredSessionId: UUID?
    @State private var editingSessionId: UUID?
    @State private var editingText: String = ""
    @State private var iconPickerSessionId: UUID?
    @State private var draggingSessionId: UUID?
    @State private var showPickerPopover: Bool = false
    @State private var lastDragTranslation: CGSize = .zero

    private var isCollapsed: Bool { store.preferences.isCollapsed }
    private var hasAnyUnreadAlert: Bool { store.sessions.contains(where: \.hasUnreadAlert) }

    var body: some View {
        ZStack {
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .opacity(store.isEdgeTucked ? 0.0 : 1.0)

            VStack(spacing: 0) {
                headerBar
                Divider().opacity(0.25)
                sessionList
                if let toast = store.statusToast, !isCollapsed {
                    toastBar(toast)
                }
                Divider().opacity(0.25)
                footerBar
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            )
            .opacity(store.isEdgeTucked ? 0.0 : 1.0)

            // Ultra-slim glowing edge handle shown only when tucked into the screen edge
            if store.isEdgeTucked {
                tuckedEdgeHandle
            }
        }
        .padding(1)
        .animation(.easeInOut(duration: 0.16), value: store.isEdgeTucked)
    }

    private var tuckedEdgeHandle: some View {
        HStack(spacing: 0) {
            if store.preferences.dockEdge == .left {
                Spacer(minLength: 0)
            }
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: hasAnyUnreadAlert
                            ? [Color.green.opacity(0.95), Color.mint.opacity(0.85)]
                            : [Color.cyan.opacity(0.65), Color.blue.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 4, height: hasAnyUnreadAlert ? 96 : 68)
                .shadow(color: (hasAnyUnreadAlert ? Color.green : Color.cyan).opacity(0.55), radius: 4)
            if store.preferences.dockEdge == .right {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            // Drag handle + logo mark
            HStack(spacing: 5) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.cyan, Color.blue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                if !isCollapsed {
                    Text("心流")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let delta = CGSize(
                            width: value.translation.width - lastDragTranslation.width,
                            height: value.translation.height - lastDragTranslation.height
                        )
                        lastDragTranslation = value.translation
                        onDragChanged(delta)
                    }
                    .onEnded { _ in
                        lastDragTranslation = .zero
                        onDragEnded()
                    }
            )
            .help("拖动调整上下位置，拖至另一侧自动贴边")

            Spacer(minLength: 0)

            if !isCollapsed {
                // Quick capture current workspace
                Button(action: onCaptureCurrent) {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Color.accentColor.opacity(0.16))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("捕获当前工作区 (⌃⌥S)")

                // Auto-hide at edge toggle
                Button {
                    store.preferences.autoHideAtEdge.toggle()
                    store.savePreferences()
                } label: {
                    Image(systemName: store.preferences.autoHideAtEdge ? "pin.slash" : "pin.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .frame(width: 20, height: 20)
                        .foregroundStyle(store.preferences.autoHideAtEdge ? Color.accentColor : Color.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.preferences.autoHideAtEdge ? "当前：贴边自动隐藏（点击改为常驻显示）" : "当前：常驻显示（点击开启贴边自动隐藏）")

                // Browse open Chrome / Terminal tabs
                Button {
                    showPickerPopover.toggle()
                } label: {
                    Image(systemName: "square.stack")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 22)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("从已打开的 Chrome / 终端标签页中选择")
                .popover(isPresented: $showPickerPopover, arrowEdge: store.preferences.dockEdge == .right ? .leading : .trailing) {
                    WorkspacePickerView(
                        onPick: { session in
                            store.upsertCapturedSession(session)
                            showPickerPopover = false
                        },
                        onClose: { showPickerPopover = false }
                    )
                }
            }

            // Collapse / expand toggle
            Button {
                store.preferences.isCollapsed.toggle()
                store.savePreferences()
            } label: {
                Image(systemName: collapseIconName)
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isCollapsed ? "展开文字描述" : "折叠为图标窄条")
        }
        .padding(.horizontal, isCollapsed ? 6 : 10)
        .frame(height: 40)
    }

    private var collapseIconName: String {
        switch (store.preferences.dockEdge, isCollapsed) {
        case (.right, false): return "chevron.right"
        case (.right, true): return "chevron.left"
        case (.left, false): return "chevron.left"
        case (.left, true): return "chevron.right"
        }
    }

    private var sessionList: some View {
        let ordered = store.orderedSessions

        return Group {
            if ordered.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, session in
                            if index > 0 && ordered[index - 1].group != session.group {
                                groupDivider(label: session.group.displayName)
                            }
                            sessionRow(session: session, index: index)
                                .opacity(draggingSessionId == session.id ? 0.45 : 1.0)
                                .onDrag {
                                    draggingSessionId = session.id
                                    return NSItemProvider(object: session.id.uuidString as NSString)
                                }
                                .onDrop(
                                    of: [UTType.text],
                                    delegate: SessionDropDelegate(
                                        targetSession: session,
                                        store: store,
                                        draggingSessionId: $draggingSessionId
                                    )
                                )
                        }
                    }
                    .padding(.horizontal, isCollapsed ? 5 : 6)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    @ViewBuilder
    private func groupDivider(label: String) -> some View {
        if isCollapsed {
            Rectangle()
                .fill(Color.primary.opacity(0.18))
                .frame(height: 1)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        } else {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: 0.75)
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: 0.75)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            if isCollapsed {
                Button(action: onCaptureCurrent) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("捕获当前工作区 (⌃⌥S)")
            } else {
                Text("暂无固定工作区")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("点击 + 或按 ⌃⌥S 捕获")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, isCollapsed ? 12 : 20)
    }

    @ViewBuilder
    private func sessionRow(session: FlowSession, index: Int) -> some View {
        let isHovered = hoveredSessionId == session.id
        let isActive = store.activeSessionId == session.id
        let isEditing = editingSessionId == session.id

        HStack(spacing: isCollapsed ? 0 : 8) {
            sessionIcon(for: session)

            if !isCollapsed {
                if isEditing {
                    TextField("简短描述", text: $editingText, onCommit: {
                        store.renameSession(id: session.id, newTitle: editingText)
                        editingSessionId = nil
                    })
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .onExitCommand {
                        editingSessionId = nil
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 4) {
                            if session.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                            }
                            Text(session.title)
                                .font(.system(size: 12, weight: session.hasUnreadAlert ? .semibold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        HStack(spacing: 4) {
                            if session.hasUnreadAlert || session.aiState != .idle {
                                Text(session.displaySubtitle)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(statusColor(for: session))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            } else {
                                Text(session.target.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isHovered {
                        HStack(spacing: 3) {
                            Button {
                                editingText = session.title
                                editingSessionId = session.id
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 9.5))
                                    .frame(width: 18, height: 18)
                                    .background(Color.primary.opacity(0.08))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("重命名")

                            Button {
                                store.removeSession(id: session.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .frame(width: 18, height: 18)
                                    .background(Color.primary.opacity(0.08))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("移除")
                        }
                    } else if index < 9 {
                        Text("\(index + 1)")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, isCollapsed ? 6 : 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(rowBackground(session: session, isHovered: isHovered, isActive: isActive))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(rowBorderColor(session: session, isActive: isActive), lineWidth: session.hasUnreadAlert ? 1.2 : 0.6)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredSessionId = hovering ? session.id : (hoveredSessionId == session.id ? nil : hoveredSessionId)
        }
        .onTapGesture {
            guard !isEditing else { return }
            onSelectSession(session)
        }
        .popover(
            isPresented: Binding(
                get: { iconPickerSessionId == session.id },
                set: { if !$0 && iconPickerSessionId == session.id { iconPickerSessionId = nil } }
            ),
            arrowEdge: store.preferences.dockEdge == .right ? .leading : .trailing
        ) {
            SessionIconPickerView(
                session: session,
                appIcon: iconProvider.appIcon(for: session.target.bundleIdentifier),
                onApply: { icon, color in
                    store.updateAppearance(id: session.id, customIcon: icon, customColor: color)
                },
                onClose: { iconPickerSessionId = nil }
            )
        }
        .contextMenu {
            Button("切换到此工作区") { onSelectSession(session) }
            Button("自定义图标 / 文字图标…") {
                iconPickerSessionId = session.id
            }
            Button("重命名…") {
                editingText = session.title
                editingSessionId = session.id
            }
            Button(session.isPinned ? "取消置顶" : "置顶") {
                store.togglePin(id: session.id)
            }
            Divider()
            Button("移至「\(session.group.opposite.displayName)」分组") {
                store.moveSession(id: session.id, to: session.group.opposite)
            }
            Divider()
            Button("移除", role: .destructive) {
                store.removeSession(id: session.id)
            }
        }
        .help("\(session.title)\n\(session.displaySubtitle)（可拖动排序，右键自定义图标）")
    }

    @ViewBuilder
    private func sessionIcon(for session: FlowSession) -> some View {
        let appIconImg = iconProvider.appIcon(for: session.target.bundleIdentifier)

        if isCollapsed || session.hasCustomIcon {
            CustomSessionBadge(
                session: session,
                appIcon: appIconImg,
                size: isCollapsed ? 30 : 26,
                miniAppSize: isCollapsed ? 14 : 12,
                statusColor: (session.hasUnreadAlert || session.aiState != .idle) ? statusColor(for: session) : nil,
                isPulsing: session.hasUnreadAlert || session.aiState == .running
            )
        } else {
            let browserFavicon: (favicon: NSImage, browserBundleId: String)? = {
                switch session.target {
                case .chromeTab(let ctx):
                    return iconProvider.favicon(for: ctx.url).map { ($0, "com.google.Chrome") }
                case .safariTab(let ctx):
                    return iconProvider.favicon(for: ctx.url).map { ($0, "com.apple.Safari") }
                default:
                    return nil
                }
            }()

            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let pair = browserFavicon {
                        Image(nsImage: pair.favicon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 21, height: 21)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    } else {
                        Image(nsImage: appIconImg)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 24, height: 24)
                    }
                }
                .frame(width: 26, height: 26)

                if session.hasUnreadAlert || session.aiState != .idle {
                    PulsingStatusDot(color: statusColor(for: session), isPulsing: session.hasUnreadAlert || session.aiState == .running)
                        .offset(x: 2, y: 2)
                } else if let pair = browserFavicon {
                    Image(nsImage: iconProvider.appIcon(for: pair.browserBundleId))
                        .resizable()
                        .frame(width: 10, height: 10)
                        .offset(x: 2, y: 2)
                }
            }
        }
    }

    private func rowBackground(session: FlowSession, isHovered: Bool, isActive: Bool) -> Color {
        if session.hasUnreadAlert {
            return statusColor(for: session).opacity(isHovered ? 0.22 : 0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.10)
        }
        if isActive {
            return Color.accentColor.opacity(0.11)
        }
        return Color.primary.opacity(0.03)
    }

    private func rowBorderColor(session: FlowSession, isActive: Bool) -> Color {
        if session.hasUnreadAlert {
            return statusColor(for: session).opacity(0.75)
        }
        if isActive {
            return Color.accentColor.opacity(0.35)
        }
        return Color.clear
    }

    private func statusColor(for session: FlowSession) -> Color {
        switch session.aiState {
        case .completed: return .green
        case .needsInput: return .orange
        case .running: return .cyan
        case .error: return .red
        case .idle: return .secondary
        }
    }

    private func toastBar(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(Color.accentColor.opacity(0.14))
    }

    private var footerBar: some View {
        HStack(spacing: isCollapsed ? 2 : 6) {
            if !isCollapsed {
                Circle()
                    .fill(server.isRunning ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                    .help(server.isRunning ? "AI Hook 监听中 (127.0.0.1:\(String(server.listenPort)))" : "AI 通知服务未运行")

                Text("⌃⌥S 捕获")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
            }

            Button(action: onOpenAgentManager) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("AI Agent 会话管理（Codex / Antigravity）")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("设置与 AI Hook 配置")
        }
        .padding(.horizontal, isCollapsed ? 5 : 10)
        .frame(height: 30)
    }
}

struct PulsingStatusDot: View {
    let color: Color
    let isPulsing: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            if isPulsing {
                Circle()
                    .fill(color.opacity(0.45))
                    .frame(width: 12, height: 12)
                    .scaleEffect(pulse ? 1.35 : 0.75)
                    .opacity(pulse ? 0.1 : 0.7)
                    .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1))
        }
        .onAppear {
            if isPulsing { pulse = true }
        }
    }
}

// MARK: - Drag & Drop Reorder Delegate

@MainActor
private struct SessionDropDelegate: DropDelegate {
    let targetSession: FlowSession
    let store: SessionStore
    @Binding var draggingSessionId: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggingId = draggingSessionId, draggingId != targetSession.id else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            store.reorderSession(draggingId: draggingId, targetId: targetSession.id)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingSessionId = nil
        return true
    }
}

// MARK: - Custom / Auto Text Monogram Badge with Top-Left Mini App Icon

private enum BadgePalette {
    static let all: [(key: String, label: String, top: Color, bottom: Color)] = [
        ("blue", "海蓝", Color(red: 0.18, green: 0.52, blue: 0.96), Color(red: 0.10, green: 0.34, blue: 0.80)),
        ("teal", "青碧", Color(red: 0.10, green: 0.68, blue: 0.68), Color(red: 0.06, green: 0.48, blue: 0.56)),
        ("purple", "靛紫", Color(red: 0.56, green: 0.34, blue: 0.94), Color(red: 0.38, green: 0.20, blue: 0.78)),
        ("indigo", "深蓝", Color(red: 0.32, green: 0.42, blue: 0.92), Color(red: 0.20, green: 0.26, blue: 0.72)),
        ("emerald", "翠绿", Color(red: 0.16, green: 0.72, blue: 0.46), Color(red: 0.08, green: 0.52, blue: 0.34)),
        ("amber", "琥珀", Color(red: 0.94, green: 0.60, blue: 0.14), Color(red: 0.80, green: 0.40, blue: 0.08)),
        ("rose", "玫红", Color(red: 0.92, green: 0.32, blue: 0.48), Color(red: 0.74, green: 0.18, blue: 0.36)),
        ("slate", "石墨", Color(red: 0.38, green: 0.44, blue: 0.54), Color(red: 0.24, green: 0.28, blue: 0.36))
    ]

    static func gradient(for session: FlowSession) -> LinearGradient {
        let pair: (Color, Color)
        if let key = session.customColor,
           let found = all.first(where: { $0.key == key }) {
            pair = (found.top, found.bottom)
        } else {
            var hash: UInt64 = 5381
            for byte in session.id.uuidString.utf8 {
                hash = ((hash << 5) &+ hash) &+ UInt64(byte)
            }
            let picked = all[Int(hash % UInt64(all.count))]
            pair = (picked.top, picked.bottom)
        }
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct CustomSessionBadge: View {
    let session: FlowSession
    let appIcon: NSImage
    let size: CGFloat
    let miniAppSize: CGFloat
    let statusColor: Color?
    let isPulsing: Bool

    private var glyph: String { session.effectiveCollapsedGlyph }

    private var isEmojiGlyph: Bool {
        guard let firstScalar = glyph.unicodeScalars.first else { return false }
        return firstScalar.properties.isEmojiPresentation || (firstScalar.properties.isEmoji && firstScalar.value > 0x238C)
    }

    private var fontSize: CGFloat {
        if isEmojiGlyph {
            return size * 0.56
        }
        return glyph.count >= 2 ? size * 0.37 : size * 0.47
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(BadgePalette.gradient(for: session))
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                )

            Text(glyph)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 1, x: 0, y: 0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: size, height: size)
        // Top-left mini App Icon badge (preserves Terminal / Chrome / Safari / NeonSVN app identity)
        .overlay(alignment: .topLeading) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                    .frame(width: miniAppSize + 2, height: miniAppSize + 2)
                    .shadow(color: .black.opacity(0.28), radius: 1.5, x: 0, y: 0.5)
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: miniAppSize, height: miniAppSize)
                    .clipShape(RoundedRectangle(cornerRadius: miniAppSize * 0.24, style: .continuous))
            }
            .offset(x: -4, y: -4)
        }
        // Bottom-right AI status dot
        .overlay(alignment: .bottomTrailing) {
            if let statusColor {
                PulsingStatusDot(color: statusColor, isPulsing: isPulsing)
                    .offset(x: 2, y: 2)
            }
        }
    }
}

private struct SessionIconPickerView: View {
    let session: FlowSession
    let appIcon: NSImage
    let onApply: (String?, String?) -> Void
    let onClose: () -> Void

    @State private var draftIcon: String
    @State private var draftColor: String?

    init(
        session: FlowSession,
        appIcon: NSImage,
        onApply: @escaping (String?, String?) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        self.appIcon = appIcon
        self.onApply = onApply
        self.onClose = onClose
        self._draftIcon = State(initialValue: session.customIcon ?? "")
        self._draftColor = State(initialValue: session.customColor)
    }

    private var previewSession: FlowSession {
        var copy = session
        copy.customIcon = draftIcon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftIcon
        copy.customColor = draftColor
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Live Preview
            HStack(spacing: 10) {
                CustomSessionBadge(
                    session: previewSession,
                    appIcon: appIcon,
                    size: 36,
                    miniAppSize: 16,
                    statusColor: nil,
                    isPulsing: false
                )
                .padding(.leading, 4)

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Text(previewSession.hasCustomIcon ? "当前：自定义图标" : "当前：自动提取文字「\(session.autoMonogram)」")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            // Custom text / emoji input + Reset to auto text monogram
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("文字图标或 Emoji（最多 2 字）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("自动提取文字") {
                        draftIcon = ""
                        onApply(nil, draftColor)
                    }
                    .font(.system(size: 10.5))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
                TextField("留空自动提取「\(session.autoMonogram)」", text: $draftIcon)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onChange(of: draftIcon) { _, newValue in
                        if newValue.count > 2 {
                            draftIcon = String(newValue.prefix(2))
                        }
                        onApply(draftIcon, draftColor)
                    }
            }

            // Emoji Presets
            VStack(alignment: .leading, spacing: 5) {
                Text("快捷图标")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                    ForEach(AgentSession.presetIcons, id: \.self) { emoji in
                        Button {
                            draftIcon = emoji
                            onApply(emoji, draftColor)
                        } label: {
                            Text(emoji)
                                .font(.system(size: 15))
                                .frame(width: 26, height: 26)
                                .background(draftIcon == emoji ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Color Theme Swatches
            VStack(alignment: .leading, spacing: 5) {
                Text("底色")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 7) {
                    Button {
                        draftColor = nil
                        onApply(draftIcon, nil)
                    } label: {
                        Text("自动")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(draftColor == nil ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07))
                            .foregroundStyle(draftColor == nil ? Color.accentColor : .secondary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    ForEach(BadgePalette.all, id: \.key) { swatch in
                        Button {
                            draftColor = swatch.key
                            onApply(draftIcon, swatch.key)
                        } label: {
                            Circle()
                                .fill(LinearGradient(colors: [swatch.top, swatch.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 18, height: 18)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(draftColor == swatch.key ? 0.85 : 0), lineWidth: 2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(swatch.label)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 276)
    }
}
