import Foundation
import Observation

/// An open pull request, shown as a row in the sidebar's Pull Requests folder.
struct PullRequest: Equatable, Sendable {
    /// The one thing to know about it right now, most urgent first.
    enum Status: Sendable, CaseIterable {
        case reviewRequested, checksFailed, changesRequested, draft, checksRunning, approved, checksPassed, open
    }

    /// Also its bookmark id, so Safari tabs are matched to it like to any bookmark.
    let id: String
    let title: String
    let url: String
    /// Repository name without the owner.
    let repo: String
    let number: Int
    let isDraft: Bool
    let status: Status

    var bookmark: Bookmark { Bookmark(id: id, title: title, urlString: url, children: []) }
}

/// The user's open pull requests and the ones waiting for their review.
/// GitHub is only asked while they can be seen, and nothing is stored on disk.
@MainActor
@Observable
final class PullRequests {
    enum State { case loading, ready, noCLI, signedOut, offline }

    /// Id of the sidebar folder that shows them.
    nonisolated static let folderID = "hop.github.pulls"
    nonisolated static let webURL = URL(string: "https://github.com/pulls")!

    private(set) var state = State.loading
    private(set) var byID: [String: PullRequest] = [:]
    /// GitHub user name, once known.
    private(set) var login: String?

    /// Called with the whole list whenever something in it changed.
    @ObservationIgnored var onChange: (([PullRequest]) -> Void)?
    /// True while the sidebar is on screen and has the folder.
    @ObservationIgnored var isVisible = false { didSet { if isVisible != oldValue { schedule() } } }
    @ObservationIgnored var safariInFront = false { didSet { if safariInFront != oldValue { schedule() } } }

    @ObservationIgnored private var items: [PullRequest] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private(set) var isLoading = false
    @ObservationIgnored private var lastLoad = Date.distantPast
    /// Wait after a failed try, instead of the usual time.
    @ObservationIgnored private var retryIn: TimeInterval?

    /// Every minute while Safari is in front, every 5 minutes otherwise. Catches up at once when it's overdue.
    private func schedule() {
        timer?.invalidate()
        guard isVisible, !isLoading else { return }
        let wait = lastLoad.addingTimeInterval(retryIn ?? (safariInFront ? 60 : 300)).timeIntervalSinceNow
        guard wait > 0 else { return refresh() }
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = wait / 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        timer?.invalidate()
        Task {
            await load()
            isLoading = false
            lastLoad = Date()
            schedule()
        }
    }

    private func load() async {
        retryIn = nil
        do {
            let answer = try await GitHubLogin.shared.use { try await GitHub.pullRequests(token: $0) }
            login = answer.login
            apply(.ready, answer.pulls)
        } catch GitHub.Failure.noCLI {
            apply(.noCLI, [])
        } catch GitHub.Failure.signedOut {
            apply(.signedOut, [])
        } catch {
            // Keep showing the last list; it's still the best guess.
            if state != .ready { state = .offline }
            if case GitHub.Failure.refused(_, let wait) = error { retryIn = max(300, wait ?? 0) } else { retryIn = 30 }
            log.error("GitHub: \(String(describing: error), privacy: .public)")
        }
    }

    private func apply(_ newState: State, _ list: [PullRequest]) {
        if state != newState { state = newState }
        guard list != items else { return }
        items = list
        byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        log.info("GitHub: \(list.count) pull requests")
        onChange?(list)
    }

    #if DEBUG
    func injectForSnapshot(_ list: [PullRequest], state: State = .ready) { apply(state, list) }
    #endif
}

/// Keeps the login of `gh` in memory between requests.
@MainActor
final class GitHubLogin {
    static let shared = GitHubLogin()
    private var token: String?

    /// Asks gh again next time (the user may have switched accounts).
    func forget() { token = nil }

    /// Runs `request` with the token, and once more with a new one if GitHub no longer accepts it.
    func use<T: Sendable>(_ request: @Sendable (String) async throws -> T) async throws -> T {
        if let token {
            do { return try await request(token) } catch GitHub.Failure.signedOut {
                // The token was replaced or has expired: gh has the current one.
                if self.token == token { self.token = nil }
            }
        }
        let fresh = try await GitHub.cliToken()
        let answer = try await request(fresh)
        token = fresh
        return answer
    }
}

/// Reads from GitHub with the login of its `gh` command line tool. Hop never changes anything there.
enum GitHub {
    enum Failure: Error {
        case noCLI, signedOut
        /// GitHub answered, but not with the list (too many requests, an outage…).
        case refused(status: Int, retryAfter: TimeInterval?)
    }

    struct Answer: Sendable {
        let login: String
        let pulls: [PullRequest]
    }

    /// Costs 1 of the 5,000 points GitHub allows per hour. Shows the newest 50 of each kind.
    private static let query = """
    {
      viewer { login }
      review: search(query: "is:open is:pr review-requested:@me archived:false sort:created-desc", type: ISSUE, first: 50) { nodes { ...pull } }
      mine: search(query: "is:open is:pr author:@me archived:false sort:created-desc", type: ISSUE, first: 50) { nodes { ...pull } }
    }
    fragment pull on PullRequest {
      number title url isDraft reviewDecision
      repository { name nameWithOwner }
      latestOpinionatedReviews(first: 10) { nodes { state } }
      statusCheckRollup { state }
    }
    """

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    static func pullRequests(token: String) async throws -> Answer {
        try parse(await send(query, token: token))
    }

    /// Runs a GraphQL query and returns GitHub's answer.
    static func send(_ query: String, variables: [String: String] = [:], token: String) async throws -> Data {
        struct Body: Encodable { let query: String, variables: [String: String] }
        var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("macOS app", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(Body(query: query, variables: variables))
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        switch http?.statusCode ?? 0 {
        case 200: return data
        case 401: throw Failure.signedOut
        case let code: throw Failure.refused(status: code, retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        }
    }

    private struct Response: Decodable {
        struct Payload: Decodable { let viewer: Viewer; let review: Found; let mine: Found }
        struct Viewer: Decodable { let login: String }
        struct Found: Decodable { let nodes: [Node?] }
        struct Node: Decodable {
            let number: Int, title: String, url: String, isDraft: Bool, reviewDecision: String?
            let repository: Repository
            let latestOpinionatedReviews: Reviews?
            let statusCheckRollup: State?
        }
        struct Repository: Decodable { let name: String, nameWithOwner: String }
        struct Reviews: Decodable { let nodes: [State?]? }
        struct State: Decodable { let state: String }
        let data: Payload?
    }

    static func parse(_ data: Data) throws -> Answer {
        guard let found = try JSONDecoder().decode(Response.self, from: data).data else { throw Failure.refused(status: 200, retryAfter: nil) }
        func pulls(_ list: Response.Found, reviewing: Bool) -> [PullRequest] {
            list.nodes.compactMap { $0 }.map { n in
                PullRequest(id: "github:\(n.repository.nameWithOwner)#\(n.number)", title: n.title, url: n.url, repo: n.repository.name,
                            number: n.number, isDraft: n.isDraft, status: reviewing ? .reviewRequested : status(of: n))
            }
        }
        let mine = pulls(found.mine, reviewing: false)
        // A review asked of a team the user is in can include their own pull requests.
        let own = Set(mine.map(\.id))
        return Answer(login: found.viewer.login, pulls: pulls(found.review, reviewing: true).filter { !own.contains($0.id) } + mine)
    }

    private static func status(of n: Response.Node) -> PullRequest.Status {
        let checks = n.statusCheckRollup?.state
        // Without required reviews GitHub makes no decision, so go by the reviews themselves.
        let reviews = n.latestOpinionatedReviews?.nodes?.compactMap { $0?.state } ?? []
        let review = n.reviewDecision ?? ["CHANGES_REQUESTED", "APPROVED"].first(where: reviews.contains)
        if checks == "FAILURE" || checks == "ERROR" { return .checksFailed }
        if review == "CHANGES_REQUESTED" { return .changesRequested }
        if n.isDraft { return .draft }
        if checks == "PENDING" || checks == "EXPECTED" { return .checksRunning }
        if review == "APPROVED" { return .approved }
        return checks == "SUCCESS" ? .checksPassed : .open
    }

    /// The token `gh` is signed in with. Hop only keeps it in memory.
    static func cliToken() async throws -> String {
        // Apps don't get the shell's PATH, so look where Homebrew, MacPorts and the installer put it.
        let places = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh", NSHomeDirectory() + "/.local/bin/gh"]
        guard let path = places.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw Failure.noCLI }
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let gh = Process(), output = Pipe()
                gh.executableURL = URL(fileURLWithPath: path)
                gh.arguments = ["auth", "token", "--hostname", "github.com"]
                gh.standardInput = FileHandle.nullDevice
                gh.standardOutput = output
                gh.standardError = FileHandle.nullDevice
                do { try gh.run() } catch { return done.resume(throwing: error) }
                // Don't wait forever, e.g. for a locked keychain.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) { if gh.isRunning { gh.terminate() } }
                let token = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                gh.waitUntilExit()
                if gh.terminationStatus == 0, !token.isEmpty { done.resume(returning: token) } else { done.resume(throwing: Failure.signedOut) }
            }
        }
    }
}
