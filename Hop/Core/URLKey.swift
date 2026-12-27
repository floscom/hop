import Foundation

/// A normalized form of a URL used to match tabs to bookmarks.
/// Ignores scheme, `www.`, trailing slashes and fragments.
struct URLKey: Hashable, Sendable {
    let host: String
    let path: String
    let query: String

    var full: String { query.isEmpty ? host + path : host + path + "?" + query }

    init?(_ string: String) {
        guard !string.isEmpty, let comps = URLComponents(string: string) else { return nil }
        let scheme = comps.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            guard var host = comps.host?.lowercased(), !host.isEmpty else { return nil }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            if let port = comps.port, port != 80, port != 443 { host += ":\(port)" }
            var path = comps.percentEncodedPath
            while path.hasSuffix("/") { path.removeLast() }
            self.host = host
            self.path = path
            self.query = comps.percentEncodedQuery ?? ""
        } else {
            // file:, about:, etc. – match on the whole string.
            self.host = scheme
            self.path = string
            self.query = ""
        }
    }

    /// Host + the first path segment, e.g. `mail.google.com/mail`. Used to learn where a bookmark lands after redirects.
    var landingPrefix: URLKey {
        let first = path.split(separator: "/", omittingEmptySubsequences: true).first.map { "/" + $0 } ?? ""
        return URLKey(host: host, path: first, query: "")
    }

    private init(host: String, path: String, query: String) {
        self.host = host
        self.path = path
        self.query = query
    }

    /// True when `other` lives under this key (same host, path starts at a segment boundary).
    func contains(_ other: URLKey) -> Bool {
        guard host == other.host else { return false }
        if path.isEmpty { return true }
        guard other.path.hasPrefix(path) else { return false }
        let rest = other.path.dropFirst(path.count)
        return rest.isEmpty || rest.hasPrefix("/")
    }

    var stored: String { host + "\u{1}" + path }

    init?(stored: String) {
        let parts = stored.components(separatedBy: "\u{1}")
        guard parts.count == 2 else { return nil }
        self.init(host: parts[0], path: parts[1], query: "")
    }
}

enum URLInput {
    /// Turns what the user typed into a URL if it looks like one ("github.com", "localhost:3000", "https://…").
    static func url(from raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }

        let lower = text.lowercased()
        for scheme in ["http://", "https://", "file://", "about:", "safari-", "x-apple"] where lower.hasPrefix(scheme) {
            return URL(string: text)
        }

        let hostPart = String(lower.split(separator: "/", maxSplits: 1).first ?? "")
        let hostOnly = String(hostPart.split(separator: ":").first ?? "")
        let isLocal = hostOnly == "localhost" || hostOnly.hasSuffix(".local") || hostOnly.hasSuffix(".test")
        let isIP = hostOnly.split(separator: ".").count == 4 && hostOnly.allSatisfy { $0.isNumber || $0 == "." }
        let labels = hostOnly.split(separator: ".")
        let tld = labels.last.map(String.init) ?? ""
        let isDomain = labels.count >= 2 && tld.count >= 2 && tld.allSatisfy(\.isLetter)
            && hostOnly.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }

        guard isLocal || isIP || isDomain else { return nil }
        let scheme = (isLocal || isIP) ? "http://" : "https://"
        return URL(string: scheme + text)
    }
}

extension String {
    /// Escaped for use as a value in a URL's query.
    var urlQueryValue: String {
        addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? self
    }

    /// Host without `www.` for display.
    var displayHost: String {
        guard let host = URLComponents(string: self)?.host else { return self }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
