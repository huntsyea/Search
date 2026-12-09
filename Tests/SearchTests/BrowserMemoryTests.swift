import AppKit
import WebKit
import XCTest
@testable import Search

@MainActor
final class BrowserMemoryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }

    func testMovingThenClosingATabReleasesItsSubscriptions() throws {
        let first = Browser(record: WindowRecord())
        let second = Browser(record: WindowRecord())
        defer { first.closeAll(); second.closeAll() }
        let tab = try XCTUnwrap(first.active)
        let original = { [weak token = tab.windowSubscriptions.first] in token }
        XCTAssertNotNil(original())
        first.moveToWindow(tab, second)
        XCTAssertTrue(second.active === tab)
        XCTAssertNil(original())
        let replacement = { [weak token = tab.windowSubscriptions.first] in token }
        XCTAssertNotNil(replacement())
        tab.setAddressOptimistically(URL(string: "https://example.org/")!)
        second.close(tab)
        XCTAssertNil(replacement())
    }

    func testRetiringWindowStopsItsSleepMonitor() throws {
        let browser = Browser(record: WindowRecord())
        let timer = try XCTUnwrap(browser.dozing)
        let pressure = try XCTUnwrap(browser.pressure)
        browser.watchForSleep()
        XCTAssertTrue(browser.dozing === timer)
        browser.closeAll()
        XCTAssertFalse(timer.isValid)
        XCTAssertTrue(pressure.isCancelled)
        XCTAssertNil(browser.dozing)
        XCTAssertNil(browser.pressure)
    }

    func testCriticalSleepProtectsDraftAndForegroundAndWakesWithoutAPicture() async throws {
        let fixture = try LocalDownloadServer(size: 1024)
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll(); fixture.stop() }
        let url = fixture.url("/page")
        let idle = browser.open(url, foreground: false)
        let draft = browser.open(url, foreground: false)
        let front = browser.open(url, foreground: true)
        try await waitUntil {
            [idle, draft, front].allSatisfy { $0.title == "Download fixture" && !$0.loading }
        }
        let installed: Bool = await withCheckedContinuation { reply in
            draft.web.evaluateInSearch("globalThis.__officeDrafts = () => true; window.webkit.messageHandlers.officeDrafts.postMessage(true); true") {
                reply.resume(returning: $0 as? Bool == true)
            }
        }
        XCTAssertTrue(installed)
        browser.sleepIdle(within: 0, takePictures: false)
        try await waitUntil { idle.asleep }
        XCTAssertFalse(draft.asleep)
        XCTAssertFalse(front.asleep)
        XCTAssertTrue(idle.wake())
        XCTAssertNil(idle.cover)
    }

    func testOverlappingIdleScansFinishOneBatchAndKeepTheFrontTab() async throws {
        let fixture = try LocalDownloadServer(size: 1024)
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll(); fixture.stop() }
        let front = try XCTUnwrap(browser.active)
        let tabs = (0..<3).map { _ in browser.open(fixture.url("/page"), foreground: false) }
        try await waitUntil { tabs.allSatisfy { $0.title == "Download fixture" && !$0.loading } }
        browser.sleepIdle(within: 0)
        let batch = try XCTUnwrap(browser.idleSleep)
        browser.sleepIdle(within: 0)
        XCTAssertEqual(browser.idleSleep, batch)
        await batch.value
        XCTAssertTrue(tabs.allSatisfy { $0.asleep && $0.built == nil })
        XCTAssertNil(browser.idleSleep)
        XCTAssertTrue(browser.active === front)
    }

    func testClearHistoryReleasesCachedAndQueuedIcons() async throws {
        let icons = Favicons.shared
        let host = "icon-\(UUID().uuidString.lowercased()).example"
        let image = try XCTUnwrap(NSImage(systemSymbolName: "star", accessibilityDescription: nil))
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        await icons.adopt(png, for: host)
        let displayed = try XCTUnwrap(icons.cached(host))
        icons.forgetAll()
        XCTAssertNil(icons.cached(host))
        XCTAssertNil(Favicons().cached(host))
        XCTAssertGreaterThan(displayed.size.width, 0)
    }

    func testIconBodyLimitWithAndWithoutContentLength() async throws {
        let server = try LocalDownloadServer(size: 2_000_000)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel(); server.stop() }
        let small = try await Favicons.readIcon(server.url("/page"), session: session)
        XCTAssertFalse(small.0.isEmpty)
        for path in ["/range.bin", "/no-length.bin"] {
            let result = try await Favicons.readIcon(server.url(path), session: session)
            XCTAssertTrue(result.0.isEmpty, path)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), "WebKit fixture did not reach the requested state")
    }
}
