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
            "com.apple.developer.icloud-services": ["CloudKit"],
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

    // MARK: - wildcard profiles (Apple TN3125)

    func testWildcardProfileEmitsResolvedBundleIDNeverALiteralStar() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(forkTeam).*",
            "com.apple.developer.team-identifier": forkTeam,
            "com.apple.developer.web-browser.public-key-credential": true,
        ])
        let result = try generate(profile: profile, signerTeam: forkTeam, bundleID: "com.example.search")
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "com.example.search")

        let generated = try entitlements(result.output)
        XCTAssertEqual(generated["com.apple.application-identifier"] as? String,
                       "\(forkTeam).com.example.search")
        let text = String(decoding: try PropertyListSerialization.data(fromPropertyList: generated, format: .xml, options: 0), as: UTF8.self)
        XCTAssertFalse(text.contains("*"), "entitlements must never contain a literal wildcard: \(text)")
    }

    func testPrefixWildcardProfileAcceptsMatchingBundleIDAndRejectsOther() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(forkTeam).com.example.*",
            "com.apple.developer.team-identifier": forkTeam,
        ])
        let accepted = try generate(profile: profile, signerTeam: forkTeam, bundleID: "com.example.search")
        XCTAssertEqual(accepted.status, 0, accepted.stderr)
        XCTAssertEqual(accepted.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "com.example.search")
        let generated = try entitlements(accepted.output)
        XCTAssertEqual(generated["com.apple.application-identifier"] as? String,
                       "\(forkTeam).com.example.search")

        let rejected = try generate(profile: profile, signerTeam: forkTeam, bundleID: "com.other.search")
        XCTAssertNotEqual(rejected.status, 0, "a bundle id outside the wildcard prefix must fail")
        XCTAssertTrue(rejected.stderr.contains("bundle id mismatch"), rejected.stderr)
        XCTAssertTrue(rejected.stderr.contains("com.other.search"), rejected.stderr)
        XCTAssertTrue(rejected.stderr.contains("com.example.*"), rejected.stderr)
    }

    // MARK: - ship guards

    func testShipPasskeysCheckRejectsProfileWithoutEntitlementUnlessAllowed() throws {
        let withoutPasskeys = try writeProfile([
            "com.apple.application-identifier": "\(forkTeam).com.example.search",
            "com.apple.developer.team-identifier": forkTeam,
        ])
        let generated = try generate(profile: withoutPasskeys, signerTeam: forkTeam)
        XCTAssertEqual(generated.status, 0, generated.stderr)

        let rejected = try runBuild(
            ["--check-passkeys-entitlement", generated.output.path],
            environment: ["SEARCH_ALLOW_NO_PASSKEYS": ""]
        )
        XCTAssertNotEqual(rejected.status, 0, "ship must reject entitlements without the passkeys entitlement")
        XCTAssertTrue(rejected.stderr.contains("com.apple.developer.web-browser.public-key-credential"), rejected.stderr)

        let allowed = try runBuild(
            ["--check-passkeys-entitlement", generated.output.path],
            environment: ["SEARCH_ALLOW_NO_PASSKEYS": "1"]
        )
        XCTAssertEqual(allowed.status, 0, allowed.stderr)

        let withPasskeys = try writeProfile([
            "com.apple.application-identifier": "\(forkTeam).com.example.search",
            "com.apple.developer.team-identifier": forkTeam,
            "com.apple.developer.web-browser.public-key-credential": true,
        ])
        let generatedWith = try generate(profile: withPasskeys, signerTeam: forkTeam)
        XCTAssertEqual(generatedWith.status, 0, generatedWith.stderr)
        let accepted = try runBuild(
            ["--check-passkeys-entitlement", generatedWith.output.path],
            environment: ["SEARCH_ALLOW_NO_PASSKEYS": ""]
        )
        XCTAssertEqual(accepted.status, 0, accepted.stderr)
    }

    // MARK: - identity / subject parsing

    func testSubjectOUParsingHandlesMultilineAndCommaFormats() throws {
        let multiline = """
        subject=
            UID=84JSP4VCPF
            CN=Apple Development: Hunter Yeagley (7K4KS8X2DG)
            OU=\(forkTeam)
            O=Hunter Yeagley
            C=US
        """
        let multilineResult = try runBuild(["--team-from-subject", multiline])
        XCTAssertEqual(multilineResult.status, 0, multilineResult.stderr)
        XCTAssertEqual(multilineResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines), forkTeam)

        let comma = "subject=UID=84JSP4VCPF, CN=Apple Development: Hunter Yeagley (7K4KS8X2DG), OU=\(forkTeam), O=Hunter Yeagley, C=US"
        let commaResult = try runBuild(["--team-from-subject", comma])
        XCTAssertEqual(commaResult.status, 0, commaResult.stderr)
        XCTAssertEqual(commaResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines), forkTeam)

        let identity = "Developer ID Application: Hunter Yeagley (\(forkTeam))"
        let identityResult = try runBuild(["--identity-team", identity])
        XCTAssertEqual(identityResult.status, 0, identityResult.stderr)
        XCTAssertEqual(identityResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines), forkTeam)
    }

    func testAdHocIdentitiesAreRecognizedAndRejectedForShip() throws {
        for identity in ["", "-"] {
            let kind = try runBuild(["--is-adhoc", identity])
            XCTAssertEqual(kind.status, 0, kind.stderr)
            XCTAssertEqual(kind.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "adhoc")

            let team = try runBuild(["--identity-team", identity])
            XCTAssertNotEqual(team.status, 0, "ad-hoc identity \(identity.debugDescription) has no team")

            let ship = try runBuild(["--check-ship-identity", "ship", identity])
            XCTAssertNotEqual(ship.status, 0, "ship must reject ad-hoc identity \(identity.debugDescription)")
            XCTAssertTrue(ship.stderr.contains("ad-hoc"), ship.stderr)
        }

        let developerID = "Developer ID Application: Hunter Yeagley (\(forkTeam))"
        let kind = try runBuild(["--is-adhoc", developerID])
        XCTAssertEqual(kind.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "developer-id")
        let ship = try runBuild(["--check-ship-identity", "ship", developerID])
        XCTAssertEqual(ship.status, 0, ship.stderr)
        let dmg = try runBuild(["--check-ship-identity", "dmg", "-"])
        XCTAssertEqual(dmg.status, 0, dmg.stderr)

        // Hermetic PATH fixture so discovery always finds a Developer ID cert
        // even on CI hosts with an empty keychain: proves unset discovers it
        // while explicitly empty SEARCH_SIGN_IDENTITY="" stays empty (ad-hoc).
        let bin = scratch.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fakeSecurity = bin.appendingPathComponent("security")
        try """
        #!/bin/sh
        echo '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Test Signer (\(forkTeam))"'
        """.write(to: fakeSecurity, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSecurity.path)
        let pathEnv = bin.path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")

        let resolvedUnset = try runBuild(["--resolve-identity"], environment: ["PATH": pathEnv], unset: ["SEARCH_SIGN_IDENTITY"])
        XCTAssertEqual(resolvedUnset.status, 0, resolvedUnset.stderr)
        XCTAssertEqual(resolvedUnset.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                       "Developer ID Application: Test Signer (\(forkTeam))")

        let resolvedEmpty = try runBuild(["--resolve-identity"], environment: ["PATH": pathEnv, "SEARCH_SIGN_IDENTITY": ""])
        XCTAssertEqual(resolvedEmpty.status, 0, resolvedEmpty.stderr)
        XCTAssertEqual(resolvedEmpty.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "")

        let resolvedDash = try runBuild(["--resolve-identity"], environment: ["PATH": pathEnv, "SEARCH_SIGN_IDENTITY": "-"])
        XCTAssertEqual(resolvedDash.status, 0, resolvedDash.stderr)
        XCTAssertEqual(resolvedDash.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "-")
    }

    func testDocumentsOnlyICloudProfileDoesNotClaimCloudKit() throws {
        let profile = try writeProfile([
            "com.apple.application-identifier": "\(forkTeam).com.huntsyea.search",
            "com.apple.developer.team-identifier": forkTeam,
            "com.apple.developer.web-browser.public-key-credential": true,
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.huntsyea.search"],
            "com.apple.developer.icloud-services": ["CloudDocuments"],
            "com.apple.developer.icloud-container-environment": "Production",
            "com.apple.developer.aps-environment": "production",
        ])
        let result = try generate(profile: profile, signerTeam: forkTeam)
        XCTAssertEqual(result.status, 0, result.stderr)
        let generated = try entitlements(result.output)
        XCTAssertEqual(generated["com.apple.developer.web-browser.public-key-credential"] as? Bool, true)
        for key in [
            "com.apple.developer.icloud-container-identifiers",
            "com.apple.developer.icloud-services",
            "com.apple.developer.icloud-container-environment",
            "com.apple.developer.aps-environment",
        ] {
            XCTAssertNil(generated[key], "Documents-only iCloud profile must not emit \(key)")
        }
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

    private struct CommandResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func runBuild(_ arguments: [String], environment: [String: String] = [:], unset: [String] = []) throws -> CommandResult {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.currentDirectoryURL = repoRoot
        process.arguments = [repoRoot.appendingPathComponent("build.sh").path] + arguments
        var env = ProcessInfo.processInfo.environment
        for key in unset { env.removeValue(forKey: key) }
        for (key, value) in environment { env[key] = value }
        process.environment = env
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            XCTFail("build.sh didn't finish")
        }
        let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return CommandResult(status: process.terminationStatus, stdout: out, stderr: err)
    }

    private func generate(profile: URL, signerTeam: String, bundleID: String = "") throws -> HelperResult {
        let output = scratch.appendingPathComponent("entitlements-\(UUID().uuidString).plist")
        let result = try runBuild([
            "--generate-entitlements",
            profile.path,
            repoRoot.appendingPathComponent("Search.entitlements").path,
            output.path,
            signerTeam,
            bundleID,
        ])
        return HelperResult(status: result.status, stdout: result.stdout, stderr: result.stderr, output: output)
    }

    private func entitlements(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try XCTUnwrap(plist as? [String: Any], "generated entitlements are a valid plist dictionary")
    }
}
