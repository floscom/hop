import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Something in the sidebar that can be selected (Shift-click) or dragged.
enum SidebarItem: Hashable, Sendable {
    case bookmark(String)
    case tab(Int)
}

/// Where a drop lands relative to the row under the pointer.
enum DropPosition: Equatable { case before, into, after }

extension UTType {
    /// Private drag type for sidebar items (declared in Info.plist; never leaves Hop).
    static let hopItem = UTType(exportedAs: "dev.hop.item")
}

/// Transient sidebar UI state: multi-selection, inline rename, drag & drop, the undo toast.
@MainActor
@Observable
final class SidebarState {
    /// Shift-click selection, in the order it was made (that's the left-to-right order in Split View).
    var selection: [SidebarItem] = []
    /// Bookmark or folder currently being renamed in place.
    var renamingID: String?
    /// The rename field that is actually on screen (set by the field itself).
    @ObservationIgnored var renameFieldID: String?
    var dropTarget: (id: String, position: DropPosition)?
    var toast: Toast?

    /// What is being dragged out of the sidebar right now (set when a drag starts).
    @ObservationIgnored var dragging: SidebarItem?
    @ObservationIgnored private var toastWork: DispatchWorkItem?
    @ObservationIgnored private var dropWatch: Task<Void, Never>?

    struct Toast: Equatable {
        let message: String
        /// Undo action name of the change this toast reports (its Undo only undoes that).
        let undoName: String?
    }

    /// Marks where the dragged item would land, for as long as the drag lasts. SwiftUI doesn't always report the end
    /// of a drag, which left the marker on screen, so this also watches for the mouse button to be released.
    func showDrop(at id: String, _ position: DropPosition) {
        guard Self.mouseIsDown else { return clearDrop() }
        if dropTarget?.id != id || dropTarget?.position != position { dropTarget = (id, position) }
        guard dropWatch == nil else { return }
        dropWatch = Task { [weak self] in
            while Self.mouseIsDown { try? await Task.sleep(for: .milliseconds(100)) }
            self?.dropWatch = nil
            self?.clearDrop()
        }
    }

    func clearDrop() { if dropTarget != nil { dropTarget = nil } }

    private static var mouseIsDown: Bool { NSEvent.pressedMouseButtons != 0 }

    func isSelected(_ item: SidebarItem) -> Bool { selection.contains(item) }

    func toggle(_ item: SidebarItem) {
        if let i = selection.firstIndex(of: item) { selection.remove(at: i) } else { selection.append(item) }
    }

    func clearSelection() { if !selection.isEmpty { selection = [] } }

    func showToast(_ message: String, undoName: String? = nil) {
        toastWork?.cancel()
        withAnimation(.snappy(duration: 0.2)) { toast = Toast(message: message, undoName: undoName) }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { withAnimation(.snappy(duration: 0.25)) { self?.toast = nil } }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    func hideToast() {
        toastWork?.cancel()
        withAnimation(.snappy(duration: 0.2)) { toast = nil }
    }
}

// MARK: - Space pager

/// Horizontal paging between spaces: follows two-finger swipes on the trackpad and slides
/// when a space button is clicked, like swiping between pages in Safari.
@MainActor
@Observable
final class SpacePager {
    /// Offset of the current page in points (negative = moving toward the next space).
    private(set) var offset: CGFloat = 0
    /// Space shown beside the current one while swiping or sliding.
    private(set) var incoming: String?
    /// +1: the incoming space comes from the right (next), -1: from the left (previous).
    private(set) var side: CGFloat = 1
    @ObservationIgnored var width: CGFloat = 260

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var raw: CGFloat = 0
    @ObservationIgnored private var velocity: CGFloat = 0
    @ObservationIgnored private var lastTime: TimeInterval = 0
    @ObservationIgnored private var generation = 0
    /// Space a running slide/swipe animation is about to land on.
    @ObservationIgnored private var landing: String?

    func attach(_ model: AppModel) { self.model = model }

    /// Lands an animation that is still running at once, so the next gesture starts from where the user is headed.
    private func finishPending() {
        guard let target = landing, let model else { return }
        generation += 1
        settle(on: target, model: model)
    }

    private var spaces: [Space] { model?.visibleSpaces ?? [] }
    private var currentIndex: Int? {
        guard let id = model?.currentSpace?.id else { return nil }
        return spaces.firstIndex { $0.id == id }
    }

    private func neighbor(_ side: CGFloat) -> Space? {
        guard let i = currentIndex else { return nil }
        let j = i + (side > 0 ? 1 : -1)
        return spaces.indices.contains(j) ? spaces[j] : nil
    }

    // MARK: Clicking a space

    func slide(to target: Space) {
        finishPending()
        guard let model, let from = currentIndex, let to = spaces.firstIndex(where: { $0.id == target.id }) else {
            model?.prefs.selectedSpaceID = target.id
            return
        }
        guard to != from else { return }
        generation += 1
        let gen = generation
        side = to > from ? 1 : -1
        incoming = target.id
        offset = 0
        landing = target.id
        // Let the incoming page appear off-screen first, then slide both pages together.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard gen == self.generation else { return }
                withAnimation(.smooth(duration: 0.34)) {
                    self.offset = -self.side * self.width
                } completion: {
                    guard gen == self.generation else { return }
                    self.settle(on: target.id, model: model)
                }
            }
        }
    }

    private func settle(on id: String?, model: AppModel) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if let id { model.prefs.selectedSpaceID = id }
            incoming = nil
            offset = 0
            landing = nil
        }
    }

    // MARK: Trackpad swipe

    var isSwiping = false

    func swipeBegan() {
        finishPending()
        generation += 1
        isSwiping = true
        raw = offset
        velocity = 0
        lastTime = ProcessInfo.processInfo.systemUptime
    }

    func swipeChanged(_ dx: CGFloat) {
        raw += dx
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(now - lastTime, 1.0 / 240)
        velocity = velocity * 0.6 + (dx / dt) * 0.4
        lastTime = now

        let towards: CGFloat = raw < 0 ? 1 : -1
        if let n = neighbor(towards) {
            if incoming != n.id || side != towards { incoming = n.id; side = towards }
            offset = max(-width, min(width, raw))
        } else {
            // Rubber band at the first and last space.
            if incoming != nil { incoming = nil }
            let sign: CGFloat = raw < 0 ? -1 : 1
            offset = sign * min(60, pow(abs(raw), 0.75))
        }
    }

    func swipeEnded() {
        isSwiping = false
        guard let model else { return }
        generation += 1
        let gen = generation
        let fast = abs(velocity) > 350 && (velocity < 0) == (offset < 0)
        let commit = incoming != nil && (abs(offset) > width * 0.3 || fast)
        let target = commit ? incoming : nil
        landing = target
        let remaining = commit ? (width - abs(offset)) : abs(offset)
        let duration = min(0.32, max(0.16, Double(remaining / max(abs(velocity), 900))))
        withAnimation(.smooth(duration: duration)) {
            offset = commit ? -side * width : 0
        } completion: {
            guard gen == self.generation else { return }
            self.settle(on: target, model: model)
        }
    }
}

/// Recognizes horizontal two-finger swipes over the sidebar and drives the pager.
/// Vertical scrolling, mouse wheels and everything else pass through untouched.
@MainActor
final class SwipeRecognizer {
    private enum State { case idle, undecided, swiping, passing }
    private var state = State.idle
    private var swallowMomentum = false
    private var dx: CGFloat = 0, dy: CGFloat = 0
    private let pager: SpacePager

    init(pager: SpacePager) { self.pager = pager }

    /// Returns true when the event was used for swiping (and must not reach the scroll view).
    func handle(_ e: NSEvent) -> Bool {
        guard e.hasPreciseScrollingDeltas else { return false }
        if e.momentumPhase != [] {
            if e.momentumPhase.contains(.ended) || e.momentumPhase.contains(.cancelled) {
                defer { swallowMomentum = false }
                return swallowMomentum
            }
            return swallowMomentum
        }
        if e.phase.contains(.began) {
            if state == .swiping { pager.swipeEnded() } // the previous gesture's end never arrived
            state = .undecided; dx = 0; dy = 0; swallowMomentum = false
        }
        switch state {
        case .idle, .passing:
            if e.phase.contains(.ended) || e.phase.contains(.cancelled) { state = .idle }
            return false
        case .undecided:
            dx += e.scrollingDeltaX; dy += e.scrollingDeltaY
            if abs(dx) > 5, abs(dx) > abs(dy) * 1.3 {
                state = .swiping
                pager.swipeBegan()
                pager.swipeChanged(dx)
                armWatchdog()
                return true
            }
            if abs(dy) > 5 || e.phase.contains(.ended) { state = .passing }
            return false
        case .swiping:
            if e.phase.contains(.changed) { pager.swipeChanged(e.scrollingDeltaX) }
            if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
                watchdog?.cancel()
                pager.swipeEnded()
                state = .idle
                swallowMomentum = true
            } else {
                armWatchdog()
            }
            return true
        }
    }

    /// Ends a swipe whose end never reaches the sidebar (pointer left it, a menu or Mission Control took over…).
    func cancel() {
        guard state == .swiping else { return }
        watchdog?.cancel()
        state = .idle
        pager.swipeEnded()
    }

    private var watchdog: DispatchWorkItem?

    private func armWatchdog() {
        watchdog?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.cancel() } }
        watchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }
}
