import AppKit
import Combine
import SwiftUI

/// Non-activating borderless floating NSPanel that snaps magnetically to the left or right screen edge
/// and optionally tucks completely into the edge until the cursor approaches.
@MainActor
final class EdgeDockPanel: NSPanel {
    private let store: SessionStore
    private var cancellables = Set<AnyCancellable>()
    private var hostingView: NSHostingView<AnyView>?

    private let expandedWidth: CGFloat = 196
    private let collapsedWidth: CGFloat = 56
    private let edgeMargin: CGFloat = 6
    private let peekWidth: CGFloat = 5
    private let revealTriggerZone: CGFloat = 7

    private var isDraggingPanel = false
    private var lastUnreadCount = 0
    private var hideTimer: Timer?
    private var peekTimer: Timer?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    init(store: SessionStore, rootView: AnyView) {
        self.store = store
        self.lastUnreadCount = store.sessions.filter(\.hasUnreadAlert).count
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 196, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .utilityWindow

        let host = NSHostingView(rootView: rootView)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = host
        self.contentView = host

        store.isEdgeTucked = store.preferences.autoHideAtEdge

        observeStoreChanges()
        installMouseMonitors()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        reposition(animated: false)
    }

    deinit {
        hideTimer?.invalidate()
        peekTimer?.invalidate()
        if let g = globalMouseMonitor { NSEvent.removeMonitor(g) }
        if let l = localMouseMonitor { NSEvent.removeMonitor(l) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Allow the panel to slide cleanly past the screen edge when tucked in auto-hide mode.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        return frameRect
    }

    private func observeStoreChanges() {
        store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in
                guard let self else { return }
                let unread = sessions.filter(\.hasUnreadAlert).count
                let gotNewAlert = unread > self.lastUnreadCount
                self.lastUnreadCount = unread
                if gotNewAlert && self.store.preferences.autoHideAtEdge {
                    self.peekTemporarily(duration: 3.5)
                } else {
                    self.reposition(animated: true)
                }
            }
            .store(in: &cancellables)

        store.$preferences
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] prefs in
                guard let self else { return }
                if !prefs.autoHideAtEdge {
                    self.cancelTimers()
                    self.store.isEdgeTucked = false
                    self.reposition(animated: true)
                } else {
                    // When auto-hide is turned on, keep revealed while cursor is over the panel; otherwise tuck cleanly
                    let mouse = NSEvent.mouseLocation
                    if !self.frame.insetBy(dx: -16, dy: -16).contains(mouse) {
                        self.scheduleTuck(delay: 0.45)
                    } else {
                        self.reposition(animated: true)
                    }
                }
            }
            .store(in: &cancellables)

        store.$statusToast
            .receive(on: DispatchQueue.main)
            .sink { [weak self] toast in
                guard let self else { return }
                if toast != nil && self.store.preferences.autoHideAtEdge && self.store.isEdgeTucked {
                    self.peekTemporarily(duration: 2.8)
                } else {
                    self.reposition(animated: true)
                }
            }
            .store(in: &cancellables)
    }

    private func installMouseMonitors() {
        let handler: () -> Void = { [weak self] in
            Task { @MainActor in
                self?.evaluateMousePosition()
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
            handler()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            handler()
            return event
        }
    }

    private func evaluateMousePosition() {
        guard store.preferences.autoHideAtEdge, !isDraggingPanel, isVisible else { return }
        guard let screen = targetScreen() else { return }
        let mouse = NSEvent.mouseLocation

        if store.isEdgeTucked {
            let screenFrame = screen.frame
            let verticalSpan = (frame.minY - 36)...(frame.maxY + 36)
            guard verticalSpan.contains(mouse.y) else { return }

            let nearEdge: Bool
            switch store.preferences.dockEdge {
            case .right:
                nearEdge = mouse.x >= screenFrame.maxX - revealTriggerZone && mouse.x <= screenFrame.maxX + 2
            case .left:
                nearEdge = mouse.x <= screenFrame.minX + revealTriggerZone && mouse.x >= screenFrame.minX - 2
            }

            if nearEdge {
                reveal(animated: true)
            }
        } else {
            let safeZone = frame.insetBy(dx: -18, dy: -18)
            if safeZone.contains(mouse) {
                cancelHideTimer()
                peekTimer?.invalidate()
                peekTimer = nil
            } else if !shouldPreventAutoHide() {
                if hideTimer == nil && peekTimer == nil {
                    scheduleTuck(delay: 0.38)
                }
            }
        }
    }

    private func shouldPreventAutoHide() -> Bool {
        if isDraggingPanel { return true }
        if attachedSheet != nil { return true }
        if let children = childWindows, !children.isEmpty { return true }
        if firstResponder is NSTextView { return true }
        return false
    }

    func reveal(animated: Bool) {
        cancelTimers()
        guard store.isEdgeTucked else { return }
        store.isEdgeTucked = false
        reposition(animated: animated)
    }

    func tuck(animated: Bool) {
        cancelTimers()
        guard store.preferences.autoHideAtEdge, !shouldPreventAutoHide() else { return }
        guard !store.isEdgeTucked else { return }
        store.isEdgeTucked = true
        reposition(animated: animated)
    }

    func peekTemporarily(duration: TimeInterval) {
        cancelTimers()
        store.isEdgeTucked = false
        reposition(animated: true)
        peekTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.peekTimer = nil
                let mouse = NSEvent.mouseLocation
                if !self.frame.insetBy(dx: -18, dy: -18).contains(mouse) {
                    self.tuck(animated: true)
                }
            }
        }
    }

    private func scheduleTuck(delay: TimeInterval) {
        cancelHideTimer()
        hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.hideTimer = nil
                let mouse = NSEvent.mouseLocation
                if !self.frame.insetBy(dx: -18, dy: -18).contains(mouse) {
                    self.tuck(animated: true)
                }
            }
        }
    }

    private func cancelHideTimer() {
        hideTimer?.invalidate()
        hideTimer = nil
    }

    private func cancelTimers() {
        cancelHideTimer()
        peekTimer?.invalidate()
        peekTimer = nil
    }

    @objc private func screenDidChange() {
        reposition(animated: false)
    }

    private func targetScreen() -> NSScreen? {
        // When tucked slightly off-screen, `self.screen` can sometimes become nil; fall back cleanly to NSScreen.main or first screen.
        self.screen ?? NSScreen.main ?? NSScreen.screens.first
    }

    func computeTargetSize(for screen: NSScreen) -> NSSize {
        let width: CGFloat = store.preferences.isCollapsed ? collapsedWidth : expandedWidth
        let headerHeight: CGFloat = 40
        let footerHeight: CGFloat = 32
        let toastHeight: CGFloat = (store.statusToast != nil && !store.preferences.isCollapsed) ? 30 : 0
        let rowHeight: CGFloat = store.preferences.isCollapsed ? 44 : 48
        let emptyHeight: CGFloat = store.preferences.isCollapsed ? 44 : 84

        let visibleCount = store.orderedSessions.count
        let dividerHeight: CGFloat = store.hasBothGroups() ? (store.preferences.isCollapsed ? 14 : 24) : 0

        let listHeight: CGFloat
        if visibleCount == 0 {
            listHeight = emptyHeight
        } else {
            listHeight = CGFloat(visibleCount) * rowHeight + dividerHeight + 10
        }

        let maxHeight = max(240, screen.visibleFrame.height * 0.74)
        let desiredHeight = min(maxHeight, headerHeight + listHeight + footerHeight + toastHeight + 8)
        return NSSize(width: width, height: desiredHeight)
    }

    func reposition(animated: Bool) {
        guard let screen = targetScreen() else { return }
        let visible = screen.visibleFrame
        let full = screen.frame
        let size = computeTargetSize(for: screen)

        let isTuckedNow = store.preferences.autoHideAtEdge && store.isEdgeTucked
        hasShadow = !isTuckedNow

        let targetX: CGFloat
        if isTuckedNow {
            switch store.preferences.dockEdge {
            case .left:
                targetX = full.minX - size.width + peekWidth
            case .right:
                targetX = full.maxX - peekWidth
            }
        } else {
            switch store.preferences.dockEdge {
            case .left:
                targetX = visible.minX + edgeMargin
            case .right:
                targetX = visible.maxX - size.width - edgeMargin
            }
        }

        let availableTravel = max(0, visible.height - size.height - 24)
        let clampedRatio = min(1, max(0, store.preferences.verticalOffsetRatio))
        let topY = visible.maxY - 12 - availableTravel * clampedRatio
        let targetY = max(visible.minY + 12, topY - size.height)

        let targetFrame = NSRect(x: targetX, y: targetY, width: size.width, height: size.height)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    /// Called while dragging the dock handle.
    func dragBy(deltaX: CGFloat, deltaY: CGFloat) {
        isDraggingPanel = true
        cancelTimers()
        if store.isEdgeTucked {
            store.isEdgeTucked = false
        }
        var nextOrigin = frame.origin
        nextOrigin.x += deltaX
        nextOrigin.y -= deltaY
        setFrameOrigin(nextOrigin)
    }

    /// Snaps the panel to the nearest horizontal screen edge and persists its vertical ratio.
    func finishDragAndSnap() {
        isDraggingPanel = false
        guard let screen = targetScreen() else { return }
        let visible = screen.visibleFrame

        let newEdge: DockEdge = frame.midX < visible.midX ? .left : .right
        let availableTravel = max(1, visible.height - frame.height - 24)
        let currentTopOffset = (visible.maxY - 12) - frame.maxY
        let newRatio = min(1, max(0, Double(currentTopOffset / availableTravel)))

        store.preferences.dockEdge = newEdge
        store.preferences.verticalOffsetRatio = newRatio
        store.savePreferences()
        reposition(animated: true)
    }
}
