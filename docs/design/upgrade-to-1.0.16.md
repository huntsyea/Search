# Search 1.0.16 upgrade review

**Local integration branch `codex/upgrade-1.0.16` · 21 November 2026**

Your fork started with Search 1.0.5, a native Mac browser with Spaces, pinned tabs, two-page Split View, and Chrome extension support. You also have fork-specific features, including a saved agent chat. **Upstream** means the original Search project. Between 1.0.5 and the published 1.0.16, it shipped eleven releases. The biggest changes are how you organize work, what you can do beside a page, and how you carry that work to another device. The walkthrough covers those shipped releases. Later work on upstream’s main branch has its own release cycle. [Upstream release notes](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/NOTES.md)

## What changes in the browser

**Open the browser.** Settings, History, Bookmarks, Downloads, and Passwords now open as tabs. You can search Settings and keep it open while browsing. On a fresh install, tabs start down the left and a link from another app opens in a small window. An existing install keeps its tab placement and link-opening preference. Appearance choices include an always-visible address bar, an icons-only column, Space colours and gradients, higher-contrast titles, and a glass window. These are individual choices. [Settings and defaults in the changelog](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/CHANGELOG.md)

**Separate work from personal browsing.** A *Profile* owns its sign-ins, Spaces, history, and bookmarks. A *Space* organizes tabs and pins within that profile and can have its own sign-ins. Your old setup becomes Personal. For example, you can create a Work profile, put a client’s sites in a Space, and have links to that client open there from Mail. You can switch profiles in one window or use separate windows. Extensions, downloads, and the Mac’s saved passwords are shared across profiles. [Profiles](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/Sources/Search/Profiles.swift)

**Work with pages.** Split View grows from two pages to four. Pins can go in folders, and live folders fill from feeds. The address field can run browser commands or open from another app with a shortcut. Closing and reopening a tab restores its Back history and scroll position. You can let idle tabs sleep sooner, keep selected sites awake, or enable automatic closing and find those tabs later in Archived Tabs. Sleep releases the live page while leaving its tab in place. [Release notes](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/NOTES.md)

**Use the space beside a page.** The side panel can hold an extension’s interface, Downloads, or a second website. For example, you can keep a reference page beside a form. Upstream also supplies shortcuts to Claude, ChatGPT, Gemini, and Perplexity. Those open the providers’ websites. A separate developer setting lets an external coding agent such as Codex request permission to browse in tabs it owns. Your fork supplies the native conversation UI, saved chats, and agent picker. Upstream has experimental page-summary and Q&A code with its release flag disabled. [Side panel](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/Sources/Search/SidePanel.swift) · [Agent control](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/Sources/Search/AgentControl.swift) · [AI release flag](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/Sources/Search/AI.swift)

**Read, save, and sign in.** Search adds on-device page translation, selected-area and whole-page capture, web archives, full-page PDF export, and custom CSS per site. Apple Passwords can offer accounts and verification codes. Contacts can offer your own address when enabled. The site card puts camera, microphone, location, and notification permissions in one place. You can choose where an extension runs, use an HTTP or SOCKS5 proxy, and copy a link with tracking parameters removed. Blocking and compatibility fixes cover YouTube ads, password managers, extension popups, video, PDFs, and common web apps. Some Apple integrations depend on the macOS version. [Full changelog](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/CHANGELOG.md)

**Continue on another device.** Folder sync shares Spaces, pins, bookmarks, and selected settings across Macs through a folder you choose. iCloud sync also shares eligible open tabs and works with the iPhone beta. It serves the Personal profile and requires a suitably provisioned build. History, passwords, and cookies stay outside these sync payloads. You choose one sync method, and both start off. Handoff is a separate option for opening the page in front on another Apple device. [Folder sync](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/Sources/Search/Sync.swift) · [iCloud sync](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/Sources/Search/ICloudSync.swift)

**What improves even if you leave the new features off.** History loads away from the window’s main thread. Shield reuses its compiled block list. Tab switching and waking sleeping pages start drawing sooner. Upstream also worked on memory held by site icons and extension rules. Day-to-day fixes include sideways scrolling in Google Sheets, PDFs that stopped zooming, Teams’ Shared tab, stale pages after clearing cache, and windows that Swish could not move. These are upstream release changes. The integrated fork still needs its own performance and compatibility checks. [Release changelog](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/CHANGELOG.md)

### What each release added

| Release | Main changes in that release |
|---|---|
| 1.0.6 | Extension side panels, blocked-popup controls, optional search-engine suggestions, sleep timing and automatic tab closing, pins shared across Spaces, PDF export, and darkening light websites. |
| 1.0.7 | Profiles, browser tools as tabs, searchable Settings, websites in the side panel, local translation, Apple Passwords, and YouTube ad blocking. Several formerly optional commands became available by default. |
| 1.0.8 | Save a page as a web archive, open a link in Split View, close tabs below the current tab, and find bookmarks from the address field. Added an MCP interface to the developer test browser controls. |
| 1.0.9 | Switch profiles in one window, use Downloads as a floating card or side panel, and get address suggestions that tolerate typos. Improved extension sign-in and page crash recovery. |
| 1.0.10 | Per-site permissions, verification-code autofill, a second search engine on Shift-Return, translation language selection, and better restoration of closed tabs. |
| 1.0.11 | Route links into Spaces, set a browser-wide proxy, import open tabs and groups from Chromium browsers, and handle large tab collections more efficiently. |
| 1.0.12 | Fill contact details from your own Contacts card, open a bookmark folder as tabs, and get drag-and-drop and extension loading fixes. |
| 1.0.13 | Four-page splits, folders for pins, shared-folder sync, page capture, address-field commands, Archived Tabs, a system-wide address shortcut, and new-install layout defaults. |
| 1.0.14 | Feed-backed live folders, custom CSS for a website, Space-coloured window frames, and more control over pins and full-screen layout. |
| 1.0.15 | Per-extension site access, permission-based external coding-agent control, optional shared tab lists across windows, Space gradients, webmail links, and more keyboard and pointer choices. |
| 1.0.16 | iCloud sync with open tabs and the iPhone beta, Handoff, always-visible address bar, glass appearance, dimmed sleeping tabs, group colours, and a Space chooser for incoming links. |

The table gives the main changes in each release. The tagged changelog lists the individual additions, default changes, compatibility fixes, and platform requirements. [Complete version-by-version record](https://github.com/driceroland/Search/blob/ca6128cf4f975a118abe4f4136346ec00f02b39f/CHANGELOG.md)

## How the fork fits the release

| Area | Decision in this build |
|---|---|
| Side panel | The upstream side panel now hosts the fork’s saved native chat, with its agent picker and suggestions. On first open it shows Chat if enabled, or an empty panel otherwise. This Page opens a site the user chooses. Downloads and extensions retain their own panels. |
| Website shortcuts | The four built-in ChatGPT, Claude, Gemini, and Perplexity website shortcuts are omitted. A regression test reads the actual macOS menus with native chat both enabled and disabled. It checks the list of allowed entries so a new upstream preset will fail the test. Run `python3 Tests/site_panel.py` against the rebuilt bundle at each upstream upgrade. [Menu test](../../Tests/site_panel.py) |
| Profiles and agents | Existing chats belong to Personal. Each profile owns its chats, agent session files, and remembered chat permissions. A running chat stays with its window. Transcripts stay on the Mac. The upstream external-agent connection keeps its separate opt-in, consent rules, and tab ownership. [Chat storage](../../Sources/Search/Chats.swift) · [External agents](../../Sources/Search/AgentControl.swift) |
| Tabs | Upstream owns the window’s tabs, groups, and two- to four-page splits. Sort Tabs uses those operations. Undo belongs to the window and restores the original order while preserving new tabs and groups. [Tab sorting](../../Sources/Search/TabSort.swift) |
| Extensions and memory | The fork’s worker watchdog uses upstream’s port recovery. Reloading an extension refreshes its scripts. Tab observers follow window ownership. Menu and hover callbacks release closed tabs. Clearing history invalidates outstanding favicon writes. [Extension workers](../../Sources/Search/ExtensionWorkers.swift) · [Favicon store](../../Sources/Search/Icons.swift) |
| History, sync, and updates | The tagged release supplies History behavior. Each Space with separate sign-ins starts its own history empty. Folder sync is opt-in. The local build keeps the iCloud provisioning check and the fork’s updater signature check. |

## Verification

The integration combines fork commit `7bb341c` and release commit `ca6128c`. The upstream change touched 618 files since the common ancestor. The merge had 19 conflicting paths. Testing used isolated profiles on Apple Silicon running macOS 26.5.2.

| Check | Result |
|---|---|
| Swift tests | 1,430 discovered across 187 suites. 1,411 passed, 14 skipped, and five failed in isolated runs. The skips cover opt-in performance benchmarks and the live authenticated agent. |
| Sidebar gestures | All five failures also reproduced on a separate checkout of the upstream tag using the one-line Swift compiler fix in `Fold.swift`. Two exercise pin dragging among rows. Three exercise the row editor, the rename field, and double-clicking an active pin. End-to-end mouse and keyboard behavior for these paths remains open. |
| 1.0.5 migration and rollback | A fixture made with the old browser retained both windows, both Spaces, a pin, a split, and its saved chat over two 1.0.16 launches. Reopening the old browser with its pre-upgrade backup restored the fixture. |
| Side panels | 25 website/menu checks and 63 extension-panel checks passed. |
| Profile and sync boundaries | 58 profile checks, five folder-sync checks, and ten checks of the unprovisioned iCloud path passed. |
| Extension workers | Four script-update checks passed. |
| Memory | All 26 checks for close, sleep, and last-window behavior passed. After each ten-tab close the tracked objects returned to the one remaining tab, and all ten page processes exited. |
| Comparative footprint | In two four-page debug workloads, both builds returned to zero page processes after closing the pages. The app process used 31.8 MiB at startup on 1.0.5 and 35.0 MiB on 1.0.16. After round two the figures were 57.0 and 61.7 MiB. These are observations from one comparison. |
| Local agent control | 105 checks passed, including consent, denial, Stop, and refusal to persist trust on an ad-hoc build. |
| Pin and group operations | 29 hidden-browser checks passed for moving, persisting, and sharing pins and groups. |
| Distribution | The local candidate is an ad-hoc Apple Silicon build. Developer ID signing, notarization, a provisioned iCloud/iPhone round trip, persistent keychain grants, and live authenticated AI providers require separate verification. |

## Using the candidate

For a first launch with real browsing data, quit Search and back up its Application Support data and preferences together. Keep the previous app bundle with that backup. Rolling back means restoring both the old app and that snapshot. Changes made after the snapshot are lost on rollback.
