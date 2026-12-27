import Foundation
import Observation

/// User settings, persisted in UserDefaults. Observable so SwiftUI views update live.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    enum SidebarMode: String, CaseIterable, Identifiable {
        case pinned, autoHide
        var id: String { rawValue }
        var label: String { self == .pinned ? "Pinned" : "Auto-hide" }
    }

    @ObservationIgnored private let defaults = UserDefaults.standard

    var mode: SidebarMode { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    var width: Double { didSet { defaults.set(width, forKey: Keys.width) } }
    var featuredCount: Int { didSet { defaults.set(featuredCount, forKey: Keys.featuredCount) } }
    var makeRoom: Bool { didSet { defaults.set(makeRoom, forKey: Keys.makeRoom) } }
    var onlyWithSafari: Bool { didSet { defaults.set(onlyWithSafari, forKey: Keys.onlyWithSafari) } }
    var useGlass: Bool { didSet { defaults.set(useGlass, forKey: Keys.useGlass) } }
    /// A small marker on the screen edge while the sidebar is hidden.
    var showEdgeIndicator: Bool { didSet { defaults.set(showEdgeIndicator, forKey: Keys.showEdgeIndicator) } }
    var searchEngine: SearchEngine { didSet { defaults.set(searchEngine.rawValue, forKey: Keys.searchEngine) } }
    /// Google's autocomplete in the ⌘T search. Sends what's typed there to Google.
    var showSuggestions: Bool { didSet { defaults.set(showSuggestions, forKey: Keys.showSuggestions) } }
    /// Pages from Safari's history in the ⌘T search.
    var showHistory: Bool { didSet { defaults.set(showHistory, forKey: Keys.showHistory) } }
    var hiddenSpaces: Set<String> { didSet { defaults.set(Array(hiddenSpaces), forKey: Keys.hiddenSpaces) } }
    var selectedSpaceID: String? { didSet { defaults.set(selectedSpaceID, forKey: Keys.selectedSpace) } }
    var expandedFolders: Set<String> { didSet { defaults.set(Array(expandedFolders), forKey: Keys.expanded) } }
    var collapsedWindows: Set<Int> = []

    private init() {
        let d = UserDefaults.standard
        mode = SidebarMode(rawValue: d.string(forKey: Keys.mode) ?? "") ?? .pinned
        width = d.object(forKey: Keys.width) as? Double ?? 260
        featuredCount = d.object(forKey: Keys.featuredCount) as? Int ?? 4
        makeRoom = d.object(forKey: Keys.makeRoom) as? Bool ?? true
        onlyWithSafari = d.object(forKey: Keys.onlyWithSafari) as? Bool ?? false
        useGlass = d.object(forKey: Keys.useGlass) as? Bool ?? true
        showEdgeIndicator = d.object(forKey: Keys.showEdgeIndicator) as? Bool ?? true
        searchEngine = SearchEngine(rawValue: d.string(forKey: Keys.searchEngine) ?? "") ?? .google
        showSuggestions = d.object(forKey: Keys.showSuggestions) as? Bool ?? true
        showHistory = d.object(forKey: Keys.showHistory) as? Bool ?? true
        hiddenSpaces = Set(d.stringArray(forKey: Keys.hiddenSpaces) ?? [])
        selectedSpaceID = d.string(forKey: Keys.selectedSpace)
        expandedFolders = Set(d.stringArray(forKey: Keys.expanded) ?? [])
    }

    func toggleFolder(_ id: String) {
        if expandedFolders.contains(id) { expandedFolders.remove(id) } else { expandedFolders.insert(id) }
    }

    private enum Keys {
        static let mode = "sidebarMode"
        static let width = "sidebarWidth"
        static let featuredCount = "featuredCount"
        static let makeRoom = "makeRoom"
        static let onlyWithSafari = "onlyWithSafari"
        static let useGlass = "useGlass"
        static let showEdgeIndicator = "showEdgeIndicator"
        static let searchEngine = "searchEngine"
        static let showSuggestions = "showSuggestions"
        static let showHistory = "showHistory"
        static let hiddenSpaces = "hiddenSpaces"
        static let selectedSpace = "selectedSpace"
        static let expanded = "expandedFolders"
    }
}

enum SearchEngine: String, CaseIterable, Identifiable {
    case google, duckDuckGo, bing, ecosia, kagi, startpage, brave

    var id: String { rawValue }

    var name: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .bing: "Bing"
        case .ecosia: "Ecosia"
        case .kagi: "Kagi"
        case .startpage: "Startpage"
        case .brave: "Brave Search"
        }
    }

    func url(for query: String) -> URL? {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search?q="
        case .duckDuckGo: base = "https://duckduckgo.com/?q="
        case .bing: base = "https://www.bing.com/search?q="
        case .ecosia: base = "https://www.ecosia.org/search?q="
        case .kagi: base = "https://kagi.com/search?q="
        case .startpage: base = "https://www.startpage.com/do/search?q="
        case .brave: base = "https://search.brave.com/search?q="
        }
        return URL(string: base + query.urlQueryValue)
    }
}
