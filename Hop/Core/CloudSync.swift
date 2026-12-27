import Foundation
import Observation

/// Shares settings and bookmark edits between Macs through a file in iCloud Drive. Off until switched on.
/// (A plain file, because iCloud's own APIs need a provisioning profile that Hop isn't signed with.)
@MainActor
@Observable
final class CloudSync {
    enum Status: Equatable { case off, waiting, synced, noICloudDrive, newerVersion, failed(String) }

    private(set) var status = Status.off
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            UserDefaults.standard.set(isOn, forKey: "iCloudSync")
            status = isOn ? .waiting : .off
            sync()
        }
    }

    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let bookmarks: BookmarkStore
    /// iCloud Drive itself; it only exists while iCloud Drive is on.
    @ObservationIgnored private let drive: URL
    /// This Mac's copy of the document, which remembers when each thing changed here.
    @ObservationIgnored private let stateURL: URL
    @ObservationIgnored private var mine: SyncDocument?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private let queue = DispatchQueue(label: "hop.sync", qos: .utility)

    private var fileURL: URL { drive.appendingPathComponent("Hop/Settings.json") }

    init(prefs: Preferences, bookmarks: BookmarkStore,
         drive: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"),
         stateURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hop/SyncState.json")) {
        self.prefs = prefs
        self.bookmarks = bookmarks
        self.drive = drive
        self.stateURL = stateURL
        isOn = UserDefaults.standard.bool(forKey: "iCloudSync")
        if isOn { status = .waiting }
        mine = (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(SyncDocument.self, from: $0) }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        timer?.tolerance = 1
    }

    private enum Cloud: Sendable {
        case noDrive, none, document(SyncDocument), unreadable(String)
    }

    func sync() {
        // Bookmarks first: without them the Favorites and Menu IDs aren't known.
        guard isOn, !busy, bookmarks.access == .ok else { return }
        busy = true
        let drive = drive, file = fileURL
        // Off the main thread: reading a file iCloud has evicted waits for the download.
        queue.async { [weak self] in
            let cloud = Self.read(drive: drive, file: file)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.merge(cloud) }
            }
        }
    }

    private nonisolated static func read(drive: URL, file: URL) -> Cloud {
        let files = FileManager.default
        guard files.fileExists(atPath: drive.path) else { return .noDrive }
        // Older macOS leaves a placeholder for a file that's only in the cloud. Writing now would replace it.
        let placeholder = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud")
        if files.fileExists(atPath: placeholder.path) {
            try? files.startDownloadingUbiquitousItem(at: file)
            return .unreadable("Downloading from iCloud…")
        }
        guard files.fileExists(atPath: file.path) else { return .none }
        do { return .document(try JSONDecoder().decode(SyncDocument.self, from: Data(contentsOf: file))) }
        catch { return .unreadable(error.localizedDescription) }
    }

    private func merge(_ cloud: Cloud) {
        guard isOn else { busy = false; return }
        var theirs: SyncDocument?
        switch cloud {
        case .noDrive: return finish(.noICloudDrive)
        case .unreadable(let why): return finish(.failed(why))
        case .document(let d) where d.version > SyncDocument.currentVersion: return finish(.newerVersion)
        case .document(let d): theirs = d
        case .none: break
        }
        // Matching first: a Mac that joins has to record its own edits under the IDs already in use.
        var ids = ids
        ids.match(theirs?.about ?? [:])
        var next = record(ids)
        if let theirs { next.merge(theirs) }
        next.aliases = ids.aliases
        ids.match(next.about ?? [:])
        next.aliases = ids.aliases.isEmpty ? nil : ids.aliases
        apply(next.state, ids)
        let about = (next.about ?? [:]).merging(ids.about(next.state)) { _, mine in mine }
        next.about = about.isEmpty ? nil : about
        save(next)
        var shared = next
        shared.aliases = nil
        guard shared != theirs else { return finish(.synced) }
        let file = fileURL
        queue.async { [weak self] in
            var error: String?
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.encode(shared).write(to: file, options: .atomic)
            } catch let e { error = e.localizedDescription }
            let result = error.map(Status.failed) ?? .synced
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finish(result) }
            }
        }
    }

    private func finish(_ result: Status) {
        busy = false
        guard isOn else { return }
        if status != result {
            if case .failed(let why) = result { log.error("iCloud sync: \(why, privacy: .public)") }
            status = result
        }
    }

    /// Writes down changes made since the last sync, so they keep their time even if Hop quits now.
    func flush() {
        guard isOn, mine != nil, bookmarks.access == .ok else { return }
        save(record(ids))
        queue.sync {}
    }

    private func record(_ ids: SyncIDs) -> SyncDocument {
        var next = mine ?? SyncDocument()
        next.record(current(ids), at: mine == nil ? 0 : Date().timeIntervalSince1970)
        return next
    }

    private func save(_ document: SyncDocument) {
        guard document != mine else { return }
        mine = document
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.encode(document).write(to: stateURL, options: .atomic)
    }

    private nonisolated static func encode(_ document: SyncDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(document)
    }

    // MARK: What's shared

    private var ids: SyncIDs {
        SyncIDs(favorites: bookmarks.library.favoritesID, menu: bookmarks.menuID, known: bookmarks.safariPrints, aliases: mine?.aliases ?? [:])
    }

    /// Which space is showing and which folders are open stay per Mac.
    private func current(_ ids: SyncIDs) -> [String: String] {
        var out = ids.entries(for: bookmarks.edits)
        out["pref/mode"] = prefs.mode.rawValue
        out["pref/width"] = String(prefs.width)
        out["pref/featuredCount"] = String(prefs.featuredCount)
        out["pref/makeRoom"] = String(prefs.makeRoom)
        out["pref/onlyWithSafari"] = String(prefs.onlyWithSafari)
        out["pref/useGlass"] = String(prefs.useGlass)
        out["pref/showEdgeIndicator"] = String(prefs.showEdgeIndicator)
        out["pref/searchEngine"] = prefs.searchEngine.rawValue
        out["pref/showSuggestions"] = String(prefs.showSuggestions)
        out["pref/showHistory"] = String(prefs.showHistory)
        for id in prefs.hiddenSpaces { out["hidden/" + ids.shared(id)] = "1" }
        return out
    }

    private func apply(_ state: [String: String], _ ids: SyncIDs) {
        let before = current(ids)
        func take<T>(_ key: String, _ path: ReferenceWritableKeyPath<Preferences, T>, _ parse: (String) -> T?) {
            if state[key] != before[key], let value = state[key].flatMap(parse) { prefs[keyPath: path] = value }
        }
        take("pref/mode", \.mode) { Preferences.SidebarMode(rawValue: $0) }
        take("pref/width", \.width) { Double($0) }
        take("pref/featuredCount", \.featuredCount) { Int($0) }
        take("pref/makeRoom", \.makeRoom) { Bool($0) }
        take("pref/onlyWithSafari", \.onlyWithSafari) { Bool($0) }
        take("pref/useGlass", \.useGlass) { Bool($0) }
        take("pref/showEdgeIndicator", \.showEdgeIndicator) { Bool($0) }
        take("pref/searchEngine", \.searchEngine) { SearchEngine(rawValue: $0) }
        take("pref/showSuggestions", \.showSuggestions) { Bool($0) }
        take("pref/showHistory", \.showHistory) { Bool($0) }
        let hidden = Set(state.keys.filter { $0.hasPrefix("hidden/") }.map { ids.local(String($0.dropFirst("hidden/".count))) })
        if hidden != prefs.hiddenSpaces { prefs.hiddenSpaces = hidden }
        bookmarks.defaultTopCount = prefs.featuredCount
        bookmarks.adopt(ids.edits(from: state))
    }
}
