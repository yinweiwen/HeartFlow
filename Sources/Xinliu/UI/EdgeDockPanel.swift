import AppKit
import Combine
import SwiftUI

/// Non-activating borderless floating NSPanel that snaps magnetically to the left or right screen edge.
@MainActor
final class EdgeDockPanel: NSPanel {
    private let store: SessionStore
    private var cancellables = Set<AnyCancellable>()
    private var hostingView: NSHostingView<AnyView>?

    private let expandedWidth: CGFloat = 196
    private let collapsedWidth: CGFloat = 56
    private let edgeMargin: CGFloat = 6

    init(store: SessionStore, rootView: AnyView) {
        self.store = store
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

        observeStoreChanges()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        reposition(animated: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private func observeStoreChanges() {
        store.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reposition(animated: true)
            }
            .store(in: &cancellables)

        store.$preferences
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reposition(animated: true)
            }
            .store(in: &cancellables)

        store.$statusToast
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reposition(animated: true)
            }
            .store(in: &cancellables)
    }

    @objc private func screenDidChange() {
        reposition(animated: false)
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
        guard let screen = self.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = computeTargetSize(for: screen)

        let targetX: CGFloat
        switch store.preferences.dockEdge {
        case .left:
            targetX = visible.minX + edgeMargin
        case .right:
            targetX = visible.maxX - size.width - edgeMargin
        }

        let availableTravel = max(0, visible.height - size.height - 24)
        // verticalOffsetRatio: 0 = top, 1 = bottom
        let clampedRatio = min(1, max(0, store.preferences.verticalOffsetRatio))
        let topY = visible.maxY - 12 - availableTravel * clampedRatio
        let targetY = max(visible.minY + 12, topY - size.height)

        let targetFrame = NSRect(x: targetX, y: targetY, width: size.width, height: size.height)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    /// Called while dragging the dock handle.
    func dragBy(deltaX: CGFloat, deltaY: CGFloat) {
        var nextOrigin = frame.origin
        nextOrigin.x += deltaX
        nextOrigin.y -= deltaY // SwiftUI drag translation Y is downward; AppKit Y is upward
        setFrameOrigin(nextOrigin)
    }

    /// Snaps the panel to the nearest horizontal screen edge and persists its vertical ratio.
    func finishDragAndSnap() {
        guard let screen = self.screen ?? NSScreen.main else { return }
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
