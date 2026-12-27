import Foundation

/// A GitHub repository the user can open from the ⌘T search.
struct Repository: Equatable, Sendable {
    /// With the owner, e.g. `apple/swift`. Unique on GitHub.
    let fullName: String
    let name: String
    let owner: String
    let about: String
    let url: String
    /// `URLKey.full`, to leave out repositories that are already listed as a tab or bookmark.
    let key: String
    /// Lowercased, for searching on every keystroke.
    fileprivate let nameText: String
    fileprivate let fullText: String

    init?(fullName: String, about: String?, url: String) {
        let parts = fullName.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let key = URLKey(url)?.full else { return nil }
        self.fullName = fullName
        owner = parts[0]
        name = parts[1]
        self.about = about ?? ""
        self.url = url
        self.key = key
        nameText = name.lowercased()
        fullText = fullName.lowercased()
    }
}

/// The user's own, shared and organization repositories, for the ⌘T search.
/// Loaded once GitHub is on, then again when the search opens and the list is a few minutes old. Never stored on disk.
@MainActor
final class Repositories {
    /// Last pushed to first.
    private(set) var items: [Repository] = []
    /// Called after `items` changed.
    var onChange: (() -> Void)?
    /// True while Hop shows the user's GitHub.
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { return refresh() }
            stop()
            staleAt = .distantPast
            apply([])
        }
    }

    private var task: Task<Void, Never>?
    private var staleAt = Date.distantPast
    var isLoading: Bool { task != nil }

    /// Loads the list if it's old, or in any case with `force`.
    func refresh(force: Bool = false) {
        guard isEnabled, force || (task == nil && staleAt < Date()) else { return }
        stop()
        task = Task {
            let result: Result<[Repository], Error>
            do { result = .success(try await GitHubLogin.shared.use { try await GitHub.repositories(token: $0) }) } catch { result = .failure(error) }
            // Switched off or started over in the meantime.
            guard !Task.isCancelled else { return }
            task = nil
            finish(result)
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
    }

    private func finish(_ result: Result<[Repository], Error>) {
        var wait: TimeInterval = 300
        switch result {
        case .success(let list):
            apply(list)
        case .failure(GitHub.Failure.noCLI), .failure(GitHub.Failure.signedOut):
            wait = 30
            apply([])
        case .failure(let error):
            // Keep the last list; it's still the best guess.
            if case GitHub.Failure.refused(_, let retry) = error { wait = max(300, retry ?? 0) } else { wait = 30 }
            log.error("GitHub repositories: \(String(describing: error), privacy: .public)")
        }
        staleAt = Date().addingTimeInterval(wait)
    }

    private func apply(_ list: [Repository]) {
        guard list != items else { return }
        items = list
        log.info("GitHub: \(list.count) repositories")
        onChange?()
    }

    /// Repositories whose name has every word of `query` (lowercased), best first, without those in `listed` (`URLKey.full`).
    func matches(_ query: String, limit: Int, except listed: Set<String>) -> [(repo: Repository, score: Int)] {
        let withOwner = query.contains("/")
        var hits: [(index: Int, score: Int)] = []
        for (i, repo) in items.enumerated() {
            // No letters-in-order matches: with this many names nearly every web search would find one.
            guard var score = SearchModel.score(query, title: withOwner ? repo.fullText : repo.nameText, url: repo.fullText, loose: false),
                  !listed.contains(repo.key) else { continue }
            // A bookmark that matches as well was put there on purpose, so it wins unless this is the exact name.
            if query != repo.nameText, query != repo.fullText { score -= 10 }
            hits.append((i, score))
        }
        hits.sort { ($0.score, $1.index) > ($1.score, $0.index) }
        return hits.prefix(limit).map { (items[$0.index], $0.score) }
    }

    #if DEBUG
    func injectForSnapshot(_ list: [Repository]) {
        staleAt = .distantFuture
        apply(list)
    }
    #endif
}

extension GitHub {
    /// Up to 1,000, the last pushed to first. Costs 1 point per 100.
    static func repositories(token: String) async throws -> [Repository] {
        var found: [Repository] = []
        var cursor: String?
        for _ in 0..<10 {
            let page = try parseRepositories(await send(repositoryQuery, variables: cursor.map { ["after": $0] } ?? [:], token: token))
            found += page.repos
            cursor = page.next
            if cursor == nil { break }
        }
        // A push while loading can move a repository to the next page, too.
        var seen = Set<String>()
        return found.filter { seen.insert($0.fullName).inserted }
    }

    private static let repositoryQuery = """
    query($after: String) {
      viewer {
        repositories(first: 100, after: $after, orderBy: {field: PUSHED_AT, direction: DESC},
                     affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER], ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER]) {
          nodes { nameWithOwner description url }
          pageInfo { hasNextPage endCursor }
        }
      }
    }
    """

    private struct RepositoryResponse: Decodable {
        struct Payload: Decodable { let viewer: Viewer }
        struct Viewer: Decodable { let repositories: Page }
        struct Page: Decodable { let nodes: [Node?], pageInfo: PageInfo }
        struct Node: Decodable { let nameWithOwner: String, description: String?, url: String }
        struct PageInfo: Decodable { let hasNextPage: Bool, endCursor: String? }
        let data: Payload?
    }

    private static func parseRepositories(_ data: Data) throws -> (repos: [Repository], next: String?) {
        guard let page = try JSONDecoder().decode(RepositoryResponse.self, from: data).data?.viewer.repositories else {
            throw Failure.refused(status: 200, retryAfter: nil)
        }
        let repos = page.nodes.compactMap { $0 }.compactMap { Repository(fullName: $0.nameWithOwner, about: $0.description, url: $0.url) }
        return (repos, page.pageInfo.hasNextPage ? page.pageInfo.endCursor : nil)
    }
}
