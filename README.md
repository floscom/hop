<p align="center">
  <img src="Hop/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="Hop app icon">
</p>

<h1 align="center">Hop</h1>

<p align="center">An Arc-style sidebar for Safari on macOS.<br>Your Safari bookmarks and open tabs in one column, with a Spotlight-style search on ⌘T.</p>

![Hop's sidebar and its ⌘T search on a macOS desktop](docs/screenshots/hero.jpg)

Hop is for people who liked Arc's sidebar but want to browse in Safari, so bookmarks and tabs keep syncing to their iPhone. It's a native Swift app (AppKit and SwiftUI) whose only dependency is [Sparkle](https://sparkle-project.org) for updates. It runs in the menu bar and floats at the left edge of your screen.

<p align="center">
  <img src="docs/screenshots/sidebar-light.jpg" height="640" alt="The sidebar in light mode">
  <img src="docs/screenshots/sidebar-dark.jpg" height="640" alt="The sidebar in dark mode">
  <img src="docs/screenshots/pull-requests.jpg" height="640" alt="The Pull Requests folder with the state of each pull request">
</p>

<sub>All screenshots show made-up sample data.</sub>

## Features

### Sidebar

- **Tiles on top.** Right-click a bookmark and choose **Show on Top**, or drag a bookmark, tab or link up there. Drag tiles to reorder them, or drag one into the list to take it off the top. Until your first change in Hop, the tiles are the first 4 bookmarks in Safari's Favorites.
- **Bookmarks above the line, open tabs below.** Folders remember whether they're open. A tab that belongs to a bookmark shows on that bookmark, not in the tab list.
- **Clicking a bookmark works like Arc.** Hop switches to the bookmark's tab if there is one, and otherwise opens a new one. ⌘-click always opens a new tab. If you've browsed away, a button takes you back to the bookmarked page.
- **Clear** closes the front window's tabs that don't belong to a bookmark.
- **Spaces.** Your top-level bookmark folders become spaces in the bottom bar. Start a folder name with an emoji (`✈️ Travel`) to give the space that icon. Swipe with two fingers to move between spaces.
- **Split View.** Shift-click 2–4 bookmarks or tabs, then click **Split View**. Safari windows open side by side next to the sidebar.
- **Pinned or auto-hide.** Pinned moves Safari windows to start right of the sidebar. Auto-hide slides the sidebar away until you rest the pointer on the left screen edge, where a small handle marks the spot.

### Search (⌘T)

Press ⌘T while Safari is in front.

- Searches open tabs, all bookmarks and Safari's history. You can also type an address or a web search.
- **Your GitHub repositories** open straight from the search: type a name, or `owner/name` (see [GitHub](#github)).
- **Google suggestions** complete your search as you type. Your search engine can be Google, DuckDuckGo, Bing, Ecosia, Kagi, Startpage or Brave.
- ↩ opens a tab, bookmark, repository or address if one fits, and searches the web otherwise. It never opens an old history page unless you select it.
- Tab or ↩ on a folder browses into it.
- Click the address at the top of the sidebar to edit the current tab's URL.

History and suggestions can each be turned off in Settings.

### GitHub

Your open pull requests, and the ones waiting for your review, in a folder that fills itself. Each one shows its repository, number and state: review requested, checks failed, changes requested, draft, checks running, approved or checks passed. Clicking one works like a bookmark, and ⌘T finds them too.

⌘T also finds your repositories: your own, the ones shared with you and those of your organizations. Turn both off in Settings, or by deleting the folder.

This needs the GitHub command line tool, signed in:

```sh
brew install gh
gh auth login
```

### Bookmarks

Hop reads your bookmarks from Safari and reloads them when they change, so what iCloud syncs from your iPhone shows up in the sidebar. A bookmark Safari saved without a name gets its page title once you've opened it.

You can add, rename, move and delete bookmarks in Hop, by right-click and drag and drop, or in the bookmark editor (gear menu → **Edit Bookmarks…**) with search, multi-select, undo and a list of deleted items. **These edits don't change Safari's bookmarks** (see [Limits](#limits)).

<p align="center">
  <img src="docs/screenshots/bookmark-editor.jpg" width="700" alt="The bookmark editor window">
</p>

### Sync between Macs

Turn on **Settings → iCloud → Sync with iCloud Drive** on each Mac to share your settings and the bookmark changes made in Hop. They go into `Hop/Settings.json` in your iCloud Drive. When two Macs change the same thing, the later change wins. Which space is showing, which folders are open and **Open Hop at login** stay per Mac. With **Show open tabs on my other Macs**, each Mac also gets a list of the others' open tabs below its own; click one to open it. Only addresses that are also in Safari's history are shared, which leaves out private windows. Folders and bookmarks that Safari numbers differently on each Mac are matched by name and place.

A Mac that joins takes over the shared settings and adds its own bookmark changes. After another Mac's changes arrive, earlier edits can't be undone.

### Looks like macOS

Liquid Glass on macOS 26 (the system sidebar material before that), system fonts, SF Symbols, your accent color, and light and dark mode.

## Shortcuts

| Key | Action |
|---|---|
| ⌘T | Open search |
| ⌥⌘S | Switch between pinned and auto-hide |
| ↩ | Open the selected result |
| ⌘↩ | Open it in a new tab |
| ⇥ | Browse into a folder, or put a suggestion in the field |
| ⌫ on an empty field | Go up a folder |
| ⌘-click a bookmark | Open it in a new tab |
| ⇧-click | Select for Split View |

⌘T and ⌥⌘S belong to Hop only while Safari (or Hop) is in front. Every other app keeps its own.

## Install

Hop needs macOS 15 or later, on Apple silicon or Intel.

**With Homebrew:**

```sh
brew install floscom/tap/hop
```

Use the full name. Plain `brew install hop` installs a different app, [HOP](https://golbin.github.io/hop/), an editor for HWP documents. By default macOS treats `HOP.app` and `Hop.app` as the same name, so the two can't both be in Applications.

**Or by hand:** download `Hop-x.y.z.zip` from the [latest release](https://github.com/floscom/hop/releases/latest), unzip it and move **Hop.app** to Applications.

### First launch

Hop isn't notarized by Apple yet, so macOS blocks it once, however you installed it:

1. Open Hop and click **Done** on *“Hop” Not Opened*.
2. Go to **System Settings → Privacy & Security**, scroll down to *“Hop” was blocked…* and click **Open Anyway**.
3. Confirm with your password or Touch ID, then click **Open**.

Or remove the download flag in Terminal: `xattr -dr com.apple.quarantine /Applications/Hop.app`

### Updates

Hop updates itself. It checks GitHub once a day and shows **Update Available…** in its menu bar menu; **Check for Updates…** is there and in Settings. Updates are signed and don't ask you to approve the app again.

### Permissions

| Permission | Why | Where to grant it |
|---|---|---|
| Full Disk Access | macOS protects Safari's bookmark and history files | System Settings → Privacy & Security → Full Disk Access → Hop |
| Automation → Safari | To read, switch, open and close tabs | The prompt on first launch, or Privacy & Security → Automation |

## Privacy

- **Bookmarks and history** are read on your Mac and stay there. Hop never writes to Safari's files.
- **Suggestions:** what you type in the search goes to Google after a short pause, without cookies. Addresses and searches inside a folder aren't sent. You can turn this off.
- **GitHub:** Hop asks `gh` for its login, keeps it in memory only and sends it to nobody but GitHub. It only reads, and doesn't store your pull requests or repositories on disk.
- **iCloud sync:** off by default. When on, the file in your iCloud Drive holds your settings and the titles and addresses you added or changed in Hop, plus the names of folders and addresses of bookmarks those changes refer to. With tab sharing on, each Mac's open tabs are there too.
- **Updates:** once a day Hop fetches the list of releases from GitHub to see whether there's a newer version.
- **Favicons** are loaded from each site itself, never through an icon service, and cached in `~/Library/Caches/dev.hop.Hop/Favicons`.

## Limits

- **Bookmark edits stay in Hop.** Safari syncs bookmarks through iCloud, and a change made by another app would never get there, so bookmarks could duplicate or vanish on your other devices. Hop keeps your edits in `~/Library/Application Support/Hop/BookmarkEdits.json` and layers them on top of Safari's bookmarks. Safari and your iPhone keep Safari's version; other Macs get your edits through [Sync between Macs](#sync-between-macs). **Settings → Bookmarks → Reset** undoes all Hop edits.
- **Split View** uses separate Safari windows, because Safari has no split view inside one window.
- **Tab groups:** Safari only exposes the tabs of each window's current tab group.

## How it works

Safari has no bookmarks API for extensions, so Hop reads `~/Library/Safari/Bookmarks.plist`. Tabs go through Safari's scripting interface: Hop builds the Apple Events itself on a background queue, so the UI never waits on Safari.

- **Polling only when needed:** every 0.8 s while Safari is in front, every 2.5 s otherwise, and never while the sidebar is hidden. At idle Hop uses about 0% CPU and under 100 MB of memory.
- **Tab identity:** Safari doesn't give tabs stable IDs, so Hop lines up each snapshot with the previous one by URL. That's how a bookmark keeps its tab after you browse away inside it.
- **Learned redirects:** Hop learns where a bookmark lands after a redirect (`gmail.com` → `mail.google.com/mail`), so an open tab is reused instead of opening a duplicate.
- **History:** the latest 5,000 pages from Safari's `History.db`, read-only, when you open the search and the file has changed.
- **Pull requests:** fetched every minute while Safari is in front, every 5 minutes otherwise, and never while the sidebar is hidden.
- **Repositories:** up to 1,000, the last pushed to first. Loaded when Hop starts, and again when you open the search and the list is more than 5 minutes old.

## Development

Building needs Xcode 26 or later.

```sh
make install   # release build → /Applications/Hop.app, then starts it
make run       # debug build and start
make logs      # live log
make clean     # remove build/
```

`make install` signs with the certificate named in `signing.env` (`CODESIGN_IDENTITY="Apple Development: …"`), else with the first one in your Keychain, else ad hoc. With ad hoc, macOS asks for the permissions again after every rebuild. `make run` and Xcode sign with the team set in the project, so choose your own under **Signing & Capabilities**.

`make release VERSION=1.1.0` publishes a release: it builds, signs, uploads to GitHub with the update feed and points the Homebrew cask at it (see [release.sh](release.sh)). Installed copies pick it up within a day.

```
Hop/App      entry point, AppDelegate (menu bar, hot keys), AppModel, debug helpers
Hop/Core     preferences, updates, URL matching, favicons, Carbon hot keys, search ranking, Google suggestions, bookmark edits layer, GitHub pull requests and repositories
Hop/Safari   Bookmarks.plist parser + watcher + edit store, history reader, Apple Event toolkit, Safari bridge, tab tracker
Hop/UI       sidebar panel and views (space pager, drag and drop), edge indicator, ⌘T search panel, bookmark editor, settings
```

Debug builds also accept `HOP_SNAPSHOT=<dir>`, which renders the UI with sample data to PNGs (add `HOP_PROBE=github` to read your real pull requests and repositories), and a `dev.hop.debug` distributed notification for scripted testing (see `Hop/App/DebugCommands.swift`).

## License

[MIT](LICENSE)
