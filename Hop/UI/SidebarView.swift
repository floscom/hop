import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .zIndex(2)

            switch model.bookmarks.access {
            case .needsFullDiskAccess:
                FullDiskAccessCard()
                    .padding(10)
                Spacer()
            default:
                TopGrid(model: model)
                    .padding(.horizontal, 10)
                    .zIndex(1)
                SpacePages(model: model)
            }

            if !model.ui.selection.isEmpty {
                SelectionBar(model: model)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let toast = model.ui.toast {
                ToastView(model: model, toast: toast)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            BottomBar(model: model)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .padding(.top, 4)
                .zIndex(2)
        }
        .animation(.snappy(duration: 0.2), value: model.ui.selection.isEmpty)
        .font(.system(size: 13))
        .environment(\.controlActiveState, .active)
    }
}

// MARK: - Top bar

private struct TopBar: View {
    let model: AppModel
    @State private var hover = false

    var body: some View {
        let pinned = model.prefs.mode == .pinned
        HStack(spacing: 6) {
            IconButton(symbol: pinned ? "sidebar.left" : "pin",
                       help: pinned ? "Hide sidebar (⌥⌘S)" : "Keep sidebar open (⌥⌘S)",
                       hintAlignment: .leading) {
                model.actions.toggleSidebarMode()
            }
            address
        }
    }

    private var address: some View {
        let tab = model.safari.currentTab
        let isWeb = tab.map { $0.url.hasPrefix("http") } ?? false
        return HStack(spacing: 6) {
            Image(systemName: isWeb ? (tab!.url.hasPrefix("https") ? "lock.fill" : "globe") : "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(isWeb ? tab!.url.displayHost : "Search or enter address")
                .foregroundStyle(isWeb ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hover ? 0.09 : 0.055)))
        .contentShape(Rectangle())
        .onTapGesture { model.actions.showSearch(isWeb ? tab : nil) }
        .hoverTracking($hover)
        .hoverHint("Search or enter address (⌘T)")
    }
}

// MARK: - On top

/// Bookmarks kept on top as tiles. Which ones is up to the user: right-click ▸ Show on Top, or drag them here.
private struct TopGrid: View {
    let model: AppModel

    var body: some View {
        let items = model.topBookmarks
        VStack(spacing: 0) {
            if !items.isEmpty {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: min(4, max(items.count, 1)))
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(items) { TopTile(model: model, bookmark: $0) }
                }
            }
            TopDropZone(model: model, empty: items.isEmpty)
        }
    }
}

/// Below the tiles: drop here to add a bookmark, tab or link to the end of the tiles.
private struct TopDropZone: View {
    let model: AppModel
    let empty: Bool
    static let id = "top:end"

    var body: some View {
        let active = model.ui.dropTarget?.id == Self.id
        ZStack {
            if active {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                Label("Show on Top", systemImage: "square.grid.2x2")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tint)
            }
        }
        .frame(height: active ? 42 : (empty ? 6 : 10))
        .padding(.top, active && !empty ? 6 : 0)
        .padding(.bottom, active ? 10 : 0)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: Self.id, kind: .topEnd))
        .animation(.snappy(duration: 0.18), value: active)
    }
}

private struct TopTile: View {
    let model: AppModel
    let bookmark: Bookmark
    @State private var hover = false
    @State private var width: CGFloat = 0

    var body: some View {
        let current = model.safari.isCurrent(bookmark: bookmark.id)
        let open = model.safari.isOpen(bookmark: bookmark.id)
        let picked = model.ui.isSelected(.bookmark(bookmark.id))
        let drop = model.ui.dropTarget?.id == bookmark.id ? model.ui.dropTarget?.position : nil
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(current ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor).opacity(0.95)) : AnyShapeStyle(Color.primary.opacity(hover ? 0.1 : 0.055)))
                .shadow(color: .black.opacity(current ? 0.12 : 0), radius: 2, y: 1)
            if picked {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
            FaviconView(url: bookmark.urlString, size: 20)
                .frame(maxHeight: .infinity)
            if open && !current {
                Circle().fill(Color.secondary).frame(width: 4, height: 4).padding(.bottom, 4)
            }
        }
        .frame(height: 42)
        // Where a dragged item would go: a bar on the left or right edge, between the tiles.
        .overlay(alignment: drop == .after ? .trailing : .leading) {
            if let drop {
                Capsule().fill(Color.accentColor)
                    .frame(width: 3)
                    .padding(.vertical, 5)
                    .offset(x: drop == .after ? 4.5 : -4.5)
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(Rectangle())
        .onTapGesture { model.click(.bookmark(bookmark.id)) { model.safari.open(bookmark, newTab: NSEvent.ModifierFlags.currentCommand) } }
        .hoverTracking($hover)
        .hoverHint(bookmark.title)
        .onDrag { model.dragProvider(for: bookmark) }
        .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: bookmark.id, kind: .tile, width: width))
        .contextMenu { BookmarkMenu(model: model, bookmark: bookmark) }
    }
}

// MARK: - Space pages

/// The spaces side by side: the current one, plus its neighbor while swiping or sliding.
private struct SpacePages: View {
    let model: AppModel

    private struct Page: Identifiable {
        let id: String
        let space: Space?
        let x: CGFloat
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                ForEach(pages(width: w)) { page in
                    SpacePage(model: model, space: page.space)
                        .frame(width: w, height: geo.size.height)
                        .offset(x: page.x)
                }
            }
            .frame(width: w, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
    }

    private func pages(width w: CGFloat) -> [Page] {
        let pager = model.pager
        let current = model.currentSpace
        var out = [Page(id: current?.id ?? "none", space: current, x: pager.offset)]
        if let id = pager.incoming, id != current?.id, let s = model.visibleSpaces.first(where: { $0.id == id }) {
            out.append(Page(id: id, space: s, x: pager.offset + pager.side * w))
        }
        return out
    }
}

private struct SpacePage: View {
    let model: AppModel
    let space: Space?

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 1) {
                if let space {
                    SpaceHeader(model: model, space: space)
                    BookmarkTreeView(model: model, space: space)
                }
                TabsSection(model: model, space: space)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
    }
}

// MARK: - Space header

private struct SpaceHeader: View {
    let model: AppModel
    let space: Space

    var body: some View {
        let renaming = model.ui.renamingID == space.id
        let dropping = model.ui.dropTarget?.id == space.id
        if renaming || model.visibleSpaces.count > 1 || space.title != "Favorites" {
            HStack(spacing: 8) {
                SpaceIcon(space: space, size: 13)
                    .frame(width: 16)
                if renaming {
                    RenameField(model: model, id: space.id, initial: space.folder.title)
                        .fontWeight(.semibold)
                } else {
                    Text(space.title)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: dropping ? 2 : 0))
            .contentShape(Rectangle())
            .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: space.id, kind: .spaceTop))
            .contextMenu { SpaceMenu(model: model, space: space) }
        }
    }
}

private struct SpaceMenu: View {
    let model: AppModel
    let space: Space

    var body: some View {
        Button("Rename Space") { model.startRename(space.id) }
        if let tab = model.safari.currentTab, tab.url.hasPrefix("http") {
            Button("Add Current Tab to “\(space.title)”") { model.bookmarkTab(tab, in: space.id) }
        }
        Button("New Folder") { model.newFolder(in: space.id) }
        Divider()
        Button("New Space") { model.newSpace() }
        Button("Edit Bookmarks…") { model.actions.showEditor(space.id, false) }
        if space.id != model.bookmarks.library.favoritesID {
            Divider()
            Button("Delete Space") { model.delete([space.id]) }
        }
    }
}

struct SpaceIcon: View {
    let space: Space
    var size: CGFloat = 14

    var body: some View {
        if let emoji = space.emoji {
            Text(emoji).font(.system(size: size))
        } else {
            Image(systemName: space.symbol).font(.system(size: size - 1, weight: .medium))
        }
    }
}

// MARK: - Bookmark tree

private struct TreeRow: Identifiable {
    let node: Bookmark
    let depth: Int
    let expanded: Bool
    var id: String { node.id }
}

private struct BookmarkTreeView: View {
    let model: AppModel
    let space: Space

    var body: some View {
        ForEach(rows) { row in
            if row.node.isFolder {
                FolderRow(model: model, folder: row.node, depth: row.depth, expanded: row.expanded)
                if row.expanded, row.node.children.isEmpty, row.node.id == model.bookmarks.library.liveFolderID {
                    PullsNotice(model: model, depth: row.depth + 1)
                }
            } else {
                LinkRow(model: model, bookmark: row.node, depth: row.depth, pull: model.pulls.byID[row.node.id])
            }
        }
        if rows.isEmpty {
            EmptySpaceRow(model: model, space: space)
        }
    }

    private var rows: [TreeRow] {
        let lib = model.bookmarks.library
        let children = space.folder.children
        // Bookmarks on top show as tiles there, not in their folder.
        let onTop = lib.topIDs
        let expanded = model.prefs.expandedFolders
        // The current tab's bookmark stays visible even inside a collapsed folder (like Arc).
        let currentID = model.safari.currentTab?.owner
        let currentAncestors = currentID.map { Set(lib.ancestors(of: $0)) } ?? []
        var out: [TreeRow] = []
        func walk(_ nodes: [Bookmark], depth: Int) {
            for n in nodes where !onTop.contains(n.id) {
                if n.isFolder {
                    let isOpen = expanded.contains(n.id)
                    out.append(TreeRow(node: n, depth: depth, expanded: isOpen))
                    if isOpen {
                        walk(n.children, depth: depth + 1)
                    } else if currentAncestors.contains(n.id), let id = currentID, !onTop.contains(id), let b = lib.byID[id] {
                        out.append(TreeRow(node: b, depth: depth + 1, expanded: false))
                    }
                } else {
                    out.append(TreeRow(node: n, depth: depth, expanded: false))
                }
            }
        }
        walk(children, depth: 0)
        return out
    }
}

/// Shown in a space without bookmarks: a hint and a drop target.
private struct EmptySpaceRow: View {
    let model: AppModel
    let space: Space

    var body: some View {
        let dropping = model.ui.dropTarget?.id == space.id
        Text("Drag tabs or bookmarks here")
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(dropping ? Color.accentColor : Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: dropping ? 2 : 1, dash: dropping ? [] : [4, 3])))
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: space.id, kind: .spaceTop))
            .contextMenu { SpaceMenu(model: model, space: space) }
    }
}

private struct RowBackground: View {
    let selected: Bool
    let hover: Bool
    var picked = false
    var dropInto = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(picked ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(Color.primary.opacity(selected ? 0.12 : hover ? 0.06 : 0)))
            .overlay {
                if dropInto {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
    }
}

/// The insertion line shown while dragging between rows.
private struct DropLine: View {
    let position: DropPosition?
    let indent: CGFloat

    var body: some View {
        if let position, position != .into {
            VStack {
                if position == .after { Spacer(minLength: 0) }
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .padding(.leading, indent)
                if position == .before { Spacer(minLength: 0) }
            }
            .offset(y: position == .before ? -1 : 1)
            .allowsHitTesting(false)
        }
    }
}

private struct FolderRow: View {
    let model: AppModel
    let folder: Bookmark
    let depth: Int
    let expanded: Bool
    @State private var hover = false

    var body: some View {
        let picked = model.ui.isSelected(.bookmark(folder.id))
        let drop = model.ui.dropTarget?.id == folder.id ? model.ui.dropTarget?.position : nil
        let indent = 10 + CGFloat(depth) * 14
        let live = folder.id == model.bookmarks.library.liveFolderID
        HStack(spacing: 8) {
            Image(systemName: live ? PullRequest.symbol : expanded ? "folder.fill" : "folder")
                .font(.system(size: live ? 14 : 13, weight: live ? .semibold : .regular))
                .foregroundStyle(.tint)
                .frame(width: 16)
            if model.ui.renamingID == folder.id {
                RenameField(model: model, id: folder.id, initial: folder.title)
            } else {
                Text(folder.title)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if live, !folder.children.isEmpty {
                Text("\(folder.children.count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if hover {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
        }
        .padding(.leading, indent)
        .padding(.trailing, 10)
        .frame(height: 30)
        .background(RowBackground(selected: false, hover: hover, picked: picked, dropInto: drop == .into))
        .overlay(DropLine(position: drop, indent: indent))
        .contentShape(Rectangle())
        .onTapGesture {
            model.click(.bookmark(folder.id)) {
                withAnimation(.snappy(duration: 0.18)) { model.prefs.toggleFolder(folder.id) }
            }
        }
        .hoverTracking($hover)
        .onDrag { model.dragProvider(for: folder) }
        // Nothing can go into the live folder, only before or after it.
        .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: folder.id, kind: live ? .link : expanded ? .expandedFolder : .folder))
        .contextMenu { if live { PullsMenu(model: model, folder: folder) } else { FolderMenu(model: model, folder: folder) } }
    }
}

private struct FolderMenu: View {
    let model: AppModel
    let folder: Bookmark

    var body: some View {
        Button("Open All in Tabs") {
            for b in folder.children where !b.isFolder { model.safari.open(b, newTab: true) }
        }
        Button("Search in Folder…") {
            model.actions.showSearch(nil)
            model.search.enter(folder)
        }
        Divider()
        if let tab = model.safari.currentTab, tab.url.hasPrefix("http") {
            Button("Add Current Tab Here") {
                model.prefs.expandedFolders.insert(folder.id)
                model.bookmarkTab(tab, in: folder.id)
            }
        }
        Button("New Folder Inside") { model.newFolder(in: folder.id) }
        Divider()
        Button("Rename") { model.startRename(folder.id) }
        MoveMenu(model: model, ids: model.targets(for: folder.id))
        Button("Edit in Bookmark Editor…") { model.actions.showEditor(folder.id, false) }
        Divider()
        DeleteButton(model: model, id: folder.id)
    }
}

private struct PullsMenu: View {
    let model: AppModel
    let folder: Bookmark

    var body: some View {
        Button("Refresh") { model.reloadGitHub() }
        Button("Show on GitHub") { model.safari.openURL(PullRequests.webURL) }
        if !folder.children.isEmpty {
            Button("Open All in Tabs") { for b in folder.children { model.safari.open(b, newTab: true) } }
        }
        Divider()
        Button("Rename") { model.startRename(folder.id) }
        MoveMenu(model: model, ids: model.targets(for: folder.id))
        Divider()
        DeleteButton(model: model, id: folder.id)
    }
}

/// Shown in the Pull Requests folder while it's empty: why, and what to do about it.
private struct PullsNotice: View {
    let model: AppModel
    let depth: Int

    var body: some View {
        switch model.pulls.state {
        case .ready: note("No open pull requests")
        case .loading: note("Loading…")
        case .offline: note("Can’t reach GitHub right now")
        case .signedOut: card("Sign in to GitHub", "Hop uses the login of the GitHub command line tool. Run “gh auth login” in Terminal, then try again.")
        case .noCLI: card("Set up the GitHub command line tool", "Hop reads your pull requests with its login. Install gh, run “gh auth login” in Terminal, then try again.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .padding(.leading, 10 + CGFloat(depth) * 14)
            .frame(height: 26)
    }

    private func card(_ title: String, _ message: String) -> some View {
        Card(symbol: "terminal", title: title, message: message) {
            Button("Try Again") { model.reloadGitHub() }
        }
        .padding(.vertical, 4)
    }
}

extension PullRequest {
    static let symbol = "arrow.triangle.pull"
}

private extension PullRequest.Status {
    /// Not worth a word, so the repository name has the room.
    var isUsual: Bool { self == .checksPassed || self == .open }

    var label: String {
        switch self {
        case .reviewRequested: "Review requested"
        case .checksFailed: "Checks failed"
        case .changesRequested: "Changes requested"
        case .draft: "Draft"
        case .checksRunning: "Checks running"
        case .approved: "Approved"
        case .checksPassed: "Checks passed"
        case .open: "Open"
        }
    }

    var mark: (symbol: String, color: Color)? {
        switch self {
        case .reviewRequested: ("eye.circle.fill", .accentColor)
        case .checksFailed: ("xmark.circle.fill", .red)
        case .changesRequested: ("exclamationmark.circle.fill", .orange)
        case .checksRunning: ("clock", .secondary)
        case .approved: ("checkmark.circle.fill", .green)
        case .checksPassed: ("checkmark", .green)
        case .draft, .open: nil
        }
    }
}

private struct LinkRow: View {
    let model: AppModel
    let bookmark: Bookmark
    let depth: Int
    /// Set when the row is one of the user's pull requests.
    var pull: PullRequest?
    @State private var hover = false

    var body: some View {
        let safari = model.safari
        let current = safari.isCurrent(bookmark: bookmark.id)
        let open = safari.isOpen(bookmark: bookmark.id)
        let drifted = current && open && !isAtHome
        let picked = model.ui.isSelected(.bookmark(bookmark.id))
        let drop = model.ui.dropTarget?.id == bookmark.id ? model.ui.dropTarget?.position : nil
        let indent = 10 + CGFloat(depth) * 14
        HStack(spacing: 8) {
            if let pull {
                Image(systemName: PullRequest.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(pull.isDraft ? Color.secondary : .green)
                    .frame(width: 16)
            } else {
                FaviconView(url: bookmark.urlString, size: 16)
            }
            if model.ui.renamingID == bookmark.id {
                RenameField(model: model, id: bookmark.id, initial: bookmark.title)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(bookmark.title)
                        .lineLimit(1)
                    if let pull { details(of: pull) }
                }
            }
            Spacer(minLength: 4)
            if hover && drifted {
                IconButton(symbol: "arrow.uturn.backward", help: pull == nil ? "Back to bookmarked page" : "Back to pull request", size: 10, hintEdge: .top) { safari.reset(bookmark) }
                    .frame(width: 18, height: 18)
            }
            if hover && open {
                CloseTabButton { safari.closeTabs(of: bookmark) }
            } else {
                if open && !current {
                    Circle().fill(Color.secondary.opacity(0.8)).frame(width: 5, height: 5).padding(.trailing, pull == nil ? 4 : 0)
                }
                if let status = pull?.status, let mark = status.mark {
                    Image(systemName: mark.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(mark.color)
                        .frame(width: 18)
                        .accessibilityLabel(status.label)
                        // The other states are already in the text.
                        .accessibilityHidden(!status.isUsual)
                }
            }
        }
        .padding(.leading, indent)
        .padding(.trailing, 6)
        .frame(height: pull == nil ? 30 : 40)
        .background(RowBackground(selected: current, hover: hover, picked: picked))
        .overlay(DropLine(position: drop, indent: indent))
        .contentShape(Rectangle())
        .onTapGesture { model.click(.bookmark(bookmark.id)) { safari.open(bookmark, newTab: NSEvent.ModifierFlags.currentCommand) } }
        .hoverTracking($hover)
        .onDrag { model.dragProvider(for: bookmark) }
        .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: bookmark.id, kind: .link))
        .contextMenu { BookmarkMenu(model: model, bookmark: bookmark) }
    }

    /// "hop #12 · Checks failed"
    private func details(of pull: PullRequest) -> some View {
        Text("\(pull.repo) #\(pull.number)" + (pull.status.isUsual ? "" : " · " + pull.status.label))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var isAtHome: Bool {
        guard let tab = model.safari.ownedTabs[bookmark.id]?.first, let a = URLKey(tab.url), let b = bookmark.key else { return true }
        return a.full == b.full
    }
}

private struct BookmarkMenu: View {
    let model: AppModel
    let bookmark: Bookmark

    var body: some View {
        let split = model.sideBySideItems(including: .bookmark(bookmark.id))
        let splitCount = model.splitEntryCount(split)
        let live = model.bookmarks.library.isLiveItem(bookmark.id)
        Button("Open") { model.safari.open(bookmark) }
        Button("Open in New Tab") { model.safari.open(bookmark, newTab: true) }
        Button("Open in New Window") { if let u = bookmark.url { model.safari.openURL(u, newWindow: true) } }
        if splitCount >= 2 {
            Button("Open \(min(splitCount, 4)) Side by Side") { model.openSideBySide(split) }
        }
        Divider()
        if !live {
            let onTop = model.bookmarks.isOnTop(bookmark.id)
            let count = model.targets(for: bookmark.id).filter { model.bookmarks.library.byID[$0]?.isFolder == false }.count
            Button(onTop ? (count > 1 ? "Remove \(count) from Top" : "Remove from Top") : (count > 1 ? "Show \(count) on Top" : "Show on Top")) {
                model.toggleOnTop(bookmark.id)
            }
        }
        Button("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(bookmark.urlString ?? "", forType: .string)
        }
        if model.safari.isOpen(bookmark: bookmark.id) {
            Divider()
            Button(live ? "Back to Pull Request" : "Back to Bookmarked Page") { model.safari.reset(bookmark) }
            Button("Close Tab") { model.safari.closeTabs(of: bookmark) }
        }
        if !live { editing }
    }

    @ViewBuilder private var editing: some View {
        Divider()
        Button("Rename") { model.startRename(bookmark.id) }
        if let tab = model.safari.ownedTabs[bookmark.id]?.first, !tab.title.isEmpty,
           let title = BookmarkTree.cleanPageTitle(tab.title), title != bookmark.title {
            Button("Rename to “\(title.count > 40 ? String(title.prefix(40)) + "…" : title)”") { model.bookmarks.rename(bookmark.id, to: title) }
        }
        Button("Edit Address…") { model.actions.showEditor(bookmark.id, true) }
        MoveMenu(model: model, ids: model.targets(for: bookmark.id))
        Divider()
        if let tab = model.safari.currentTab, tab.url.hasPrefix("http"), tab.owner == nil {
            Button("Add Current Tab Here") { model.bookmarkTab(tab, in: model.targetFolder(for: bookmark.id)) }
        }
        Button("New Folder") { model.newFolder(in: model.targetFolder(for: bookmark.id)) }
        Divider()
        DeleteButton(model: model, id: bookmark.id)
    }
}

/// "Move to" submenu: every space, plus the folders of the current space.
private struct MoveMenu: View {
    let model: AppModel
    let ids: [String]

    var body: some View {
        let lib = model.bookmarks.library
        Menu(ids.count > 1 ? "Move \(ids.count) Items to" : "Move to") {
            ForEach(model.visibleSpaces) { space in
                Button(space.emoji.map { "\($0) \(space.title)" } ?? space.title) { model.bookmarks.move(ids, to: space.id) }
                    .disabled(!ids.contains { lib.parentOf[$0] != space.id && model.bookmarks.canMove($0, to: space.id) })
            }
            if let space = model.currentSpace {
                let folders = Self.folders(in: space.folder)
                if !folders.isEmpty {
                    Divider()
                    ForEach(folders, id: \.0.id) { folder, depth in
                        Button(String(repeating: "    ", count: depth) + folder.title) { model.bookmarks.move(ids, to: folder.id) }
                            .disabled(!ids.contains { lib.parentOf[$0] != folder.id && model.bookmarks.canMove($0, to: folder.id) })
                    }
                }
            }
        }
    }

    private static func folders(in root: Bookmark) -> [(Bookmark, Int)] {
        var out: [(Bookmark, Int)] = []
        func walk(_ n: Bookmark, _ d: Int) {
            for c in n.children where c.isFolder && c.id != PullRequests.folderID { out.append((c, d)); walk(c, d + 1) }
        }
        walk(root, 0)
        return out
    }
}

private struct DeleteButton: View {
    let model: AppModel
    let id: String

    var body: some View {
        let ids = model.targets(for: id)
        Button(ids.count > 1 ? "Delete \(ids.count) Items" : "Delete", role: .destructive) { model.delete(ids) }
    }
}

/// In-place name editing. Return saves, Escape cancels; clicking elsewhere or the row going away saves.
private struct RenameField: View {
    let model: AppModel
    let id: String
    let initial: String
    @State private var text = ""
    @State private var done = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5))
            .padding(.leading, -5)
            .focused($focused)
            .onAppear {
                text = initial
                model.ui.renameFieldID = id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
            }
            .onDisappear { finish(text) }
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { was, now in if was && !now { finish(text) } }
    }

    private func finish(_ value: String?) {
        guard !done else { return }
        done = true
        if model.ui.renameFieldID == id { model.ui.renameFieldID = nil }
        model.finishRename(id, title: value)
    }
}

// MARK: - Tabs

private struct TabsSection: View {
    let model: AppModel
    let space: Space?

    var body: some View {
        let safari = model.safari
        let groups = safari.looseTabs
        let frontLoose = groups.first?.tabs.count ?? 0

        DividerWithClear(showClear: frontLoose > 0) { safari.clearLooseTabs() }
            .padding(.top, 6)

        switch safari.status {
        case .denied:
            AutomationCard()
        case .notRunning:
            SafariNotRunningCard(model: model)
        default:
            NewTabRow(model: model)
            ForEach(Array(groups.enumerated()), id: \.element.window.id) { index, group in
                if index > 0 && !group.tabs.isEmpty {
                    WindowHeader(model: model, window: group.window, number: index + 1, count: group.tabs.count)
                }
                if index == 0 || !model.prefs.collapsedWindows.contains(group.window.id) {
                    ForEach(group.tabs) { TabRow(model: model, tab: $0, space: space) }
                }
            }
        }

        ForEach(model.tabSharing.others) { RemoteTabs(model: model, device: $0) }
    }
}

/// Another Mac's open tabs. Closed until clicked.
private struct RemoteTabs: View {
    let model: AppModel
    let device: DeviceTabs
    @State private var open = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .rotationEffect(.degrees(open ? 90 : 0))
            Text("On \(device.name)").lineLimit(1)
            Text("\(device.tabs.count)").foregroundStyle(.tertiary)
            Spacer()
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(hover ? .primary : .secondary)
        .padding(.leading, 10)
        .padding(.top, 8)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { open.toggle() }
        .hoverTracking($hover)

        if open {
            ForEach(Array(device.tabs.enumerated()), id: \.offset) { _, tab in
                RemoteTabRow(model: model, tab: tab)
            }
        }
    }
}

private struct RemoteTabRow: View {
    let model: AppModel
    let tab: SharedTab
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            FaviconView(url: tab.url, size: 16)
            Text(tab.title).lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 30)
        .background(RowBackground(selected: false, hover: hover))
        .contentShape(Rectangle())
        .onTapGesture { if let url = URL(string: tab.url) { model.safari.openURL(url) } }
        .hoverTracking($hover)
    }
}

private struct DividerWithClear: View {
    let showClear: Bool
    let clear: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
            if showClear {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down")
                    Text("Clear")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hover ? .primary : .secondary)
                .contentShape(Rectangle())
                .onTapGesture(perform: clear)
                .hoverTracking($hover)
                .hoverHint("Close tabs in this window that aren't bookmarks", edge: .top, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
    }
}

private struct NewTabRow: View {
    let model: AppModel
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 16)
            Text("New Tab")
            Spacer()
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .frame(height: 30)
        .background(RowBackground(selected: false, hover: hover))
        .contentShape(Rectangle())
        .onTapGesture { model.actions.showSearch(nil) }
        .hoverTracking($hover)
    }
}

private struct WindowHeader: View {
    let model: AppModel
    let window: TrackedWindow
    let number: Int
    let count: Int
    @State private var hover = false

    var body: some View {
        let collapsed = model.prefs.collapsedWindows.contains(window.id)
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .rotationEffect(.degrees(collapsed ? 0 : 90))
            Text("Window \(number)")
            Text("\(count)").foregroundStyle(.tertiary)
            Spacer()
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(hover ? .primary : .secondary)
        .padding(.leading, 10)
        .padding(.top, 8)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture {
            if collapsed { model.prefs.collapsedWindows.remove(window.id) } else { model.prefs.collapsedWindows.insert(window.id) }
        }
        .hoverTracking($hover)
    }
}

private struct TabRow: View {
    let model: AppModel
    let tab: TrackedTab
    let space: Space?
    @State private var hover = false

    var body: some View {
        let current = model.safari.isCurrent(tab: tab)
        let picked = model.ui.isSelected(.tab(tab.uid))
        HStack(spacing: 8) {
            FaviconView(url: tab.url, size: 16)
            Text(tab.displayTitle)
                .lineLimit(1)
            Spacer(minLength: 4)
            if hover { CloseTabButton { model.safari.close([tab]) } }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 30)
        .background(RowBackground(selected: current, hover: hover, picked: picked))
        .contentShape(Rectangle())
        .onTapGesture { model.click(.tab(tab.uid)) { model.safari.activateTab(tab) } }
        .hoverTracking($hover)
        .onDrag { model.dragProvider(for: tab) }
        .contextMenu {
            let split = model.sideBySideItems(including: .tab(tab.uid))
            let splitCount = model.splitEntryCount(split)
            if splitCount >= 2 {
                Button("Open \(min(splitCount, 4)) Side by Side") { model.openSideBySide(split) }
                Divider()
            }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.url, forType: .string)
            }
            if tab.url.hasPrefix("http") {
                if let owner = tab.owner, model.bookmarks.isOnTop(owner) {
                    Button("Remove from Top") { model.bookmarks.removeFromTop([owner]) }
                } else {
                    Button("Show on Top") { model.putTabOnTop(tab) }
                }
                if let space {
                    Button("Add to “\(space.title)”") { model.bookmarkTab(tab, in: space.id) }
                }
                Menu("Add to Space") {
                    ForEach(model.visibleSpaces) { s in
                        Button(s.emoji.map { "\($0) \(s.title)" } ?? s.title) { model.bookmarkTab(tab, in: s.id) }
                    }
                }
            }
            Divider()
            Button("Close Tab") { model.safari.close([tab]) }
        }
    }
}

// MARK: - Selection bar & toast

private struct SelectionBar: View {
    let model: AppModel

    var body: some View {
        let n = model.splitEntryCount(model.ui.selection)
        let total = model.ui.selection.count
        HStack(spacing: 8) {
            Text(total == 1 ? "1 selected" : "\(total) selected")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                model.openSideBySide(model.ui.selection)
            } label: {
                Label("Split View", systemImage: n >= 3 ? "rectangle.split.3x1" : "rectangle.split.2x1")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(n < 2 || n > 4)
            IconButton(symbol: "xmark", help: "Clear selection", size: 10, hintEdge: .top) { model.ui.clearSelection() }
                .frame(width: 22, height: 22)
        }
        .font(.system(size: 12))
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
        .hoverHint(n < 2 ? "Shift-click 2–4 bookmarks or tabs to show them side by side" : n > 4 ? "Split View shows up to 4 pages" : "", edge: .top)
    }
}

private struct ToastView: View {
    let model: AppModel
    let toast: SidebarState.Toast

    var body: some View {
        HStack(spacing: 8) {
            Text(toast.message)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if let undoName = toast.undoName {
                Button("Undo") {
                    let um = model.bookmarks.undoManager
                    // Only undo the action this toast is about, never a later one.
                    if um.canUndo, um.undoActionName == undoName { um.undo() }
                    model.ui.hideToast()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tint)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - Bottom bar

private struct BottomBar: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                Button("Edit Bookmarks…") { model.actions.showEditor(nil, false) }
                Button("New Space") { model.newSpace() }
                Divider()
                Button("Settings…") { model.actions.showSettings() }
                Button("Reload Bookmarks") { model.bookmarks.reload(force: true) }
                Divider()
                Button(model.prefs.mode == .pinned ? "Hide Sidebar" : "Keep Sidebar Open") { model.actions.toggleSidebarMode() }
                Divider()
                Button("Quit Hop") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .hoverHint("Settings and more", edge: .top, alignment: .leading)

            Spacer(minLength: 4)
            let spaces = model.visibleSpaces
            if spaces.count > 1 {
                let shown = shownSpaceID
                HStack(spacing: 2) {
                    ForEach(spaces) { SpaceButton(model: model, space: $0, selected: $0.id == shown) }
                }
            }
            Spacer(minLength: 4)
            Color.clear.frame(width: 26, height: 26)
        }
    }

    /// The space that fills most of the sidebar right now (follows a swipe as it happens).
    private var shownSpaceID: String? {
        let pager = model.pager
        if let incoming = pager.incoming, abs(pager.offset) > pager.width / 2 { return incoming }
        return model.currentSpace?.id
    }
}

private struct SpaceButton: View {
    let model: AppModel
    let space: Space
    let selected: Bool
    @State private var hover = false

    var body: some View {
        let dropping = model.ui.dropTarget?.id == "button:" + space.id
        SpaceIcon(space: space, size: 13)
            .foregroundStyle(selected ? .primary : .secondary)
            .frame(width: 26, height: 26)
            .background(Circle().fill(Color.primary.opacity(selected ? 0.12 : hover ? 0.06 : 0)))
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: dropping ? 2 : 0))
            .contentShape(Circle())
            .onTapGesture { model.pager.slide(to: space) }
            .hoverTracking($hover)
            .hoverHint(space.title, edge: .top)
            .onDrop(of: SidebarDrop.types, delegate: SidebarDrop(model: model, targetID: space.id, kind: .spaceButton))
            .contextMenu { SpaceMenu(model: model, space: space) }
    }
}

// MARK: - Drag & drop

/// Drops onto sidebar rows, tiles, space headers and space buttons.
/// Bookmarks move (all selected ones together), tabs become bookmarks, links from other apps are added.
struct SidebarDrop: DropDelegate {
    enum Kind { case link, folder, expandedFolder, tile, topEnd, spaceTop, spaceButton }
    static let types: [UTType] = [.hopItem, .url]

    let model: AppModel
    let targetID: String
    let kind: Kind
    /// Width of a tile (drops on its left half go before it, on its right half after it).
    var width: CGFloat = 0
    private let rowHeight: CGFloat = 30

    private var highlightID: String { kind == .spaceButton ? "button:" + targetID : targetID }

    private func position(_ info: DropInfo) -> DropPosition {
        let y = info.location.y
        switch kind {
        case .link: return y < rowHeight / 2 ? .before : .after
        case .folder, .expandedFolder: return y < rowHeight * 0.28 ? .before : y > rowHeight * 0.72 ? .after : .into
        case .tile: return width > 0 && info.location.x > width / 2 ? .after : .before
        case .topEnd, .spaceTop, .spaceButton: return .into
        }
    }

    /// Folder and index a drop lands in.
    private func placement(_ pos: DropPosition) -> (parent: String, index: Int?)? {
        let lib = model.bookmarks.library
        switch kind {
        case .tile:
            guard let i = lib.top.firstIndex(where: { $0.id == targetID }) else { return (AppModel.topID, nil) }
            return (AppModel.topID, pos == .after ? i + 1 : i)
        case .topEnd: return (AppModel.topID, nil)
        case .spaceTop:
            // Top of the list: before the first item shown there (bookmarks on top aren't).
            let kids = lib.children(of: targetID)
            return (targetID, kids.firstIndex { !lib.topIDs.contains($0.id) } ?? kids.count)
        case .spaceButton: return (targetID, nil)
        default: break
        }
        if pos == .into { return (targetID, nil) }
        if pos == .after, kind == .expandedFolder { return (targetID, 0) }
        guard let parent = lib.parent(of: targetID) else { return nil }
        guard let i = lib.children(of: parent).firstIndex(where: { $0.id == targetID }) else { return nil }
        return (parent, pos == .before ? i : i + 1)
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: Self.types) && !model.bookmarks.library.isLiveItem(targetID) }

    func dropEntered(info: DropInfo) {
        if kind == .spaceButton, let space = model.visibleSpaces.first(where: { $0.id == targetID }) {
            // Hovering a space button while dragging opens that space, so items can be dropped into its folders.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated {
                    if model.ui.dropTarget?.id == highlightID, model.currentSpace?.id != targetID { model.pager.slide(to: space) }
                }
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let pos = position(info)
        model.ui.showDrop(at: highlightID, pos)
        let isInternal = info.hasItemsConforming(to: [.hopItem])
        if isInternal, case .bookmark(let id)? = model.ui.dragging {
            guard let p = placement(pos) else { return DropProposal(operation: .forbidden) }
            if p.parent == AppModel.topID {
                // Only bookmarks can be tiles, not folders.
                return DropProposal(operation: model.bookmarks.library.byID[id]?.isFolder == false ? .move : .forbidden)
            }
            if !model.bookmarks.canMove(id, to: p.parent) { return DropProposal(operation: .forbidden) }
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if model.ui.dropTarget?.id == highlightID { model.ui.clearDrop() }
    }

    func performDrop(info: DropInfo) -> Bool {
        let pos = position(info)
        model.ui.clearDrop()
        guard let p = placement(pos) else { return false }
        if p.parent != AppModel.topID, pos == .into || kind == .spaceTop { model.prefs.expandedFolders.insert(p.parent) }
        return model.handleDrop(info.itemProviders(for: Self.types), isInternal: info.hasItemsConforming(to: [.hopItem]), into: p.parent, at: p.index)
    }
}

// MARK: - Permission cards

private struct Card<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            actions
                .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

private struct FullDiskAccessCard: View {
    var body: some View {
        Card(symbol: "lock.shield", title: "Allow access to Safari bookmarks",
             message: "Hop reads your Safari bookmarks (the ones iCloud syncs to your iPhone) straight from disk. macOS asks for Full Disk Access for that. Add Hop in System Settings, then relaunch Hop.") {
            HStack {
                Button("Open System Settings") { SystemSettings.openFullDiskAccess() }
                Button("Relaunch") { AppRelauncher.relaunch() }
            }
        }
    }
}

private struct AutomationCard: View {
    var body: some View {
        Card(symbol: "safari", title: "Allow Hop to control Safari",
             message: "Hop needs permission to see and switch your Safari tabs. Turn on Safari under Hop in Privacy & Security → Automation.") {
            Button("Open Automation Settings") { SystemSettings.openAutomation() }
        }
        .padding(.top, 6)
    }
}

private struct SafariNotRunningCard: View {
    let model: AppModel

    var body: some View {
        Card(symbol: "safari", title: "Safari isn't running", message: "Open Safari to see your tabs here.") {
            Button("Open Safari") { model.safari.newTab() }
        }
        .padding(.top, 6)
    }
}

enum AppRelauncher {
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
