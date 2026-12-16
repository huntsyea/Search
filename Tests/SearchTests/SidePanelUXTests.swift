import AppKit
import XCTest
@testable import Search

/// The Side Panel's door, in the sidebar's foot and the tab bar: when it is
/// there, what the foot counts for it, and what a click on it opens. On the
/// model only: no window is ever shown.
@MainActor
final class SidePanelUXTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    /// A window with a profile whose last panel site says nothing, so the
    /// door's first press has only the empty panel to show, and the switches
    /// as they were left once the test is over.
    private func staged() -> Browser {
        let browser = Browser(record: WindowRecord())
        let prefs = browser.prefs
        let key = "panel.site.\(browser.profileID)"
        let saved = (prefs.sitesInPanel, prefs.utilitySidebar, prefs.panelSite,
                     Store.settings.string(forKey: key))
        if browser.profileID == Profile.personalID { prefs.panelSite = "" }
        else { Store.settings.set("", forKey: key) }
        addTeardownBlock { @MainActor in
            prefs.sitesInPanel = saved.0
            prefs.utilitySidebar = saved.1
            prefs.panelSite = saved.2
            if let kept = saved.3 { Store.settings.set(kept, forKey: key) }
            else { Store.settings.removeObject(forKey: key) }
            browser.closeAll()
        }
        return browser
    }

    // MARK: - the door

    func testTheDoorShowsForWhatThePanelCanHold() {
        let prefs = staged().prefs
        for (sites, assistant) in [(false, false), (true, false), (false, true), (true, true)] {
            prefs.sitesInPanel = sites
            prefs.utilitySidebar = assistant
            XCTAssertEqual(SidePanelDoor.shows(prefs), sites || assistant,
                           "websites \(sites), Assistant \(assistant)")
        }
    }

    // MARK: - what the foot counts

    func testTheFootCountsTheDoorAndLeavesRoomForIt() {
        let browser = staged()
        let prefs = browser.prefs
        prefs.sitesInPanel = false
        prefs.utilitySidebar = false
        let hidden = SideFoot.doors(prefs, browser.gauge, hanging: false, spaces: 2, dot: true)
        let hiddenWidth = SideFoot.keptWidth(prefs, spaces: 2, dot: true)
        // The door is one more of the foot's, and the room it takes: a door
        // is 26 points with 2 after it, less the last one's 2 (keptWidth).
        prefs.sitesInPanel = true
        XCTAssertEqual(SideFoot.doors(prefs, browser.gauge, hanging: false, spaces: 2, dot: true), hidden + 1,
                       "a website in the panel shows the door")
        XCTAssertEqual(SideFoot.keptWidth(prefs, spaces: 2, dot: true), hiddenWidth + 26 + 2,
                       "and the lights' row keeps room for it")
        // The Assistant's alone shows it, as one more door and one more place.
        prefs.sitesInPanel = false
        prefs.utilitySidebar = true
        XCTAssertEqual(SideFoot.doors(prefs, browser.gauge, hanging: false, spaces: 2, dot: true), hidden + 1,
                       "the Assistant alone shows the door")
        XCTAssertEqual(SideFoot.keptWidth(prefs, spaces: 2, dot: true), hiddenWidth + 26 + 2)
        // Neither, and the foot is as it was before there was a door.
        prefs.utilitySidebar = false
        XCTAssertEqual(SideFoot.doors(prefs, browser.gauge, hanging: false, spaces: 2, dot: true), hidden)
        XCTAssertEqual(SideFoot.keptWidth(prefs, spaces: 2, dot: true), hiddenWidth)
    }

    // MARK: - what a click opens

    func testAFreshProfileOpensTheEmptyPanel() {
        let browser = staged()
        browser.prefs.sitesInPanel = true
        browser.prefs.utilitySidebar = false
        XCTAssertFalse(browser.sidePanelShown)
        browser.toggleSitePanel()
        XCTAssertTrue(browser.sidePanelShown)
        XCTAssertEqual(browser.sidePanel, .empty)
        XCTAssertNil(SidePanelPages.shared.web(in: browser), "nothing was made for it")
    }

    func testTheAssistantOpensWhenItIsOn() throws {
        let browser = staged()
        browser.prefs.sitesInPanel = true
        browser.prefs.utilitySidebar = true
        browser.toggleSitePanel()
        XCTAssertTrue(browser.sidePanelShown)
        XCTAssertEqual(browser.sidePanel, .chat)
        XCTAssertNotNil(try XCTUnwrap(browser.chat).browser, "the Assistant is this window's")
        XCTAssertNil(SidePanelPages.shared.web(in: browser))
    }

    func testAPressOnAnOpenPanelClosesIt() {
        let browser = staged()
        browser.prefs.sitesInPanel = true
        browser.prefs.utilitySidebar = false
        browser.toggleSitePanel()
        XCTAssertTrue(browser.sidePanelShown)
        browser.toggleSitePanel()
        XCTAssertFalse(browser.sidePanelShown)
        XCTAssertNil(browser.sidePanel)
    }

    func testNarrowFooterAccountsForSortTabsBesideSidePanel() {
        let browser = staged()
        let prefs = browser.prefs
        let saved = (prefs.usesSpaces, prefs.spaceButtons, prefs.hidesBookmarksDoor, prefs.sortsTabs,
                     prefs.sitesInPanel, prefs.utilitySidebar, prefs.spreadDoor, prefs.hidesProfileDoor)
        defer {
            (prefs.usesSpaces, prefs.spaceButtons, prefs.hidesBookmarksDoor, prefs.sortsTabs,
             prefs.sitesInPanel, prefs.utilitySidebar, prefs.spreadDoor, prefs.hidesProfileDoor) = saved
        }
        prefs.usesSpaces = true
        prefs.spaceButtons = true
        prefs.hidesBookmarksDoor = false
        prefs.sitesInPanel = true
        prefs.utilitySidebar = false
        prefs.spreadDoor = false
        prefs.hidesProfileDoor = true
        // 4 space buttons (88pt) + Bookmarks + Side Panel (56pt) - 2 = 142pt fits in 162 - 20 = 142pt.
        prefs.sortsTabs = false
        XCTAssertTrue(SideFoot.buttonsFit(prefs, browser.gauge, width: 162, spaces: 4, puzzle: false, showsSpaces: true))
        // Adding Sort Tabs needs 170pt > 142pt available, so footer must switch to space dot.
        prefs.sortsTabs = true
        XCTAssertFalse(SideFoot.buttonsFit(prefs, browser.gauge, width: 162, spaces: 4, puzzle: false, showsSpaces: true))
    }

    func testOpenAssistantSettingsClearsStaleSettingsSearchQuery() {
        let browser = staged()
        let tab = browser.show(InternalPage(.settings, "assistant"))
        browser.settingsQueries[tab.id] = "privacy"
        let before = browser.settingsClearQuery
        browser.openAssistantSettings()
        XCTAssertNil(browser.settingsQueries[tab.id], "explicit section link clears saved search")
        XCTAssertEqual(browser.settingsClearQuery, before + 1, "explicit section link signals live Settings view to clear query")
        XCTAssertEqual(browser.settingsPage, .chat)
    }

    func testReturningToSettingsTabPreservesSavedSearchQuery() {
        let browser = staged()
        let settingsTab = browser.show(InternalPage(.settings, "general"))
        browser.settingsQueries[settingsTab.id] = "sidebar"
        let before = browser.settingsClearQuery
        // Switch away to a normal tab and come back to Settings: search query must stay intact.
        let other = browser.newTab()
        XCTAssertEqual(browser.activeID, other.id)
        browser.select(settingsTab)
        XCTAssertEqual(browser.settingsQueries[settingsTab.id], "sidebar")
        XCTAssertEqual(browser.settingsClearQuery, before)
    }

    func testCollapsedFooterOverflowsIntoMoreMenuInsteadOfClipping() {
        let browser = staged()
        let prefs = browser.prefs
        let saved = (prefs.usesSpaces, prefs.spaceButtons, prefs.hidesBookmarksDoor, prefs.sortsTabs,
                     prefs.sitesInPanel, prefs.utilitySidebar, prefs.spreadDoor, prefs.hidesProfileDoor)
        defer {
            (prefs.usesSpaces, prefs.spaceButtons, prefs.hidesBookmarksDoor, prefs.sortsTabs,
             prefs.sitesInPanel, prefs.utilitySidebar, prefs.spreadDoor, prefs.hidesProfileDoor) = saved
        }
        prefs.usesSpaces = true
        prefs.spaceButtons = true
        prefs.spreadDoor = true
        prefs.hidesBookmarksDoor = false
        prefs.sortsTabs = true
        prefs.sitesInPanel = true
        prefs.utilitySidebar = false
        prefs.hidesProfileDoor = true

        // At 162pt (142pt inner = 5 slots), Spaces (dot) + Spread + Bookmarks + Sort + Side Panel = 5 doors -> fits directly.
        let withoutDownloads = SideFoot.collapsedPlan(prefs, browser.gauge, width: 162, puzzle: false, showsSpaces: true, hanging: false)
        XCTAssertFalse(withoutDownloads.showsMore)
        XCTAssertEqual(withoutDownloads.drawnDoors, 5)
        XCTAssertLessThanOrEqual(withoutDownloads.requiredWidth, 142)

        // With Downloads active (hanging: true), 6 doors would need 166pt > 142pt -> overflows lowest-priority controls into More.
        let withDownloads = SideFoot.collapsedPlan(prefs, browser.gauge, width: 162, puzzle: false, showsSpaces: true, hanging: true)
        XCTAssertTrue(withDownloads.showsMore)
        XCTAssertEqual(withDownloads.overflow, [.sortTabs, .sidePanel])
        XCTAssertEqual(withDownloads.drawnDoors, 5)
        XCTAssertLessThanOrEqual(withDownloads.requiredWidth, 142)

        // Worst case: all 8 doors enabled at 162pt (Profile + SpaceDot + Puzzle + Downloads + 4 overflowable) -> still 5 doors (138pt <= 142pt).
        let worst = SideFoot.collapsedPlan(prefs, browser.gauge, width: 162, puzzle: true, showsSpaces: true, hanging: true, showsProfile: true)
        XCTAssertTrue(worst.showsMore)
        XCTAssertEqual(worst.overflow, [.spread, .bookmarks, .sortTabs, .sidePanel])
        XCTAssertEqual(worst.drawnDoors, 5)
        XCTAssertLessThanOrEqual(worst.requiredWidth, 142)

        // Minimum column width (120pt -> 100pt inner = 3 slots) with SpaceDot + Bookmarks + Sort + Side Panel.
        prefs.hidesProfileDoor = true
        prefs.spreadDoor = false
        let narrow = SideFoot.collapsedPlan(prefs, browser.gauge, width: Metrics.sideMin, puzzle: false, showsSpaces: true, hanging: false)
        XCTAssertTrue(narrow.showsMore)
        XCTAssertEqual(narrow.overflow, [.sortTabs, .sidePanel])
        XCTAssertEqual(narrow.drawnDoors, 3)
        XCTAssertLessThanOrEqual(narrow.requiredWidth, Metrics.sideMin - 20)

        // Minimum column width (120pt -> 100pt inner = 3 slots) with ALL 8 controls enabled:
        // SpaceDot + Puzzle stay fixed, remaining 6 move into More -> still 3 doors (82pt <= 100pt).
        prefs.spreadDoor = true
        let narrowAll = SideFoot.collapsedPlan(prefs, browser.gauge, width: Metrics.sideMin, puzzle: true, showsSpaces: true, hanging: true, showsProfile: true)
        XCTAssertTrue(narrowAll.showsMore)
        XCTAssertEqual(narrowAll.overflow, [.downloads, .profile, .spread, .bookmarks, .sortTabs, .sidePanel])
        XCTAssertEqual(narrowAll.drawnDoors, 3)
        XCTAssertLessThanOrEqual(narrowAll.requiredWidth, Metrics.sideMin - 20)
    }

    func testOpenAssistantSettingsFromPrivateWindowClearsRegularWindowSearchQuery() {
        let regular = Browsers.regularWindow(profile: Profile.personalID, foreground: false)
        let settingsTab = regular.show(InternalPage(.settings, "assistant"))
        regular.settingsQueries[settingsTab.id] = "privacy"
        let regularBefore = regular.settingsClearQuery

        let privateBrowser = Browser(record: WindowRecord(), privateWindow: true)
        defer {
            privateBrowser.closeAll()
            regular.settingsQueries[settingsTab.id] = nil
        }
        let privateBefore = privateBrowser.settingsClearQuery

        privateBrowser.openAssistantSettings()
        XCTAssertNil(regular.settingsQueries[settingsTab.id], "regular window's stale Settings search must be cleared")
        XCTAssertEqual(regular.settingsClearQuery, regularBefore + 1, "regular window must receive the clear-query signal")
        XCTAssertEqual(privateBrowser.settingsClearQuery, privateBefore, "private window itself does not own Settings")
        XCTAssertEqual(regular.settingsPage, .chat)
    }

    func testShowChatPanelWhenAlreadyOpenDoesNotTeardownChat() {
        let browser = staged()
        browser.prefs.utilitySidebar = true
        browser.showChatPanel()
        let first = browser.chat
        browser.focusChatOnOpen = false
        browser.showChatPanel()
        XCTAssertTrue(browser.sidePanelShown)
        XCTAssertEqual(browser.sidePanel, .chat)
        XCTAssertTrue(browser.chat === first)
        XCTAssertTrue(browser.focusChatOnOpen)
    }
}
