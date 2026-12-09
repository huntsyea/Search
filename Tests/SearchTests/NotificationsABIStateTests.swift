import XCTest
@testable import Search

/// The hand-laid-out page notification provider (Notifications.swift): the
/// numbers its table is built from, and the breaker that keeps a WebKit whose
/// layout disagrees with it from crashing the next launch the same way.
final class NotificationsABIStateTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "bld-notification-provider-\(getpid())"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// A launch, reading and writing the same preferences as the one before it.
    private func install() -> PageProviderInstall { PageProviderInstall(defaults: defaults) }

    // MARK: - the layout

    func testTableIsOneIntThenSevenPointers() {
        XCTAssertEqual(PageProviderLayout.versionOffset, 0)
        XCTAssertEqual(PageProviderLayout.callbackCount, 7)
        XCTAssertEqual(PageProviderLayout.headerBytes, 16)
        // The client's pointer begins where the padded int ends, and the
        // callbacks follow the header.
        XCTAssertEqual(PageProviderLayout.clientOffset + PageProviderLayout.pointerSize,
                       PageProviderLayout.headerBytes)
        XCTAssertEqual(PageProviderLayout.tableBytes, 72)
        XCTAssertEqual(PageProviderLayout.tableBytes,
                       PageProviderLayout.clientOffset + PageProviderLayout.pointerSize
                           + PageProviderLayout.callbackCount * PageProviderLayout.pointerSize)
    }

    func testOnlyWebKitsOwnShapeFits() {
        XCTAssertTrue(PageProviderLayout.fits(7))
        XCTAssertFalse(PageProviderLayout.fits(6), "a callback short of V0's")
        XCTAssertFalse(PageProviderLayout.fits(8), "a callback past V0's")
        XCTAssertTrue(MemoryLayout<Int32>.size <= 8 && PageProviderLayout.pointerSize == 8,
                      "these are the sizes WebKit's struct is written for")
    }

    // MARK: - the breaker

    func testCleanInstallLeavesNothingArmed() {
        let first = install()
        XCTAssertTrue(first.allows(webkit: "26100"))
        first.arm()
        XCTAssertTrue(defaults.bool(forKey: PageProviderInstall.armedKey), "armed before the call")
        first.disarm()
        XCTAssertFalse(defaults.bool(forKey: PageProviderInstall.armedKey), "and cleared after it")
        XCTAssertFalse(defaults.bool(forKey: PageProviderInstall.trippedKey))
        // The next launch installs, as the one before it did.
        XCTAssertTrue(install().allows(webkit: "26100"))
    }

    func testInstallThatNeverReturnedTripsTheNextLaunch() {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "26100"))
        crashed.arm()
        // No disarm(): the process went down inside WKNotificationManagerSetProvider.

        XCTAssertFalse(install().allows(webkit: "26100"), "the same WebKit is not tried again")
        XCTAssertFalse(install().allows(webkit: "26100"), "and stays untried")
        XCTAssertFalse(defaults.bool(forKey: PageProviderInstall.armedKey), "the leftover flag is put down")
        XCTAssertTrue(defaults.bool(forKey: PageProviderInstall.trippedKey))
        XCTAssertEqual(defaults.string(forKey: PageProviderInstall.trippedVersionKey), "26100")
    }

    func testANewWebKitClearsTheTrip() {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "26100"))
        crashed.arm()
        XCTAssertFalse(install().allows(webkit: "26100"))

        // An OS update: a new build, a new question.
        XCTAssertTrue(install().allows(webkit: "26200"))
        XCTAssertFalse(defaults.bool(forKey: PageProviderInstall.trippedKey))
        XCTAssertNil(defaults.string(forKey: PageProviderInstall.trippedVersionKey))
        XCTAssertTrue(install().allows(webkit: "26200"), "and the new WebKit is installed into, once")
    }

    /// A trip is not an install in flight: a launch that skipped the provider
    /// leaves nothing armed for the next one to mistake for a crash.
    func testASkippedLaunchLeavesNothingArmed() {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "26100"))
        crashed.arm()
        XCTAssertFalse(install().allows(webkit: "26100"))
        XCTAssertFalse(defaults.bool(forKey: PageProviderInstall.armedKey))
        XCTAssertFalse(install().allows(webkit: "26100"), "still tripped, not read as an install that returned")
    }
}
