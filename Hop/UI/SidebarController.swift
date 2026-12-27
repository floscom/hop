import AppKit
import SwiftUI

/// Owns the sidebar panel: placement on the left screen edge, pinned vs. auto-hide,
/// the invisible edge strip that reveals it, and making room for Safari windows.
@MainActor
final class SidebarController: NSObject {
    private let model: AppModel
    private var prefs: Preferences { model.prefs }
    private let panel: HopPanel
    private let container = TrackingContainerView()
    private var background: NSView?
    private var handle: ResizeHandle?
    private var edgeWindows: [EdgeWindow] = []
    private var indicators: [EdgeIndicatorWindow] = []
    private var explainEdgeNextTime = false
    private var scrollMonitor: Any?
    private lazy var swipe = SwipeRecognizer(pager: model.pager)
    private var screen: NSScreen = NSScreen.screens.first ?? NSScreen.main!

    private(set) var isShown = false
    private var isPeeking = false
    private var suppressedByFrontmost = false
    private var menuTracking = false
    private var hideWork: DispatchWorkItem?
    private var roomEdge: CGFloat?
    private var appliedMode: Preferences.SidebarMode
    private var appliedGlass: Bool
    private var appliedWidth: Double

    /// Space around the floating card, like the inset sidebars of macOS 26.
    private let inset: CGFloat = 6

    init(model: AppModel) {
        self.model = model
        appliedMode = model.prefs.mode
        appliedGlass = model.prefs.useGlass
        appliedWidth = model.prefs.width
        panel = HopPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 600),
                         styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                         backing: .buffered, defer: false)
        super.init()

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false

        container.onExit = { [weak self] in self?.mouseLeftPanel() }
        container.onEnter = { [weak self] in self?.hideWork?.cancel() }
        panel.contentView = container
        installContent()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(menuBegan), name: NSMenu.didBeginTrackingNotification, object: nil)
        nc.addObserver(self, selector: #selector(menuEnded), name: NSMenu.didEndTrackingNotification, object: nil)
        observePrefs()
        model.pager.width = CGFloat(prefs.width)

        // Two-finger horizontal swipes over the sidebar switch spaces.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            nonisolated(unsafe) let e = event
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                guard e.window === self.panel else { self.swipe.cancel(); return false }
                return self.swipe.handle(e)
            }
            return consumed ? nil : event
        }
    }

    func start() {
        applyMode(initial: true)
        #if DEBUG
        DebugCommands.swipeHandler = { [weak self] dx in self?.simulateSwipe(dx) }
        #endif
    }

    #if DEBUG
    /// Builds real trackpad scroll events (continuous, with phases) and runs them through the recognizer over time.
    private func simulateSwipe(_ total: Double) {
        func event(_ dx: Double, phase: Int) -> NSEvent? {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(dx), wheel3: 0) else { return nil }
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
            return NSEvent(cgEvent: cg)
        }
        let steps = 12
        var events: [NSEvent] = []
        if let e = event(0, phase: 1) { events.append(e) }
        for _ in 0..<steps { if let e = event(total / Double(steps), phase: 2) { events.append(e) } }
        if let e = event(0, phase: 4) { events.append(e) }
        let first = events.first
        log.info("simulated swipe: precise=\(first?.hasPreciseScrollingDeltas ?? false) phase=\(first?.phase.rawValue ?? 0) dx=\(events.dropFirst().first?.scrollingDeltaX ?? 0)")
        for (i, e) in events.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.016) { [weak self] in
                MainActor.assumeIsolated { let used = self?.swipe.handle(e) ?? false; if i == 1 || i == events.count - 1 { log.info("swipe event \(i) consumed=\(used)") } }
            }
        }
    }
    #endif

    // MARK: Keyboard focus (renaming in place)

    /// The panel never activates Hop; it only takes key status while a name is edited, then gives it back to Safari.
    func setFocus(_ on: Bool) {
        if on {
            panel.makeKey()
        } else if panel.isKeyWindow {
            panel.resignKey()
            // Hop never became active, so the app in front (usually Safari) just gets its keyboard focus back.
            if let front = NSWorkspace.shared.frontmostApplication, front != .current { front.activate() }
        }
    }

    /// Where Split View puts Safari windows: right of the sidebar while it's pinned, else the whole screen.
    var sideBySideArea: CGRect {
        var area = screen.visibleFrame
        if prefs.mode == .pinned, isShown {
            let edge = frame(shown: true, on: screen).maxX
            area.size.width = area.maxX - edge
            area.origin.x = edge
        }
        return area
    }

    // MARK: Content

    private func installContent() {
        background?.removeFromSuperview()
        handle?.removeFromSuperview()
        let hosting = FirstMouseHostingView(rootView: SidebarView(model: model).tint(Color.accentColor))
        hosting.sizingOptions = []
        let bg = PanelBackground.make(content: hosting, cornerRadius: 16, glass: prefs.useGlass, material: .sidebar)
        bg.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bg)
        NSLayoutConstraint.activate([
            bg.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
            bg.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
            bg.topAnchor.constraint(equalTo: container.topAnchor, constant: inset),
            bg.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -inset),
        ])
        background = bg

        let handle = ResizeHandle()
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.onDrag = { [weak self] dx in self?.resize(by: dx) }
        handle.onEnd = { [weak self] in self?.resizeEnded() }
        container.addSubview(handle)
        self.handle = handle
        NSLayoutConstraint.activate([
            handle.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            handle.topAnchor.constraint(equalTo: container.topAnchor, constant: 30),
            handle.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -30),
            handle.widthAnchor.constraint(equalToConstant: inset + 4),
        ])
    }

    // MARK: Geometry

    private func frame(shown: Bool, on screen: NSScreen) -> NSRect {
        let vf = screen.visibleFrame
        let w = CGFloat(prefs.width) + inset * 2
        return NSRect(x: shown ? vf.minX : vf.minX - w - 4, y: vf.minY, width: w, height: vf.height)
    }

    private var mouseScreen: NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? screen
    }

    // MARK: Show / hide

    func show(peek: Bool, on target: NSScreen? = nil, animated: Bool = true) {
        hideWork?.cancel()
        if let target { screen = target }
        isPeeking = peek
        let shownFrame = frame(shown: true, on: screen)
        if isShown, panel.isVisible {
            panel.setFrame(shownFrame, display: true)
            return
        }
        isShown = true
        model.isSidebarVisible = true
        updateIndicators()
        if !panel.isVisible { panel.setFrame(frame(shown: false, on: screen), display: false) }
        panel.orderFrontRegardless()
        animate(to: shownFrame, animated: animated)
    }

    func hide(animated: Bool = true) {
        hideWork?.cancel()
        guard isShown else { return }
        swipe.cancel()
        isShown = false
        isPeeking = false
        let target = frame(shown: false, on: screen)
        animate(to: target, animated: animated) { [weak self] in
            guard let self, !self.isShown else { return }
            self.panel.orderOut(nil)
            self.model.isSidebarVisible = false
            self.updateIndicators()
        }
    }

    private func animate(to frame: NSRect, animated: Bool, completion: (() -> Void)? = nil) {
        guard animated else {
            panel.setFrame(frame, display: true)
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: { MainActor.assumeIsolated { completion?() } })
    }

    // MARK: Modes

    func toggleMode() {
        if prefs.mode == .pinned {
            explainEdgeNextTime = true
            prefs.mode = .autoHide
        } else {
            if !isShown { screen = mouseScreen }
            prefs.mode = .pinned
        }
    }

    private func applyMode(initial: Bool = false) {
        appliedMode = prefs.mode
        switch prefs.mode {
        case .pinned:
            setEdgeTriggers(enabled: false)
            if suppressedByFrontmost { hide(animated: false) } else { show(peek: false, animated: !initial) }
            makeRoom()
        case .autoHide:
            restoreRoom()
            setEdgeTriggers(enabled: !suppressedByFrontmost)
            if initial || !isMouseInsidePanel { hide(animated: !initial) } else { isPeeking = true }
        }
    }

    func frontmostChanged(isSafari: Bool, isHop: Bool) {
        let suppressed = prefs.onlyWithSafari && !isSafari && !isHop
        if suppressed != suppressedByFrontmost {
            suppressedByFrontmost = suppressed
            switch prefs.mode {
            case .pinned: suppressed ? hide(animated: true) : show(peek: false)
            case .autoHide:
                setEdgeTriggers(enabled: !suppressed)
                if suppressed { hide() }
            }
        }
        if isSafari, prefs.mode == .pinned, isShown { makeRoom() }
    }

    func safariWindowsAppeared() {
        if prefs.mode == .pinned, isShown { makeRoom() }
    }

    // MARK: Peek (auto-hide)

    private func edgeReached(on screen: NSScreen) {
        guard prefs.mode == .autoHide, !suppressedByFrontmost else { return }
        show(peek: true, on: screen)
    }

    private func mouseLeftPanel() {
        guard isPeeking, prefs.mode == .autoHide else { return }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isPeeking, !self.menuTracking, !self.isMouseInsidePanel else { return }
            self.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private var isMouseInsidePanel: Bool {
        panel.isVisible && NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
    }

    @objc private func menuBegan() { menuTracking = true; hideWork?.cancel() }
    @objc private func menuEnded() {
        menuTracking = false
        if isPeeking && !isMouseInsidePanel { mouseLeftPanel() }
    }

    private func setEdgeTriggers(enabled: Bool) {
        edgeWindows.forEach { $0.orderOut(nil) }
        edgeWindows = []
        defer { updateIndicators() }
        guard enabled else { return }
        for s in NSScreen.screens {
            let w = EdgeWindow(screen: s) { [weak self] scr in self?.edgeReached(on: scr) }
            w.orderFrontRegardless()
            edgeWindows.append(w)
        }
    }

    /// Shows the edge handle on every screen while the sidebar is tucked away (auto-hide), if enabled.
    private func updateIndicators() {
        let wanted = prefs.showEdgeIndicator && prefs.mode == .autoHide && !isShown && !suppressedByFrontmost && !edgeWindows.isEmpty
        guard wanted else {
            indicators.forEach { $0.disappear() }
            return
        }
        let screens = NSScreen.screens
        if indicators.count != screens.count {
            indicators.forEach { $0.disappear() }
            indicators = screens.map { EdgeIndicatorWindow(screen: $0) }
        }
        let explain = explainEdgeNextTime
        explainEdgeNextTime = false
        for (w, s) in zip(indicators, screens) {
            w.place(on: s)
            w.appear(explain: explain && s == screen)
        }
    }

    @objc private func screensChanged() {
        if !NSScreen.screens.contains(screen) { screen = NSScreen.screens.first ?? screen }
        indicators.forEach { $0.disappear() }
        indicators = []
        if isShown { panel.setFrame(frame(shown: true, on: screen), display: true) }
        if prefs.mode == .autoHide { setEdgeTriggers(enabled: !suppressedByFrontmost) }
    }

    // MARK: Making room for Safari

    private func makeRoom() {
        guard prefs.makeRoom, isShown else { return }
        let edge = frame(shown: true, on: screen).maxX
        model.safari.makeRoom(edge: edge, previousEdge: roomEdge, screen: screen, restore: false)
        roomEdge = edge
    }

    private func restoreRoom() {
        guard prefs.makeRoom, let edge = roomEdge else { return }
        model.safari.makeRoom(edge: edge, previousEdge: nil, screen: screen, restore: true)
        roomEdge = nil
    }

    // MARK: Resizing

    private func resize(by dx: CGFloat) {
        prefs.width = min(440, max(200, prefs.width + Double(dx)))
        appliedWidth = prefs.width
        model.pager.width = CGFloat(prefs.width)
        panel.setFrame(frame(shown: true, on: screen), display: true)
    }

    private func resizeEnded() {
        if prefs.mode == .pinned { makeRoom() }
    }

    // MARK: Preferences

    private func observePrefs() {
        withObservationTracking {
            _ = prefs.mode; _ = prefs.useGlass; _ = prefs.width; _ = prefs.onlyWithSafari; _ = prefs.makeRoom; _ = prefs.showEdgeIndicator
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.prefsChanged()
                    self.observePrefs()
                }
            }
        }
    }

    private func prefsChanged() {
        if prefs.useGlass != appliedGlass {
            appliedGlass = prefs.useGlass
            installContent()
        }
        model.pager.width = CGFloat(prefs.width)
        updateIndicators()
        if prefs.width != appliedWidth {
            appliedWidth = prefs.width
            if isShown { panel.setFrame(frame(shown: true, on: screen), display: true) }
            if prefs.mode == .pinned { makeRoom() }
        }
        if prefs.mode != appliedMode { applyMode() }
        if !prefs.onlyWithSafari && suppressedByFrontmost {
            suppressedByFrontmost = false
            applyMode()
        }
    }
}

// MARK: - Helper views & windows

/// Content view of the sidebar panel; reports when the mouse leaves (works while another app is active).
final class TrackingContainerView: NSView {
    var onExit: (() -> Void)?
    var onEnter: (() -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A 1pt invisible strip on a screen's left edge. Resting the pointer there reveals the sidebar.
final class EdgeWindow: NSPanel {
    init(screen: NSScreen, onReach: @escaping (NSScreen) -> Void) {
        let f = screen.frame
        super.init(contentRect: NSRect(x: f.minX, y: f.minY, width: 1, height: f.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = NSColor.black.withAlphaComponent(0.002)
        ignoresMouseEvents = false
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        let view = EdgeView()
        view.onReach = { [weak screen] in if let screen { onReach(screen) } }
        contentView = view
    }

    override var canBecomeKey: Bool { false }

    final class EdgeView: NSView {
        var onReach: (() -> Void)?
        private var area: NSTrackingArea?
        private var timer: Timer?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) {
            timer?.invalidate()
            // Short dwell so merely passing the edge (e.g. to another display) doesn't trigger.
            timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let w = self.window, NSMouseInRect(NSEvent.mouseLocation, w.frame.insetBy(dx: -1, dy: 0), false) else { return }
                    self.onReach?()
                }
            }
        }

        override func mouseExited(with event: NSEvent) { timer?.invalidate() }
    }
}

/// Drag the sidebar's right edge to change its width.
final class ResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var last: CGFloat = 0

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) { last = NSEvent.mouseLocation.x }

    override func mouseDragged(with event: NSEvent) {
        let x = NSEvent.mouseLocation.x
        onDrag?(x - last)
        last = x
    }

    override func mouseUp(with event: NSEvent) { onEnd?() }
}
