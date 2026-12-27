import AppKit
import SwiftUI

/// The ⌘T panel: a Spotlight-style search over tabs, bookmarks, GitHub repositories, history and web search suggestions.
@MainActor
final class SearchController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let panel: HopPanel
    private var search: SearchModel { model.search }
    private let width: CGFloat = 660

    init(model: AppModel) {
        self.model = model
        panel = HopPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 60),
                         styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                         backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .utilityWindow
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let hosting = FirstMouseHostingView(rootView: SearchView(model: search, onHeight: { [weak self] h in self?.setHeight(h) }))
        hosting.sizingOptions = []
        let bg = PanelBackground.make(content: hosting, cornerRadius: 22, glass: model.prefs.useGlass, material: .popover)
        panel.contentView = bg

        search.onClose = { [weak self] in self?.hide() }
    }

    var isShown: Bool { panel.isVisible }

    func toggle() {
        isShown ? hide() : show(editing: nil)
    }

    func show(editing tab: TrackedTab?) {
        model.safari.refresh()
        search.refreshSources()
        search.reset(editing: tab)
        place()
        panel.makeKeyAndOrderFront(nil)
        focusField(selectAll: tab != nil)
    }

    /// Centers the panel in the upper part of the screen the mouse is on.
    private func place() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let h = panel.frame.height
        let top = vf.maxY - vf.height * 0.2
        panel.setFrame(NSRect(x: vf.midX - width / 2, y: top - h, width: width, height: h), display: false)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    /// Fits the panel to its results, keeping its top edge in place.
    private func setHeight(_ h: CGFloat) {
        // Not from inside SwiftUI's update: resizing the window there applied the change to the content twice,
        // which left the panel's content a sliver showing the middle of the list.
        DispatchQueue.main.async { [weak self] in self?.applyHeight(h) }
    }

    private func applyHeight(_ h: CGFloat) {
        var f = panel.frame
        if abs(f.height - h) > 0.5 {
            let top = f.maxY
            f.size.height = h
            f.origin.y = top - h
            panel.setFrame(f, display: true)
        }
        // The content always fills the panel exactly.
        if let content = panel.contentView, content.frame != NSRect(origin: .zero, size: f.size) {
            content.frame = NSRect(origin: .zero, size: f.size)
        }
    }

    private func focusField(selectAll: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let field = Self.findField(in: self.panel.contentView) else { return }
            self.panel.makeFirstResponder(field)
            if let editor = field.currentEditor() {
                if selectAll { editor.selectAll(nil) } else { editor.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0) }
            }
        }
    }

    #if DEBUG
    /// Types queries into an off-screen panel and logs its height after each step (HOP_PROBE=search).
    func debugProbe(glass: Bool, dir: String) {
        let hosting = FirstMouseHostingView(rootView: SearchView(model: search, onHeight: { [weak self] h in
            print("probe   onHeight(\(h))")
            self?.setHeight(h)
        }))
        hosting.sizingOptions = []
        panel.contentView = PanelBackground.make(content: hosting, cornerRadius: 22, glass: glass, material: .popover)
        search.reset()
        panel.setFrame(NSRect(x: -3000, y: 300, width: width, height: panel.frame.height), display: false)
        panel.orderFrontRegardless()
        func step(_ label: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            print("probe glass=\(glass) \(label) results=\(search.results.count) panel.h=\(panel.frame.height) content.h=\(panel.contentView!.frame.height) hosting.h=\(hosting.frame.height)")
        }
        step("start")
        for q in ["s", "st", "sta", "stat", "stats", "sta", "", "github", "zzzz", "s"] { search.query = q; step("q='\(q)'") }
        for _ in 0..<12 { search.move(1) }
        step("moved 12")
        for round in 0..<3 {
            for q in ["g", "gi", "git", "gith", "githu", "github", "githu", "gi", "", "s", "st", "sta", "stat", "zz", "z", "", "s"] {
                search.query = q
                RunLoop.main.run(until: Date().addingTimeInterval(0.012))
            }
            step("rapid \(round)")
        }
        // A resting pointer must not select, a late result must not move the selection, and ⇥ completes a suggestion.
        search.query = "sidebar"
        step("sidebar")
        panel.makeFirstResponder(Self.findField(in: panel.contentView))
        while case let item = search.results[search.selection], item.section != "Google Suggestions" { search.move(1) }
        let chosen = search.results[search.selection].id
        search.hover(0)
        print("probe resting pointer keeps selection=\(search.results[search.selection].id == chosen)")
        let pages = search.history.pages
        search.history.injectForSnapshot(pages + [HistoryPage(url: "https://example.com/late", title: "Late sidebar page", lastVisit: .now, visits: 1)!])
        search.history.onChange?()
        print("probe late result keeps selection=\(search.results[search.selection].id == chosen) results=\(search.results.count)")
        search.history.injectForSnapshot(pages)
        // A repository that's open in a tab is only listed as that tab.
        for q in ["swift", "apple/swift", "me/dev", "sidebar"] {
            search.query = q
            print("probe '\(q)' first=\(search.results.first?.id.prefix(1) ?? "-") repositories=\(search.results.filter { $0.section == "Repositories" }.map(\.id))")
        }
        step("sidebar again")
        while case let item = search.results[search.selection], item.section != "Google Suggestions" { search.move(1) }
        let field = Self.findField(in: panel.contentView)
        if let field, let editor = field.currentEditor() as? NSTextView {
            _ = field.delegate?.control?(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:)))
        }
        step("tab")
        print("probe tab field='\(field?.stringValue ?? "-")' caret=\(String(describing: field?.currentEditor()?.selectedRange)) selection=\(search.selection)")
        if let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("probe-search-glass\(glass).png"))
        }
        panel.orderOut(nil)
    }

    /// Opens, resizes and reopens the panel on screen and captures it with its window shadow,
    /// which `cacheDisplay` leaves out (HOP_PROBE=shadow).
    func debugShadowProbe(dir: String) {
        func shoot(_ name: String, after delay: TimeInterval = 0.4) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            DebugSnapshot.capture(panel, to: "\(dir)/probe-shadow-\(name).png")
        }
        func open() {
            search.reset()
            place()
            panel.makeKeyAndOrderFront(nil)
        }
        open(); shoot("early", after: 0.02); shoot("opened")
        search.query = "dev"; shoot("typed")
        search.query = ""; shoot("cleared")
        hide(); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        open(); shoot("reopened")
        hide()
    }
    #endif

    private static func findField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let f = view as? NSTextField, f.isEditable { return f }
        for sub in view.subviews { if let f = findField(in: sub) { return f } }
        return nil
    }
}

// MARK: - SwiftUI

struct SearchView: View {
    @Bindable var model: SearchModel
    let onHeight: (CGFloat) -> Void

    private let fieldHeight: CGFloat = 56
    private let rowHeight: CGFloat = 40
    private let headerHeight: CGFloat = 26

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: model.editingTab == nil ? "magnifyingglass" : "globe")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.secondary)
                ForEach(model.scope) { folder in
                    HStack(spacing: 4) {
                        Image(systemName: "folder").foregroundStyle(.tint)
                        Text(folder.title)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                SearchField(text: $model.query,
                            placeholder: model.scope.isEmpty ? "Search tabs, bookmarks and the web, or enter an address" : "Search in folder",
                            onMove: { model.move($0) },
                            onSubmit: { model.activate(alternate: $0) },
                            onCancel: { model.onClose?() },
                            onBackspaceEmpty: { model.leaveFolder() },
                            onTab: { model.tab() })
            }
            .padding(.horizontal, 18)
            .frame(height: fieldHeight)

            if !model.results.isEmpty {
                Divider().opacity(0.5)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.results.enumerated()), id: \.element.id) { i, item in
                                let section = model.section(at: i)
                                if i == 0 || model.section(at: i - 1) != section, !section.isEmpty {
                                    Text(section)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 14)
                                        .frame(height: headerHeight)
                                }
                                ResultRow(item: item, selected: i == model.selection)
                                    .id(item.id)
                                    .onTapGesture { model.selection = i; model.activate(item, alternate: NSEvent.ModifierFlags.currentCommand) }
                                    .hoverTracking { if $0 { model.hover(i) } }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .scrollIndicators(.never)
                    .frame(height: listHeight)
                    .onChange(of: model.selection) { _, new in
                        if model.results.indices.contains(new) { proxy.scrollTo(model.results[new].id) }
                    }
                }
            }
        }
        // Pinned to the top, so the field stays put while the panel catches up with a new height.
        .frame(width: 660)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: totalHeight, initial: true) { _, h in onHeight(h) }
    }

    private var listHeight: CGFloat {
        var h: CGFloat = 12
        var last = ""
        for i in model.results.indices {
            let section = model.section(at: i)
            if section != last, !section.isEmpty { h += headerHeight }
            last = section
            h += rowHeight
        }
        return min(h, 11.5 * rowHeight + 3 * headerHeight)
    }

    private var totalHeight: CGFloat {
        model.results.isEmpty ? fieldHeight : fieldHeight + 1 + listHeight
    }
}

private struct ResultRow: View {
    let item: SearchItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if selected, let hint {
                Text(hint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(selected ? .white : .primary)
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var icon: some View {
        switch item {
        case .tab(let t): FaviconView(url: t.url, size: 18)
        case .bookmark(let b, _): FaviconView(url: b.urlString, size: 18)
        case .folder: Image(systemName: "folder").font(.system(size: 15)).foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
        case .repository: Image(systemName: "book.closed").font(.system(size: 15)).foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        case .openURL: Image(systemName: "globe").font(.system(size: 15)).foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        case .history: Image(systemName: "clock").font(.system(size: 15)).foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        case .webSearch, .suggestion: Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        case .newTab: Image(systemName: "plus.square").font(.system(size: 15)).foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
        }
    }

    private var title: String {
        switch item {
        case .tab(let t): t.displayTitle
        case .bookmark(let b, _), .folder(let b, _): b.title
        case .repository(let r): r.name
        case .openURL(let u): u.absoluteString
        case .webSearch(let q, let e): "Search \(e.name) for “\(q)”"
        case .suggestion(let s, _): s
        case .history(let p): p.title
        case .newTab: "New Tab"
        }
    }

    private var subtitle: String? {
        switch item {
        case .tab(let t): t.url.displayHost
        case .bookmark(let b, let path): path.isEmpty ? b.host : "\(b.host) · \(path)"
        case .folder(let b, let path): path.isEmpty ? "\(b.children.count) items" : path
        case .repository(let r): r.about.isEmpty ? r.owner : "\(r.owner) · \(r.about)"
        case .history(let p): "\(p.url.displayHost) · \(p.lastVisit.formatted(.relative(presentation: .named)))"
        default: nil
        }
    }

    private var hint: String? {
        switch item {
        case .tab: "Switch to Tab ↩"
        case .folder: "Open Folder ⇥"
        case .bookmark, .repository, .history: "Open ↩"
        case .suggestion: "Complete ⇥  Search ↩"
        case .openURL, .webSearch, .newTab: "↩"
        }
    }
}

/// An AppKit text field so arrow keys, Return, Escape and Backspace can be intercepted reliably.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onMove: (Int) -> Void
    let onSubmit: (_ alternate: Bool) -> Void
    let onCancel: () -> Void
    let onBackspaceEmpty: () -> Bool
    /// Returns text to put in the field, if any.
    let onTab: () -> String?

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20, weight: .regular)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchField
        init(parent: SearchField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1); return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit(NSEvent.modifierFlags.contains(.command)); return true
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.onSubmit(true); return true
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel(); return true
            case #selector(NSResponder.insertTab(_:)):
                if let text = parent.onTab() {
                    // Set here rather than by SwiftUI's update, which would select it all.
                    (control as? NSTextField)?.stringValue = text
                    textView.selectedRange = NSRange(location: text.utf16.count, length: 0)
                }
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                return textView.string.isEmpty ? parent.onBackspaceEmpty() : false
            default: return false
            }
        }
    }
}
