import Foundation

/// Google's search autocomplete for the ⌘T search.
@MainActor
final class SearchSuggestions {
    private(set) var items: [String] = []
    /// Called when suggestions arrive for the current query.
    var onChange: (() -> Void)?

    private var cache: [String: [String]] = [:]
    private var pending: String?
    private var task: Task<Void, Never>?
    private let session: URLSession = {
        // No cookies or disk cache, so requests aren't tied to a Google account.
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 4
        return URLSession(configuration: config)
    }()

    /// Asks for suggestions for `query` (nil = none). Until they arrive, `items` keeps the earlier ones that still fit.
    func update(for query: String?) {
        guard query == nil || query != pending else { return }
        task?.cancel()
        pending = nil
        guard let query else { items = []; return }
        if let known = cache[query] { items = known; return }
        items = items.filter { $0.lowercased().hasPrefix(query.lowercased()) }
        pending = query
        task = Task { [weak self, session] in
            // Wait for a short pause in typing.
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let found = await Self.fetch(query, session: session)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            guard let found else { return }
            if self.cache.count > 300 { self.cache = [:] }
            self.cache[query] = found
            self.items = found
            self.onChange?()
        }
    }

    private nonisolated static func fetch(_ query: String, session: URLSession) async -> [String]? {
        let language = Locale.preferredLanguages.first?.split(separator: "-").first ?? "en"
        guard let url = URL(string: "https://www.google.com/complete/search?client=firefox&ie=utf-8&oe=utf-8&hl=\(language)&q=\(query.urlQueryValue)"),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parse(data)
    }

    /// The answer looks like `["swift", ["swift ui", "swift taylor", …], …]`.
    nonisolated static func parse(_ data: Data) -> [String]? {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [Any], answer.count > 1 else { return nil }
        return answer[1] as? [String]
    }

    #if DEBUG
    func injectForSnapshot(_ items: [String], for query: String) { cache[query] = items }
    #endif
}
