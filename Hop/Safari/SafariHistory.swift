import Foundation
import SQLite3

/// A page from Safari's history.
struct HistoryPage: Equatable, Sendable {
    let url: String
    let title: String
    let lastVisit: Date
    let visits: Int
    /// `URLKey.full`, to leave out pages that are already listed as a tab or bookmark.
    let key: String
    /// Lowercased C strings, so thousands of pages can be searched on every keystroke.
    fileprivate let titleText: [CChar]
    fileprivate let addressText: [CChar]

    init?(url: String, title: String, lastVisit: Date, visits: Int) {
        guard let key = URLKey(url)?.full else { return nil }
        self.url = url
        self.title = title.isEmpty ? key : title
        self.lastVisit = lastVisit
        self.visits = visits
        self.key = key
        titleText = Array(self.title.lowercased().utf8CString)
        addressText = Array(key.lowercased().utf8CString)
    }
}

/// The most recent pages from Safari's history, kept in memory for the ⌘T search.
/// Hop only reads Safari's database, and history never leaves this Mac.
@MainActor
final class SafariHistory {
    private(set) var pages: [HistoryPage] = []
    /// Called after `pages` changed.
    var onChange: (() -> Void)?

    private var stamp: [Date?] = []
    private var loading = false
    private let queue = DispatchQueue(label: "hop.history", qos: .userInitiated)
    nonisolated static let fileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari/History.db")

    /// Reads the history again if Safari changed it since the last time.
    func refresh() {
        guard !loading else { return }
        loading = true
        let last = stamp
        queue.async { [weak self] in
            // New visits land in the write-ahead log first.
            let now = ["", "-wal"].map { suffix in
                (try? FileManager.default.attributesOfItem(atPath: Self.fileURL.path + suffix))?[.modificationDate] as? Date
            }
            let result = now == last ? nil : Result { try Self.read(from: Self.fileURL) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.loading = false
                    switch result {
                    case .success(let pages)?:
                        self.stamp = now
                        self.pages = pages
                        self.onChange?()
                    case .failure(let error)?:
                        log.error("Reading Safari history failed: \(error.localizedDescription, privacy: .public)")
                    case nil: break
                    }
                }
            }
        }
    }

    func clear() {
        pages = []
        stamp = []
    }

    // MARK: Lookup

    /// The latest pages, without those in `listed` (`URLKey.full`).
    func recent(_ limit: Int, except listed: Set<String>) -> [HistoryPage] {
        pick(limit, from: pages, except: listed)
    }

    /// Pages containing every word of `query`, best first: how well they match, how often and how recently they were visited.
    func matches(_ query: String, limit: Int, except listed: Set<String>) -> [HistoryPage] {
        let words = query.lowercased().split(separator: " ").map { w in (word: Array(String(w).utf8CString), start: Array(" \(w)".utf8CString)) }
        guard !words.isEmpty else { return [] }
        let now = Date()
        var hits: [(index: Int, score: Double)] = []
        for (i, page) in pages.enumerated() {
            var score = 0.0
            for (word, start) in words {
                let length = word.count - 1
                if strncmp(page.addressText, word, length) == 0 { score += 100 }
                else if strncmp(page.titleText, word, length) == 0 { score += 90 }
                else if strstr(page.titleText, start) != nil { score += 70 }
                else if strstr(page.titleText, word) != nil { score += 45 }
                else if strstr(page.addressText, word) != nil { score += 25 }
                else { score = -1; break }
            }
            guard score >= 0 else { continue }
            let weeks = max(0, now.timeIntervalSince(page.lastVisit)) / (7 * 86400)
            score += min(40, 10 * log2(Double(max(1, page.visits)))) + 40 / (1 + weeks) - Double(min(page.addressText.count, 100)) / 10
            hits.append((i, score))
        }
        hits.sort { $0.score > $1.score }
        return pick(limit, from: hits.lazy.map { self.pages[$0.index] }, except: listed)
    }

    /// The first `limit` pages, showing pages of one site with the same title only once.
    private func pick(_ limit: Int, from pages: some Sequence<HistoryPage>, except listed: Set<String>) -> [HistoryPage] {
        var seen = Set<String>()
        var out: [HistoryPage] = []
        for page in pages where !listed.contains(page.key) && seen.insert(page.url.displayHost + "\n" + page.title).inserted {
            out.append(page)
            if out.count == limit { break }
        }
        return out
    }

    // MARK: Reading

    struct ReadError: LocalizedError {
        let errorDescription: String?
    }

    nonisolated static func read(from file: URL, limit: Int = 5000) throws -> [HistoryPage] {
        // Without a write-ahead log nobody is using the database. Opening it as immutable then keeps SQLite from
        // creating its helper files in Safari's folder.
        let idle = !FileManager.default.fileExists(atPath: file.path + "-wal")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        func check(_ code: Int32) throws {
            guard code == SQLITE_OK else { throw ReadError(errorDescription: "\(String(cString: sqlite3_errmsg(db))) (\(code))") }
        }
        try check(sqlite3_open_v2(file.absoluteString + (idle ? "?immutable=1" : ""), &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil))
        sqlite3_busy_timeout(db, 300)

        // MAX() makes SQLite take the title from the latest visit.
        let sql = """
            SELECT i.url, v.title, MAX(v.visit_time), i.visit_count
            FROM history_visits v JOIN history_items i ON i.id = v.history_item
            WHERE v.load_successful = 1 AND v.redirect_destination IS NULL AND i.url LIKE 'http%'
            GROUP BY v.history_item ORDER BY 3 DESC LIMIT \(limit)
            """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        try check(sqlite3_prepare_v2(db, sql, -1, &query, nil))

        var pages: [HistoryPage] = []
        var seen = Set<String>()
        while true {
            let step = sqlite3_step(query)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { try check(step); break }
            guard let url = sqlite3_column_text(query, 0).map({ String(cString: $0) }) else { continue }
            let title = sqlite3_column_text(query, 1).map { String(cString: $0) } ?? ""
            guard let page = HistoryPage(url: url, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                         lastVisit: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(query, 2)),
                                         visits: Int(sqlite3_column_int64(query, 3))),
                  seen.insert(page.key).inserted else { continue }
            pages.append(page)
        }
        return pages
    }

    #if DEBUG
    func injectForSnapshot(_ pages: [HistoryPage]) { self.pages = pages }
    #endif
}
