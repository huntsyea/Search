import Foundation
import XCTest

/// build.sh turns a provisioning profile into the entitlements an app is
/// signed with: the team and bundle id come from the profile (a fork's own
/// team, never Office Commun's hardcoded ones), the passkey entitlement only
/// when the profile grants it, and iCloud only when the profile names a
/// container. These tests run the script's `--generate-entitlements` helper
/// against synthetic decoded profile plists, so no certificate, CMS blob or
/// real Apple profile is needed.
final class ProvisioningEntitlementsTests: XCTestCase {
    private let upstreamTeam = "7BYKA895MC"
    private let forkTeam = "5J4FVDUC9M"

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("provisioning-entitlements-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: - profile-derived entitlements

    func testUpstreamProfileProducesPasskeysAndICloudEntitlements() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(upstreamTeam).com.officecommun.search",
            "com.apple.developer.team-identifier": upstreamTeam,
            "com.apple.developer.web-browser.public-key-credential": true,
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.officecommun.search"],
            "com.apple.developer.icloud-container-environment": "Production",
            "com.apple.developer.aps-environment": "production",
        ])
        let result = try generate(profile: profile, signerTeam: upstreamTeam)
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "com.officecommun.search")
        XCTAssertTrue(result.stderr.contains("web-browser entitlement enabled from profile"), result.stderr)

        let generated = try entitlements(result.output)
        XCTAssertEqual(generated["com.apple.application-identifier"] as? String,
                       "\(upstreamTeam).com.officecommun.search")
        XCTAssertEqual(generated["com.apple.developer.team-identifier"] as? String, upstreamTeam)
        XCTAssertEqual(generated["com.apple.developer.web-browser.public-key-credential"] as? Bool, true)
        XCTAssertEqual(generated["com.apple.developer.icloud-container-identifiers"] as? [String],
                       ["iCloud.com.officecommun.search"])
        XCTAssertEqual(generated["com.apple.developer.icloud-services"] as? [String], ["CloudKit"])
        XCTAssertEqual(generated["com.apple.developer.icloud-container-environment"] as? String, "Production")
        XCTAssertEqual(generated["com.apple.developer.aps-environment"] as? String, "production")
        for key in [
            "com.apple.security.device.camera",
            "com.apple.security.device.audio-input",
            "com.apple.security.personal-information.location",
            "com.apple.security.personal-information.addressbook",
        ] {
            XCTAssertEqual(generated[key] as? Bool, true, "base entitlement \(key) kept")
        }
    }

    func testForkProfileUsesItsOwnTeamAndBundleIDWithoutOfficeCommunicationsKeys() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(forkTeam).com.huntsyea.search",
            "com.apple.developer.team-identifier": forkTeam,
            "com.apple.developer.web-browser.public-key-credential": true,
        ])
        let result = try generate(profile: profile, signerTeam: forkTeam)
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "com.huntsyea.search",
                       "the bundle id resolves to the profile's app id")
        XCTAssertTrue(result.stderr.contains("web-browser entitlement enabled from profile"), result.stderr)

        let generated = try entitlements(result.output)
        XCTAssertEqual(generated["com.apple.application-identifier"] as? String,
                       "\(forkTeam).com.huntsyea.search")
        XCTAssertEqual(generated["com.apple.developer.team-identifier"] as? String, forkTeam)
        XCTAssertEqual(generated["com.apple.developer.web-browser.public-key-credential"] as? Bool, true)
        for key in [
            "com.apple.security.device.camera",
            "com.apple.security.device.audio-input",
            "com.apple.security.personal-information.location",
            "com.apple.security.personal-information.addressbook",
        ] {
            XCTAssertEqual(generated[key] as? Bool, true, "base entitlement \(key) kept")
        }
        // Nothing of Office Commun's team or iCloud container leaks in.
        XCTAssertFalse(generated.keys.contains { $0.hasPrefix("com.apple.developer.icloud") })
        XCTAssertNil(generated["com.apple.developer.aps-environment"])
        let serialized = try PropertyListSerialization.data(fromPropertyList: generated, format: .xml, options: 0)
        let text = String(decoding: serialized, as: UTF8.self)
        XCTAssertFalse(text.contains(upstreamTeam), "no upstream team id in the fork's entitlements")
    }

    func testProfileWithoutPasskeyEntitlementDoesNotInjectIt() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(upstreamTeam).com.officecommun.search",
            "com.apple.developer.team-identifier": upstreamTeam,
        ])
        let result = try generate(profile: profile, signerTeam: upstreamTeam)
        XCTAssertEqual(result.status, 0, result.stderr)
        let generated = try entitlements(result.output)
        XCTAssertNil(generated["com.apple.developer.web-browser.public-key-credential"])
        XCTAssertFalse(result.stderr.contains("web-browser entitlement enabled"), result.stderr)
    }

    // MARK: - failures that must stop the build loudly

    func testTeamMismatchFailsWithAClearDiagnostic() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(upstreamTeam).com.officecommun.search",
            "com.apple.developer.team-identifier": upstreamTeam,
            "com.apple.developer.web-browser.public-key-credential": true,
        ])
        let result = try generate(profile: profile, signerTeam: forkTeam)
        XCTAssertNotEqual(result.status, 0, "a fork signing upstream entitlements must fail")
        XCTAssertTrue(result.stderr.contains("team mismatch"), result.stderr)
        XCTAssertTrue(result.stderr.contains(upstreamTeam), result.stderr)
        XCTAssertTrue(result.stderr.contains(forkTeam), result.stderr)
    }

    func testExplicitBundleIDMismatchAgainstNonWildcardProfileFails() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(upstreamTeam).com.officecommun.search",
            "com.apple.developer.team-identifier": upstreamTeam,
        ])
        let result = try generate(profile: profile, signerTeam: upstreamTeam, bundleID: "com.huntsyea.search")
        XCTAssertNotEqual(result.status, 0, "a bundle id that doesn't match the profile must fail")
        XCTAssertTrue(result.stderr.contains("bundle id mismatch"), result.stderr)
        XCTAssertTrue(result.stderr.contains("com.huntsyea.search"), result.stderr)
        XCTAssertTrue(result.stderr.contains("com.officecommun.search"), result.stderr)
    }

    // MARK: - helpers

    private struct HelperResult {
        let status: Int32
        let stdout: String
        let stderr: String
        let output: URL
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func writeProfile(_ entitlements: [String: Any]) throws -> URL {
        let url = scratch.appendingPathComponent("profile-\(UUID().uuidString).plist")
        let profile: [String: Any] = ["Entitlements": entitlements]
        let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        try data.write(to: url)
        return url
    }

    private func generate(profile: URL, signerTeam: String, bundleID: String = "") throws -> HelperResult {
        let output = scratch.appendingPathComponent("entitlements-\(UUID().uuidString).plist")
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.currentDirectoryURL = repoRoot
        process.arguments = [
            repoRoot.appendingPathComponent("build.sh").path,
            "--generate-entitlements",
            profile.path,
            repoRoot.appendingPathComponent("Search.entitlements").path,
            output.path,
            signerTeam,
            bundleID,
        ]
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            XCTFail("build.sh --generate-entitlements didn't finish")
        }
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return HelperResult(status: process.terminationStatus, stdout: out, stderr: err, output: output)
    }

    private func entitlements(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try XCTUnwrap(plist as? [String: Any], "generated entitlements are a valid plist dictionary")
    }
}
