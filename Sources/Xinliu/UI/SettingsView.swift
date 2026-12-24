import AppKit
import ApplicationServices
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var server: NotificationServer

    @State private var selectedTab: Int = 0
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var hookStatusMessage: String?
    @State private var automationStatusMessage: String?
    @State private var claudeInstalled = HookInstaller.isClaudeHooksInstalled
    @State private var geminiInstalled = HookInstaller.isGeminiHooksInstalled
    @State private var codexInstalled = HookInstaller.isCodexHooksInstalled
    @State private var antigravityInstalled = HookInstaller.isAntigravityHooksInstalled

    init(store: SessionStore, server: NotificationServer, initialTab: Int = 0) {
        self.store = store
        self.server = server
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem { Label("外观与交互", systemImage: "sidebar.right") }
                .tag(0)

            aiHooksTab
                .tabItem { Label("AI 任务通知", systemImage: "bell.badge") }
                .tag(1)

            permissionsTab
                .tabItem { Label("系统权限", systemImage: "lock.shield") }
                .tag(2)
        }
        .frame(width: 520, height: 420)
        .onAppear {
            accessibilityGranted = AXIsProcessTrusted()
            refreshHookStatuses()
        }
    }

    private var generalTab: some View {
        Form {
            Section("边缘吸附") {
                Picker("吸附位置", selection: Binding(
                    get: { store.preferences.dockEdge },
                    set: {
                        store.preferences.dockEdge = $0
                        store.savePreferences()
                    }
                )) {
                    ForEach(DockEdge.allCases, id: \.self) { edge in
                        Text(edge.displayName).tag(edge)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("折叠为极简图标窄条", isOn: Binding(
                    get: { store.preferences.isCollapsed },
                    set: {
                        store.preferences.isCollapsed = $0
                        store.savePreferences()
                    }
                ))

                Toggle("吸附隐藏到屏幕边缘（鼠标贴边自动滑出）", isOn: Binding(
                    get: { store.preferences.autoHideAtEdge },
                    set: {
                        store.preferences.autoHideAtEdge = $0
                        store.savePreferences()
                    }
                ))
            }

            Section("通知行为") {
                Toggle("AI 完成时播放提示音", isOn: Binding(
                    get: { store.preferences.enableSound },
                    set: {
                        store.preferences.enableSound = $0
                        store.savePreferences()
                    }
                ))
                Toggle("发送 macOS 系统横幅通知", isOn: Binding(
                    get: { store.preferences.enableSystemNotification },
                    set: {
                        store.preferences.enableSystemNotification = $0
                        store.savePreferences()
                    }
                ))
                Toggle("未固定的终端收到 AI 通知时自动创建卡片", isOn: Binding(
                    get: { store.preferences.autoCreateOnAINotify },
                    set: {
                        store.preferences.autoCreateOnAINotify = $0
                        store.savePreferences()
                    }
                ))
            }

            Section("全局快捷键") {
                LabeledContent("捕获当前活跃工作区", value: "⌃⌥S")
                LabeledContent("快速切换至第 1~9 个会话", value: "⌃⌥1 ~ ⌃⌥9")
            }
        }
        .formStyle(.grouped)
    }

    private var aiHooksTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Server status card
                HStack {
                    Circle()
                        .fill(server.isRunning ? Color.green : Color.red)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.isRunning ? "本地 Hook 接收服务运行中" : "服务未启动")
                            .font(.system(size: 13, weight: .semibold))
                        Text("http://127.0.0.1:\(String(server.listenPort))/api/notify")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("发送测试通知") {
                        sendTestNotification()
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                // One-click installers
                VStack(alignment: .leading, spacing: 10) {
                    Text("一键配置 AI CLI Hooks")
                        .font(.system(size: 13, weight: .semibold))

                    Text("安装 ~/.local/bin/xinliu-notify 并在 AI 工具完成任务或等待确认时，自动定位所属 Terminal.app 标签页并点亮心流卡片。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Button {
                                do {
                                    let path = try HookInstaller.installCodexHooks(port: server.listenPort)
                                    refreshHookStatuses()
                                    hookStatusMessage = "✓ 已写入 Codex Hooks（SessionStart + Prompt + Stop）：\(path)"
                                } catch {
                                    hookStatusMessage = "安装失败：\(error.localizedDescription)"
                                }
                            } label: {
                                Label(codexInstalled ? "Codex CLI (已安装)" : "安装 Codex Hook",
                                      systemImage: codexInstalled ? "checkmark.circle.fill" : "plus.circle")
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                do {
                                    let path = try HookInstaller.installAntigravityHooks(port: server.listenPort)
                                    refreshHookStatuses()
                                    hookStatusMessage = "✓ 已写入 Antigravity Hooks（SessionStart + Stop）：\(path)"
                                } catch {
                                    hookStatusMessage = "安装失败：\(error.localizedDescription)"
                                }
                            } label: {
                                Label(antigravityInstalled ? "Antigravity (已安装)" : "安装 Antigravity Hook",
                                      systemImage: antigravityInstalled ? "checkmark.circle.fill" : "plus.circle")
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        HStack(spacing: 10) {
                            Button {
                                do {
                                    let path = try HookInstaller.installClaudeCodeHooks(port: server.listenPort)
                                    refreshHookStatuses()
                                    hookStatusMessage = "✓ 已写入 Claude Code Hooks：\(path)"
                                } catch {
                                    hookStatusMessage = "安装失败：\(error.localizedDescription)"
                                }
                            } label: {
                                Label(claudeInstalled ? "Claude Code (已安装)" : "安装 Claude Code Hook",
                                      systemImage: claudeInstalled ? "checkmark.circle.fill" : "plus.circle")
                            }

                            Button {
                                do {
                                    let path = try HookInstaller.installGeminiCLIHooks(port: server.listenPort)
                                    refreshHookStatuses()
                                    hookStatusMessage = "✓ 已写入 Gemini CLI Hooks：\(path)"
                                } catch {
                                    hookStatusMessage = "安装失败：\(error.localizedDescription)"
                                }
                            } label: {
                                Label(geminiInstalled ? "Gemini CLI (已安装)" : "安装 Gemini CLI Hook",
                                      systemImage: geminiInstalled ? "checkmark.circle.fill" : "plus.circle")
                            }

                            Button("更新 CLI 脚本") {
                                do {
                                    try HookInstaller.installHelperScript(port: server.listenPort)
                                    refreshHookStatuses()
                                    hookStatusMessage = "✓ 已安装脚本：\(HookInstaller.helperScriptPath)"
                                } catch {
                                    hookStatusMessage = "安装失败：\(error.localizedDescription)"
                                }
                            }
                        }
                    }

                    if let msg = hookStatusMessage {
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundStyle(msg.contains("失败") ? .red : .green)
                    }
                }

                // Codex & custom snippets
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Codex CLI 配置 (~/.codex/config.toml)")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("复制") {
                            copyToClipboard(HookInstaller.codexSnippet())
                            hookStatusMessage = "已复制 Codex 配置片段"
                        }
                        .controlSize(.small)
                    }
                    codeBlock(HookInstaller.codexSnippet())
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("命令行 / 脚本手动触发示例")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("复制") {
                            copyToClipboard(HookInstaller.manualCurlSnippet(port: server.listenPort))
                            hookStatusMessage = "已复制命令行示例"
                        }
                        .controlSize(.small)
                    }
                    codeBlock(HookInstaller.manualCurlSnippet(port: server.listenPort))
                }
            }
            .padding(18)
        }
    }

    private var permissionsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Accessibility
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(accessibilityGranted ? .green : .orange)
                        Text("辅助功能 (Accessibility)")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("用于精准切换多标签/多窗口终端（如 Terminal.app 合并标签页），以及读取/置顶其他 App 的指定窗口。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !accessibilityGranted {
                    Button("前往授权") {
                        requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Text("已授权")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.green)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Automation
            VStack(alignment: .leading, spacing: 8) {
                Text("自动化控制权限 (Automation)")
                    .font(.system(size: 13, weight: .semibold))
                Text("首次捕获或切换 Safari / Google Chrome / 终端标签页时，macOS 会弹出授权框，请点击“允许”。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button("测试 Safari") {
                        Task {
                            do {
                                _ = try await AppleScriptRunner.shared.run(#"tell application "Safari" to count of windows"#)
                                automationStatusMessage = "✓ Safari 自动化权限正常"
                            } catch {
                                automationStatusMessage = "Safari 自动化失败：\(error.localizedDescription)"
                            }
                        }
                    }

                    Button("测试 Chrome") {
                        Task {
                            do {
                                _ = try await AppleScriptRunner.shared.run(#"tell application "Google Chrome" to count of windows"#)
                                automationStatusMessage = "✓ Google Chrome 自动化权限正常"
                            } catch {
                                automationStatusMessage = "Chrome 自动化失败：\(error.localizedDescription)"
                            }
                        }
                    }

                    Button("测试终端") {
                        Task {
                            do {
                                _ = try await AppleScriptRunner.shared.run(#"tell application "Terminal" to count of windows"#)
                                automationStatusMessage = "✓ Terminal.app 自动化权限正常"
                            } catch {
                                automationStatusMessage = "终端自动化失败：\(error.localizedDescription)"
                            }
                        }
                    }

                    Button("刷新状态") {
                        accessibilityGranted = AXIsProcessTrusted()
                    }
                }

                if let msg = automationStatusMessage {
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(msg.hasPrefix("✓") ? .green : .orange)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            Spacer()
        }
        .padding(18)
    }

    private func codeBlock(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .textSelection(.enabled)
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func refreshHookStatuses() {
        claudeInstalled = HookInstaller.isClaudeHooksInstalled
        geminiInstalled = HookInstaller.isGeminiHooksInstalled
        codexInstalled = HookInstaller.isCodexHooksInstalled
        antigravityInstalled = HookInstaller.isAntigravityHooksInstalled
    }

    private func sendTestNotification() {
        Task {
            guard let url = URL(string: "http://127.0.0.1:\(server.listenPort)/api/notify") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "source": "claude-code",
                "event": "stop",
                "title": "Claude · 示例任务",
                "message": "单元测试全部通过，等待检查",
                "cwd": FileManager.default.homeDirectoryForCurrentUser.path
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await URLSession.shared.data(for: req)
        }
    }
}
