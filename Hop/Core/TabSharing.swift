import Foundation
import Observation

struct SharedTab: Codable, Equatable, Sendable {
    let title: String
    let url: String
}

/// One Mac's open tabs, as it wrote them into iCloud Drive.
struct DeviceTabs: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var updated: Date
    var tabs: [SharedTab]
}

/// Shows each Mac's open Safari tabs on the others. Every Mac writes only its own file, so nothing can conflict,
/// and nothing opens or closes by itself. Part of iCloud sync, with its own switch.
///
/// Safari doesn't say which windows are private, so only addresses that are also in Safari's history are
/// shared: private browsing doesn't write any.
@MainActor
@Observable
final class TabSharing {
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            UserDefaults.standard.set(isOn, forKey: "shareTabs")
            if !isOn { stop() }
        }
    }
    /// The other Macs that have tabs open, by name.
    private(set) var others: [DeviceTabs] = []

    @ObservationIgnored private let sync: CloudSync
    @ObservationIgnored private let safari: SafariController
    @ObservationIgnored private let history = SafariHistory()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var published: [SharedTab]?
    @ObservationIgnored private var publishedAt = Date.distantPast
    @ObservationIgnored private let queue = DispatchQueue(label: "hop.tabsharing", qos: .utility)
    @ObservationIgnored private let drive = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")

    private var folder: URL { drive.appendingPathComponent("Hop/Tabs") }

    @ObservationIgnored private let deviceID: String = {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }()

    init(sync: CloudSync, safari: SafariController) {
        self.sync = sync
        self.safari = safari
        isOn = UserDefaults.standard.bool(forKey: "shareTabs")
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 2
    }

    private func tick() {
        guard isOn, sync.isOn, FileManager.default.fileExists(atPath: drive.path) else {
            if !others.isEmpty { others = [] }
            return
        }
        // History is only read again when Safari changed it.
        if ticks % 3 == 0 { history.refresh() }
        ticks += 1
        publish()
        receive()
    }

    private func publish() {
        // Without Safari there's nothing new to say, so the last tabs stay. Without history nothing is shared.
        guard safari.status == .ok, !history.pages.isEmpty else { return }
        var titles: [String: String] = [:]
        for page in history.pages { titles[page.key] = page.title }
        let tabs: [SharedTab] = safari.windows.flatMap(\.tabs).compactMap { tab in
            guard tab.url.hasPrefix("http"), let key = URLKey(tab.url)?.full, let title = titles[key] else { return nil }
            return SharedTab(title: tab.title.isEmpty ? title : tab.title, url: tab.url)
        }
        // Also written now and then without changes, which tells the other Macs this one is still around.
        guard tabs != published || Date().timeIntervalSince(publishedAt) > 3600 else { return }
        published = tabs
        publishedAt = Date()
        let mine = DeviceTabs(id: deviceID, name: Host.current().localizedName ?? "Mac", updated: publishedAt, tabs: tabs)
        let folder = folder
        queue.async {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(mine).write(to: folder.appendingPathComponent(mine.id + ".json"), options: .atomic)
            } catch {
                log.error("Sharing tabs failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func receive() {
        let folder = folder, own = deviceID
        queue.async { [weak self] in
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            // A Mac not heard from for two weeks drops out.
            let cutoff = Date().addingTimeInterval(-14 * 86400)
            let found = files.filter { $0.pathExtension == "json" }
                .compactMap { try? JSONDecoder().decode(DeviceTabs.self, from: Data(contentsOf: $0)) }
                .filter { $0.id != own && $0.updated > cutoff && !$0.tabs.isEmpty }
                .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isOn, self.others != found else { return }
                    self.others = found
                }
            }
        }
    }

    /// Takes this Mac's tabs out of iCloud Drive again.
    private func stop() {
        others = []
        published = nil
        history.clear()
        let file = folder.appendingPathComponent(deviceID + ".json")
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// Switching iCloud sync off takes the tabs out too.
    func syncChanged() {
        if !sync.isOn { stop() }
    }
}
