import AppKit
import XCTest
@testable import Search

/// "Use your Apple passwords?" under a sign-in box (Drice, 25 Oct 2026): off
/// by default, offered once per site where Search keeps nothing, never again
/// after two unanswered or one ✕, never where it must not be. Apple's helper
/// is never run: the pairing it starts is a stand-in's.
@MainActor
final class ApplePasswordsOfferTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private var suite = ""
    private var store: UserDefaults!

    override func setUp() {
        _ = NSApplication.shared
        suite = "bld-ai-offer-store-\(getpid())"
        store = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        store.removePersistentDomain(forName: suite)
        ApplePasswordsOffer.benchAsks = false
        ApplePasswordsOffer.benchHelper = nil
    }

    private let page = URL(string: "https://accounts.example.com/login")!
    /// As a person would have it: no test run, the helper there.
    private let person = ApplePasswordsOffer.Settings()

    private func field(_ url: URL? = nil, privateTab: Bool = false, frame: String? = nil,
                       passwords: Bool = true, kept: Int = 0) -> ApplePasswordsOffer.Field {
        .init(page: url ?? page, privateTab: privateTab, frameHost: frame, passwords: passwords, kept: kept)
    }

    // MARK: - where

    func testOfferedOnAnHttpsPageWithNothingKept() {
        let offer = ApplePasswordsOffer(store: store)
        XCTAssertEqual(offer.site(for: field(), person), "example.com")
        // A frame of the page's own site is the page's.
        XCTAssertEqual(offer.site(for: field(frame: "login.example.com"), person), "example.com")
    }

    func testNeverWhereItMustNotBe() {
        let offer = ApplePasswordsOffer(store: store)
        XCTAssertNil(offer.site(for: field(kept: 1), person), "an account of Search's own for the site")
        XCTAssertNil(offer.site(for: field(privateTab: true), person), "a private tab")
        XCTAssertNil(offer.site(for: field(URL(string: "http://accounts.example.com/login")), person), "http")
        XCTAssertNil(offer.site(for: field(frame: "auth.other.test"), person), "a frame of another site")
        XCTAssertNil(offer.site(for: field(passwords: false), person), "a box for passkeys alone")
        XCTAssertNil(offer.site(for: field(URL(string: "file:///tmp/login.html")), person))
        XCTAssertNil(offer.site(for: field(URL(string: "chrome-extension://abc/popup.html")), person))
        var settings = person
        settings.appleOn = true
        XCTAssertNil(offer.site(for: field(), settings), "already on")
        settings = person
        settings.fills = false
        XCTAssertNil(offer.site(for: field(), settings), "filling turned off")
        settings = person
        settings.helper = false
        XCTAssertNil(offer.site(for: field(), settings), "no helper on this Mac (or macOS before 15.4)")
        XCTAssertTrue(offer.offered.isEmpty, "asking writes nothing down")
    }

    func testNeverInATestRunUnlessTheBenchAsks() {
        let offer = ApplePasswordsOffer(store: store)
        var settings = person
        settings.testRun = true
        XCTAssertNil(offer.site(for: field(), settings))
        settings.benchAsks = true
        XCTAssertEqual(offer.site(for: field(), settings), "example.com")
    }

    // MARK: - how often

    func testOncePerSite() {
        let offer = ApplePasswordsOffer(store: store)
        offer.shown(on: "example.com")
        XCTAssertNil(offer.site(for: field(), person))
        XCTAssertNil(offer.site(for: field(URL(string: "https://www.example.com/")), person), "the same site, another host")
        XCTAssertEqual(offer.site(for: field(URL(string: "https://bank.test/")), person), "bank.test")
    }

    func testTwiceUnansweredAndItStops() {
        let offer = ApplePasswordsOffer(store: store)
        offer.unanswered()
        XCTAssertFalse(offer.retired)
        XCTAssertEqual(offer.site(for: field(), person), "example.com")
        offer.unanswered()
        XCTAssertTrue(offer.retired)
        XCTAssertNil(offer.site(for: field(URL(string: "https://bank.test/")), person))
    }

    func testTheCrossStopsItAtOnce() {
        let offer = ApplePasswordsOffer(store: store)
        offer.dismissed()
        XCTAssertTrue(offer.retired)
        XCTAssertNil(offer.site(for: field(), person))
        offer.forget()
        XCTAssertEqual(offer.site(for: field(), person), "example.com")
    }

    func testTheHelperIsNeverRunFromATest() async {
        // The default connection, in a test run, refuses before running
        // anything: Apple's helper would show its window on a real screen.
        let apple = ApplePasswords()
        await apple.connect()
        XCTAssertEqual(apple.state, .idle)
        XCTAssertEqual(apple.trouble, "Apple's Passwords helper isn't run in a test")
    }

    // MARK: - the row in the list

    private func browser() -> Browser {
        let browser = Browser(record: WindowRecord())
        browser.applePasswordsOffer = ApplePasswordsOffer(store: store)
        let link = StandInLink()
        browser.applePasswords = ApplePasswords(makeLink: { link })
        browser.applePasswords.standIn = link
        return browser
    }

    func testClickingTurnsItOnAndPairs() async throws {
        let browser = browser()
        defer { browser.closeAll(); browser.prefs.applePasswords = false }
        browser.prefs.applePasswords = false
        let tab = UUID()
        browser.testOffer(on: tab, site: "example.com")
        XCTAssertEqual(browser.suggesting?.appleOffer, "example.com")
        XCTAssertEqual(browser.applePasswordsOffer.offered, ["example.com"])
        browser.useApplePasswords()
        XCTAssertNil(browser.suggesting)
        XCTAssertTrue(browser.prefs.applePasswords, "the switch is on")
        XCTAssertEqual(browser.applePairing?.tab, tab, "the pairing card where the list was")
        try await settle { (browser.applePasswords.standIn as? StandInLink)?.starts == 1 }
        // Taken, not ignored.
        XCTAssertEqual(store.integer(forKey: ApplePasswordsOffer.unansweredKey), 0)
        XCTAssertFalse(browser.applePasswordsOffer.retired)
    }

    func testAClickTooSoonIsNotAChoice() {
        let browser = browser()
        defer { browser.closeAll(); browser.prefs.applePasswords = false }
        browser.prefs.applePasswords = false
        browser.testOffer(on: UUID(), site: "example.com", age: 0)
        browser.useApplePasswords()
        browser.neverOfferApplePasswords()
        XCTAssertNotNil(browser.suggesting?.appleOffer)
        XCTAssertFalse(browser.prefs.applePasswords)
        XCTAssertFalse(browser.applePasswordsOffer.retired)
    }

    func testTheCrossInTheList() {
        let browser = browser()
        defer { browser.closeAll() }
        browser.testOffer(on: UUID(), site: "example.com")
        browser.neverOfferApplePasswords()
        XCTAssertNil(browser.suggesting, "the offer alone: the list goes with it")
        XCTAssertTrue(store.bool(forKey: ApplePasswordsOffer.neverKey))
        XCTAssertEqual(store.integer(forKey: ApplePasswordsOffer.unansweredKey), 0, "a ✕ is an answer")
        XCTAssertFalse(browser.prefs.applePasswords)
        XCTAssertNil(browser.applePairing)
    }

    func testLeftUnansweredIsCounted() {
        let browser = browser()
        defer { browser.closeAll() }
        browser.testOffer(on: UUID(), site: "example.com")
        browser.testOffer(on: nil)
        XCTAssertEqual(store.integer(forKey: ApplePasswordsOffer.unansweredKey), 1)
        browser.testOffer(on: UUID(), site: "bank.test")
        browser.testOffer(on: nil)
        XCTAssertTrue(browser.applePasswordsOffer.retired)
        XCTAssertNil(browser.applePasswordsOffer.site(for: field(URL(string: "https://third.test/")), person))
        XCTAssertEqual(browser.applePasswordsOffer.offered, ["bank.test", "example.com"])
    }

    func testAnUnentitledBuildHidesTheConnectRowAndIsUnavailable() throws {
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll(); browser.prefs.applePasswords = false }
        let link = StandInLink()
        browser.applePasswords = ApplePasswords(makeLink: { link }, entitled: false, requiresEntitlement: true)
        browser.applePasswordsOffer = ApplePasswordsOffer(store: store)
        browser.applePasswordsOffer.forget()
        XCTAssertTrue(browser.applePasswords.missingBrowserEntitlement)
        XCTAssertTrue(browser.applePasswords.unavailable)

        browser.prefs.applePasswords = false
        let (tab, spot) = try signInPage(in: browser, "https://accounts.example.com/login")
        browser.prefs.applePasswords = true
        tab.onField?(tab, spot, true, false, true, false, nil)
        XCTAssertNotEqual(browser.suggesting?.appleConnect, true, "no dead Connect row")
        XCTAssertNil(browser.suggesting?.appleOffer, "no offer behind a helper this copy can't run")
        XCTAssertEqual(link.starts, 0, "nothing spawned")

        // An entitled copy still gets the row.
        let good = Browser(record: WindowRecord())
        defer { good.closeAll(); good.prefs.applePasswords = false }
        let goodLink = StandInLink()
        good.applePasswords = ApplePasswords(makeLink: { goodLink }, entitled: true, requiresEntitlement: true)
        good.prefs.applePasswords = false
        let (goodTab, goodSpot) = try signInPage(in: good, "https://accounts.example.com/login")
        good.prefs.applePasswords = true
        goodTab.onField?(goodTab, goodSpot, true, false, true, false, nil)
        XCTAssertEqual(good.suggesting?.appleConnect, true)
    }

    func testAnUnavailableHelperSuppressesTheOfferWithAppleOff() async throws {
        // Missing browser entitlement, Apple Passwords still off: even with
        // the bench offering on every site, nothing is offered.
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll(); browser.prefs.applePasswords = false }
        let link = StandInLink()
        let apple = ApplePasswords(makeLink: { link }, entitled: false, requiresEntitlement: true)
        apple.standIn = link
        browser.applePasswords = apple
        browser.applePasswordsOffer = ApplePasswordsOffer(store: store)
        browser.applePasswordsOffer.forget()
        ApplePasswordsOffer.benchAsks = true
        browser.prefs.applePasswords = false
        XCTAssertTrue(apple.missingBrowserEntitlement)
        XCTAssertTrue(apple.unavailable)
        let (tab, spot) = try signInPage(in: browser, "https://accounts.example.com/login")
        tab.onField?(tab, spot, true, false, true, false, nil)
        XCTAssertNil(browser.suggesting?.appleOffer)

        // The same offer path does produce the row for an entitled copy.
        let good = Browser(record: WindowRecord())
        defer { good.closeAll(); good.prefs.applePasswords = false }
        let goodLink = StandInLink()
        let goodApple = ApplePasswords(makeLink: { goodLink }, entitled: true, requiresEntitlement: true)
        goodApple.standIn = goodLink
        good.applePasswords = goodApple
        good.applePasswordsOffer = ApplePasswordsOffer(store: store)
        good.prefs.applePasswords = false
        XCTAssertFalse(goodApple.unavailable)
        let (goodTab, goodSpot) = try signInPage(in: good, "https://accounts.example.com/login")
        goodTab.onField?(goodTab, goodSpot, true, false, true, false, nil)
        XCTAssertEqual(good.suggesting?.appleOffer, "example.com")

        // Refused by macOS, Apple Passwords still off: nothing is offered
        // either, so turning it off can't bring the row straight back.
        let refused = Browser(record: WindowRecord())
        defer { refused.closeAll(); refused.prefs.applePasswords = false }
        let refusedLink = StandInLink()
        let refusedApple = ApplePasswords(makeLink: { KilledLink() }, entitled: true, requiresEntitlement: true)
        await refusedApple.connect()
        XCTAssertTrue(refusedApple.refused)
        XCTAssertTrue(refusedApple.unavailable)
        refusedApple.standIn = refusedLink
        refused.applePasswords = refusedApple
        refused.applePasswordsOffer = ApplePasswordsOffer(store: store)
        refused.applePasswordsOffer.forget()
        refused.prefs.applePasswords = false
        let (refusedTab, refusedSpot) = try signInPage(in: refused, "https://accounts.example.com/login")
        refusedTab.onField?(refusedTab, refusedSpot, true, false, true, false, nil)
        XCTAssertNil(refused.suggesting?.appleOffer)
    }

    func testTheBenchStandInKeepsTheOfferEvenWithoutTheHelper() throws {
        ApplePasswordsOffer.benchAsks = true
        XCTAssertNil(ApplePasswordsOffer.benchHelper)
        let browser = browser()
        defer { browser.closeAll(); browser.prefs.applePasswords = false }
        browser.prefs.applePasswords = false
        XCTAssertNotNil(browser.applePasswords.standIn)
        let (tab, spot) = try signInPage(in: browser, "https://accounts.example.com/login")
        tab.onField?(tab, spot, true, false, true, false, nil)
        XCTAssertEqual(browser.suggesting?.appleOffer, "example.com",
                       "the bench's stand-in counts as a helper, even on a build macOS won't let run Apple's")
    }

    func testAnExplicitBenchNoHelperStillSuppressesTheOffer() throws {
        ApplePasswordsOffer.benchAsks = true
        let browser = browser()
        defer { browser.closeAll(); browser.prefs.applePasswords = false }
        browser.prefs.applePasswords = false
        let (tab, spot) = try signInPage(in: browser, "https://accounts.example.com/login")
        // First show the offer through the stand-in helper.
        tab.onField?(tab, spot, true, false, true, false, nil)
        XCTAssertEqual(browser.suggesting?.appleOffer, "example.com")
        // Flipping benchHelper = false must clear the visible offer on the same tab and site
        // (both on a same-box recompute and when moving to another box on the same page).
        ApplePasswordsOffer.benchHelper = false
        tab.onField?(tab, spot, true, false, true, false, nil)
        XCTAssertNil(browser.suggesting?.appleOffer)

        // And when moving from username box (name: true) to password box (name: false) on a fresh browser:
        ApplePasswordsOffer.benchHelper = nil
        let second = self.browser()
        defer { second.closeAll(); second.prefs.applePasswords = false }
        second.prefs.applePasswords = false
        second.applePasswordsOffer.forget()
        let (tab2, spot2) = try signInPage(in: second, "https://accounts.example.com/login")
        tab2.onField?(tab2, spot2, true, false, true, false, nil)
        XCTAssertEqual(second.suggesting?.appleOffer, "example.com")
        ApplePasswordsOffer.benchHelper = false
        tab2.onField?(tab2, spot2, false, false, true, false, nil)
        XCTAssertNil(second.suggesting?.appleOffer)
    }

    private func signInPage(in browser: Browser, _ address: String) throws -> (Tab, CGRect) {
        let url = try XCTUnwrap(URL(string: address))
        browser.newTab()
        let tab = try XCTUnwrap(browser.tabs.last)
        tab.restore(url: url, title: "Sign in")
        browser.activeID = tab.id
        return (tab, CGRect(x: 40, y: 120, width: 280, height: 30))
    }

    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(done())
    }
}

/// A helper macOS stops the instant it starts (a launch constraint): the
/// first message still goes into the pipe, then its output closes.
private final class KilledLink: AppleLink {
    var onMessage: (([String: Any]) -> Void)?
    var onEnd: (() -> Void)?
    func start() throws { DispatchQueue.main.async { self.onEnd?() } }
    func send(_ message: [String: Any]) throws {}
    func stop() {}
}
