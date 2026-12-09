import AppKit
import WebKit
import XCTest
@testable import Search

/// An extension's side panel beside a private tab: held back unless that
/// extension has been let into private tabs. On the model only: no window is
/// ever shown, and no extension is loaded, so the panel here belongs to one
/// that is gone, which is held back for the same reason as one shut out.
@MainActor
final class SidePanelPrivacyTests: XCTestCase {
    override class func setUp() {
        setenv("SEARCH_PROBE", "panel-private-\(getpid())", 1)
        super.setUp()
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    override func tearDown() async throws {
        XCTAssertTrue(NSApp.windows.allSatisfy { !$0.isVisible }, "a window was shown")
    }

    /// A tab with somewhere to be, so the row keeps it: `receive` closes the
    /// blank tabs behind a tab that arrives, and a pair wants both halves
    /// still in the row.
    private func page(_ name: String, shy: Bool = false) -> Tab {
        let tab = Tab(shy: shy)
        tab.restore(url: URL(string: "about:blank#\(name)")!, title: name)
        return tab
    }

    private func panelUp(in browser: Browser) {
        browser.sidePanel = .page(extensionID: "panel-test-extension", url: URL(string: "chrome-extension://panel-test-extension/panel.html")!, tab: nil)
        browser.sidePanelShown = true
    }

    func testFirstPanelHasNoWebsiteAndChatStaysWithItsWindow() throws {
        let first = Browser(record: WindowRecord()), second = Browser(record: WindowRecord())
        let prefs = first.prefs, previousSite = prefs.panelSite, previousChat = prefs.utilitySidebar
        defer {
            prefs.panelSite = previousSite
            prefs.utilitySidebar = previousChat
            first.closeAll()
            second.closeAll()
        }
        prefs.panelSite = ""
        prefs.utilitySidebar = false
        first.toggleSitePanel()
        XCTAssertEqual(first.sidePanel, .empty)
        XCTAssertNil(SidePanelPages.shared.web(in: first))
        first.closeSidePanel()
        prefs.utilitySidebar = true
        first.toggleSitePanel()
        XCTAssertEqual(first.sidePanel, .chat)
        XCTAssertNil(SidePanelPages.shared.web(in: first))
        let chat = try XCTUnwrap(first.chat)
        chat.open(in: second)
        XCTAssertTrue(chat.browser === first)
        XCTAssertFalse(chat.available(in: second))
        let work = Chats.make(in: UUID())
        XCTAssertNotEqual(Chats.sessions(in: work.profileID), Chats.sessions(in: first.profileID))
        XCTAssertNotEqual(Chats.stepsFile("same-session", in: work.profileID), Chats.stepsFile("same-session", in: first.profileID))
        XCTAssertNotEqual(Chat.grantKey("example.com", in: work.profileID), Chat.grantKey("example.com", in: first.profileID))
        work.open(in: first)
        XCTAssertNil(work.browser)
        XCTAssertFalse(work.available(in: first))
        first.closeAll()
        XCTAssertTrue(chat.available(in: second))
    }

    func testChatStartsFreshAndFollowsOnlyThePageInFront() throws {
        let browser = Browser(record: WindowRecord())
        let previous = browser.prefs.utilitySidebar
        browser.prefs.utilitySidebar = true
        let saved = Chats.make(in: browser.profileID)
        Chats.remember(saved)
        defer {
            browser.closeAll()
            Chats.delete(saved)
            browser.prefs.utilitySidebar = previous
        }

        let front = try XCTUnwrap(browser.active)
        front.show(InternalPage(.history))
        browser.showChatPanel()
        let first = try XCTUnwrap(browser.chat)
        XCTAssertFalse(first === saved)
        XCTAssertFalse(Chats.all.contains { $0 === first })

        browser.chat = saved
        browser.closeSidePanel()
        browser.showChatPanel()
        XCTAssertTrue(browser.chat === saved)
        front.show(InternalPage(.history))
        XCTAssertTrue(browser.chat === saved)
        front.show(InternalPage(.bookmarks))
        let second = try XCTUnwrap(browser.chat)
        XCTAssertFalse(second === saved)
        XCTAssertTrue(Chats.available(in: browser).contains { $0 === saved })
        browser.newTab()
        let blank = try XCTUnwrap(browser.chat)
        XCTAssertFalse(blank === second)
        front.show(InternalPage(.settings))
        XCTAssertTrue(browser.chat === blank)
        browser.newTab()
        XCTAssertFalse(browser.chat === blank)

        browser.closeSidePanel()
        browser.select(front)
        XCTAssertNil(browser.chat)
        browser.showChatPanel()
        XCTAssertFalse(browser.chat === saved)
    }

    func testChatFollowsWebNavigationButKeepsReloadsAndAnchors() async throws {
        let page = LocalPageServer.Page(type: "text/html", body: "<title>Chat fixture</title>")
        let server = try LocalPageServer(["/one": page, "/two": page])
        let browser = Browser(record: WindowRecord())
        let previous = browser.prefs.utilitySidebar
        browser.prefs.utilitySidebar = true
        defer {
            browser.closeAll()
            browser.prefs.utilitySidebar = previous
            server.stop()
        }
        let tab = try XCTUnwrap(browser.active)
        let web = tab.web
        func arrived(_ path: String) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while tab.committed != server.url(path) || web.isLoading {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        tab.go(to: server.url("/one"))
        try await arrived("/one")
        browser.showChatPanel()
        let first = try XCTUnwrap(browser.chat)
        _ = try await web.evaluateJavaScript("history.pushState(null, '', '#section')")
        try await arrived("/one#section")
        XCTAssertTrue(browser.chat === first)
        _ = try await web.evaluateJavaScript("history.pushState(null, '', '/two')")
        try await arrived("/two")
        let second = try XCTUnwrap(browser.chat)
        XCTAssertFalse(second === first)
        tab.reload()
        try await arrived("/two")
        XCTAssertTrue(browser.chat === second)
        tab.go(to: server.url("/one"))
        try await arrived("/one")
        XCTAssertFalse(browser.chat === second)
    }

    func testPageChangeKeepsAnActiveTurnAndItsApproval() async throws {
        let browser = Browser(record: WindowRecord())
        let previous = browser.prefs.utilitySidebar
        browser.prefs.utilitySidebar = true
        let script = ScriptedPi()
        let chat = Chat(title: "Working", agent: .pi(script.pi))
        defer {
            browser.closeAll()
            Chats.delete(chat)
            browser.prefs.utilitySidebar = previous
        }
        browser.chat = chat
        browser.showChatPanel()
        XCTAssertTrue(chat.send("Review this page"))
        let asking = Task { await chat.permit("open the next page", on: URL(string: "https://example.test")) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !script.sentTypes.contains("prompt") || chat.asking.isEmpty {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
        let tab = try XCTUnwrap(browser.active)
        tab.show(InternalPage(.notes))
        XCTAssertTrue(browser.chat === chat)
        XCTAssertEqual(chat.asking.count, 1)
        chat.answer(.deny)
        let denied = await asking.value
        XCTAssertNotNil(denied)
        tab.show(InternalPage(.downloads))
        XCTAssertTrue(browser.chat === chat)
        script.emit(["type": "agent_settled"])
        XCTAssertFalse(chat.busy)
        tab.show(InternalPage(.history))
        XCTAssertFalse(browser.chat === chat)
    }

    func testThePrivateTabAndTheSwitchDecideIt() {
        XCTAssertTrue(Browser.holdsPanel(shy: true, letIn: false), "a private tab, an extension not let in: held back")
        XCTAssertFalse(Browser.holdsPanel(shy: true, letIn: true), "let into private tabs: the panel shows")
        XCTAssertFalse(Browser.holdsPanel(shy: false, letIn: false))
        XCTAssertFalse(Browser.holdsPanel(shy: false, letIn: true))
    }

    func testAPrivateTabInFrontHoldsThePanelBack() {
        let browser = Browser(record: WindowRecord())
        panelUp(in: browser)
        browser.receive(Tab())
        XCTAssertFalse(browser.sidePanelHeld, "an ordinary tab: the panel stays")
        browser.receive(Tab(shy: true))
        XCTAssertTrue(browser.sidePanelHeld, "a private tab in front: the panel is held back")
        XCTAssertNotNil(browser.sidePanel, "held back, not closed")
        XCTAssertTrue(browser.sidePanelShown, "the panel is still the one you opened")
    }

    func testBackOnAnOrdinaryTabThePanelComesThrough() {
        let browser = Browser(record: WindowRecord())
        panelUp(in: browser)
        let plain = Tab()
        browser.receive(plain)
        browser.receive(Tab(shy: true))
        XCTAssertTrue(browser.sidePanelHeld)
        browser.select(plain)
        XCTAssertFalse(browser.sidePanelHeld, "the tab it may see is in front again")
    }

    func testNoPanelIsNeverHeldBack() {
        let browser = Browser(record: WindowRecord())
        browser.receive(Tab(shy: true))
        XCTAssertNil(browser.sidePanel)
        XCTAssertFalse(browser.sidePanelHeld, "nothing to hold back")
    }

    /// A pair holds two tabs of the same kind: `Browser.canSplit` asks for
    /// `first.shy == second.shy`, so a private page never stands beside an
    /// ordinary one. The panel is held back for the pair as it is for a tab.
    func testAPairOfPrivatePagesHoldsThePanelBack() {
        let browser = Browser(record: WindowRecord())
        browser.prefs.splitView = true
        panelUp(in: browser)
        let first = page("one", shy: true), second = page("two", shy: true)
        browser.receive(first)
        browser.receive(second)
        browser.pair(second, with: first, onLeft: false)
        XCTAssertNotNil(browser.activeSplit, "the pair was made")
        XCTAssertTrue(browser.sidePanelHeld)
    }

    func testAPrivatePageIsNeverPairedWithAnOrdinaryOne() {
        let browser = Browser(record: WindowRecord())
        browser.prefs.splitView = true
        let plain = page("plain"), shy = page("shy", shy: true)
        browser.receive(plain)
        browser.receive(shy)
        XCTAssertFalse(browser.canSplit(shy, with: plain), "a mixed pair is refused")
        browser.pair(shy, with: plain, onLeft: false)
        XCTAssertNil(browser.activeSplit, "so no pair was made")
    }

    func testAPairOfOrdinaryPagesKeepsThePanel() {
        let browser = Browser(record: WindowRecord())
        browser.prefs.splitView = true
        panelUp(in: browser)
        let first = page("one"), second = page("two")
        browser.receive(first)
        browser.receive(second)
        browser.pair(second, with: first, onLeft: false)
        XCTAssertFalse(browser.sidePanelHeld)
    }

    func testClosingThePanelLetsTheHoldGo() {
        let browser = Browser(record: WindowRecord())
        panelUp(in: browser)
        browser.receive(Tab(shy: true))
        XCTAssertTrue(browser.sidePanelHeld)
        browser.closeSidePanel()
        XCTAssertFalse(browser.sidePanelHeld)
        XCTAssertNil(browser.sidePanel)
    }
}
