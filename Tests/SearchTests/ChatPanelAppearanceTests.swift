import AppKit
import ScreenCaptureKit
import SwiftUI
import XCTest
@testable import Search

@MainActor
final class ChatPanelAppearanceTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testAppearanceChangesPreserveFocusedMultilineDraft() async throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let prefs = browser.prefs
        let original = (prefs.glass, prefs.glassStyle)
        let script = ScriptedPi()
        let chat = Chat(title: "Planning the next release of the Search browser", agent: .pi(script.pi))
        browser.chat = chat
        browser.sidePanel = .chat
        browser.sidePanelShown = true
        let window = NSWindow(contentRect: NSRect(x: -16000, y: -16000, width: 380, height: 560),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Search"
        let host = NSHostingView(rootView: GeometryReader { geometry in
            SidePanelBeside(browser: browser, prefs: prefs, onLeft: false, card: true,
                            width: geometry.size.width - Metrics.cardGap)
                .background(Color(red: 0, green: 1, blue: 0))
        })
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
            browser.closeAll()
            Chats.delete(chat)
            (prefs.glass, prefs.glassStyle) = original
        }
        prefs.glass = true
        prefs.glassStyle = .liquid
        let panel = SidePanelBeside(browser: browser, prefs: prefs, onLeft: false, card: true, width: 380)
        XCTAssertFalse(panel.usesLiquidGlass(reduceTransparency: true))
        XCTAssertEqual(panel.usesLiquidGlass(reduceTransparency: false), GlassStyle.liquidAvailable)
        let shots = ProcessInfo.processInfo.environment["CHAT_PANEL_SHOTS"]
        let previousApp = NSWorkspace.shared.frontmostApplication
        let policy = NSApp.activationPolicy()
        if shots != nil {
            NSApp.setActivationPolicy(.accessory)
            window.center()
            NSApp.activate(ignoringOtherApps: true)
        }
        defer {
            if shots != nil {
                NSApp.setActivationPolicy(policy)
                previousApp?.activate()
            }
        }
        window.makeKeyAndOrderFront(nil)
        try await settle()
        XCTAssertEqual(try showsGreenBackdrop(in: host),
                       GlassStyle.liquidAvailable && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let draft = "Review the release notes.\nKeep the profile changes together."
        editor.insertText(draft, replacementRange: editor.selectedRange())
        try await settle()
        let ask = Task { await chat.permit("open the release notes", on: URL(string: "https://example.test")!) }
        defer { chat.answer(.deny) }
        try await settle()
        XCTAssertEqual(chat.asking.count, 1)

        for look in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: look)
            for width in [Preferences.sidePanelWidths.lowerBound, 380] {
                window.setContentSize(NSSize(width: width, height: 560))
                try await settle()
                XCTAssertTrue(window.firstResponder === editor)
                XCTAssertEqual(editor.string, draft)
                if #available(macOS 14.4, *), let folder = shots {
                    let file = "\(look == .aqua ? "light" : "dark")-\(Int(width)).png"
                    try await capture(window, to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
            }
        }
        prefs.glassStyle = .frosted
        XCTAssertFalse(panel.usesLiquidGlass(reduceTransparency: false))
        try await settle()
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertFalse(try showsGreenBackdrop(in: host))
        prefs.glass = false
        XCTAssertFalse(panel.usesLiquidGlass(reduceTransparency: false))
        try await settle()
        XCTAssertTrue(window.firstResponder === editor)
        prefs.glassStyle = .liquid
        prefs.glass = true
        browser.fullScreen = true
        XCTAssertFalse(panel.usesLiquidGlass(reduceTransparency: false))
        try await settle()
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.string, draft)
        chat.answer(.deny)
        let denial = await ask.value
        XCTAssertNotNil(denial)
        browser.fullScreen = false
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   characters: "\r", charactersIgnoringModifiers: "\r",
                                                   isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        try await settle()
        XCTAssertTrue(script.sentTypes.contains("prompt"))
        XCTAssertTrue(chat.busy)
        try press(in: host, trailing: 33, y: 58)
        try await settle()
        XCTAssertTrue(script.sentTypes.contains("abort"))
        script.replay(PiTranscripts.events(PiTranscripts.abortedTurn))
        try await settle()
        XCTAssertFalse(chat.busy)
        let savedExecutable = Pi.executable
        Pi.executable = Store.folder.appendingPathComponent("absent-pi")
        defer { Pi.executable = savedExecutable }
        try press(in: host, trailing: 48, y: host.bounds.height - 19)
        try await settle()
        XCTAssertNotEqual(browser.chat?.id, chat.id)
        try press(in: host, trailing: 20, y: host.bounds.height - 19)
        try await settle()
        XCTAssertFalse(browser.sidePanelShown)
    }

    func testWideMarkdownScrollsWithinTheSidebar() async throws {
        _ = NSApplication.shared
        let source = """
        ## Model comparison
        | Provider | Latency | Input per million | Output per million |
        | :--- | ---: | ---: | ---: |
        | **North** | 120 ms | $0.40 | $1.60 |
        | South | 95 ms | $0.65 | $2.10 |

        - **South** has lower latency.
        - North has a lower price.

        ```swift
        let fastest = providers.sorted { $0.latency < $1.latency }.first
        ```
        """
        let width: CGFloat = 300
        let host = NSHostingView(rootView: ChatMarkdown(source: source, liquid: GlassStyle.liquidAvailable)
            .padding(12).background(Palette.frame))
        let window = NSWindow(contentRect: NSRect(x: -16000, y: -16000, width: width, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        let shots = ProcessInfo.processInfo.environment["CHAT_PANEL_SHOTS"]
        if shots != nil { window.center() }
        window.orderFront(nil)
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: look)
            try await settle()
            func scrolling(in view: NSView) -> [NSScrollView] {
                if let scroll = view as? NSScrollView { return [scroll] }
                return view.subviews.flatMap { scrolling(in: $0) }
            }
            let scrolls = scrolling(in: host)
            XCTAssertEqual(scrolls.count, 2)
            for scroll in scrolls {
                XCTAssertLessThanOrEqual(scroll.bounds.width, width)
                XCTAssertGreaterThan(scroll.documentView?.bounds.width ?? 0, scroll.contentSize.width)
                XCTAssertGreaterThan(scroll.contentSize.height, 20)
            }
            if #available(macOS 14.4, *), let shots {
                let name = look == .aqua ? "markdown-light.png" : "markdown-dark.png"
                try await capture(window, to: URL(fileURLWithPath: shots).appendingPathComponent(name))
            }
        }
    }

    /// A reply read while it streams is parsed the same as the whole answer:
    /// each finished block is parsed once and kept, so only the block still
    /// being written is parsed again — and its blocks must not move as it grows.
    func testAStreamedReplyIsTheWholeAnswerAllTheWay() {
        let answer = """
        ## Notes

        Some **bold** words with a [link](https://example.com), and `code`.

        - loose one

        - loose two

        - item

          carried on

        ```swift
        let x = 1

        let y = 2
        ```

        | a | b |
        |---|---|
        | 1 | 2 |

        > quoted
        > twice

        A paragraph that
        carries on.

        ---

        Last.

        ```
        an unclosed fence
        """
        // Numbers, nesting and fences inside them, quotes, tags, a setext
        // heading, and a table: the places a reply's blocks can begin.
        let more = """
        1. first
        2. second

        3. third

           - nested
           - nested

        > a quote
        > ```
        > code in a quote

        Setext
        ======

        <Note>
        A line of a tag.

        | a |
        |---|
        | 1 |

        - one
        - two
          ```
          code in a list
          ```

        Done.
        """
        for whole in [answer, more] {
            // Grown a character at a time, and taken back the same way: a reply
            // that shrinks is parsed whole again.
            for end in whole.indices {
                let partial = String(whole[..<end])
                XCTAssertEqual(ChatMarkdown.blocks(partial), Markdown.chatBlocks(partial),
                               "at \(partial.count) of \(whole.count) characters")
            }
            for end in whole.indices.reversed() {
                let partial = String(whole[..<end])
                XCTAssertEqual(ChatMarkdown.blocks(partial), Markdown.chatBlocks(partial),
                               "back at \(partial.count) of \(whole.count) characters")
            }
            XCTAssertEqual(ChatMarkdown.blocks(whole), Markdown.chatBlocks(whole))
        }
    }

    /// A blank line doesn't end a list when the line under it is indented under an
    /// item: a fence there is the item's code, and an indented line is the item's
    /// own. A reply that stopped before one read back as a tight list and a block
    /// of the top level's; every prefix here must read as the whole answer does.
    func testAListGoesOnPastABlankLine() {
        streamsLikeTheWhole([
            // The case that read back differently: a fence indented under an item.
            "- item\n\n  ```\n",
            "- item\n\n  ```\n  code in the item\n  ```\n",
            // The same, with something after it for the finished blocks to hold.
            "- item\n\n  ```\n  code in the item\n  ```\n\nAfter.\n",
            // An item's lines indented under it, blank line and all.
            "- item\n\n      indented code in the item\n\nAfter.\n",
            // A nested list of its own, with blank lines between its items.
            "- a\n\n  - b\n\n  - c\n\nAfter.\n",
            // A quote's blank line is written with its mark, and a fence inside one
            // is the quote's.
            "> quoted\n>\n> more\n\nAfter.\n",
            "> ```\n> code in a quote\n>\n> more code\n> ```\n\nAfter.\n",
            // A quote ends at a blank line, so what follows it is the top level's.
            "> quoted\n\n> quoted again\n\nAfter.\n",
            // A fence at the margin, unclosed: nothing after it is a place.
            "```\nunclosed\n\n- not a list\n",
            // A list whose items' code is indented, then a fence at the margin.
            "- one\n- two\n\n```\ncode\n```\n\nAfter.\n",
        ])
    }

    /// The finished blocks are still found and kept: a reply of whole blocks at
    /// the margin is split at its last one rather than parsed whole each time.
    func testTheFinishedBlocksAreStillFound() throws {
        // As a reply arrives: the last line, still being written, has no ending yet,
        // so the place to break is the block above it.
        let source = """
        One.

        ## Two

        | a | b |
        |---|---|
        | 1 | 2 |

        ```swift
        let x = 1
        ```

        Still writing
        """ + "\n"
        let at = try XCTUnwrap(ChatMarkdown.boundary(source[...]))
        XCTAssertEqual(String(source[..<at]), "One.\n\n## Two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```swift\nlet x = 1\n```\n\n")
    }

    /// The lines the search reads are the parser's: `Markdown.chatBlocks`
    /// splits on any newline — `\r\n`, `\r`, `\u{0085}`, `\u{2028}`,
    /// `\u{2029}` — and trims `.whitespaces`, every Unicode space. A reply
    /// with either in it read back differently: a no-break space before a
    /// fence is a fence to the parser, so the search reads one too (and finds
    /// no place there), rather than split a block in two.
    func testUnicodeSpacesAndNewlinesReadAsTheParserReadsThem() throws {
        // The case that read back differently: the fence the search couldn't see.
        XCTAssertNil(ChatMarkdown.boundary("\u{00A0}~~~\n\nbody\n"[...]),
                     "a line the parser trims to a fence is no place to break")
        XCTAssertNil(ChatMarkdown.boundary("\u{200B}~~~\n\nbody\n"[...]),
                     "Foundation .whitespaces includes U+200B even though Character.isWhitespace does not")
        XCTAssertNil(ChatMarkdown.boundary("\u{2003}~~~\n\nbody\n"[...]))
        XCTAssertNil(ChatMarkdown.boundary("\u{3000}```\n\nbody\n"[...]))
        XCTAssertNil(ChatMarkdown.boundary("\u{00A0}# heading\n\nbody\n"[...]),
                     "nor is one it trims to a heading")

        // A newline is a newline, whatever the character: a blank line made of
        // them is a blank line, and the block under it begins after it.
        for newline in ["\r\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}"] {
            let source = "One." + newline + newline + "Two." + newline
            let at = try XCTUnwrap(ChatMarkdown.boundary(source[...]),
                                   "a blank line of \(newline.debugDescription) is a blank line")
            XCTAssertEqual(String(source[..<at]), "One." + newline + newline,
                           newline.debugDescription)
        }

        readsBothWays([
            // The reviewer's case, and the spaces it stands for.
            "\u{00A0}~~~\n\nbody\n",
            "\u{200B}~~~\n\nbody\n",
            "\u{2003}~~~\n\nbody\n",
            "\u{3000}~~~\n\nbody\n",
            "\u{00A0}# heading\n\nor two\n",
            // A whitespace-only line is the blank line the parser reads.
            "One.\n\u{00A0}\nTwo.\n",
            "One.\n\u{200B}\nTwo.\n",
            "One.\n\u{3000}\n```\ncode\n```\n",
            // Every newline the parser splits on, growing and shrinking through
            // a prefix cut between two of them.
            "One.\r\n\r\nTwo.\r\n",
            "One.\r\rTwo.\r",
            "One.\u{0085}\u{0085}Two.\u{0085}",
            "One.\u{2028}\u{2028}Two.\u{2028}",
            "One.\u{2029}\u{2029}Two.\u{2029}",
            // A fence closed behind a space the search has to trim, and code
            // lines carrying them inside.
            "~~~\ncode\n\u{00A0}\n```\nafter\n",
            "\u{00A0}\n\n- not a list\n",
        ])
    }

    /// Every prefix of each source reads as the whole of it does: grown a
    /// character at a time, the way a reply streams, and taken back the same
    /// way, the way one is parsed whole again once it shrinks.
    private func readsBothWays(_ sources: [String], file: StaticString = #filePath, line: UInt = #line) {
        for whole in sources {
            for end in whole.indices {
                let partial = String(whole[..<end])
                XCTAssertEqual(ChatMarkdown.blocks(partial), Markdown.chatBlocks(partial),
                               "at \(partial.count) of \(whole.count) characters: \(partial.debugDescription)",
                               file: file, line: line)
            }
            for end in whole.indices.reversed() {
                let partial = String(whole[..<end])
                XCTAssertEqual(ChatMarkdown.blocks(partial), Markdown.chatBlocks(partial),
                               "back at \(partial.count) of \(whole.count) characters: \(partial.debugDescription)",
                               file: file, line: line)
            }
            XCTAssertEqual(ChatMarkdown.blocks(whole), Markdown.chatBlocks(whole),
                           whole.debugDescription, file: file, line: line)
        }
    }

    /// Every prefix of each source reads as the whole of it does, and so does the
    /// whole: grown a character at a time, the way a reply streams.
    private func streamsLikeTheWhole(_ sources: [String], file: StaticString = #filePath, line: UInt = #line) {
        for whole in sources {
            for end in whole.indices {
                let partial = String(whole[..<end])
                XCTAssertEqual(ChatMarkdown.blocks(partial), Markdown.chatBlocks(partial),
                               "at \(partial.count) of \(whole.count) characters: \(partial.debugDescription)",
                               file: file, line: line)
            }
            XCTAssertEqual(ChatMarkdown.blocks(whole), Markdown.chatBlocks(whole),
                           file: file, line: line)
        }
    }

    private func showsGreenBackdrop(in host: NSView) throws -> Bool {
        let bounds = host.bounds
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: rep)
        let pixel = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return pixel.greenComponent > max(pixel.redComponent, pixel.blueComponent) + 0.3
    }

    private func press(in host: NSView, trailing: CGFloat, y: CGFloat) throws {
        let point = NSPoint(x: host.bounds.width - trailing, y: y)
        func button(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.convert(button.bounds, to: nil).contains(point) {
                return button
            }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        try XCTUnwrap(button(in: host), "Expected a button at \(point)").performClick(nil)
    }

    @available(macOS 14.4, *)
    private func capture(_ window: NSWindow, to url: URL) async throws {
        let content = try await SCShareableContent.currentProcess
        let target = try XCTUnwrap(content.windows.first { $0.windowID == window.windowNumber })
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        config.width = Int(window.frame.width * window.backingScaleFactor)
        config.height = Int(window.frame.height * window.backingScaleFactor)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }
}
