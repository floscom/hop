import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let model: AppModel

    init(model: AppModel) { self.model = model }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Hop Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(model: model))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    let model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var prefs = model.prefs
        @Bindable var sync = model.sync
        @Bindable var tabSharing = model.tabSharing
        Form {
            Section {
                Toggle("Sync with iCloud Drive", isOn: $sync.isOn)
                    .onChange(of: sync.isOn) { model.tabSharing.syncChanged() }
                if sync.isOn {
                    Toggle("Show open tabs on my other Macs", isOn: $tabSharing.isOn)
                    LabeledContent("Status") {
                        HStack {
                            status(sync.status == .synced)
                            Text(syncStatus)
                        }
                    }
                }
            } header: {
                Text("iCloud")
            } footer: {
                Text("Shares these settings and your bookmark changes made in Hop with your other Macs, in the Hop folder in iCloud Drive. Turn it on on each Mac. Open tabs are shared only if they're in Safari's history, so private windows stay private.")
                    .foregroundStyle(.secondary)
            }

            Section("Sidebar") {
                Picker("Mode", selection: $prefs.mode) {
                    ForEach(Preferences.SidebarMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Width") {
                    Slider(value: $prefs.width, in: 200...440)
                }
                Toggle("Move Safari windows next to the pinned sidebar", isOn: $prefs.makeRoom)
                Toggle("Show only while Safari is in front", isOn: $prefs.onlyWithSafari)
                Toggle("Mark the screen edge while the sidebar is hidden", isOn: $prefs.showEdgeIndicator)
                if #available(macOS 26.0, *) {
                    Toggle("Liquid Glass background", isOn: $prefs.useGlass)
                }
            }

            Section {
                if model.bookmarks.library.spaces.isEmpty {
                    Text("No bookmarks loaded yet.").foregroundStyle(.secondary)
                }
                ForEach(model.bookmarks.library.spaces) { space in
                    Toggle(isOn: Binding(
                        get: { !prefs.hiddenSpaces.contains(space.id) },
                        set: { on in if on { prefs.hiddenSpaces.remove(space.id) } else { prefs.hiddenSpaces.insert(space.id) } }
                    )) {
                        Label { Text(space.title) } icon: { SpaceIcon(space: space) }
                    }
                }
            } header: {
                Text("Spaces")
            } footer: {
                Text("Spaces are your top-level bookmark folders. Swipe left or right with two fingers on the sidebar to switch between them. Start a folder name with an emoji (e.g. “⚡️ Daily use”) to give it an icon. To keep a bookmark on top as a tile, right-click it and choose Show on Top, or drag it up there.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Bookmark editor") {
                    Button("Edit Bookmarks…") { model.actions.showEditor(nil, false) }
                }
                if !model.bookmarks.edits.isEmpty {
                    LabeledContent("Changes made in Hop") {
                        Button("Reset…") { confirmReset() }
                    }
                }
            } header: {
                Text("Bookmarks")
            } footer: {
                Text("Bookmarks you add, rename, move or delete in Hop don't change Safari's own bookmarks, so Safari and your iPhone keep Safari's version.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Search engine", selection: $prefs.searchEngine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0) }
                }
                Toggle("Show Google search suggestions", isOn: $prefs.showSuggestions)
                Toggle("Show pages from Safari's history", isOn: $prefs.showHistory)
                LabeledContent("Open search", value: "⌘T (in Safari)")
                LabeledContent("Hide / keep sidebar", value: "⌥⌘S (in Safari)")
            } header: {
                Text("Search")
            } footer: {
                Text("For suggestions, Hop sends what you type in the search to Google. Your history is only read on this Mac.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show my pull requests and repositories", isOn: Binding(
                    get: { model.bookmarks.library.liveFolderID != nil },
                    set: { on in if on { model.bookmarks.restoreLiveFolder() } else { model.bookmarks.delete([PullRequests.folderID]) } }
                ))
                if model.bookmarks.library.liveFolderID != nil {
                    LabeledContent("Account") {
                        HStack {
                            status(model.pulls.state == .ready)
                            Text(account)
                        }
                    }
                }
            } header: {
                Text("GitHub")
            } footer: {
                Text("Your open pull requests and the ones waiting for your review get a sidebar folder, and the ⌘T search finds your repositories. Hop uses the login of the GitHub command line tool (gh) and never changes anything on GitHub.")
                    .foregroundStyle(.secondary)
            }

            Section("Permissions") {
                LabeledContent("Safari bookmarks") {
                    HStack {
                        status(model.bookmarks.access == .ok)
                        Button("Full Disk Access…") { SystemSettings.openFullDiskAccess() }
                    }
                }
                LabeledContent("Safari tabs") {
                    HStack {
                        status(model.safari.status == .ok)
                        Button("Automation…") { SystemSettings.openAutomation() }
                    }
                }
            }

            Section {
                LabeledContent("Version \(Updater.version)") {
                    Button("Check for Updates…") { Updater.shared.checkForUpdates(nil) }
                        .disabled(!Updater.shared.canCheck)
                }
                Toggle("Open Hop at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 520)
    }

    private var syncStatus: String {
        switch model.sync.status {
        case .off, .waiting: "Syncing…"
        case .synced: "Up to date"
        case .noICloudDrive: "iCloud Drive is off"
        case .newerVersion: "Update Hop on this Mac"
        case .failed(let why): why
        }
    }

    private var account: String {
        switch model.pulls.state {
        case .ready: model.pulls.login ?? ""
        case .loading: "Checking…"
        case .offline: "Can’t reach GitHub"
        case .signedOut: "Not signed in"
        case .noCLI: "gh isn’t installed"
        }
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = "Reset all bookmark changes made in Hop?"
        alert.informativeText = "Bookmarks and folders created in Hop are removed, and renamed, moved or deleted Safari bookmarks go back to how they are in Safari. You can undo this in the bookmark editor."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { model.bookmarks.resetAllEdits() }
    }

    private func status(_ ok: Bool) -> some View {
        Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .foregroundStyle(ok ? .green : .orange)
    }
}
