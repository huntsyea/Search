import AppKit
import CryptoKit
import XCTest
@testable import Search

@MainActor
final class FaviconMemoryTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testClearingHistoryReleasesItsCachedImagesButNotAnOpenTabs() async throws {
        _ = NSApplication.shared
        let icons = Favicons()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        await icons.adopt(png, for: "favicon-memory.example")
        let cache = try XCTUnwrap(Mirror(reflecting: icons).children.first { $0.label == "memory" }?.value as? NSCache<NSString, NSImage>)
        cache.removeAllObjects()
        let tab = Tab(bench: true)
        tab.icon = try XCTUnwrap(icons.cached("favicon-memory.example"))
        let ident = SHA256.hash(data: Data("adopted:favicon-memory.example".utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        func cachedImage() -> NSImage? {
            let cache = Mirror(reflecting: icons).children.first { $0.label == "memory" }?.value
            if let cache = cache as? [String: NSImage] { return cache[ident] }
            return (cache as? NSCache<NSString, NSImage>)?.object(forKey: ident as NSString)
        }
        XCTAssertNotNil(cachedImage())
        icons.forgetAll()
        XCTAssertNotNil(tab.icon, "an open tab keeps its own icon")
        XCTAssertNil(cachedImage(), "clearing history must empty the decoded image cache")
    }

    func testLargeAnswersAreStoppedWithAndWithoutALength() async throws {
        let large = String(repeating: "x", count: 10_000_000)
        let server = try LocalPageServer([
            "/known": .init(type: "image/png", body: large, slowly: true),
            "/unknown": .init(type: "image/png", body: large, withoutLength: true, slowly: true),
            "/small": .init(type: "image/png", body: String(repeating: "x", count: 100)),
        ])
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (small, _) = try await Favicons.readIcon(server.url("/small"), session: session)
        XCTAssertEqual(small.count, 100)
        let inline = try XCTUnwrap(URL(string: "data:image/png;base64," + Data(repeating: 42, count: 100).base64EncodedString()))
        let (inlineData, _) = try await Favicons.readIcon(inline, session: session)
        XCTAssertEqual(inlineData, Data(repeating: 42, count: 100))
        let (known, _) = try await Favicons.readIcon(server.url("/known"), session: session)
        XCTAssertTrue(known.isEmpty)
        let (unknown, _) = try await Favicons.readIcon(server.url("/unknown"), session: session)
        XCTAssertTrue(unknown.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        print("Icon bytes sent: known \(server.bytesSent("/known")), unknown \(server.bytesSent("/unknown"))")
        XCTAssertLessThan(server.bytesSent("/known"), 500_000)
        XCTAssertGreaterThanOrEqual(server.bytesSent("/unknown"), 2_000_000)
        XCTAssertLessThan(server.bytesSent("/unknown"), 4_000_000)
    }

    /// Clear History in the same turn as an icon asked for by a new tab's
    /// tile (fetchOnce): the ask is stamped where it was made, so an icon
    /// that answers after the clear is not kept — not in memory, not on disk.
    /// `download` would have stamped its own ticket when it began, which is
    /// the clear's, and filled the cleared cache back up.
    func testATileIconAskedForBeforeClearHistoryNeverArrivesAfterIt() async throws {
        _ = NSApplication.shared
        let icons = Favicons()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.setColor(.blue, atX: 4, y: 4)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let server = try LocalPageServer(["/favicon.ico": .init(type: "image/png", body: "", bytes: png)])
        defer { server.stop() }
        let url = server.url("/")
        let icon = try XCTUnwrap(URL(string: "/favicon.ico", relativeTo: url)?.absoluteURL)
        let ident = SHA256.hash(data: Data(icon.absoluteString.utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        let file = Store.folder.appendingPathComponent("icons").appendingPathComponent(ident + ".png")

        icons.fetchOnce(for: url)
        icons.forgetAll()
        // As long as an ask made anyway would take to be answered, decoded and
        // written; nothing here waits on it, and the clear happened first.
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline,
              icons.cached(for: url) == nil, !server.requests.contains("/favicon.ico"),
              !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(server.requests.contains("/favicon.ico"),
                       "the icon asked for before the clear was asked for after it")
        XCTAssertNil(icons.cached(for: url), "clearing history is not undone by an ask made before it")
        XCTAssertNil(Favicons().cached(for: url), "the icon came back from the disk after the clear")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nor was it written there again")
    }

    func testPrivateIconsStayPrivateAndCanBeRedrawnAfterEviction() async throws {
        _ = NSApplication.shared
        let icons = Favicons()
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let icon = try XCTUnwrap(URL(string: "data:image/png;base64," + png.base64EncodedString()))
        let site = "\(UUID().uuidString.lowercased()).example"
        let page = try XCTUnwrap(URL(string: "https://\(site)/private"))
        await icons.download([icon], site: site, page: "/private", dark: Favicons.dark, shy: true)
        XCTAssertNil(icons.cached(for: page))
        let cache = try XCTUnwrap(Mirror(reflecting: icons).children.first { $0.label == "memory" }?.value as? NSCache<NSString, NSImage>)
        XCTAssertEqual(cache.totalCostLimit, 16 * 1024 * 1024)
        cache.removeAllObjects()
        XCTAssertNotNil(icons.cached(for: page, shy: true))
        icons.forgetShy()
        XCTAssertNil(icons.cached(for: page, shy: true))
    }
}
