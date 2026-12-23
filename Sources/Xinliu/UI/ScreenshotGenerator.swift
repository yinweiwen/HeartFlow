import AppKit
import SwiftUI

/// Renders crisp 2x Retina screenshots of real Xinliu SwiftUI views using clean demo data (no personal data).
/// Invoked only via `Xinliu --render-screenshots <output_dir>`.
@MainActor
enum ScreenshotGenerator {
    static func run(outputDir: String) {
        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        let demoFlowStore = makeDemoFlowStore()
        let demoAgentStore = makeDemoAgentStore()
        let demoServer = NotificationServer()
        demoServer.start(port: 47899) // temporary loopback port so status dot is green

        // 1. Edge Dock (Expanded) on tasteful dark desktop wallpaper canvas
        demoFlowStore.preferences.isCollapsed = false
        let expandedCanvas = ZStack(alignment: .trailing) {
            desktopBackdrop(width: 480, height: 540)
            EdgeDockView(
                store: demoFlowStore,
                server: demoServer,
                onCaptureCurrent: {},
                onSelectSession: { _ in },
                onOpenAgentManager: {},
                onOpenSettings: {},
                onDragChanged: { _ in },
                onDragEnded: {}
            )
            .frame(width: 204, height: 468)
            .shadow(color: .black.opacity(0.45), radius: 18, x: -4, y: 8)
            .padding(.trailing, 18)
        }
        .frame(width: 480, height: 540)
        .preferredColorScheme(.dark)
        renderPNG(view: expandedCanvas, size: NSSize(width: 480, height: 540), to: outURL.appendingPathComponent("dock-expanded.png"))

        // 2. Edge Dock (Collapsed with custom/auto text icons + top-left mini app icons)
        demoFlowStore.preferences.isCollapsed = true
        let collapsedCanvas = ZStack(alignment: .trailing) {
            desktopBackdrop(width: 340, height: 520)
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("极简收缩态")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                    Text("自动提取标题文字或自定义 Emoji\n左上角保留原应用角标\n右下角实时显示 AI 完成呼吸灯")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineSpacing(4)
                }
                .padding(.leading, 24)

                Spacer()

                EdgeDockView(
                    store: demoFlowStore,
                    server: demoServer,
                    onCaptureCurrent: {},
                    onSelectSession: { _ in },
                    onOpenAgentManager: {},
                    onOpenSettings: {},
                    onDragChanged: { _ in },
                    onDragEnded: {}
                )
                .frame(width: 58, height: 432)
                .shadow(color: .black.opacity(0.45), radius: 18, x: -4, y: 8)
                .padding(.trailing, 18)
            }
        }
        .frame(width: 340, height: 520)
        .preferredColorScheme(.dark)
        renderPNG(view: collapsedCanvas, size: NSSize(width: 340, height: 520), to: outURL.appendingPathComponent("dock-collapsed.png"))

        // 3. AI Agent Session Manager (Full 3-column macOS window)
        let managerView = AgentSessionManagerView(
            agentStore: demoAgentStore,
            flowStore: demoFlowStore,
            server: demoServer,
            initialSelectedId: demoAgentStore.sessions.first?.id
        )
        .frame(width: 1020, height: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(.dark)
        renderPNG(view: managerView, size: NSSize(width: 1020, height: 640), to: outURL.appendingPathComponent("agent-manager.png"))

        // 4. Settings View (omit personal username in rendered docs; use clean demo port 47890 in UI)
        // We keep the 3 primary showcase screenshots (dock-expanded, dock-collapsed, agent-manager)
        demoServer.stop()
        print("Screenshots written to \(outputDir)")
    }

    private static func desktopBackdrop(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.08, blue: 0.16),
                    Color(red: 0.07, green: 0.14, blue: 0.25),
                    Color(red: 0.06, green: 0.10, blue: 0.19)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.cyan.opacity(0.32), Color.clear],
                center: UnitPoint(x: 0.2, y: 0.2),
                startRadius: 10,
                endRadius: width * 0.72
            )
            RadialGradient(
                colors: [Color.indigo.opacity(0.36), Color.clear],
                center: UnitPoint(x: 0.85, y: 0.82),
                startRadius: 10,
                endRadius: width * 0.75
            )
        }
    }

    private static func renderPNG<V: View>(view: V, size: NSSize, to url: URL) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .clear
        window.isOpaque = false

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // Pump RunLoop briefly so SwiftUI layout & state settle
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)

        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url, options: .atomic)
        }
        window.orderOut(nil)
    }

    private static func makeDemoFlowStore() -> SessionStore {
        let store = SessionStore(inMemoryOnly: true)
        let now = Date()
        let s1 = FlowSession(
            title: "Codex · api-gateway",
            target: .terminalTab(TerminalTabContext(
                tty: "/dev/ttys001",
                workingDirectory: "/Users/dev/code/api-gateway",
                foregroundProcess: "codex"
            )),
            group: .work,
            customIcon: "⚡",
            customColor: "blue",
            aiState: .completed,
            aiMessage: "单元测试 42/42 全部通过",
            aiSource: "codex",
            hasUnreadAlert: true,
            isPinned: true,
            lastAccessedAt: now
        )
        let s2 = FlowSession(
            title: "心流 · HeartFlow",
            target: .terminalTab(TerminalTabContext(
                tty: "/dev/ttys002",
                workingDirectory: "/Users/dev/code/HeartFlow",
                foregroundProcess: "agy"
            )),
            group: .work,
            customIcon: nil,
            customColor: "teal",
            aiState: .running,
            aiMessage: "构建 macOS 应用中…",
            aiSource: "antigravity",
            hasUnreadAlert: false,
            isPinned: false,
            lastAccessedAt: now.addingTimeInterval(-120)
        )
        let s3 = FlowSession(
            title: "GitHub PR #142",
            target: .chromeTab(ChromeTabContext(
                url: "https://github.com/yinweiwen/HeartFlow/pull/142",
                pageTitle: "feat: AX multi-tab switcher · PR #142"
            )),
            group: .work,
            customIcon: nil,
            customColor: "purple",
            lastAccessedAt: now.addingTimeInterval(-300)
        )
        let s4 = FlowSession(
            title: "数据链路监控面板",
            target: .safariTab(SafariTabContext(
                url: "https://grafana.local/d/pipeline",
                pageTitle: "数据链路监控面板"
            )),
            group: .work,
            customIcon: nil,
            customColor: "emerald",
            lastAccessedAt: now.addingTimeInterval(-500)
        )
        let s5 = FlowSession(
            title: "core-engine #1",
            target: .neonSVN(NeonSVNContext(
                projectId: "p1",
                projectName: "core-engine",
                projectPath: "/Users/dev/svn/core-engine",
                view: "terminal",
                terminalId: "t1",
                terminalNumber: 1,
                cwd: "/Users/dev/svn/core-engine"
            )),
            group: .work,
            customIcon: "🛠️",
            customColor: "indigo",
            lastAccessedAt: now.addingTimeInterval(-700)
        )
        let s6 = FlowSession(
            title: "技术周报与笔记",
            target: .genericApp(GenericAppContext(
                bundleIdentifier: "com.apple.Notes",
                appName: "备忘录",
                windowTitle: "技术周报与笔记"
            )),
            group: .other,
            customIcon: "📝",
            customColor: "amber",
            lastAccessedAt: now.addingTimeInterval(-1200)
        )
        let s7 = FlowSession(
            title: "算法刷题复盘",
            target: .chromeTab(ChromeTabContext(
                url: "https://leetcode.com/problemset/",
                pageTitle: "LeetCode"
            )),
            group: .other,
            customIcon: "💡",
            customColor: "rose",
            lastAccessedAt: now.addingTimeInterval(-2400)
        )
        store.sessions = [s1, s2, s3, s4, s5, s6, s7]
        store.activeSessionId = s2.id
        return store
    }

    private static func makeDemoAgentStore() -> AgentSessionStore {
        let store = AgentSessionStore(inMemoryOnly: true)
        let now = Date()
        let a1 = AgentSession(
            agent: .antigravity,
            externalSessionId: "00633dd6-2bb9-4a44-92d6-f7221af4e9c8",
            title: "HeartFlow 边缘悬浮条与多标签精准切换",
            icon: "🚀",
            tags: ["HeartFlow", "macOS", "SwiftUI"],
            group: "工具开发",
            isFavorite: true,
            cwd: "/Users/dev/code/HeartFlow",
            lastMessagePreview: "已完成拖动排序与收缩态文字图标",
            modelName: "gemini-neon",
            turnCount: 24,
            openCount: 15,
            createdAt: now.addingTimeInterval(-86400 * 2),
            lastActiveAt: now.addingTimeInterval(-60),
            lastOpenedAt: now.addingTimeInterval(-120),
            lastApp: "Terminal",
            lastTty: "/dev/ttys015"
        )
        let a2 = AgentSession(
            agent: .codex,
            externalSessionId: "01a29cad-6684-77a1-bf07-9bc04f4b66ce",
            title: "修复高并发 MQTT 协议解析与写入延迟",
            icon: "⚡",
            tags: ["api-gateway", "Go", "MQTT"],
            group: "架构排查",
            isFavorite: true,
            cwd: "/Users/dev/code/api-gateway",
            lastMessagePreview: "基准测试吞吐提升 3.4x，零数据丢失",
            modelName: "gpt-codex",
            turnCount: 18,
            openCount: 11,
            createdAt: now.addingTimeInterval(-86400 * 3),
            lastActiveAt: now.addingTimeInterval(-420),
            lastOpenedAt: now.addingTimeInterval(-600),
            lastApp: "Terminal",
            lastTty: "/dev/ttys012"
        )
        let a3 = AgentSession(
            agent: .codex,
            externalSessionId: "01a29bc4-e152-7283-a206-48b4ab8c30f4",
            title: "重构 InfluxDB 时序数据批量写入模块",
            icon: "📊",
            tags: ["data-loader", "InfluxDB", "性能优化"],
            group: "工作",
            isFavorite: false,
            cwd: "/Users/dev/code/data-loader",
            lastMessagePreview: "修复字段类型冲突并补充集成测试",
            turnCount: 12,
            openCount: 6,
            createdAt: now.addingTimeInterval(-86400),
            lastActiveAt: now.addingTimeInterval(-1800),
            lastOpenedAt: now.addingTimeInterval(-2000),
            lastApp: "Terminal",
            lastTty: "/dev/ttys005"
        )
        let a4 = AgentSession(
            agent: .claudeCode,
            externalSessionId: "9f8c2a11-7e12-40b9-9a02-119b2d8e41c0",
            title: "K8s 集群持久化存储卷与健康检查方案",
            icon: "🛠️",
            tags: ["Kubernetes", "DevOps"],
            group: "架构排查",
            isFavorite: false,
            cwd: "/Users/dev/code/infra-k8s",
            lastMessagePreview: "已生成 StatefulSet 与探针 YAML 模板",
            turnCount: 9,
            openCount: 4,
            createdAt: now.addingTimeInterval(-86400 * 4),
            lastActiveAt: now.addingTimeInterval(-5400)
        )
        let a5 = AgentSession(
            agent: .antigravity,
            externalSessionId: "89dd1e58-a5e3-4c02-bf6b-7a04b92e5f63",
            title: "Markdown 编辑器实时预览与快捷键优化",
            icon: "📝",
            tags: ["editor", "Frontend"],
            group: "工具开发",
            isFavorite: false,
            cwd: "/Users/dev/code/md-studio",
            lastMessagePreview: "修复中文输入法组合态光标偏移问题",
            turnCount: 14,
            openCount: 7,
            createdAt: now.addingTimeInterval(-86400 * 5),
            lastActiveAt: now.addingTimeInterval(-14400)
        )
        let a6 = AgentSession(
            agent: .geminiCLI,
            externalSessionId: "757d91e5-9183-4aab-b93f-eae739772f98",
            title: "技术架构复盘与设计文档梳理",
            icon: "💡",
            tags: ["文档", "RFC"],
            group: "其他",
            isFavorite: false,
            cwd: "/Users/dev/notes/rfc",
            lastMessagePreview: "整理核心模块边界与时序图",
            turnCount: 6,
            openCount: 3,
            createdAt: now.addingTimeInterval(-86400 * 6),
            lastActiveAt: now.addingTimeInterval(-28800)
        )

        store.sessions = [a1, a2, a3, a4, a5, a6]
        store.liveOpenSessionIds = [a1.id, a2.id]
        return store
    }
}
