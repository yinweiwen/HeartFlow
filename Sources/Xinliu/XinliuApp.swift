import AppKit
import Combine
import SwiftUI

@main
struct XinliuMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-screenshots"), idx + 1 < args.count {
            let outDir = args[idx + 1]
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            MainActor.assumeIsolated {
                ScreenshotGenerator.run(outputDir: outDir)
            }
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SessionStore()
    private let agentStore = AgentSessionStore()
    private let server = NotificationServer()
    private var dockPanel: EdgeDockPanel?
    private var agentManagerWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var autoHideMenuItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Initialize active external app tracker
        _ = ContextCaptureService.shared

        // Start local AI Hook HTTP server
        server.configure(store: store, agentStore: agentStore) { [weak self] sessionId in
            guard let self, let session = self.store.sessions.first(where: { $0.id == sessionId }) else {
                return
            }
            self.activateSession(session)
        }
        server.start(port: store.preferences.serverPort)

        // Ensure ~/.local/bin/xinliu-notify exists and includes latest env forwarding (e.g. NeonSVN)
        HookInstaller.ensureHelperScriptUpToDate(port: store.preferences.serverPort)

        setupMainMenu()
        setupDockPanel()
        setupStatusBarItem()
        setupGlobalHotkeys()
        observeUnreadCount()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openAgentManagerWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.unregisterAll()
        server.stop()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "AI Agent 会话管理", action: #selector(menuOpenAgentManager), keyEquivalent: "1"))
        appMenu.addItem(NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "隐藏心流", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(NSMenuItem(title: "退出心流", action: #selector(menuQuit), keyEquivalent: "q"))
        for item in appMenu.items where item.action != #selector(NSApplication.hide(_:)) {
            item.target = self
        }
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (enables ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z in search and inspector text fields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupDockPanel() {
        let rootView = EdgeDockView(
            store: store,
            server: server,
            onCaptureCurrent: { [weak self] in self?.captureCurrentWorkspace() },
            onSelectSession: { [weak self] session in self?.activateSession(session) },
            onOpenAgentManager: { [weak self] in self?.openAgentManagerWindow() },
            onOpenSettings: { [weak self] in self?.openSettingsWindow() },
            onDragChanged: { [weak self] delta in
                self?.dockPanel?.dragBy(deltaX: delta.width, deltaY: delta.height)
            },
            onDragEnded: { [weak self] in
                self?.dockPanel?.finishDragAndSnap()
            }
        )

        let panel = EdgeDockPanel(store: store, rootView: AnyView(rootView))
        panel.orderFrontRegardless()
        self.dockPanel = panel
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "心流")
            button.imagePosition = .imageLeading
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "捕获当前工作区 (⌃⌥S)", action: #selector(menuCapture), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "显示 / 隐藏边缘悬浮条", action: #selector(menuToggleDock), keyEquivalent: ""))
        let autoHideItem = NSMenuItem(title: "边缘自动隐藏（鼠标贴边滑出）", action: #selector(menuToggleAutoHide), keyEquivalent: "")
        autoHideItem.state = store.preferences.autoHideAtEdge ? .on : .off
        menu.addItem(autoHideItem)
        self.autoHideMenuItem = autoHideItem
        menu.addItem(NSMenuItem(title: "切换左 / 右贴边", action: #selector(menuFlipEdge), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "清除所有 AI 未读提示", action: #selector(menuClearAlerts), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "AI Agent 会话管理…", action: #selector(menuOpenAgentManager), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "设置与 AI Hooks…", action: #selector(menuOpenSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出心流", action: #selector(menuQuit), keyEquivalent: "q"))

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
        self.statusItem = item
    }

    private func observeUnreadCount() {
        store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in
                let unread = sessions.filter(\.hasUnreadAlert).count
                self?.statusItem?.button?.title = unread > 0 ? " \(unread)" : ""
            }
            .store(in: &cancellables)

        store.$preferences
            .receive(on: DispatchQueue.main)
            .sink { [weak self] prefs in
                self?.autoHideMenuItem?.state = prefs.autoHideAtEdge ? .on : .off
            }
            .store(in: &cancellables)
    }

    private func setupGlobalHotkeys() {
        let manager = HotkeyManager.shared
        manager.onCaptureTriggered = { [weak self] in
            self?.captureCurrentWorkspace()
        }
        manager.onJumpToIndex = { [weak self] index in
            guard let self else { return }
            let ordered = self.store.orderedSessions
            guard index < ordered.count else { return }
            self.activateSession(ordered[index])
        }
        manager.registerDefaults()
    }

    private func captureCurrentWorkspace() {
        Task {
            let result = await ContextCaptureService.shared.captureCurrentContext()
            switch result {
            case .success(let session):
                store.upsertCapturedSession(session)
            case .failure(let error):
                store.showToast(error.localizedDescription)
            }
        }
    }

    private func activateSession(_ session: FlowSession) {
        store.markActivated(id: session.id)
        Task {
            let outcome = await ContextSwitchService.shared.switchTo(session: session)
            switch outcome {
            case .focused:
                break
            case .reopened(let note):
                store.showToast(note)
            case .failed(let err):
                store.showToast(err)
            }
        }
    }

    @objc private func menuCapture() {
        captureCurrentWorkspace()
    }

    @objc private func menuToggleDock() {
        guard let panel = dockPanel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.reposition(animated: false)
            panel.orderFrontRegardless()
        }
    }

    @objc private func menuToggleAutoHide() {
        store.preferences.autoHideAtEdge.toggle()
        store.savePreferences()
    }

    @objc private func menuFlipEdge() {
        store.preferences.dockEdge = (store.preferences.dockEdge == .right) ? .left : .right
        store.savePreferences()
    }

    @objc private func menuClearAlerts() {
        store.clearAllAlerts()
    }

    @objc private func menuOpenAgentManager() {
        openAgentManagerWindow()
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    private func openAgentManagerWindow() {
        if let existing = agentManagerWindow {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            Task { await agentStore.refreshLiveStatus() }
            return
        }

        let managerView = AgentSessionManagerView(
            agentStore: agentStore,
            flowStore: store,
            server: server
        )
        let hosting = NSHostingController(rootView: managerView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "心流 · AI Agent 会话管理"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1020, height: 660))
        window.minSize = NSSize(width: 940, height: 600)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.agentManagerWindow = window
    }

    private func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let settingsView = SettingsView(store: store, server: server)
        let hosting = NSHostingController(rootView: settingsView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "心流 · 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = window
    }
}
