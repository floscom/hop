import AppKit
import Observation

/// One favicon slot per host. Views observe only their own slot, so a loaded icon redraws one row.
@MainActor
@Observable
final class FaviconSlot {
    var image: NSImage?
    /// Mostly-black icon (e.g. GitHub) that needs a light backing in dark mode.
    var isDark = false
}

/// Loads site icons straight from each site (never via a third-party icon service),
/// caches them on disk and in memory.
@MainActor
final class Favicons {
    static let shared = Favicons()

    private var slots: [String: FaviconSlot] = [:]
    private let loader = FaviconLoader()

    func slot(for urlString: String?) -> FaviconSlot? {
        guard let urlString, let comps = URLComponents(string: urlString),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(), !host.isEmpty else { return nil }
        let key = comps.port.map { "\(host):\($0)" } ?? host
        if let s = slots[key] { return s }
        let slot = FaviconSlot()
        slots[key] = slot
        let loader = loader
        Task.detached(priority: .utility) {
            if let (image, dark) = await loader.load(host: key, scheme: scheme) {
                await MainActor.run { slot.isDark = dark; slot.image = image }
            }
        }
        return slot
    }
}

actor FaviconLoader {
    private let cacheDir: URL
    private let session: URLSession
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDir = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Hop").appendingPathComponent("Favicons")
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            "Accept-Language": Locale.preferredLanguages.first ?? "en",
        ]
        session = URLSession(configuration: config)
    }

    func load(host: String, scheme: String) async -> (NSImage, Bool)? {
        let safe = host.replacingOccurrences(of: ":", with: "_")
        let file = cacheDir.appendingPathComponent(safe + ".png")
        let miss = cacheDir.appendingPathComponent(safe + ".none")

        if let data = try? Data(contentsOf: file), let img = NSImage(data: data) { return (img, Self.isDark(data)) }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: miss.path),
           let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < 3 * 86400 {
            return nil
        }

        await acquire()
        defer { release() }

        guard let image = await fetch(host: host, scheme: scheme), let png = Self.normalized(image) else {
            FileManager.default.createFile(atPath: miss.path, contents: Data())
            return nil
        }
        try? png.write(to: file, options: .atomic)
        try? FileManager.default.removeItem(at: miss)
        return NSImage(data: png).map { ($0, Self.isDark(png)) }
    }

    private func acquire() async {
        if running < 6 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }

    private func fetch(host: String, scheme: String) async -> NSImage? {
        guard let home = URL(string: "\(scheme)://\(host)/") else { return nil }
        var base = home
        var candidates: [(URL, Int)] = []

        if let (data, response) = try? await session.data(from: home) {
            base = response.url ?? home
            let html = String(decoding: data.prefix(400_000), as: UTF8.self)
            candidates = Self.iconLinks(in: html, base: base)
        }
        // Prefer a crisp icon around 32–192px.
        candidates.sort { abs($0.1 - 64) < abs($1.1 - 64) }
        if let ico = URL(string: "/favicon.ico", relativeTo: base)?.absoluteURL { candidates.append((ico, 16)) }
        if base.host != home.host, let ico = URL(string: "/favicon.ico", relativeTo: home)?.absoluteURL { candidates.append((ico, 16)) }

        for (url, _) in candidates.prefix(4) {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let img = NSImage(data: data), img.isValid, img.size.width >= 8 else { continue }
            return img
        }
        return nil
    }

    static func iconLinks(in html: String, base: URL) -> [(URL, Int)] {
        let head = html.range(of: "</head>", options: .caseInsensitive).map { String(html[..<$0.lowerBound]) } ?? html
        var out: [(URL, Int)] = []
        let linkRegex = try! NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
        let ns = head as NSString
        for m in linkRegex.matches(in: head, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            guard let rel = attr("rel", in: tag)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
                  let href = attr("href", in: tag), let url = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
            var size = rel.contains("apple-touch") ? 180 : 32
            if let sizes = attr("sizes", in: tag), let n = Int(sizes.lowercased().split(separator: "x").first ?? "") { size = n }
            if href.lowercased().hasSuffix(".svg") { size = 64 }
            out.append((url, size))
        }
        return out
    }

    private static func attr(_ name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for i in 1...3 {
            if let r = Range(m.range(at: i), in: tag) {
                return String(tag[r]).replacingOccurrences(of: "&amp;", with: "&")
            }
        }
        return nil
    }

    /// True when the visible pixels are nearly black, so the icon would vanish on a dark background.
    private static func isDark(_ png: Data) -> Bool {
        guard let rep = NSBitmapImageRep(data: png), let px = rep.bitmapData, rep.bitsPerPixel == 32 else { return false }
        var lum = 0.0, count = 0.0
        let n = rep.pixelsWide * rep.pixelsHigh
        let alphaFirst = rep.bitmapFormat.contains(.alphaFirst)
        let premultiplied = !rep.bitmapFormat.contains(.alphaNonpremultiplied)
        let (ai, ri) = alphaFirst ? (0, 1) : (3, 0)
        for i in 0..<n {
            let a = Double(px[i * 4 + ai]) / 255
            guard a > 0.5 else { continue }
            let d = premultiplied ? a : 1
            let r = Double(px[i * 4 + ri]) / 255 / d, g = Double(px[i * 4 + ri + 1]) / 255 / d, b = Double(px[i * 4 + ri + 2]) / 255 / d
            lum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            count += 1
        }
        guard count > Double(n) * 0.08 else { return false }
        return lum / count < 0.22
    }

    /// Renders to a 64×64 PNG so every icon is cheap to draw later.
    private static func normalized(_ image: NSImage) -> Data? {
        let side = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
