import AppKit
import WebKit
import XCTest
@testable import Search

private typealias BrowserTab = Search.Tab

/// The page as an outline, the handles it gives, and the composite run: a
/// page read in a few lines, a control acted on by the handle it was given,
/// and several steps done in one call — each act still asked about, and a
/// refusal still stopping everything that would have followed.
@MainActor
final class AgentToolsOutlineRunTests: XCTestCase {
    private var browser: Browser!
    private var fixture: LocalDownloadServer!
    private var window: NSWindow!
    private var chat: Chat!
    private var page: BrowserTab!

    override class func setUp() {
        // A test world of its own, never the person's profile.
        TestWorld.enter()
        super.setUp()
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        fixture = try LocalDownloadServer()
        browser = Browser(record: WindowRecord())

        window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 700, height: 680),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        browser.window = window

        chat = Chat()
        chat.browser = browser
        chat.mode = .ask

        page = browser.open(URL(string: "about:blank")!, foreground: true)
        window.contentView = page.web
        page.go(to: fixture.url("/page"))
        try await waitUntil { page.built?.url?.path == "/page" && !page.loading }

        // A page with a heading, a field and a button: a section, a field and
        // a press for the outline to number.
        _ = try await page.web.evaluateJavaScript("""
            document.body.innerHTML = '<main>'
              + '<h1>Sign in</h1>'
              + '<form><label>Name <input aria-label="Name"></label>'
              + '<button type="button" onclick="document.body.dataset.clicked = 1">Continue</button></form>'
              + '</main>';
            true
        """)
    }

    override func tearDown() async throws {
        try? nothingShown()
        if let browser {
            for tab in browser.tabs { browser.close(tab) }
        }
        fixture?.stop()
        window?.orderOut(nil)
        window?.close()
        try await super.tearDown()
    }

    // MARK: - reading the page as an outline

    func testTheOutlineNumbersThePageAndReadsItsWords() async throws {
        let short = AgentTools.short(page)

        let seen = try await answer(start("browser_outline", ["tab": short]))
        XCTAssertFalse(isError(seen))
        let outline = text(seen)
        XCTAssertTrue(outline.contains("h1 \"Sign in\""), outline)
        XCTAssertTrue(outline.contains("textbox \"Name\""), outline)
        XCTAssertTrue(outline.contains("button \"Continue\""), outline)
        // Every control has a handle, and the marker the page could have
        // imitated is gone.
        XCTAssertNotNil(outline.range(of: #"\[s1\.e\d+\] textbox "Name""#, options: .regularExpression), outline)
        XCTAssertNotNil(outline.range(of: #"\[s1\.e\d+\] button "Continue""#, options: .regularExpression), outline)
        XCTAssertFalse(outline.unicodeScalars.contains("\u{1}"), outline)
        XCTAssertFalse(outline.unicodeScalars.contains("\u{2}"), outline)
        XCTAssertEqual((seen["details"] as? [String: Any])?["summary"] as? String, "Outlined “Download fixture”")

        let read = try await answer(start("browser_outline", ["tab": short, "mode": "read"]))
        XCTAssertFalse(isError(read))
        let words = text(read)
        XCTAssertTrue(words.contains("Sign in"), words)
        // A read gives and ends no handles.
        XCTAssertNil(words.range(of: #"\[s\d+\.e\d+\]"#, options: .regularExpression), words)

        let sought = try await answer(start("browser_outline", ["tab": short, "mode": "seek", "want": "Continue"]))
        XCTAssertFalse(isError(sought))
        let found = text(sought)
        XCTAssertTrue(found.contains("Continue"), found)
        XCTAssertNotNil(found.range(of: #"§\S+ \[s2\.e\d+\] button "Continue""#, options: .regularExpression), found)
    }

    // MARK: - acting by a handle

    func testAHandleFromTheOutlineClicksAndTypes() async throws {
        let short = AgentTools.short(page)
        let (field, button) = try await handles(short)

        let typed = start("browser_type", ["tab": short, "ref": field, "text": "Ada"])
        try await waitUntil { chat.asking.count == 1 }
        XCTAssertEqual(chat.asking.first?.action, "type into “Name” on 127.0.0.1")
        chat.answer(.once)
        let typing = try await answer(typed)
        XCTAssertFalse(isError(typing), text(typing))
        let value1 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value1, "Ada")

        let clicked = start("browser_click", ["tab": short, "ref": button])
        try await waitUntil { chat.asking.count == 1 }
        XCTAssertEqual(chat.asking.first?.action, "click “Continue” on 127.0.0.1")
        chat.answer(.once)
        let clicking = try await answer(clicked)
        XCTAssertFalse(isError(clicking), text(clicking))
        let value2 = try await inPage("document.body.dataset.clicked") as? String
        XCTAssertEqual(value2, "1")
    }

    func testAHandleFromAnEarlierOutlineIsRefusedWithoutAsking() async throws {
        let short = AgentTools.short(page)
        _ = try await answer(start("browser_outline", ["tab": short]))

        let stale = try await answer(start("browser_click", ["tab": short, "ref": "s9.e0"]))
        XCTAssertTrue(isError(stale))
        XCTAssertTrue(text(stale).contains("[s9.e0]"), text(stale))
        XCTAssertTrue(chat.asking.isEmpty)
        let value3 = try await inPage("document.body.dataset.clicked ?? null") as? String
        XCTAssertNil(value3)
    }

    // MARK: - several steps in one call

    func testARunDoesOutlineTypeClickAndReadInOneCall() async throws {
        chat.mode = .act
        let short = AgentTools.short(page)

        // The run's own outline numbers the page; the steps after it name
        // their controls by what they say, since the caller can't know the
        // numbers before the call is made.
        let run = try await answer(start("browser_run", ["tab": short, "steps": [
            ["action": "outline"],
            ["action": "type", "op": "fill", "ref": "css=input", "text": "Ada"],
            ["action": "click", "ref": "text=Continue"],
            ["action": "read"],
            ["action": "wait", "ms": 10],
        ]]))
        XCTAssertFalse(isError(run), text(run))
        XCTAssertTrue(chat.asking.isEmpty)

        let details = try XCTUnwrap(run["details"] as? [String: Any])
        XCTAssertEqual(details["completed"] as? Bool, true)
        XCTAssertNil(details["error"])
        let results = try XCTUnwrap(details["results"] as? [[String: Any]])
        XCTAssertEqual(results.compactMap { $0["action"] as? String },
                       ["outline", "type", "click", "read", "wait"])
        XCTAssertEqual(results.compactMap { $0["tool"] as? String },
                       ["browser_outline", "browser_type", "browser_click", "browser_read"])
        XCTAssertTrue(results.allSatisfy { $0["ok"] as? Bool == true }, "\(results)")
        XCTAssertTrue((results[0]["text"] as? String ?? "").contains("button \"Continue\""), "\(results[0])")
        XCTAssertTrue((results[3]["text"] as? String ?? "").contains("Sign in"), "\(results[3])")

        let value4 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value4, "Ada")
        let value5 = try await inPage("document.body.dataset.clicked") as? String
        XCTAssertEqual(value5, "1")
    }

    func testARunActsByAHandleTheOutlineGave() async throws {
        chat.mode = .act
        let short = AgentTools.short(page)
        let (field, button) = try await handles(short)

        let run = try await answer(start("browser_run", ["tab": short, "steps": [
            ["action": "type", "ref": field, "text": "Ada"],
            ["action": "click", "ref": button],
        ]]))
        XCTAssertFalse(isError(run), text(run))
        XCTAssertEqual((run["details"] as? [String: Any])?["completed"] as? Bool, true)
        let value6 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value6, "Ada")
        let value7 = try await inPage("document.body.dataset.clicked") as? String
        XCTAssertEqual(value7, "1")
    }

    func testARunStopsAtTheFirstFailingStep() async throws {
        chat.mode = .act
        let short = AgentTools.short(page)
        let (field, _) = try await handles(short)

        let run = try await answer(start("browser_run", ["tab": short, "steps": [
            ["action": "outline"],
            ["action": "click", "ref": "s9.e0"],
            ["action": "type", "ref": field, "text": "Ada"],
        ]]))
        XCTAssertTrue(isError(run))
        let details = try XCTUnwrap(run["details"] as? [String: Any])
        XCTAssertEqual(details["completed"] as? Bool, false)
        let error = try XCTUnwrap(details["error"] as? String)
        XCTAssertTrue(error.contains("[s9.e0]"), error)
        let results = try XCTUnwrap(details["results"] as? [[String: Any]])
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0]["ok"] as? Bool, true)
        XCTAssertEqual(results[1]["ok"] as? Bool, false)
        XCTAssertEqual((details["summary"] as? String), "Stopped at step 2")
        // The step after the one that failed never ran.
        let value8 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value8, "")
    }

    func testARunStopsOnAStepItCannotDo() async throws {
        chat.mode = .act
        let short = AgentTools.short(page)

        let run = try await answer(start("browser_run", ["tab": short, "steps": [
            ["action": "teleport"],
        ]]))
        XCTAssertTrue(isError(run))
        let details = try XCTUnwrap(run["details"] as? [String: Any])
        XCTAssertEqual(details["completed"] as? Bool, false)
        XCTAssertTrue((details["error"] as? String ?? "").contains("doesn't do “teleport”"), "\(details)")
        XCTAssertEqual((details["results"] as? [[String: Any]])?.count, 1)
    }

    func testARunAsksForEveryActAndARefusalStopsIt() async throws {
        // A person who has not allowed this site: the run's act is asked
        // about exactly as browser_type would be, and refusing it stops
        // everything that would have followed.
        chat.mode = .ask
        let short = AgentTools.short(page)
        let (field, button) = try await handles(short)

        let run = start("browser_run", ["tab": short, "steps": [
            ["action": "type", "ref": field, "text": "Ada"],
            ["action": "click", "ref": button],
        ]])

        try await waitUntil { chat.asking.count == 1 }
        XCTAssertEqual(chat.asking.first?.action, "type into “Name” on 127.0.0.1")
        let value9 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value9, "")
        chat.answer(.deny)

        let refused = try await answer(run)
        XCTAssertTrue(isError(refused))
        XCTAssertTrue(text(refused).contains("didn't allow"), text(refused))
        let details = try XCTUnwrap(refused["details"] as? [String: Any])
        XCTAssertEqual(details["completed"] as? Bool, false)
        let results = try XCTUnwrap(details["results"] as? [[String: Any]])
        XCTAssertEqual(results.compactMap { $0["action"] as? String }, ["type"])
        XCTAssertEqual(results[0]["ok"] as? Bool, false)

        // Nothing was typed, nothing clicked, and the next step never ran.
        let value10 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value10, "")
        let value11 = try await inPage("document.body.dataset.clicked ?? null") as? String
        XCTAssertNil(value11)
        XCTAssertTrue(chat.asking.isEmpty)
        XCTAssertFalse(page.chatWorking)
    }

    func testAnAllowedRunDoesItsStepsAndMarksTheTab() async throws {
        chat.mode = .ask
        let short = AgentTools.short(page)
        let (field, button) = try await handles(short)

        let run = start("browser_run", ["tab": short, "steps": [
            ["action": "type", "ref": field, "text": "Ada"],
            ["action": "click", "ref": button],
        ]])
        try await waitUntil { chat.asking.count == 1 }
        chat.answer(.once)
        try await waitUntil { chat.asking.count == 1 }
        XCTAssertEqual(chat.asking.first?.action, "click “Continue” on 127.0.0.1")
        chat.answer(.once)

        let allowed = try await answer(run)
        XCTAssertFalse(isError(allowed), text(allowed))
        XCTAssertEqual((allowed["details"] as? [String: Any])?["completed"] as? Bool, true)
        let value12 = try await inPage("document.body.dataset.clicked") as? String
        XCTAssertEqual(value12, "1")
        XCTAssertTrue(page.chatWorking)
    }

    // MARK: - as the extension and MCP list them

    func testTheOutlineReadsAndTheRunActs() throws {
        XCTAssertTrue(AgentTools.names.contains("browser_outline"))
        XCTAssertTrue(AgentTools.names.contains("browser_run"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(AgentTools.toolsJSON.utf8)) as? [[String: Any]])
        let outline = try XCTUnwrap(parsed.first { $0["name"] as? String == "browser_outline" })
        let run = try XCTUnwrap(parsed.first { $0["name"] as? String == "browser_run" })

        XCTAssertEqual((outline["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)
        XCTAssertEqual((run["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, false)

        let outlineSchema = try XCTUnwrap(outline["parameters"] as? [String: Any])
        let properties = try XCTUnwrap(outlineSchema["properties"] as? [String: Any])
        XCTAssertEqual(Set(properties.keys), ["tab", "mode", "want", "open", "most", "depth", "chars"])
        XCTAssertNil(outlineSchema["required"])
        XCTAssertEqual((properties["open"] as? [String: Any])?["type"] as? String, "array")
        XCTAssertEqual((properties["mode"] as? [String: Any])?["enum"] as? [String], ["see", "read", "seek"])

        let runSchema = try XCTUnwrap(run["parameters"] as? [String: Any])
        XCTAssertEqual(runSchema["required"] as? [String], ["steps"])
        let steps = try XCTUnwrap((runSchema["properties"] as? [String: Any])?["steps"] as? [String: Any])
        XCTAssertEqual(steps["type"] as? String, "array")
        XCTAssertEqual((steps["items"] as? [String: Any])?["type"] as? String, "object")

        // The system prompt names every tool it declares, and no other.
        XCTAssertTrue(AgentTools.systemPrompt.contains("browser_outline"))
        XCTAssertTrue(AgentTools.systemPrompt.contains("browser_run"))
    }

    func testTheStepLabelsSayWhatIsHappening() {
        XCTAssertEqual(Chat.label("browser_outline", [:]), "Looking over the page")
        XCTAssertEqual(Chat.label("browser_outline", ["mode": "read"]), "Reading part of the page")
        XCTAssertEqual(Chat.label("browser_outline", ["mode": "seek", "want": "prices"]), "Looking for “prices”")
        XCTAssertEqual(Chat.label("browser_run", ["steps": [["action": "read"], ["action": "read"]]]), "Running 2 steps")
        XCTAssertEqual(Chat.label("browser_run", ["steps": [["action": "read"]]]), "Running a step")
    }

    // MARK: - helpers

    /// A call through the catalogue, as the chat makes it; its answer comes
    /// later.
    private final class Pending {
        var answer: [String: Any]?
    }

    private func start(_ name: String, _ args: [String: Any] = [:]) -> Pending {
        let pending = Pending()
        AgentTools.run(["name": name, "args": args], for: chat) { pending.answer = $0 }
        return pending
    }

    private func answer(_ pending: Pending) async throws -> [String: Any] {
        try await waitUntil { pending.answer != nil }
        return try XCTUnwrap(pending.answer)
    }

    private func text(_ answer: [String: Any]) -> String {
        (answer["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
    }

    private func isError(_ answer: [String: Any]) -> Bool { answer["isError"] as? Bool == true }

    private func inPage(_ script: String) async throws -> Any? {
        try await page.web.evaluateJavaScript(script)
    }

    /// The handles the outline gave the field and the button, through the
    /// catalogue: [s1.e0] and [s1.e1], as the page numbers them.
    private func handles(_ short: String) async throws -> (field: String, button: String) {
        let seen = try await answer(start("browser_outline", ["tab": short]))
        XCTAssertFalse(isError(seen))
        return (try handle(text(seen), "textbox \"Name\""), try handle(text(seen), "button \"Continue\""))
    }

    private func handle(_ outline: String, _ said: String) throws -> String {
        let line = try XCTUnwrap(outline.split(separator: "\n").first { $0.contains(said) }, said)
        let found = try XCTUnwrap(line.range(of: #"\[s\d+\.e\d+\]"#, options: .regularExpression), said)
        return String(line[found]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    private func waitUntil(timeout: TimeInterval = 15, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try nothingShown()
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        if condition() { return }   // woken late with it already true: not a timeout
        XCTFail("Timed out waiting for the agent tools")
        throw WaitError.timedOut
    }

    /// These tests never put a window in, nor bring the app forward: one that
    /// did would be on someone's screen. It fails the test.
    private func nothingShown(file: StaticString = #filePath, line: UInt = #line) throws {
        let shown = NSApp.windows.filter(\.isVisible)
        guard !shown.isEmpty || NSApp.isActive else { return }
        for window in NSApp.windows { window.orderOut(nil); window.close() }
        NSApp.hide(nil)
        XCTFail("a window was shown or the app came forward: \(shown)", file: file, line: line)
        throw WaitError.timedOut
    }

    private enum WaitError: Error { case timedOut }
}
