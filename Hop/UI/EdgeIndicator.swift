import AppKit
import SwiftUI

/// A small handle on the left screen edge while the sidebar is hidden, so it's clear where Hop went.
/// Purely visual (clicks pass through); the 1pt `EdgeWindow` still does the revealing.
final class EdgeIndicatorWindow: NSPanel {
    private let state = IndicatorState()
    private static let size = NSSize(width: 300, height: 90)

    init(screen: NSScreen) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        animationBehavior = .none
        let hosting = NSHostingView(rootView: IndicatorView(state: state))
        hosting.sizingOptions = []
        contentView = hosting
        place(on: screen)
    }

    override var canBecomeKey: Bool { false }

    func place(on screen: NSScreen) {
        let vf = screen.visibleFrame
        setFrame(NSRect(x: screen.frame.minX, y: vf.midY - Self.size.height / 2, width: Self.size.width, height: Self.size.height), display: false)
    }

    /// Fades the handle in; with `explain`, also shows a short note next to it for a few seconds.
    func appear(explain: Bool) {
        orderFrontRegardless()
        withAnimation(.easeOut(duration: 0.25)) { state.visible = true }
        guard explain else { return }
        withAnimation(.easeOut(duration: 0.25).delay(0.15)) { state.explaining = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            MainActor.assumeIsolated { withAnimation(.easeIn(duration: 0.3)) { self?.state.explaining = false } }
        }
    }

    func disappear() {
        state.explaining = false
        state.visible = false
        orderOut(nil)
    }

    @MainActor
    @Observable
    final class IndicatorState {
        var visible = false
        var explaining = false
    }

    private struct IndicatorView: View {
        let state: IndicatorState

        var body: some View {
            HStack(spacing: 8) {
                Capsule()
                    .fill(.regularMaterial)
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5))
                    .frame(width: 5, height: 56)
                    .shadow(color: .black.opacity(0.18), radius: 2, x: 1)
                if state.explaining {
                    Label("Point here to show the sidebar", systemImage: "sidebar.left")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .opacity(state.visible ? 1 : 0)
        }
    }
}
