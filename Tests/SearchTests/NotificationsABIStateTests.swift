import Darwin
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

    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifications-provider-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// A launch, reading and writing the same markers on the disk as the one
    /// before it.
    private func install() -> PageProviderInstall { PageProviderInstall(folder: folder) }

    private func contents(of file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
    }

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
        XCTAssertTrue(first.arm(webkit: "26100"))
        XCTAssertEqual(try? contents(of: first.armedFile), "26100", "armed, with the build it would try, before the call")
        first.disarm()
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.armedFile.path), "and cleared after it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.trippedFile.path))
        // The next launch installs, as the one before it did.
        XCTAssertTrue(install().allows(webkit: "26100"))
    }

    /// The marker is on the disk, fsynced, before `WKNotificationManagerSetProvider`
    /// is called — so a crash inside the call leaves it — and it names the
    /// build that was attempted, not the one that finds it.
    func testAnArmedMarkerIsOnTheDiskBeforeTheCallAndTripsTheBuildItNames() throws {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "620.1"))
        XCTAssertTrue(crashed.arm(webkit: "620.1"))
        // Read straight off the disk, not through the type that wrote it: what
        // the next launch finds is the bytes, whatever happened to this one.
        XCTAssertEqual(try contents(of: crashed.armedFile), "620.1")
        // No disarm(): the process went down inside WKNotificationManagerSetProvider.

        let next = PageProviderInstall(folder: folder)
        XCTAssertFalse(next.allows(webkit: "620.1"), "the same WebKit is not tried again")
        XCTAssertEqual(try contents(of: next.trippedFile), "620.1", "and the trip names the build that was attempted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: next.armedFile.path), "the leftover marker is put down")
        XCTAssertFalse(PageProviderInstall(folder: folder).allows(webkit: "620.1"), "and stays untried")
    }

    /// The bug the marker's contents exist for: a crash under one build, then
    /// an OS update, must trip the build that crashed and not the one that
    /// followed it.
    func testACrashUnderOneBuildTripsThatBuildAndNotTheNext() throws {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "620.1"))
        XCTAssertTrue(crashed.arm(webkit: "620.1"))
        // No disarm(): it went down, and the folder still says 620.1.

        let updated = PageProviderInstall(folder: folder)
        XCTAssertTrue(updated.allows(webkit: "620.2"), "a build that never tried is not tripped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: updated.trippedFile.path),
                       "nor left tripped for the launch after it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: updated.armedFile.path))
        // And this launch's own attempt is what a crash here would name.
        XCTAssertTrue(updated.arm(webkit: "620.2"))
        XCTAssertEqual(try contents(of: updated.armedFile), "620.2")
        XCTAssertFalse(PageProviderInstall(folder: folder).allows(webkit: "620.2"))
        XCTAssertTrue(PageProviderInstall(folder: folder).allows(webkit: "620.3"), "a newer build is a new question")
    }

    func testANewWebKitClearsTheTrip() {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "26100"))
        XCTAssertTrue(crashed.arm(webkit: "26100"))
        XCTAssertFalse(install().allows(webkit: "26100"))

        // An OS update: a new build, a new question.
        XCTAssertTrue(install().allows(webkit: "26200"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: install().trippedFile.path))
        XCTAssertTrue(install().allows(webkit: "26200"), "and the new WebKit is installed into, once")
    }

    /// A trip is not an install in flight: a launch that skipped the provider
    /// leaves nothing armed for the next one to mistake for a crash.
    func testASkippedLaunchLeavesNothingArmed() {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "26100"))
        XCTAssertTrue(crashed.arm(webkit: "26100"))
        XCTAssertFalse(install().allows(webkit: "26100"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: install().armedFile.path))
        XCTAssertFalse(install().allows(webkit: "26100"), "still tripped, not read as an install that returned")
    }

    /// A marker that can't be put on the disk is no marker: the caller is told
    /// so, and the call it would stand for is not made.
    func testAMarkerThatCannotBeWrittenRefusesTheInstall() throws {
        let file = folder.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: file)
        let unwritable = PageProviderInstall(folder: file)
        XCTAssertFalse(unwritable.arm(webkit: "26100"), "no marker, no install")
        XCTAssertFalse(FileManager.default.fileExists(atPath: unwritable.armedFile.path))
    }

    /// A process killed outright, with no disarm() and no orderly shutdown, and
    /// a launch that comes after it: the marker is on the disk for that launch
    /// to read. The process is a test runner of its own, because the marker has
    /// to come from the real `arm` — the call that would be made — and because
    /// `fork()` in a threaded XCTest process is not one to call.
    func testAbruptKillAfterProductionArmTripsNextLaunch() throws {
        // The bundle this very process is running out of: a second runner can
        // only be asked for the compiled `PageProviderInstall`, not a copy of it.
        let bundle = Bundle(for: Self.self).bundlePath
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle), bundle)
        let died = Process()
        died.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        died.arguments = ["xctest", "-XCTest", Self.armAndAbortCase, bundle]
        died.environment = ProcessInfo.processInfo.environment.merging(
            ["SEARCH_ABI_ARM_CRASH_DIR": folder.path,
             "SEARCH_ABI_ARM_CRASH_WEBKIT": "620.1"],
            uniquingKeysWith: { _, asked in asked })
        try died.run()
        died.waitUntilExit()
        XCTAssertEqual(died.terminationStatus, 139,
                       "the child went down inside the install, before any disarm()")

        // No shutdown ran to put the marker down: what the next launch finds is
        // the bytes the install wrote before it went down.
        XCTAssertEqual(try contents(of: install().armedFile), "620.1",
                       "armed with the build that was attempted")
        XCTAssertFalse(PageProviderInstall(folder: folder).allows(webkit: "620.1"),
                       "the launch after a crash does not install into the same build")
        XCTAssertEqual(try contents(of: install().trippedFile), "620.1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: install().armedFile.path))
        XCTAssertTrue(PageProviderInstall(folder: folder).allows(webkit: "620.2"),
                      "a new build is a new question")
    }

    /// The child `testAbruptKillAfterProductionArmTripsNextLaunch` asks for: the
    /// real `arm`, then the process gone without a `disarm()`. A plain `swift
    /// test` runs it too, finds nothing asked of it, and passes.
    func testHelperArmAndAbortIfAsked() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let asked = environment["SEARCH_ABI_ARM_CRASH_DIR"],
              let webkit = environment["SEARCH_ABI_ARM_CRASH_WEBKIT"] else { return }
        let armed = PageProviderInstall(folder: URL(fileURLWithPath: asked, isDirectory: true))
            .arm(webkit: webkit)
        // This launch leaves nothing behind of its own but the marker it wrote.
        try? FileManager.default.removeItem(at: TestWorld.home)
        // 139 when the marker is on the disk and the next launch has it to read;
        // 138, which the test reads as a failure, when it could not be written.
        Darwin._exit(armed ? 139 : 138)
    }

    private static let armAndAbortCase =
        "SearchTests.NotificationsABIStateTests/testHelperArmAndAbortIfAsked"

    /// A crash the marker records is evidence, and evidence is not thrown away
    /// because the trip couldn't be written down: the marker stays for the next
    /// launch to read, and this one runs without the provider regardless.
    func testACrashThatCannotBeWrittenDownStillRefusesTheInstall() throws {
        let crashed = install()
        XCTAssertTrue(crashed.allows(webkit: "620.1"))
        XCTAssertTrue(crashed.arm(webkit: "620.1"))
        // No disarm(): it went down inside WKNotificationManagerSetProvider.
        // And the trip has nowhere to go: a folder where its file would be.
        try FileManager.default.createDirectory(at: crashed.trippedFile, withIntermediateDirectories: true)

        XCTAssertFalse(crashed.allows(webkit: "620.1"),
                       "the build that crashed is not installed into, written down or not")
        XCTAssertEqual(try contents(of: crashed.armedFile), "620.1",
                       "the marker is the evidence, and stays")
        XCTAssertFalse(crashed.allows(webkit: "620.1"), "and the launch after that refuses it too")
        XCTAssertEqual(try contents(of: crashed.armedFile), "620.1", "still the marker's to say")

        // With somewhere for the trip to go, the marker is read, written down,
        // and only then put down.
        try FileManager.default.removeItem(at: crashed.trippedFile)
        XCTAssertFalse(crashed.allows(webkit: "620.1"))
        XCTAssertEqual(try contents(of: crashed.trippedFile), "620.1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: crashed.armedFile.path),
                       "kept until it could be, then put down")
    }

    /// A process killed outright, with no disarm() and no orderly shutdown, and
    /// a launch that comes after it: the marker is on the disk for that launch
    /// to read; the child is a shell, as `fork()` in a threaded XCTest process
    /// is not one to call.
    func testAMarkerLeftByAProcessKilledOutrightTripsTheNextLaunch() throws {
        let armed = folder.appendingPathComponent(PageProviderInstall.armedName)
        let died = Process()
        died.executableURL = URL(fileURLWithPath: "/bin/sh")
        died.arguments = ["-c", "printf '630.1' > '\(armed.path)'; sync; kill -9 $$"]
        try died.run()
        died.waitUntilExit()
        XCTAssertEqual(try contents(of: armed), "630.1", "no shutdown ran to put it down")

        XCTAssertFalse(PageProviderInstall(folder: folder).allows(webkit: "630.1"),
                       "the launch after a crash does not install into the same build")
        XCTAssertEqual(try contents(of: folder.appendingPathComponent(PageProviderInstall.trippedName)), "630.1")
        XCTAssertTrue(PageProviderInstall(folder: folder).allows(webkit: "630.2"), "a new build is a new question")
    }
}
