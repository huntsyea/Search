import Foundation
import XCTest
@testable import Search
import SearchPluginAPI

/// A fork signs Search and its DevTools packages with one Developer ID team
/// of its own, and macOS's library validation (in force under the hardened
/// runtime) loads a package only from the team that signed the app. So the
/// team a package is checked against is read from the app that is running —
/// Office Commun's only when nothing signed it — and every other check is
/// kept: the bundle's signature in full, its own identifier, the executable's
/// SHA-256, the API version from the signed Info.plist, and the executable
/// name in that plist.
///
/// The packages here are made in the test's own folder and signed ad hoc,
/// which needs no certificate; the one test that signs with a Developer ID
/// skips on a Mac whose keychain has none.
@MainActor
final class DevToolsForkSigningTests: XCTestCase {
    /// A team of a fork's own, other than Office Commun's.
    private let forkTeam = "5J4FVDUC9M"

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private var scratch: URL!

    override func setUp() async throws {
        scratch = TestWorld.home.appendingPathComponent("fork-signing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    // MARK: - the team a package must be signed by

    func testExpectedTeamIsOfficeCommunsOnlyWhenNothingSignedTheApp() throws {
        // Nothing there at all: no signature, no team.
        let nothing = scratch.appendingPathComponent("not-a-bundle", isDirectory: true)
        XCTAssertNil(DevToolsPackages.signingTeam(of: nothing))
        XCTAssertEqual(DevToolsPackages.expectedTeam(appURL: nothing), Updater.team)

        // Signed ad hoc: a signature that names no team.
        let adHoc = try package(id: "adhoc")
        XCTAssertNil(DevToolsPackages.signingTeam(of: adHoc), "an ad-hoc signature has no team")
        XCTAssertEqual(DevToolsPackages.expectedTeam(appURL: adHoc), Updater.team,
                       "nothing signed it, so a release package is Office Commun's, as it always was")

        // Signed with a Developer ID: that team, never Office Commun's by
        // default. This is the mapping the app's own signature goes through.
        XCTAssertEqual(DevToolsPackages.team(signedBy: forkTeam), forkTeam)
        XCTAssertEqual(DevToolsPackages.team(signedBy: Updater.team), Updater.team)
        XCTAssertEqual(DevToolsPackages.team(signedBy: nil), Updater.team)
        XCTAssertEqual(DevToolsPackages.team(signedBy: ""), Updater.team)
    }

    /// A fork's app asks for the fork's team, and a package of that team's is
    /// accepted in release mode — the whole point of the change.
    func testADeveloperIDAppAsksForItsOwnTeam() throws {
        let identity = try developerIDIdentity()
        let bundle = try package(id: "own", signWithIdentity: identity)
        let team = try XCTUnwrap(DevToolsPackages.signingTeam(of: bundle))
        XCTAssertEqual(DevToolsPackages.expectedTeam(appURL: bundle), team, "the app's own team")
        let offer = try offer(id: "own", binary: DevToolsPackages.digest(executable(of: bundle)))
        XCTAssertNoThrow(try DevToolsPackages.verify(bundle, offer: offer, release: true, team: team),
                         "the team that signed it is the one required")
        let other = team == forkTeam ? Updater.team : forkTeam
        XCTAssertThrowsError(try DevToolsPackages.verify(bundle, offer: offer, release: true, team: other)) {
            XCTAssertEqual($0 as? DevToolsPackages.Refused, .signature, "another team's package is refused")
        }
    }

    // MARK: - verify, every check kept

    func testMismatchedTeamIsRefusedForAnAdHocPackage() throws {
        let bundle = try package()
        let offer = try offer(binary: DevToolsPackages.digest(executable(of: bundle)))
        XCTAssertNoThrow(try DevToolsPackages.verify(bundle, offer: offer, release: false),
                         "a test run takes an ad-hoc package of its own identifier")
        // Release checks, for either team: an ad-hoc signature is nobody's
        // Developer ID, Office Commun's included.
        for team in [Updater.team, forkTeam] {
            XCTAssertThrowsError(try DevToolsPackages.verify(bundle, offer: offer, release: true, team: team)) {
                XCTAssertEqual($0 as? DevToolsPackages.Refused, .signature, "team \(team)")
            }
        }
    }

    func testEveryOtherCheckStillHolds() throws {
        let bundle = try package()
        XCTAssertNoThrow(try DevToolsPackages.verify(
            bundle, offer: try offer(binary: DevToolsPackages.digest(executable(of: bundle))), release: false
        ))

        // An executable that isn't the one the feed hashed.
        XCTAssertThrowsError(try DevToolsPackages.verify(
            bundle, offer: try offer(binary: String(repeating: "a", count: 64)), release: false
        )) { XCTAssertEqual($0 as? DevToolsPackages.Refused, .hash) }

        // A byte changed after it was hashed, the feed's hash brought up to
        // date: the signature covers every byte, so it still doesn't hold. The
        // byte is one page into the first slice — the padding a universal
        // binary keeps between slices is covered by no signature at all.
        let executable = executable(of: bundle)
        var bytes = try Data(contentsOf: executable)
        bytes[firstSlice(of: bytes) + 0x1000] ^= 0xFF
        XCTAssertNoThrow(try bytes.write(to: executable))
        XCTAssertThrowsError(try DevToolsPackages.verify(
            bundle, offer: try offer(binary: DevToolsPackages.digest(executable)), release: false
        )) { XCTAssertEqual($0 as? DevToolsPackages.Refused, .signature) }

        // The executable the signature's Info.plist names: a package whose
        // executable was renamed, plist and all, is not the signed one.
        let renamed = try package(id: "renamed")
        let moved = renamed.appendingPathComponent("Contents/MacOS/Other")
        try FileManager.default.moveItem(at: self.executable(of: renamed), to: moved)
        var plist = try XCTUnwrap(NSDictionary(contentsOf: renamed.appendingPathComponent("Contents/Info.plist"))
                                    as? [String: Any])
        plist["CFBundleExecutable"] = "Other"
        XCTAssertTrue((plist as NSDictionary).write(to: renamed.appendingPathComponent("Contents/Info.plist"),
                                                   atomically: true))
        XCTAssertThrowsError(try DevToolsPackages.verify(
            renamed, offer: try offer(id: "renamed", binary: DevToolsPackages.digest(moved)),
            release: false
        )) { XCTAssertEqual($0 as? DevToolsPackages.Refused, .signature) }
    }

    func testThePackagesApiVersionIsTheSignedOnes() throws {
        // Read from the Info.plist the signature vouches for, never from the
        // package.json beside it: a package for a newer Search, for an older
        // one, and one whose plist and feed disagree.
        let newer = try package(id: "newer", api: SearchDevToolsAPI.version + 1)
        XCTAssertThrowsError(try DevToolsPackages.verify(
            newer, offer: try offer(id: "newer", api: SearchDevToolsAPI.version + 1,
                                    binary: DevToolsPackages.digest(executable(of: newer))),
            release: false
        )) { XCTAssertEqual($0 as? DevToolsPackages.Refused, .searchTooOld) }

        let older = try package(id: "older", api: SearchDevToolsAPI.version - 1)
        XCTAssertThrowsError(try DevToolsPackages.verify(
            older, offer: try offer(id: "older", api: SearchDevToolsAPI.version - 1,
                                    binary: DevToolsPackages.digest(executable(of: older))),
            release: false
        )) { XCTAssertEqual($0 as? DevToolsPackages.Refused, .packageTooOld) }

        let agreed = try package(id: "agreed")
        XCTAssertThrowsError(try DevToolsPackages.verify(
            agreed, offer: try offer(id: "agreed", api: SearchDevToolsAPI.version + 1,
                                     binary: DevToolsPackages.digest(executable(of: agreed))),
            release: false
        )) { XCTAssertEqual($0 as? DevToolsPackages.Refused, .notAPackage) }
    }

    // MARK: - what build.sh devtools-install writes

    /// The folder `./build.sh release devtools-install` lays a package out in
    /// — <DevTools>/<id>/<version>/<Product>.bundle beside that version's
    /// package.json — is the one `installed` reads at launch.
    func testInstalledFindsWhatDevtoolsInstallWrites() throws {
        let id = "forklite"
        let version = 7
        let folder = DevToolsPackages.folder
        let home = folder.appendingPathComponent(id, isDirectory: true)
        defer {
            // Left as it was found: a run with nothing installed has no DevTools
            // folder at all, and DevToolsTests says so.
            try? FileManager.default.removeItem(at: home)
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty ?? false {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let place = home.appendingPathComponent(String(version), isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let bundle = place.appendingPathComponent("DevToolsTest.bundle", isDirectory: true)
        try FileManager.default.moveItem(at: try package(id: id, version: version), to: bundle)
        let offer = try offer(id: id, version: version,
                              binary: DevToolsPackages.digest(executable(of: bundle)))
        try JSONSerialization.data(withJSONObject: offer.json, options: [.sortedKeys])
            .write(to: place.appendingPathComponent("package.json"), options: .atomic)

        let packages = DevToolsPackages()
        let kept = try XCTUnwrap(packages.installed[id], "installed finds \(place.path)")
        XCTAssertEqual(kept.offer.id, id)
        XCTAssertEqual(kept.offer.version, version)
        XCTAssertEqual(kept.offer.menu.map(\.id), ["test"], "the menu comes from package.json")
        XCTAssertEqual(kept.bundle.standardizedFileURL, bundle.standardizedFileURL)
        XCTAssertEqual(kept.folder.standardizedFileURL, place.standardizedFileURL)
        // And what it finds is the package just made: the same checks pass.
        XCTAssertNoThrow(try DevToolsPackages.verify(kept.bundle, offer: kept.offer, release: false))

        // A version folder with another version's package.json beside it is
        // not an install: the newest is read, and it says what it is.
        let stray = home.appendingPathComponent(String(version + 1), isDirectory: true)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: offer.json, options: [.sortedKeys])
            .write(to: stray.appendingPathComponent("package.json"), options: .atomic)
        XCTAssertNil(DevToolsPackages().installed[id],
                     "a folder that isn't version \(version + 1)'s is skipped")
    }

    // MARK: - helpers

    /// A package as build.sh makes one, less Search: one executable, its
    /// Info.plist, signed for the package's own identifier — ad hoc, or with
    /// a Developer ID identity when one is named.
    private func package(id: String = "test", version: Int = 1,
                         api: Int = SearchDevToolsAPI.version,
                         signWithIdentity identity: String? = nil) throws -> URL {
        let bundle = scratch.appendingPathComponent("\(id).bundle", isDirectory: true)
        try? FileManager.default.removeItem(at: bundle)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"),
                                                withIntermediateDirectories: true)
        // Any Mach-O will do: what is checked is the signature over it.
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: executable(of: bundle))
        let plist: [String: Any] = [
            "CFBundleIdentifier": DevToolsPackages.identifierPrefix + id,
            "CFBundleExecutable": "SearchDevToolsTest",
            "CFBundleName": "DevToolsTest",
            "CFBundlePackageType": "BNDL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": String(version),
            "SearchDevToolsAPI": api,
        ]
        XCTAssertTrue((plist as NSDictionary).write(to: bundle.appendingPathComponent("Contents/Info.plist"),
                                                   atomically: true))
        try sign(bundle, as: DevToolsPackages.identifierPrefix + id, with: identity)
        return bundle
    }

    /// codesign, as build.sh signs a package: the Developer ID's, with the
    /// hardened runtime, or ad hoc when no identity is named.
    private func sign(_ bundle: URL, as identifier: String, with identity: String?) throws {
        let codesign = Process()
        let complaints = Pipe()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--identifier", identifier]
            + (identity.map { ["--options", "runtime", "--sign", $0] } ?? ["--sign", "-"])
            + [bundle.path]
        codesign.standardError = complaints
        try codesign.run()
        try finish(codesign, "codesign \(bundle.lastPathComponent)")
        let said = String(decoding: complaints.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(codesign.terminationStatus, 0, "codesign signed \(bundle.lastPathComponent): \(said)")
    }

    /// A Developer ID Application identity from the keychain, if there is one:
    /// the first, as build.sh takes it.
    private func developerIDIdentity() throws -> String {
        let security = Process()
        let listed = Pipe()
        security.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        security.arguments = ["find-identity", "-v", "-p", "codesigning"]
        security.standardOutput = listed
        try security.run()
        try finish(security, "security find-identity")
        let identities = String(decoding: listed.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let identity = identities.split(separator: "\"").map(String.init)
            .first { $0.hasPrefix("Developer ID Application: ") }
        try XCTSkipIf(identity == nil, "no Developer ID Application certificate in this Mac's keychain")
        return try XCTUnwrap(identity)
    }

    /// Waits for a command, and stops it rather than hang: a signing asked for
    /// by a keychain dialog nobody is there to answer ends the test, not the
    /// run.
    private func finish(_ process: Process, _ what: String) throws {
        let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            throw XCTSkip("\(what) didn't finish")
        }
    }

    private func executable(of bundle: URL) -> URL {
        bundle.appendingPathComponent("Contents/MacOS/SearchDevToolsTest")
    }

    /// Where the first slice of a Mach-O begins: past a universal binary's fat
    /// header, at 0 in a thin one.
    private func firstSlice(of bytes: Data) -> Int {
        func big(_ range: Range<Int>) -> Int { bytes[range].reduce(0) { $0 << 8 | Int($1) } }
        guard bytes.count >= 32 else { return 0 }
        switch big(0..<4) {
        case 0xca_fe_ba_be: return big(16..<20)   // FAT_MAGIC: offset after cputype, cpusubtype
        case 0xca_fe_ba_bf: return big(16..<24)   // FAT_MAGIC_64: the offset is eight bytes
        default: return 0                        // a thin binary starts at its first byte
        }
    }

    private func offer(id: String = "test", version: Int = 1, api: Int = SearchDevToolsAPI.version,
                       binary: String) throws -> DevToolsOffer {
        let json: [String: Any] = [
            "id": id, "name": "Developer Tools Test", "summary": "a package for the tests",
            "adds": ["nothing yet"], "version": version, "display": "1.0",
            "url": "https://officecommun.com/search/devtools/DevToolsTest-\(version).zip",
            "sha256": String(repeating: "0", count: 64), "size": 1024, "binary": binary, "api": api,
            "menu": [["id": "test", "title": "Test"]],
        ]
        return try XCTUnwrap(DevToolsOffer(json: json, link: { ($0 as? String).flatMap(URL.init(string:)) }))
    }
}
