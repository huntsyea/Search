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
        // imitated is gone. The number is the process's next, not the tab's:
        // no two reads anywhere are ever given the same one.
        let first = try snap(outline)
        XCTAssertGreaterThan(first, 0)
        XCTAssertNotNil(outline.range(of: "\\[s\(first)\\.e\\d+\\] textbox \"Name\"", options: .regularExpression), outline)
        XCTAssertNotNil(outline.range(of: "\\[s\(first)\\.e\\d+\\] button \"Continue\"", options: .regularExpression), outline)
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
        // A seek numbers its controls afresh: the read above gave none, so
        // the number after this outline's is the next one given.
        let second = try snap(found)
        XCTAssertGreaterThan(second, first)
        XCTAssertNotNil(found.range(of: "§\\S+ \\[s\(second)\\.e\\d+\\] button \"Continue\"", options: .regularExpression), found)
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
        let earlier = try await handles(short)
        // A read of its own: the tab's read moves on, and so does the handle.
        _ = try await answer(start("browser_outline", ["tab": short]))

        let stale = try await answer(start("browser_click", ["tab": short, "ref": earlier.field]))
        XCTAssertTrue(isError(stale))
        XCTAssertTrue(text(stale).contains("[\(earlier.field)]"), text(stale))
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

        // The run's own outline is a read of its own: the handle taken before
        // it is no longer the page's, so the step that uses it fails.
        let run = try await answer(start("browser_run", ["tab": short, "steps": [
            ["action": "outline"],
            ["action": "click", "ref": field],
            ["action": "type", "ref": field, "text": "Ada"],
        ]]))
        XCTAssertTrue(isError(run))
        let details = try XCTUnwrap(run["details"] as? [String: Any])
        XCTAssertEqual(details["completed"] as? Bool, false)
        let error = try XCTUnwrap(details["error"] as? String)
        XCTAssertTrue(error.contains("[\(field)]"), error)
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

    // MARK: - the page moving while permission is asked

    func testAnActIsRefusedWhenThePageChangesWhilePermissionIsAsked() async throws {
        // The person is asked about typing into this page's field; while they
        // decide, the tab goes somewhere else. What they allowed was the page
        // they saw, so nothing is typed into the one that replaced it.
        chat.mode = .ask
        let short = AgentTools.short(page)

        let typing = start("browser_type", ["tab": short, "ref": "css=input", "text": "Ada"])
        try await waitUntil { chat.asking.count == 1 }
        XCTAssertEqual(chat.asking.first?.action, "type into “what matches input” on 127.0.0.1")
        let value13 = try await inPage("document.querySelector('input').value") as? String
        XCTAssertEqual(value13, "")

        // Elsewhere, while the question is up: a new document in the same tab,
        // with a field of its own to be typed into.
        let before = page.documentGeneration
        page.go(to: try XCTUnwrap(URL(string: "about:blank")))
        try await waitUntil { page.documentGeneration > before && !page.loading }
        _ = try await page.web.evaluateJavaScript("""
            document.body.innerHTML = '<input aria-label="Name">';
            true
        """)

        chat.answer(.once)
        let refused = try await answer(typing)
        XCTAssertTrue(isError(refused), text(refused))
        XCTAssertTrue(text(refused).contains("changed while waiting for permission"), text(refused))

        // The field the person didn't see is still empty, and the tab was never
        // marked as the agent's while it worked.
        let value14 = try await page.web.evaluateJavaScript("document.querySelector('input').value") as? String
        XCTAssertEqual(value14, "")
        XCTAssertFalse(page.chatWorking)
    }

    // MARK: - a private tab is never the agent's

    func testAPrivateTabIsNeverListedReadOutlinedOrActedIn() async throws {
        let secret = browser.benchOpen(fixture.url("/page"), shy: true)
        try await waitUntil { secret.built?.url?.path == "/page" && !secret.loading }
        _ = try await secret.web.evaluateJavaScript("""
            document.body.innerHTML = '<h1>Hidden heading</h1>'
              + '<input aria-label="Hidden field">'
              + '<button type="button">Hidden button</button>';
            true
        """)
        let short = AgentTools.short(secret)

        // Not listed, and not said to exist.
        let listed = try await answer(start("browser_tabs"))
        XCTAssertFalse(isError(listed))
        XCTAssertFalse(text(listed).contains(short), text(listed))
        XCTAssertFalse(text(listed).contains("Hidden"), text(listed))
        XCTAssertTrue(text(listed).contains(AgentTools.short(page)), text(listed))

        // Nor looked at, looked over or acted in — even where the agent acts
        // without asking, and even inside a run.
        chat.mode = .act
        let calls: [(String, [String: Any])] = [
            ("browser_read", ["tab": short]),
            ("browser_outline", ["tab": short]),
            ("browser_find", ["tab": short]),
            ("browser_screenshot", ["tab": short]),
            ("browser_scroll", ["tab": short]),
            ("browser_select", ["tab": short]),
            ("browser_click", ["tab": short, "ref": "css=input"]),
            ("browser_type", ["tab": short, "ref": "css=input", "text": "Ada"]),
            ("browser_press", ["tab": short, "key": "Enter"]),
            ("browser_navigate", ["tab": short, "action": "reload"]),
            ("browser_run", ["tab": short, "steps": [["action": "outline"], ["action": "read"],
                                                       ["action": "type", "ref": "css=input", "text": "Ada"]]]),
        ]
        for (name, args) in calls {
            let refused = try await answer(start(name, args))
            XCTAssertTrue(isError(refused), "\(name): \(text(refused))")
            XCTAssertTrue(text(refused).contains("private"), "\(name): \(text(refused))")
            // Nothing of the private page came back with the refusal.
            XCTAssertFalse(text(refused).contains("Hidden"), "\(name): \(text(refused))")
        }

        // Nothing was asked about it and nothing was done in it.
        XCTAssertTrue(chat.asking.isEmpty)
        let value15 = try await secret.web.evaluateJavaScript("document.querySelector('input').value") as? String
        XCTAssertEqual(value15, "")
    }

    // MARK: - the outline's numbers are the process's, once each

    func testOutlineNumbersAreNeverReusedAcrossWindowsOrReloads() async throws {
        chat.mode = .act
        let short = AgentTools.short(page)
        let first = try await handles(short)
        let firstSnap = try snap(first.field)

        // Another window of the app, with a page and an outline of its own.
        let other = Browser(record: WindowRecord())
        other.window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 700, height: 680),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        other.window?.isReleasedWhenClosed = false
        Browsers.register(other)
        defer { Browsers.discard(other) }
        let otherChat = Chat()
        otherChat.browser = other
        otherChat.mode = .act
        let otherPage = other.open(fixture.url("/page"), foreground: true)
        try await waitUntil { otherPage.built?.url?.path == "/page" && !otherPage.loading }
        _ = try await otherPage.web.evaluateJavaScript("""
            document.body.innerHTML = '<main><h1>Sign in</h1><form><label>Name <input aria-label="Name"></label></form></main>';
            true
        """)

        let there = try await answer(start("browser_outline", ["tab": AgentTools.short(otherPage)], in: otherChat))
        XCTAssertFalse(isError(there), text(there))
        let thereField = try handle(text(there), "textbox \"Name\"")
        let secondSnap = try snap(thereField)
        XCTAssertGreaterThan(secondSnap, firstSnap, "a read in another window is a new number")

        // This window reads its page again, and another window's read is still
        // its own: the handle it gave is asked about, not refused.
        let here = try await handles(short)
        let thirdSnap = try snap(here.field)
        XCTAssertGreaterThan(thirdSnap, secondSnap, "a read here is a new number too")
        otherChat.mode = .ask
        let elsewhere = start("browser_click", ["tab": AgentTools.short(otherPage), "ref": thereField], in: otherChat)
        try await waitUntil { otherChat.asking.count == 1 }
        otherChat.answer(.deny)
        _ = try await answer(elsewhere)

        // The page reloads: a new document, a new read, a new number.
        let before = page.documentGeneration
        page.reload(fromOrigin: false)
        try await waitUntil { page.documentGeneration > before && !page.loading }
        // The page as it was: a heading and a field for the outline to number.
        _ = try await page.web.evaluateJavaScript("""
            document.body.innerHTML = '<main>'
              + '<h1>Sign in</h1>'
              + '<form><label>Name <input aria-label="Name"></label>'
              + '<button type="button" onclick="document.body.dataset.clicked = 1">Continue</button></form>'
              + '</main>';
            true
        """)
        let reloaded = try await answer(start("browser_outline", ["tab": short]))
        let fourthSnap = try snap(text(reloaded))
        XCTAssertGreaterThan(fourthSnap, thirdSnap, "a reload is never given a number it had")

        // And the handle from before the reload is good for nothing.
        let stale = try await answer(start("browser_click", ["tab": short, "ref": first.field]))
        XCTAssertTrue(isError(stale), text(stale))
        XCTAssertTrue(text(stale).contains("[\(first.field)]"), text(stale))
        XCTAssertTrue(chat.asking.isEmpty)
        let value16 = try await inPage("document.body.dataset.clicked ?? null") as? String
        XCTAssertNil(value16)
    }

    func testOutlinesAtOnceAreGivenDifferentNumbers() async throws {
        chat.mode = .act
        let short = AgentTools.short(page)
        let before = try snap(text(try await answer(start("browser_outline", ["tab": short]))))

        // Two reads at the same moment, both suspended on the page: each took
        // its number before it asked the page anything.
        let one = start("browser_outline", ["tab": short])
        let two = start("browser_outline", ["tab": short])
        let numbers = [try snap(text(try await answer(one))), try snap(text(try await answer(two)))]
        XCTAssertEqual(Set(numbers).count, 2, "\(numbers)")
        for number in numbers { XCTAssertGreaterThan(number, before, "\(numbers)") }

        // The later read is the tab's; the earlier one's handle is refused
        // without a question.
        chat.mode = .ask
        let live = max(numbers[0], numbers[1]), old = min(numbers[0], numbers[1])
        let stale = try await answer(start("browser_click", ["tab": short, "ref": "s\(old).e0"]))
        XCTAssertTrue(isError(stale), text(stale))
        XCTAssertTrue(chat.asking.isEmpty)

        let clicked = start("browser_click", ["tab": short, "ref": "s\(live).e0"])
        try await waitUntil { chat.asking.count == 1 }
        chat.answer(.deny)
        _ = try await answer(clicked)
    }

    // MARK: - secrets in an address

    func testAnAddressKeepsItsSecretsOutOfTheOutlineAndARun() async throws {
        let secret = try XCTUnwrap(URL(string: fixture.url("/page").absoluteString + "?token=TOPSECRET123&api_key=XYZ"))
        page.go(to: secret)
        try await waitUntil { page.pageAddress?.query?.contains("TOPSECRET123") == true && !page.loading }
        chat.mode = .act
        let short = AgentTools.short(page)

        let outline = try await answer(start("browser_outline", ["tab": short]))
        XCTAssertFalse(isError(outline), text(outline))
        XCTAssertTrue(text(outline).contains("token=redacted"), text(outline))

        // A run's own outline and read say the address too: no token either way.
        let run = try await answer(start("browser_run", ["tab": short, "steps": [
            ["action": "outline"],
            ["action": "read"],
        ]]))
        XCTAssertFalse(isError(run), text(run))

        for said in [text(outline), text(run), String(describing: outline["details"]),
                     String(describing: run["details"])] {
            XCTAssertFalse(said.contains("TOPSECRET123"), said)
            XCTAssertFalse(said.contains("XYZ"), said)
        }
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
        start(name, args, in: chat)
    }

    /// A call in another window's chat: the tab it names is that window's.
    private func start(_ name: String, _ args: [String: Any], in chat: Chat) -> Pending {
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
    /// catalogue: [s<n>.e0] and [s<n>.e0 + 1], as the page numbers them.
    private func handles(_ short: String) async throws -> (field: String, button: String) {
        let seen = try await answer(start("browser_outline", ["tab": short]))
        XCTAssertFalse(isError(seen))
        return (try handle(text(seen), "textbox \"Name\""), try handle(text(seen), "button \"Continue\""))
    }

    /// The number of the read an outline gave, or of a handle it handed out:
    /// the s of the first handle there is.
    private func snap(_ said: String) throws -> Int {
        let found = try XCTUnwrap(said.range(of: #"s\d+(?=\.e\d+)"#, options: .regularExpression), said)
        return try XCTUnwrap(Int(said[found].dropFirst()), said)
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
