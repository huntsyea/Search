import AppKit
import SwiftUI
import WebKit
import XCTest

@testable import Search

@MainActor
final class EaselTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func makeBrowser() -> Browser {
        let profile = Profiles.shared.add(named: "Easel test")
        addTeardownBlock { @MainActor in Profiles.shared.delete(profile.id) }
        return Browser(record: WindowRecord(space: profile.home))
    }

    func testTwoBoardsKeepIndependentTabsAndRestoreFromAddresses() throws {
        let browser = makeBrowser()
        defer { browser.closeAll() }
        browser.newEasel()
        let one = try XCTUnwrap(browser.active)
        let page = try XCTUnwrap(one.page)
        browser.newEasel()
        let two = try XCTUnwrap(browser.active)
        XCTAssertNotEqual(one.id, two.id)
        XCTAssertNotEqual(page.detail, two.page?.detail)
        XCTAssertNotEqual(browser.profileID, Profile.personalID)
        XCTAssertNil(Easels.store(Profile.personalID).documents[try XCTUnwrap(UUID(uuidString: page.detail ?? ""))])
        XCTAssertTrue(browser.show(page) === one)
        let split = browser.prefs.splitView
        browser.prefs.splitView = true
        defer { browser.prefs.splitView = split }
        XCTAssertTrue(browser.canSplit(one, with: two))
        XCTAssertEqual(InternalPage(url: page.url), page)
        let library = browser.show(InternalPage(.easels))
        XCTAssertNotEqual(library.id, one.id)
        XCTAssertNotEqual(library.id, two.id)
        XCTAssertTrue(browser.open(page.url, foreground: true) === one)
        browser.flushSession()
        let restored = Browser(record: browser.record)
        defer { restored.closeAll() }
        XCTAssertEqual(restored.active?.page, page)
        XCTAssertTrue(restored.tabs.contains { $0.page == two.page })
        XCTAssertNil(restored.active?.built)
    }

    func testBoardRoundTripIncludingDrawingAndUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Easels(root: root)
        let id = try XCTUnwrap(store.make())
        let browser = makeBrowser()
        defer { browser.closeAll() }
        let controls = EaselControls()
        let canvas = EaselCanvas(store: store, id: id, controls: controls, browser: browser)
        let manager = try XCTUnwrap(canvas.undoManager)
        manager.groupsByEvent = false
        let origin = CGPoint(x: 30, y: 140)
        var arrow = EaselObject(kind: .arrow, frame: CGRect(origin: origin, size: CGSize(width: 120, height: 60)))
        arrow.points = [.zero, CGPoint(x: 1, y: 1)]
        manager.beginUndoGrouping()
        canvas.commit(arrow)
        manager.endUndoGrouping()
        arrow.frame.origin.x += 60
        manager.beginUndoGrouping()
        canvas.commit(arrow)
        manager.endUndoGrouping()
        manager.undo()
        XCTAssertEqual(store.documents[id]?.visible.first?.frame.origin, origin)
        manager.redo()
        XCTAssertEqual(store.documents[id]?.visible.first?.frame.origin, arrow.frame.origin)
        let reopened = Easels(root: root)
        XCTAssertEqual(reopened.documents[id], store.documents[id])
        let board = try XCTUnwrap(reopened.documents[id])
        XCTAssertNotNil(EaselDrawing.image(board, store: reopened)?.tiffRepresentation)
        XCTAssertTrue(canvas.players.isEmpty)
    }

    func testDrawMoveResizeAndDuplicateOnCanvas() throws {
        let browser = makeBrowser()
        defer { browser.closeAll() }
        let store = Easels.store(browser.profileID)
        let id = try XCTUnwrap(store.make())
        let controls = EaselControls()
        let canvas = EaselCanvas(store: store, id: id, controls: controls, browser: browser)
        let window = NSWindow(
            contentRect: CGRect(x: -10000, y: 0, width: 960, height: 680),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        defer { window.contentView = nil }
        func gesture(_ tool: EaselTool, from start: CGPoint, through points: [CGPoint]) throws {
            controls.tool = tool
            func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            canvas.mouseDown(with: try event(.leftMouseDown, at: start))
            for point in points { canvas.mouseDragged(with: try event(.leftMouseDragged, at: point)) }
            canvas.mouseUp(with: try event(.leftMouseUp, at: points.last ?? start))
        }
        try gesture(.rectangle, from: CGPoint(x: 60, y: 180), through: [CGPoint(x: 170, y: 240)])
        try gesture(.pointer, from: CGPoint(x: 100, y: 210), through: [CGPoint(x: 150, y: 240)])
        try gesture(.pointer, from: CGPoint(x: 220, y: 270), through: [CGPoint(x: 250, y: 290)])
        XCTAssertEqual(canvas.selected?.frame, CGRect(x: 110, y: 210, width: 140, height: 80))
        canvas.duplicateSelection()
        XCTAssertEqual(store.documents[id]?.visible.count, 2)
        canvas.deleteSelection()
        try gesture(.ellipse, from: CGPoint(x: 300, y: 200), through: [CGPoint(x: 385, y: 260)])
        try gesture(.arrow, from: CGPoint(x: 270, y: 215), through: [CGPoint(x: 200, y: 250)])
        XCTAssertEqual(canvas.selected?.points, [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)])
        try gesture(
            .pen, from: CGPoint(x: 80, y: 340),
            through: [
                CGPoint(x: 100, y: 315), CGPoint(x: 125, y: 370), CGPoint(x: 153, y: 339),
            ])
        XCTAssertEqual(canvas.selected?.points.count, 4)
        XCTAssertEqual(store.documents[id]?.visible.map(\.kind), [.rectangle, .ellipse, .arrow, .pen])
    }

    func testTwoMacsMergeObjectsAndFetchAssetsSeparately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = Easels(root: root.appendingPathComponent("A"))
        let b = Easels(root: root.appendingPathComponent("B"))
        let shared = root.appendingPathComponent("shared")
        let id = try XCTUnwrap(a.make())
        let data = Data("an asset".utf8)
        let key = Easels.hash(data)
        try FileManager.default.createDirectory(at: a.assets, withIntermediateDirectories: true)
        try data.write(to: a.assets.appendingPathComponent(key))
        var picture = EaselObject(kind: .image, frame: CGRect(x: 10, y: 20, width: 30, height: 40))
        picture.asset = key
        a.change(id) { $0.objects.append(picture) }
        try await a.syncFolder(shared, device: "a")
        try await b.syncFolder(shared, device: "b")
        XCTAssertEqual(try Data(contentsOf: b.assets.appendingPathComponent(key)), data)
        a.change(id) {
            $0.objects[0].removed = true
            $0.objects[0].modified = Date().addingTimeInterval(2)
        }
        let note = EaselObject(kind: .text, frame: CGRect(x: 4, y: 5, width: 50, height: 50))
        b.change(id) { $0.objects.append(note) }
        try await b.syncFolder(shared, device: "b")
        try await a.syncFolder(shared, device: "a")
        try await b.syncFolder(shared, device: "b")
        XCTAssertEqual(a.documents[id], b.documents[id])
        XCTAssertEqual(a.documents[id]?.visible.map(\.id), [note.id])
        let unrelated = Easels(root: root.appendingPathComponent("other"))
        try await unrelated.syncFolder(root.appendingPathComponent("other-shared"), device: "b")
        XCTAssertTrue(unrelated.boards.isEmpty)
    }

    /// What the disk thread wrote, read back by the test.
    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var main = 0
        private var off = 0

        func record(main isMain: Bool) {
            lock.lock()
            defer { lock.unlock() }
            if isMain { main += 1 } else { off += 1 }
        }

        var onMain: Int {
            lock.lock()
            defer { lock.unlock() }
            return main
        }

        var offMain: Int {
            lock.lock()
            defer { lock.unlock() }
            return off
        }
    }

    /// Reading the folder, merging it and writing this Mac's copy all happen
    /// on a thread of their own: a folder on a slow disk never holds the
    /// window.
    func testTheFolderIsReadOffTheMainThread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Easels(root: root.appendingPathComponent("A"))
        let id = try XCTUnwrap(store.make())
        let phases = Tally()
        EaselSync.diskPhaseForTests = { _ in
            XCTAssertFalse(Thread.isMainThread, "the folder should be read off the main thread")
            phases.record(main: Thread.isMainThread)
        }
        addTeardownBlock { EaselSync.diskPhaseForTests = nil }
        try await store.syncFolder(root.appendingPathComponent("shared"), device: "a")
        XCTAssertEqual(phases.onMain, 0, "no part of the disk phase should run on the main thread")
        XCTAssertEqual(phases.offMain, 1, "and it should run once per sync")
        XCTAssertNotNil(store.documents[id])
    }

    /// A board drawn on while the folder is being read keeps that drawing:
    /// what the folder brings back is merged with the board on screen, never
    /// written over it.
    func testAnEditDrawnWhileTheFolderIsReadIsKept() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Easels(root: root.appendingPathComponent("A"))
        let shared = root.appendingPathComponent("shared")
        let id = try XCTUnwrap(store.make())
        // The other Mac's copy of the same board, in the folder, with a
        // rectangle on it for the sync to bring back.
        let rectangle = EaselObject(kind: .rectangle, frame: CGRect(x: 10, y: 10, width: 40, height: 40))
        var theirs = EaselDocument()
        theirs.id = id
        theirs.title = "From the other Mac"
        theirs.modified = Date().addingTimeInterval(60)
        theirs.objects = [rectangle]
        let other = shared.appendingPathComponent("Easels").appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try JSONEncoder().encode(theirs).write(to: other.appendingPathComponent(id.uuidString + ".json"))
        // Held inside the disk phase: the folder is being read, and the board
        // here is drawn on before the folder's copy comes back.
        let reading = XCTestExpectation(description: "the folder is being read")
        let mayGo = DispatchSemaphore(value: 0)
        EaselSync.diskPhaseForTests = { _ in
            reading.fulfill()
            mayGo.wait()
        }
        addTeardownBlock {
            EaselSync.diskPhaseForTests = nil
            mayGo.signal()
        }
        let syncing = Task { try await store.syncFolder(shared, device: "a") }
        await fulfillment(of: [reading], timeout: 10)
        let note = EaselObject(kind: .text, frame: CGRect(x: 20, y: 80, width: 120, height: 40))
        store.change(id) { $0.objects.append(note) }
        mayGo.signal()
        try await syncing.value
        XCTAssertEqual(
            Set(store.documents[id]?.visible.map(\.id) ?? []), Set([rectangle.id, note.id]),
            "the drawing made while the folder was read should stay")
        XCTAssertEqual(
            Easels(root: store.root).documents[id]?.visible.count, 2,
            "and the board saved here should be the merged one")
    }

    func testCloudObjectBeforeHeaderAndOutOfOrderMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = Easels(root: root.appendingPathComponent("one"))
        let receiver = Easels(root: root.appendingPathComponent("two"))
        let id = try XCTUnwrap(source.make())
        let data = Data(repeating: 0x55, count: Easels.Chunk.size + 194)
        let hash = Easels.hash(data)
        try FileManager.default.createDirectory(at: source.assets, withIntermediateDirectories: true)
        try data.write(to: source.assets.appendingPathComponent(hash))
        var item = EaselObject(kind: .image, frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        item.asset = hash
        source.change(id) { $0.objects.append(item) }
        var records: [String: Data] = [:]
        source.cloudRecords {
            records[$0] = $1
            _ = $2
        }
        for key in records.keys.sorted(by: >) {
            if let chunk = Easels.Chunk(key) {
                try receiver.receive(chunk, data: try XCTUnwrap(source.bytes(for: chunk)))
            } else {
                receiver.applyRecord(key, data: records[key]!)
            }
        }
        XCTAssertEqual(receiver.documents[id]?.visible, [item])
        XCTAssertEqual(receiver.boards.map(\.id), [id])
        XCTAssertEqual(try Data(contentsOf: receiver.assets.appendingPathComponent(hash)), data)
    }

    func testCaptureAnElementAndRegionOnARealPage() async throws {
        let server = try LocalPageServer([
            "/page": .init(
                type: "text/html",
                body: """
                    <!doctype html><style>body{margin:0}#tile{position:absolute;top:40px;left:20px;width:200px;height:100px;background:teal}</style>
                    <button id="tile" onclick="this.textContent='Clicked'">Fixture</button>
                    """)
        ])
        defer { server.stop() }
        let browser = makeBrowser()
        defer { browser.closeAll() }
        let store = Easels.store(browser.profileID)
        let board = try XCTUnwrap(store.make())
        let item = EaselObject(kind: .capture, frame: CGRect(x: 20, y: 140, width: 200, height: 100))
        store.change(board) { $0.objects.append(item) }
        let source = server.url("/page")
        let tab = browser.open(source, foreground: true)
        let web = tab.web
        let window = NSWindow(
            contentRect: CGRect(x: -10000, y: 0, width: 640, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        for _ in 0..<200 where web.url != source || web.isLoading { try await Task.sleep(for: .milliseconds(30)) }
        let ready = try await web.evaluateJavaScript("document.readyState")
        XCTAssertEqual(ready as? String, "complete")

        func pick(_ start: CGPoint, end: CGPoint?) throws {
            EaselCapture.begin(in: browser, target: (board, item.id))
            let overlay = try XCTUnwrap(web.subviews.compactMap { $0 as? EaselCapture }.first)
            func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type, location: overlay.convert(point, to: nil),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            overlay.mouseDown(with: try event(.leftMouseDown, at: start))
            if let end { overlay.mouseDragged(with: try event(.leftMouseDragged, at: end)) }
            overlay.mouseUp(with: try event(.leftMouseUp, at: end ?? start))
        }
        try pick(CGPoint(x: 80, y: 75), end: nil)
        for _ in 0..<200 where store.documents[board]?.visible.first?.clip == nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        let captured = try XCTUnwrap(store.documents[board]?.visible.first)
        let clip = try XCTUnwrap(captured.clip, store.problem ?? "No capture")
        XCTAssertEqual(clip.selector, "#tile")
        XCTAssertEqual(clip.region, CGRect(x: 20, y: 40, width: 200, height: 100))
        XCTAssertNotNil(store.image(captured.asset))
        XCTAssertEqual(browser.active?.page, InternalPage(.easels, board.uuidString))

        let canvas = EaselCanvas(store: store, id: board, controls: EaselControls(), browser: browser)
        window.contentView = canvas
        canvas.play(captured)
        let player = try XCTUnwrap(canvas.players[item.id])
        for _ in 0..<200 where player.web.url != source || player.web.isLoading {
            try await Task.sleep(for: .milliseconds(30))
        }
        let clicked = try await player.web.evaluateJavaScript(
            "document.querySelector('#tile').click(); document.querySelector('#tile').textContent")
        XCTAssertEqual(clicked as? String, "Clicked")
        canvas.pause(item.id)
        XCTAssertTrue(canvas.players.isEmpty)

        browser.select(tab)
        window.contentView = web
        try pick(CGPoint(x: 30, y: 50), end: CGPoint(x: 110, y: 120))
        for _ in 0..<200 where store.documents[board]?.visible.first?.clip?.selector != nil {
            try await Task.sleep(for: .milliseconds(30))
        }
        let region = try XCTUnwrap(store.documents[board]?.visible.first?.clip)
        XCTAssertNil(region.selector)
        XCTAssertEqual(region.region, CGRect(x: 30, y: 50, width: 80, height: 70))
    }

    func testMountedBoardEditsSurviveASecondWindowAndExport() async throws {
        let browser = makeBrowser()
        defer { browser.closeAll() }
        browser.newEasel()
        let id = try XCTUnwrap(browser.active?.page?.detail.flatMap(UUID.init(uuidString:)))
        let store = Easels.store(browser.profileID)
        let page = EaselPage(browser: browser, store: store, detail: id.uuidString)
        let host = NSHostingView(rootView: page)
        let window = NSWindow(
            contentRect: CGRect(x: -10000, y: 0, width: 1180, height: 728),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        func canvas(in view: NSView) -> EaselCanvas? {
            if let found = view as? EaselCanvas { return found }
            return view.subviews.lazy.compactMap { canvas(in: $0) }.first
        }
        for _ in 0..<100 where !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(20)) }
        let title = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(title.selectedRange().length, ("Untitled Easel" as NSString).length)
        title.insertText("Field Notes", replacementRange: title.selectedRange())
        XCTAssertEqual(store.documents[id]?.title, "Field Notes")
        let first = try XCTUnwrap(canvas(in: host))
        XCTAssertTrue(
            first.visibleRect.contains(try XCTUnwrap(store.documents[id]?.titleObject.frame)),
            "The title should be on screen. Visible canvas: \(first.visibleRect)")
        first.finishText()
        var note = EaselObject(kind: .text, frame: CGRect(x: 55, y: 180, width: 265, height: 70))
        note.text = "Observations from the field"
        first.commit(note)
        first.editText(note)
        let second = EaselCanvas(store: store, id: id, controls: EaselControls(), browser: browser)
        note.text = "Updated in the other window"
        second.commit(note)
        first.finishText()
        XCTAssertEqual(store.documents[id]?.visible.first?.text, note.text)
        XCTAssertTrue(first.players.isEmpty)
        let scroll = try XCTUnwrap(first.enclosingScrollView)
        XCTAssertEqual(scroll.magnification * EaselDrawing.width, scroll.contentSize.width, accuracy: 3)
        window.setContentSize(CGSize(width: 430, height: 500))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scroll.magnification * EaselDrawing.width, scroll.contentSize.width, accuracy: 3)
        let board = try XCTUnwrap(store.documents[id])
        let exported = try XCTUnwrap(
            EaselDrawing.image(board, store: store)?.representations.first as? NSBitmapImageRep)
        let png = try XCTUnwrap(exported.representation(using: .png, properties: [:]))
        XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, Int(EaselDrawing.width))
        XCTAssertEqual(Easels(root: store.root).documents[id], board)
    }

    /// Where a pass waits in a test: the hook says it has got here, and the
    /// test lets it go when it has done what the race needs.
    private final class Pause: @unchecked Sendable {
        let held = XCTestExpectation(description: "the pass waits where the test holds it")
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Never>?
        private var heldOnce = false

        /// In the pass: got here, and waiting to be let go. Held once; a pass
        /// that somehow comes again goes past, as `running` keeps it from.
        func wait() async {
            await withCheckedContinuation { (pass: CheckedContinuation<Void, Never>) in
                lock.lock()
                guard !heldOnce else {
                    lock.unlock()
                    pass.resume()
                    return
                }
                heldOnce = true
                waiting = pass
                lock.unlock()
                held.fulfill()
            }
        }

        func release() {
            lock.lock()
            let pass = waiting
            waiting = nil
            lock.unlock()
            pass?.resume()
        }
    }

    /// A profile deleted while a pass waits on the disk is left alone: its
    /// boards, kept per Mac in the folder's copy of its scope, must not be
    /// imported into an Easel store made again for it — `Profiles.delete`
    /// moves no `generation`, so the pass's own check passes where the
    /// profile's liveness check (Sync.carriesOn) does not.
    func testAProfileDeletedWhileThePassWaitsTakesNoEaselStoreBack() async throws {
        let sync = Sync.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pause = Pause()
        addTeardownBlock { @MainActor in
            sync.afterRunForTests = nil
            pause.release()
            sync.turnOff()
            try? FileManager.default.removeItem(at: folder)
        }
        let profile = Profiles.shared.add(named: "Sync test")
        // The pass is held by the test where the disk used to hold it: after
        // its run for this profile, before it comes back for the Easels. The
        // Personal profile's run comes first, and is let past.
        let mine = profile.id
        sync.afterRunForTests = { id in
            guard id == mine else { return }
            await pause.wait()
        }
        let scope = folder.appendingPathComponent(Sync.inside, isDirectory: true)
            .appendingPathComponent(Sync.scope(profile.id), isDirectory: true)
        // The folder's copy of a board another Mac drew in this profile.
        let board = UUID()
        var document = EaselDocument()
        document.id = board
        document.title = "From the other Mac"
        let theirs = scope.appendingPathComponent("Easels").appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: theirs.appendingPathComponent(board.uuidString + ".json"))
        // A bookmark for the pass to take, so that it reaches apply: where the
        // profile goes, while the pass is still in the air.
        let bookmark = Bookmark.site("Shared", URL(string: "https://shared.example/")!)
        let items = SyncItems.bookmarks([bookmark]).mapValues { SyncEntry(v: $0, t: 5_000, d: "other") }
        let file = SyncFile(format: SyncMerge.format, device: "other", name: "Other Mac",
                            scope: Sync.scope(profile.id), written: 5_000, items: items)
        try XCTUnwrap(SyncMerge.encode(file)).write(to: scope.appendingPathComponent("other.json"))

        sync.turnOn(folder)
        sync.pass()
        // Held: the pass has taken the bookmark, written its own file and
        // come back off the disk, and has not yet looked at this profile's
        // Easels. No clock decides this — the pass waits at the barrier.
        await fulfillment(of: [pause.held], timeout: 10)
        XCTAssertTrue(Profiles.shared.list.contains(where: { $0.id == profile.id }),
                      "the profile goes while the pass is in the air")
        XCTAssertNotNil(Profiles.bookmarks(profile.id).roots.first,
                        "and the pass has taken the bookmark it was to take")
        Profiles.shared.delete(profile.id)
        XCTAssertFalse(Profiles.shared.list.contains(where: { $0.id == profile.id }),
                       "the profile should have gone while the pass was in the air")
        pause.release()
        let deadline = Date().addingTimeInterval(10)
        while sync.lastSynced == nil, sync.problem == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(sync.lastSynced, "the pass holds, and then runs to its end")

        let root = Store.folder.appendingPathComponent("Easels").appendingPathComponent(profile.id.uuidString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path),
                       "a deleted profile's Easels must not be made again out of the folder")
        XCTAssertTrue(Easels(root: root).documents.isEmpty, "nor its boards imported back into it")
    }

    /// A profile deleted while the folder's copy of its boards is being read
    /// and written takes no store back: the pass asks `Sync.carriesOn` again
    /// once the disk work is over, before those boards come back here.
    func testAProfileDeletedWhileEaselSyncIsInTheAirTakesNoEaselStoreBack() async throws {
        let sync = Sync.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-easel-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pause = Pause()
        addTeardownBlock { @MainActor in
            sync.duringEaselSyncForTests = nil
            pause.release()
            sync.turnOff()
            try? FileManager.default.removeItem(at: folder)
        }
        let profile = Profiles.shared.add(named: "Easel sync test")
        // Held by the test where the disk used to hold it: after this
        // profile's boards have been read off the main thread, before they
        // come back here. The Personal profile's sync is let past.
        let mine = profile.id
        sync.duringEaselSyncForTests = { id in
            guard id == mine else { return }
            await pause.wait()
        }
        // The folder's copy of a board another Mac drew in this profile: what
        // a store made again for the deleted profile would hold.
        let board = UUID()
        var document = EaselDocument()
        document.id = board
        document.title = "From the other Mac"
        let theirs = folder.appendingPathComponent(Sync.inside, isDirectory: true)
            .appendingPathComponent(Sync.scope(profile.id), isDirectory: true)
            .appendingPathComponent("Easels", isDirectory: true)
            .appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: theirs.appendingPathComponent(board.uuidString + ".json"))

        sync.turnOn(folder)
        sync.pass()
        // Held: the folder's copy has been read and this Mac's written, off
        // the main thread, and the boards have not come back here yet. No
        // clock decides this — the pass waits where the test holds it.
        await fulfillment(of: [pause.held], timeout: 10)
        XCTAssertTrue(Profiles.shared.list.contains(where: { $0.id == profile.id }),
                      "the profile goes while the pass is in the air")
        Profiles.shared.delete(profile.id)
        XCTAssertFalse(Profiles.shared.list.contains(where: { $0.id == profile.id }),
                       "the profile should have gone while the pass was in the air")
        pause.release()
        let deadline = Date().addingTimeInterval(10)
        while sync.lastSynced == nil, sync.problem == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(sync.lastSynced, "the pass holds, and then runs to its end")
        let root = Store.folder.appendingPathComponent("Easels").appendingPathComponent(profile.id.uuidString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path),
                       "a deleted profile's Easels must not be made again by the boards coming back")
        XCTAssertTrue(Easels(root: root).documents.isEmpty, "nor its boards imported back into it")
    }

    /// A profile deleted while the folder's copy of its boards is being read
    /// off the main thread takes no store back, even when that copy carries a
    /// picture this Mac never had: the disk thread keeps the folder's bytes
    /// in memory, and only `adoptFolderSync` — reached once the pass knows
    /// the profile is still here — writes this Mac's own assets.
    func testAProfileDeletedWhileTheDiskReadsAPictureTakesNoEaselStoreBack() async throws {
        let sync = Sync.shared
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-easel-asset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let reading = XCTestExpectation(description: "the folder's copy is being read")
        let mayGo = DispatchSemaphore(value: 0)
        addTeardownBlock { @MainActor in
            EaselSync.diskPhaseForTests = nil
            sync.duringEaselSyncForTests = nil
            mayGo.signal()
            sync.turnOff()
            try? FileManager.default.removeItem(at: folder)
        }
        let profile = Profiles.shared.add(named: "Easel asset sync test")
        let mine = profile.id
        let scope = folder.appendingPathComponent(Sync.inside, isDirectory: true)
            .appendingPathComponent(Sync.scope(mine), isDirectory: true)
        let easels = scope.appendingPathComponent("Easels", isDirectory: true)
        let assets = easels.appendingPathComponent("Assets", isDirectory: true)
        // The folder's copy of a board another Mac drew in this profile, with
        // a picture whose bytes are in the folder's shared assets and in no
        // store of this Mac's: what a store made again would take back.
        let picture = Data("a picture from the other Mac".utf8)
        let hash = Easels.hash(picture)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try picture.write(to: assets.appendingPathComponent(hash))
        let theirs = easels.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        var board = EaselDocument()
        board.id = UUID()
        board.title = "From the other Mac"
        var item = EaselObject(kind: .image, frame: CGRect(x: 10, y: 20, width: 30, height: 40))
        item.asset = hash
        board.objects = [item]
        try JSONEncoder().encode(board).write(to: theirs.appendingPathComponent(board.id.uuidString + ".json"))
        // Held inside this profile's read, before the boards and the picture
        // are looked at. The Personal profile's sync is let past.
        EaselSync.diskPhaseForTests = { read in
            guard read.path == scope.path else { return }
            reading.fulfill()
            mayGo.wait()
        }
        let read = XCTestExpectation(description: "the disk phase is over")
        sync.duringEaselSyncForTests = { id in
            guard id == mine else { return }
            read.fulfill()
        }
        sync.turnOn(folder)
        sync.pass()
        await fulfillment(of: [reading], timeout: 10)
        XCTAssertTrue(Profiles.shared.list.contains(where: { $0.id == mine }),
                      "the profile goes while the disk is reading its boards")
        Profiles.shared.delete(mine)
        XCTAssertFalse(Profiles.shared.list.contains(where: { $0.id == mine }),
                       "the profile should have gone while the disk was reading")
        let root = Store.folder.appendingPathComponent("Easels").appendingPathComponent(mine.uuidString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "its store goes with it")
        mayGo.signal()
        // The read comes back off the disk, picture and all, and the pass
        // asks `Sync.carriesOn` again before any of it comes here.
        await fulfillment(of: [read], timeout: 10)
        let deadline = Date().addingTimeInterval(10)
        while sync.lastSynced == nil, sync.problem == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(sync.problem, "the pass runs to its end")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path),
                       "a deleted profile's Easels must not be made again by the disk reading its boards")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Assets").path),
                       "nor its assets: the folder's picture waits in memory for the merge")
        XCTAssertTrue(Easels(root: root).documents.isEmpty, "nor its boards imported back into it")
    }

    func testPauseAndCloseReleaseTheLiveWebViews() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Easels(root: root)
        let id = try XCTUnwrap(store.make())
        let browser = makeBrowser()
        defer { browser.closeAll() }
        let canvas = EaselCanvas(store: store, id: id, controls: EaselControls(), browser: browser)
        var item = EaselObject(kind: .capture, frame: CGRect(x: 40, y: 100, width: 180, height: 90))
        item.clip = EaselClip(
            url: URL(string: "http://127.0.0.1:1/fixture")!, viewport: CGSize(width: 500, height: 300),
            region: CGRect(x: 20, y: 10, width: 180, height: 90), scroll: .zero)
        canvas.commit(item)
        XCTAssertTrue(canvas.players.isEmpty)
        weak var player: EaselPlayer?
        canvas.play(item)
        player = canvas.players[item.id]
        XCTAssertNotNil(player)
        canvas.pause(item.id)
        for _ in 0..<50 where player != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(player)
        canvas.play(item)
        canvas.stopPlayers()
        XCTAssertTrue(canvas.players.isEmpty)
        XCTAssertNotNil(store.documents[id]?.visible.first?.clip)
        XCTAssertEqual(EaselCanvas.video("https://youtu.be/abcdefgh123")?.host(), "www.youtube-nocookie.com")
    }
}
