import AppKit
import SwiftUI

// MARK: - Hosting & backgrounds

/// Hosting view that reacts to the first click even when Hop isn't the active app,
/// so the sidebar works without stealing focus from Safari.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The panel background: Liquid Glass on macOS 26, the classic sidebar material before.
@MainActor
enum PanelBackground {
    static func make(content: NSView, cornerRadius: CGFloat, glass: Bool, material: NSVisualEffectView.Material) -> NSView {
        if glass, #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = cornerRadius
            g.style = .regular
            g.contentView = content
            // In the key window, glass also draws faintly outside its rounded corners. The window's shadow follows
            // every drawn pixel, so without this clip it became a rectangle around the panel.
            let clip = NSView()
            round(clip, cornerRadius)
            fill(clip, with: g)
            return clip
        }
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        round(v, cornerRadius)
        fill(v, with: content)
        return v
    }

    private static func round(_ view: NSView, _ radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }

    private static func fill(_ view: NSView, with content: NSView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

/// Non-activating panel that can still take keyboard focus (for the search field).
final class HopPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Hover that works while another app is active

/// SwiftUI's `onHover` only fires reliably in the active app. This uses an
/// `.activeAlways` tracking area so hover effects work while Safari stays in front.
struct HoverReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ nsView: TrackingView, context: Context) { nsView.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        private var area: NSTrackingArea?
        private var inside = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) { set(true) }
        override func mouseExited(with event: NSEvent) { set(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { set(false) }
        }

        private func set(_ v: Bool) {
            guard v != inside else { return }
            inside = v
            onChange?(v)
        }
    }
}

extension View {
    func hoverTracking(_ isHovering: Binding<Bool>) -> some View {
        background(HoverReader { isHovering.wrappedValue = $0 })
    }

    func hoverTracking(_ action: @escaping (Bool) -> Void) -> some View {
        background(HoverReader(onChange: action))
    }
}

// MARK: - Favicons

struct FaviconView: View {
    let url: String?
    var size: CGFloat = 16

    var body: some View {
        if let slot = Favicons.shared.slot(for: url) {
            SlotImage(slot: slot, size: size, url: url)
        } else {
            Fallback(url: url, size: size)
        }
    }

    private struct SlotImage: View {
        let slot: FaviconSlot
        let size: CGFloat
        let url: String?
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            if let image = slot.image {
                let backed = slot.isDark && scheme == .dark
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: backed ? size * 0.78 : size, height: backed ? size * 0.78 : size)
                    .frame(width: size, height: size)
                    .background {
                        if backed { RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(.white.opacity(0.9)) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                Fallback(url: url, size: size)
            }
        }
    }

    private struct Fallback: View {
        let url: String?
        let size: CGFloat

        var body: some View {
            Image(systemName: symbol)
                .font(.system(size: size * 0.82, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }

        private var symbol: String {
            guard let url, !url.isEmpty else { return "square.dashed" }
            if url.hasPrefix("favorites:") || url == "about:blank" { return "star" }
            if url.hasPrefix("file:") { return "doc" }
            return "globe"
        }
    }
}

// MARK: - Small controls

struct IconButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 13
    var hintEdge: VerticalEdge = .bottom
    var hintAlignment: HorizontalAlignment = .center
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(hover ? .primary : .secondary)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .hoverTracking($hover)
            .hoverHint(help, edge: hintEdge, alignment: hintAlignment)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(help)
    }
}

/// A small label that explains a control after the pointer rests on it.
/// System tooltips (`.help`) don't appear while another app (Safari) is active, so the sidebar draws its own.
struct HoverHint: ViewModifier {
    let text: String
    let edge: VerticalEdge
    var alignment: HorizontalAlignment = .center
    @State private var visible = false
    @State private var work: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .hoverTracking { inside in
                work?.cancel()
                if inside {
                    let w = DispatchWorkItem { withAnimation(.easeOut(duration: 0.12)) { visible = true } }
                    work = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: w)
                } else if visible {
                    withAnimation(.easeIn(duration: 0.08)) { visible = false }
                }
            }
            .simultaneousGesture(TapGesture().onEnded { work?.cancel(); visible = false })
            .overlay(alignment: Alignment(horizontal: alignment, vertical: edge == .bottom ? .bottom : .top)) {
                if visible && !text.isEmpty {
                    Text(text)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                        .alignmentGuide(edge == .bottom ? .bottom : .top) { d in edge == .bottom ? d[.top] - 6 : d[.bottom] + 6 }
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .zIndex(visible ? 10 : 0)
    }
}

extension View {
    func hoverHint(_ text: String, edge: VerticalEdge = .bottom, alignment: HorizontalAlignment = .center) -> some View {
        modifier(HoverHint(text: text, edge: edge, alignment: alignment))
    }
}

/// Tiny "x" shown on hover to close a tab.
struct CloseTabButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.primary.opacity(hover ? 0.12 : 0)))
            .contentShape(Circle())
            .onTapGesture(perform: action)
            .hoverTracking($hover)
            .help("Close Tab")
    }
}

extension NSEvent.ModifierFlags {
    static var currentCommand: Bool { NSEvent.modifierFlags.contains(.command) }
}
