import AppKit
import WebKit
import XCTest
@testable import Search

/// Whether an extension's worker runs, and bringing back the ones WebKit
/// left dead. The kept-registration failure is WebKit's own and happens in
/// its default store, so every harness here is one launch of the browser on
/// that store; a test's launches share a fresh host so no other test's
/// registrations are in the way.
@available(macOS 15.4, *)
@MainActor
final class ExtensionWorkersTests: XCTestCase {
    private var folder: URL!
    private var harnesses: [WorkerHarness] = []

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        folder = FileManager.default.temporaryDirectory.appendingPathComponent("worker-ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"manifest_version": 3, "name": "Worker test", "version": "1.0", "description": "A made-up extension with a worker, for Search's tests.", "background": {"service_worker": "worker.js"}}"#
            .write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "self.started = Date.now();\nchrome.runtime.onMessage.addListener((message, sender, respond) => { respond(\"pong \" + self.started); });\n"
            .write(to: folder.appendingPathComponent("worker.js"), atomically: true, encoding: .utf8)
        try "<!doctype html><p>page</p>"
            .write(to: folder.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        try ExtensionShims.prepare(folder, fresh: true)
    }

    override func tearDown() async throws {
        // This launch's extensions go first, so the next test's clearing and
        // relaunches don't reach into them.
        harnesses.forEach { $0.close() }
        harnesses = []
        try? await Task.sleep(for: .milliseconds(500))
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - helpers

    /// A harness for one launch, kept so the test's launches are closed
    /// together in `tearDown`.
    private func launch(patience: Duration = .seconds(3), reviveEvery: TimeInterval = 60, networkProcess: (() -> pid_t)? = nil) -> WorkerHarness {
        let harness = WorkerHarness(folder: folder, patience: patience, reviveEvery: reviveEvery, networkProcess: networkProcess)
        harnesses.append(harness)
        return harness
    }

    /// Stands for quitting and opening Search: WebKit's network process
    /// starts afresh and the registrations it kept are still there.
    private func relaunch() async {
        _ = WKWebsiteDataStore.default().perform(NSSelectorFromString("_terminateNetworkProcess"))
        try? await Task.sleep(for: .milliseconds(500))
    }

    private func eventually(within seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// A host of its own for each test: lowercase letters, so the extension's
    /// origin can't be confused with another test's.
    private func freshHost() -> String {
        let letters = String(UUID().uuidString.prefix(8).lowercased().filter(\.isLetter))
        return ("w" + letters).padding(toLength: 8, withPad: "x", startingAt: 0)
    }
    // MARK: - tests

    func testAWorkerKeptFromTheLastLaunchIsRevived() async throws {
        let host = freshHost()

        let first = launch()
        await first.workers.forgetKept()
        let firstContext = try await first.load(host)
        let firstAnswer = try await first.ask(host)
        XCTAssertTrue(firstAnswer.hasPrefix("pong"), firstAnswer)
        try? first.controller.unload(firstContext)
        first.workers.unloaded(host)

        await relaunch()

        let second = launch()
        _ = try await second.load(host)
        let dead = try await second.ask(host)
        // Within one process WebKit now and then starts the kept worker after all;
        // then there is nothing dead to bring back, and this run proves nothing.
        if dead.hasPrefix("pong") { throw XCTSkip("WebKit started the kept worker this time") }
        XCTAssertEqual(dead, "undefined", "a kept registration's worker answered neither nothing nor pong")
        let didRevive = await eventually(within: 10) { second.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(second.revives)")
        XCTAssertEqual(second.revives.first?.reason, "its worker didn't start", "revived: \(second.revives)")
        let revived = try await second.ask(host)
        XCTAssertTrue(revived.hasPrefix("pong"), revived)
    }

    func testForgettingAtLaunchLeavesNothingToRevive() async throws {
        let host = freshHost()

        let first = launch()
        await first.workers.forgetKept()
        let firstContext = try await first.load(host)
        let firstAnswer = try await first.ask(host)
        XCTAssertTrue(firstAnswer.hasPrefix("pong"), firstAnswer)
        try? first.controller.unload(firstContext)
        first.workers.unloaded(host)

        await relaunch()

        let second = launch()
        await second.workers.forgetKept()
        _ = try await second.load(host)
        let answer = try await second.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)
        try? await Task.sleep(for: .seconds(4))
        XCTAssertTrue(second.revives.isEmpty, "revived: \(second.revives)")
    }

    func testWebKitsNetworkProcessStartingAgainRevivesWorkers() async throws {
        let host = freshHost()

        let harness = launch()
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        await relaunch()

        let didRevive = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(harness.revives)")
        // When the network process starts again with a worker running, WebKit
        // may also report backgroundContentFailedToLoad on the context. Either
        // sign leads to the one revive, and both are right.
        XCTAssertTrue(["WebKit's network process started again", "its worker failed to start"].contains(harness.revives.first?.reason ?? ""), "revived: \(harness.revives)")
        let revived = try await harness.ask(host)
        XCTAssertTrue(revived.hasPrefix("pong"), revived)
    }

    func testAWorkerThatStartsIsLeftAlone() async throws {
        let host = freshHost()

        let harness = launch()
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        try? await Task.sleep(for: .seconds(4))
        XCTAssertTrue(harness.revives.isEmpty, "revived: \(harness.revives)")
    }

    func testLoadedBeforeIsTheSecondLoadOfARun() async throws {
        let host = freshHost()

        let harness = launch()
        await harness.workers.forgetKept()
        let first = try await harness.load(host)
        XCTAssertFalse(harness.workers.loadedBefore(host))

        try? harness.controller.unload(first)
        harness.workers.unloaded(host)
        let second = try await harness.load(host)
        XCTAssertTrue(harness.workers.loadedBefore(host))

        try? harness.controller.unload(second)
        harness.workers.unloaded(host, removed: true)
        _ = try await harness.load(host)
        XCTAssertFalse(harness.workers.loadedBefore(host))
    }

    func testTheNetworkProcessWatchAloneRevives() async throws {
        let host = freshHost()
        var pid: pid_t = 100

        let harness = launch(patience: .seconds(60), networkProcess: { pid })
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        pid = 200
        let didRevive = await eventually(within: 5) { harness.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(harness.revives)")
        XCTAssertEqual(harness.revives.first?.reason, "WebKit's network process started again", "revived: \(harness.revives)")
        let revived = try await harness.ask(host)
        XCTAssertTrue(revived.hasPrefix("pong"), revived)
    }

    func testANetworkRestartWithinTheMinuteIsDeferredNotLost() async throws {
        let host = freshHost()
        var pid: pid_t = 100

        let harness = launch(patience: .seconds(60), reviveEvery: 3, networkProcess: { pid })
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        pid = 200
        let first = await eventually(within: 5) { harness.revives.count == 1 }
        XCTAssertTrue(first, "revived: \(harness.revives)")

        pid = 300
        let tooSoon = await eventually(within: 1) { harness.revives.count == 2 }
        XCTAssertFalse(tooSoon, "revived: \(harness.revives)")

        // Generous: on a busy Mac the wait for the minute, here three seconds, can run long.
        let later = await eventually(within: 20) { harness.revives.count == 2 }
        XCTAssertTrue(later, "revived: \(harness.revives)")
        XCTAssertEqual(harness.revives.last?.reason, "WebKit's network process started again", "revived: \(harness.revives)")
        let revived = try await harness.ask(host)
        XCTAssertTrue(revived.hasPrefix("pong"), revived)
    }

    func testAnExtensionThatCantStartIsGivenUpOn() async throws {
        let host = freshHost()

        let harness = launch(reviveEvery: 4)
        harness.silent.insert(host)
        await harness.workers.forgetKept()
        _ = try await harness.load(host)

        let didRevive = await eventually(within: 6) { harness.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(harness.revives)")
        XCTAssertEqual(harness.revives.first?.reason, "its worker didn't start", "revived: \(harness.revives)")

        try? await Task.sleep(for: .seconds(4 + 3 + 2))
        XCTAssertEqual(harness.revives.count, 1, "revived: \(harness.revives)")
    }

    func testEveryExtensionWithAWorkerIsRevived() async throws {
        let hostA = freshHost()
        let hostB = freshHost()

        let harness = launch()
        await harness.workers.forgetKept()
        _ = try await harness.load(hostA)
        _ = try await harness.load(hostB)
        let answerA = try await harness.ask(hostA)
        XCTAssertTrue(answerA.hasPrefix("pong"), answerA)
        let answerB = try await harness.ask(hostB)
        XCTAssertTrue(answerB.hasPrefix("pong"), answerB)

        await relaunch()

        let didRevive = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(harness.revives)")
        XCTAssertEqual(Set(harness.revives.first?.ids ?? []), Set([hostA, hostB]), "revived: \(harness.revives)")
        let revivedA = try await harness.ask(hostA)
        XCTAssertTrue(revivedA.hasPrefix("pong"), revivedA)
        let revivedB = try await harness.ask(hostB)
        XCTAssertTrue(revivedB.hasPrefix("pong"), revivedB)
    }

    // A revive is the owner's until its reload returns, and the app's reload
    // now waits for the extension to be loaded again (`Extensions.revive` is
    // async: session storage read, unload, load). Its state has to hold across
    // that wait, or the two things below go wrong.
    func testAReviveLastsUntilItsReloadReturns() async throws {
        let host = freshHost()

        let harness = launch(patience: .seconds(60), reviveEvery: 1)
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        // The reload loads the extension and then stays here, as the app's
        // does while it gives back what the extension kept.
        harness.holdReload = true
        harness.workers.workerLost(host, because: "its worker stopped answering")
        let started = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(started, "revived: \(harness.revives)")
        let held = await eventually(within: 10) { harness.reloadHeld }
        XCTAssertTrue(held, "the reload returned before the extension was loaded again")

        // An extension loaded after it was all the revive was waiting for.
        let other = freshHost()
        _ = try await harness.load(other)
        XCTAssertTrue(harness.reloadHeld, "the reload returned while the extension was still loading")

        // The minute since the last revival passes while the reload is still
        // running: a worker found gone now waits for that reload instead of
        // starting a second revive on top of it.
        try? await Task.sleep(for: .seconds(2))
        XCTAssertTrue(harness.reloadHeld, "the reload returned while the extension was still loading")
        harness.workers.workerLost(other, because: "its worker stopped answering")
        let second = await eventually(within: 2) { harness.revives.count == 2 }
        XCTAssertFalse(second, "a revive in flight was joined by another: \(harness.revives)")
        XCTAssertTrue(harness.reloadHeld, "the reload returned while the extension was still loading")

        harness.holdReload = false
        let finished = await eventually(within: 10) { !harness.reloadHeld }
        XCTAssertTrue(finished, "the reload didn't return")
    }

    // A load that happens during a revive is the revive's own, not a fresh
    // one: the worker the revive left dead is given up on, not tried again.
    func testALoadDuringAReviveKeepsWhatTheOwnerKnowsOfTheWorker() async throws {
        let host = freshHost()

        let harness = launch(patience: .seconds(60), reviveEvery: 3)
        harness.silent.insert(host)
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        harness.holdReload = true
        harness.workers.workerLost(host, because: "its worker stopped answering")
        let started = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(started, "revived: \(harness.revives)")
        // `loaded` has run for this revive (the harness loads it), and the
        // reload it belongs to hasn't returned.
        let held = await eventually(within: 10) { harness.reloadHeld }
        XCTAssertTrue(held, "the reload returned before the extension was loaded again")

        // The page asks again, in the moment after that load. Taken as the
        // revive's own load, the worker is given up on and nothing restarts
        // it; taken for a fresh one, the minute only defers a second revive —
        // which then runs, since this worker never says it started.
        harness.workers.workerLost(host, because: "its worker didn't start")
        harness.holdReload = false
        let finished = await eventually(within: 10) { !harness.reloadHeld }
        XCTAssertTrue(finished, "the reload didn't return")
        try? await Task.sleep(for: .seconds(3 + 5))
        XCTAssertEqual(harness.revives.count, 1, "a worker given up on was revived again: \(harness.revives)")
    }

    // MARK: - what a page's shim asks for

    // A page's shim that finds the worker gone (or that WebKit won't start
    // one for) says so and nothing more: ExtensionWorkers decides whether
    // anything is done, and its policy holds however many pages ask.
    func testAShimsReviveRequestGoesThroughTheOneOwner() async throws {
        let host = freshHost()
        let other = freshHost()

        let harness = launch(reviveEvery: 3)
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        _ = try await harness.load(other)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)
        let otherAnswer = try await harness.ask(other)
        XCTAssertTrue(otherAnswer.hasPrefix("pong"), otherAnswer)

        harness.workers.workerLost(host, because: "its worker stopped answering")
        let didRevive = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(harness.revives)")
        XCTAssertEqual(harness.revives.first?.reason, "its worker stopped answering", "revived: \(harness.revives)")
        // The owner's revival clears the registrations that leave workers
        // stopped, so every extension with one is loaded again — not the one
        // the page asked about alone.
        XCTAssertEqual(harness.revives.first?.ids, [host, other].sorted(), "revived: \(harness.revives)")

        let revived = try await harness.ask(host)
        XCTAssertTrue(revived.hasPrefix("pong"), revived)
    }

    func testAShimsReviveRequestsInFlightShareOneRevive() async throws {
        let host = freshHost()

        let harness = launch()
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        // Pages that found it gone together share the one revival in flight.
        harness.workers.workerLost(host, because: "its worker stopped answering")
        harness.workers.workerLost(host, because: "its worker stopped answering")
        let didRevive = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(didRevive, "revived: \(harness.revives)")
        XCTAssertEqual(harness.revives.count, 1, "revived: \(harness.revives)")
    }

    func testAShimsReviveRequestWithinTheMinuteIsNotActedOn() async throws {
        let host = freshHost()

        let harness = launch(reviveEvery: 5)
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        harness.workers.workerLost(host, because: "its worker didn't start")
        let first = await eventually(within: 10) { harness.revives.count == 1 }
        XCTAssertTrue(first, "revived: \(harness.revives)")
        let revived = try await harness.ask(host)
        XCTAssertTrue(revived.hasPrefix("pong"), revived)

        // The minute since the last revival hasn't passed, so a page finding
        // the worker gone again doesn't restart the extension a second time.
        harness.workers.workerLost(host, because: "its worker stopped answering")
        let again = await eventually(within: 1) { harness.revives.count == 2 }
        XCTAssertFalse(again, "revived: \(harness.revives)")
    }

    // A page of an extension that is no longer loaded can't set anything
    // going, whatever it says.
    func testAShimsReviveRequestForAnUnloadedExtensionIsIgnored() async throws {
        let host = freshHost()

        let harness = launch(reviveEvery: 3)
        await harness.workers.forgetKept()
        _ = try await harness.load(host)
        let answer = try await harness.ask(host)
        XCTAssertTrue(answer.hasPrefix("pong"), answer)

        harness.close()
        harness.workers.workerLost(host, because: "its worker stopped answering")
        let didRevive = await eventually(within: 3) { !harness.revives.isEmpty }
        XCTAssertFalse(didRevive, "revived: \(harness.revives)")
    }

    // WebKit keeps in memory what an extension loaded, by address, and the
    // addresses don't change with its files, so without `ExtensionFiles.replace`
    // dropping that memory, a reloaded extension ran its old scripts.
    func testReplacingAnExtensionsFilesRunsTheNewScripts() async throws {
        try "window.pageVersion = \"v1\";\n"
            .write(to: folder.appendingPathComponent("page.js"), atomically: true, encoding: .utf8)
        try "<!doctype html><p>page</p><script src=\"page.js\"></script>"
            .write(to: folder.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        try ExtensionShims.prepare(folder, fresh: true)

        let harness = launch()
        await harness.workers.forgetKept()
        let host = freshHost()
        let first = try await harness.load(host)

        let firstPong = try await harness.ask(host)
        XCTAssertTrue(firstPong.hasPrefix("pong"), firstPong)
        let firstVersion = try await harness.evaluate(host, "return String(window.pageVersion)")
        XCTAssertEqual(firstVersion, "v1", firstVersion)

        let staged = folder.deletingLastPathComponent().appendingPathComponent("staged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: staged)
        try "self.started = Date.now();\nchrome.runtime.onMessage.addListener((message, sender, respond) => { respond(\"v2 \" + self.started); });\n"
            .write(to: staged.appendingPathComponent("worker.js"), atomically: true, encoding: .utf8)
        try "window.pageVersion = \"v2\";\n"
            .write(to: staged.appendingPathComponent("page.js"), atomically: true, encoding: .utf8)
        try ExtensionShims.prepare(staged, fresh: true)

        try await ExtensionFiles.replace(staged, at: folder, in: .default())
        defer { try? FileManager.default.removeItem(at: staged) }

        try? harness.controller.unload(first)
        harness.workers.unloaded(host)
        _ = try await harness.load(host)

        let secondPong = try await harness.ask(host)
        XCTAssertTrue(secondPong.hasPrefix("v2"), secondPong)
        let secondVersion = try await harness.evaluate(host, "return String(window.pageVersion)")
        XCTAssertEqual(secondVersion, "v2", secondVersion)
    }

    // MARK: - the app's own revive

    // The harness above reloads through a closure of its own, so work started
    // and forgotten inside the app's revive would go unseen. This drives the
    // app's own: `workerMonitor` → `Extensions.revive`, which reads what the
    // extension kept, unloads it, loads it again and gives what it kept back —
    // three awaits, held at the first and last by `sessionStorageForTests`
    // and `restoreSessionStorageForTests`. The monitor holds a revive open
    // until all three have returned. Let go of early, it takes the load that
    // follows for a fresh one and starts a second revive on top of the first.
    func testTheAppsOwnReviveHoldsTheMonitorsRecoveryUntilItsLastAwaitReturns() async throws {
        let extensions = Extensions.shared
        XCTAssertNil(extensions.sessionStorageForTests, "another test left a revive's session storage hooked")
        XCTAssertTrue(extensions.installed.isEmpty, "this launch has extensions of its own to answer for")
        guard extensions.installed.isEmpty else { return }

        let host = freshHost()
        // The app's monitor on a test's clock: a worker given a long time to
        // start, so nothing of the launch's own makes a revive, and one that
        // may be brought back every two seconds, so a revive let go of early
        // shows itself in seconds.
        extensions.workerPolicyForTests = (patience: .seconds(60), reviveEvery: 2)
        let capture = ReviveGate()
        let restore = ReviveGate()
        capture.hold()
        restore.hold()
        extensions.sessionStorageForTests = { _ in
            await capture.reach()
            return ["kept": "1"]
        }
        extensions.restoreSessionStorageForTests = { _, _ in await restore.reach() }
        defer {
            capture.release()
            restore.release()
            extensions.restoreSessionStorageForTests = nil
            extensions.sessionStorageForTests = nil
            extensions.forgetForTests(host)
            extensions.workerPolicyForTests = nil
        }

        let loaded = await extensions.loadForTests(host, from: folder)
        let context = try XCTUnwrap(loaded, "the app couldn't load the test's own extension")
        XCTAssertTrue(extensions.contexts[host] === context)
        // Its worker is running, as the app's is once it has said so: what
        // waits for the minute is a worker that isn't.
        extensions.workerMonitor.started(host)

        extensions.workerMonitor.workerLost(host, because: "its worker stopped answering")
        let reading = await eventually(within: 10) { capture.reached == 1 }
        XCTAssertTrue(reading, "the app's revive never read what the extension kept")
        XCTAssertTrue(capture.isHolding)
        // Nothing of the reload has begun: the extension is still loaded, and
        // no restart is noted.
        XCTAssertTrue(restarts(host, of: extensions).isEmpty, "\(extensions.errors[host] ?? [])")
        XCTAssertTrue(context.isLoaded)

        // The two things the monitor gets wrong if the revive was let go of
        // here: a load during the revive is taken for a fresh one — this one
        // as well as the reload's own — and a worker found gone again starts
        // another revive instead of waiting for this one. Asked inside the
        // minute, so a monitor that let go defers, and revives two seconds on.
        extensions.workerMonitor.loaded(context)
        extensions.workerMonitor.workerLost(host, because: "its worker didn't start")
        try? await Task.sleep(for: .seconds(3))
        XCTAssertEqual(capture.reached, 1, "a load during a revive was taken for a fresh one: \(capture.reached) revives")
        XCTAssertTrue(capture.isHolding, "the app's revive returned before it had read what the extension kept")
        XCTAssertEqual(restore.reached, 0, "the app's revive gave back what it kept before it read it")
        XCTAssertTrue(restarts(host, of: extensions).isEmpty, "\(extensions.errors[host] ?? [])")

        // Let go, and the app's revive unloads the extension and loads it
        // again, and stays there while it gives back what it kept.
        capture.release()
        let giving = await eventually(within: 15) { restore.reached == 1 }
        XCTAssertTrue(giving, "the app's revive never gave back what the extension kept")
        XCTAssertTrue(restore.isHolding)
        XCTAssertTrue(context.isLoaded, "the extension was not loaded again")
        XCTAssertEqual(restarts(host, of: extensions), ["restarted the extension: its worker stopped answering"],
                       "\(extensions.errors[host] ?? [])")
        XCTAssertEqual(capture.reached, 1, "a second revive started while the first still ran: \(capture.reached)")

        // The same ask made while the give-back runs: the revive is still the
        // monitor's until it returns, so nothing starts now either.
        extensions.workerMonitor.loaded(context)
        extensions.workerMonitor.workerLost(host, because: "its worker didn't start")
        try? await Task.sleep(for: .seconds(3))
        XCTAssertEqual(capture.reached, 1, "a revive still giving back what the extension kept was joined by another: \(capture.reached)")
        XCTAssertTrue(restore.isHolding, "the app's revive returned before it had given back what the extension kept")

        // Only once that has returned does the monitor let go, and the worker
        // it was holding a revive for is brought back in its own.
        restore.release()
        let again = await eventually(within: 15) { capture.reached == 2 }
        XCTAssertTrue(again, "the monitor never let go of the revive it had finished: \(capture.reached) revives")
        let second = await eventually(within: 15) { restore.reached == 2 }
        XCTAssertTrue(second, "the second revive never returned: \(restore.reached)")
    }

    /// What the app noted of restarts of `id`.
    private func restarts(_ id: String, of extensions: Extensions) -> [String] {
        (extensions.errors[id] ?? []).filter { $0.hasPrefix("restarted the extension") }
    }
}

/// One launch of the browser: a controller on WebKit's default store, an
/// `ExtensionWorkers` reloading through it, and a delegate that answers the
/// shim the way the app's own does.
@available(macOS 15.4, *)
@MainActor
private final class WorkerHarness: NSObject, WKWebExtensionControllerDelegate, WKNavigationDelegate {
    let folder: URL
    let controller: WKWebExtensionController
    let patience: Duration
    let reviveEvery: TimeInterval
    let networkProcess: (() -> pid_t)?
    /// The `(ids, reason)` of each revive, in order.
    var revives: [(ids: [String], reason: String)] = []
    var contexts: [String: WKWebExtensionContext] = [:]
    /// Hosts whose worker never says it started — a worker that can't start.
    var silent: Set<String> = []
    /// Keeps a revive's reload from returning once its extensions are loaded,
    /// as the app's does while it gives back what they kept.
    var holdReload = false
    /// True while a reload has loaded its extensions and hasn't returned.
    private(set) var reloadHeld = false

    private var pages: [WKWebView] = []
    private var waiting: [ObjectIdentifier: CheckedContinuation<Void, Never>] = [:]
    private var finished: Set<ObjectIdentifier> = []
    private var lastNavigationError: Error?
    /// WebKit suspends a page that is in no window; an extension's pages live
    /// in one in the app, so its page is put in one here too. Not shown.
    private var window: NSWindow?

    init(folder: URL, patience: Duration = .seconds(3), reviveEvery: TimeInterval = 60, networkProcess: (() -> pid_t)? = nil) {
        self.folder = folder
        self.patience = patience
        self.reviveEvery = reviveEvery
        self.networkProcess = networkProcess
        let configuration = WKWebExtensionController.Configuration.default()
        configuration.defaultWebsiteDataStore = .default()
        let views = configuration.webViewConfiguration ?? WKWebViewConfiguration()
        views.preferences.inactiveSchedulingPolicy = .none
        views.websiteDataStore = .default()
        configuration.webViewConfiguration = views
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
    }

    lazy var workers: ExtensionWorkers = ExtensionWorkers(
        store: .default(),
        patience: patience,
        watch: .milliseconds(500),
        reviveEvery: reviveEvery,
        networkProcess: networkProcess
    ) { [weak self] ids, reason in
        guard let self else { return }
        self.revives.append((ids, reason))
        for id in ids {
            guard let context = self.contexts[id] else { continue }
            try? self.controller.unload(context)
            self.workers.unloaded(id)
            _ = try? await self.load(id)
        }
        // The extension is loaded — `loaded` has run — and the reload has not
        // returned yet.
        if self.holdReload {
            self.reloadHeld = true
            while self.holdReload { try? await Task.sleep(for: .milliseconds(20)) }
            self.reloadHeld = false
        }
    }

    @discardableResult
    func load(_ host: String) async throws -> WKWebExtensionContext {
        let found = try await WKWebExtension(resourceBaseURL: folder)
        let context = WKWebExtensionContext(for: found)
        context.uniqueIdentifier = host
        context.baseURL = URL(string: "webkit-extension://\(host)/")!
        for permission in context.webExtension.requestedPermissions {
            context.setPermissionStatus(.grantedExplicitly, for: permission)
        }
        context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        try controller.load(context)
        workers.loaded(context)
        contexts[host] = context
        return context
    }

    /// A test's launch ends with its extensions unloaded, so the next test's
    /// clearing and relaunches don't reach into it.
    func close() {
        for (id, context) in contexts {
            try? controller.unload(context)
            workers.unloaded(id)
        }
        contexts = [:]
        for view in pages { view.removeFromSuperview() }
        pages = []
        window?.orderOut(nil)
    }

    /// A message sent in the moment a worker starts can be answered with
    /// nothing before its listener is there, so one empty answer doesn't say
    /// the worker is dead; one that answers nothing three times running is.
    func ask(_ host: String) async throws -> String {
        let context = try XCTUnwrap(contexts[host])
        let view = try await openPage(context)
        // WebKit's own sendMessage, past the shim's, so the page's own worker
        // check plays no part.
        let script = """
        return await Promise.race([Object.getPrototypeOf(chrome.runtime).sendMessage.call(chrome.runtime, { hi: 1 }).then(String, (e) => "error " + e), new Promise((w) => setTimeout(() => w("late"), 5000))])
        """
        var answer = "undefined"
        for attempt in 0..<3 {
            let result = try await view.callAsyncJavaScript(script, in: nil, contentWorld: .page)
            answer = result as? String ?? String(describing: result)
            if answer != "undefined", answer != "late" { return answer }
            if attempt < 2 { try await Task.sleep(for: .milliseconds(500)) }
        }
        return answer
    }

    /// Runs `script` in a fresh page of the extension (`page.html`) and gives
    /// back what it returned, as a string.
    func evaluate(_ host: String, _ script: String) async throws -> String {
        let context = try XCTUnwrap(contexts[host])
        let view = try await openPage(context)
        let result = try await view.callAsyncJavaScript(script, in: nil, contentWorld: .page)
        return result as? String ?? String(describing: result)
    }

    /// Opens `page.html` in a fresh page of the extension, ready for a script.
    private func openPage(_ context: WKWebExtensionContext) async throws -> WKWebView {
        let view = try makePage(context)
        await waitForPage(view, url: try XCTUnwrap(context.baseURL).appendingPathComponent("page.html"))
        XCTAssertTrue(finished.contains(ObjectIdentifier(view)), "the extension's page didn't load: \(String(describing: view.url)) \(String(describing: lastNavigationError))")
        return view
    }

    private func makePage(_ context: WKWebExtensionContext) throws -> WKWebView {
        let configuration = try XCTUnwrap(context.webViewConfiguration)
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
        if window == nil {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.borderless], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            window = made
        }
        window?.contentView?.addSubview(view)
        pages.append(view)
        view.navigationDelegate = self
        return view
    }

    private func waitForPage(_ view: WKWebView, url: URL) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiting[ObjectIdentifier(view)] = continuation
            view.load(URLRequest(url: url))
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                self?.waiting.removeValue(forKey: ObjectIdentifier(view))?.resume()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished.insert(ObjectIdentifier(webView))
        waiting.removeValue(forKey: ObjectIdentifier(webView))?.resume()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastNavigationError = error
        waiting.removeValue(forKey: ObjectIdentifier(webView))?.resume()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        lastNavigationError = error
        waiting.removeValue(forKey: ObjectIdentifier(webView))?.resume()
    }

    // Plays the part `ExtensionShims.answer` plays in the app.
    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier applicationIdentifier: String?, for extensionContext: WKWebExtensionContext) async throws -> Any? {
        if (message as? [String: Any])?["api"] as? String == "background.started",
           !silent.contains(extensionContext.uniqueIdentifier) {
            workers.started(extensionContext.uniqueIdentifier)
        }
        return ["value": NSNull()]
    }
}

/// A check point in the app's own revive: a revive that reaches it while the
/// gate is held waits there until the test lets it go, and `reached` says how
/// many got this far.
@available(macOS 15.4, *)
@MainActor
private final class ReviveGate {
    private(set) var reached = 0
    private var holding = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// True while a revive waits here.
    var isHolding: Bool { !waiting.isEmpty }

    func hold() { holding = true }

    func reach() async {
        reached += 1
        guard holding else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiting.append(continuation)
        }
    }

    func release() {
        holding = false
        let held = waiting
        waiting = []
        held.forEach { $0.resume() }
    }
}
