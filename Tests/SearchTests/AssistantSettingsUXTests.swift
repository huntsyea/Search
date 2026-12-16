import XCTest
@testable import Search

/// Settings' Assistant — the chat built into Search, once "Agent Chat".
///
/// The section says Assistant, and its old address still opens it; every one
/// of its settings is found from the find field and lands on that page; and
/// the index's own rules hold for the rows added for it: a line under ninety
/// characters, plain words, and nothing added to the pages' budget (they are
/// the find field's rows alone).
@MainActor
final class AssistantSettingsUXTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// The rows Assistant adds to the index, all `findOnly`: Settings ›
    /// Assistant draws its own rows (ChatSettings), these are for ⌘F.
    private let assistant = ["assistant.panel", "assistant.agents", "assistant.suggests",
                             "assistant.sortTabs", "assistant.sites"]

    /// Sidebar, Side Panel and Assistant are said the same everywhere, and
    /// the section's own name in the settings file is still `chat`.
    func testTheSectionIsCalledAssistantAndItsOldNameStillOpensIt() {
        XCTAssertEqual(SettingsPanel.Page.chat.title, "Assistant")
        XCTAssertEqual(SettingsPanel.Page.named("assistant"), .chat)
        XCTAssertEqual(SettingsPanel.Page.named("chat"), .chat)
        // The case is unchanged, so what Settings remembers and what
        // search://settings/chat asks for both land on it.
        XCTAssertEqual(SettingsPanel.Page.chat.rawValue, "chat")
        XCTAssertEqual(SettingsPanel.Page(rawValue: "chat"), .chat)
        XCTAssertEqual(SettingsPanel.Page(rawValue: "assistant"), nil)
        // Assistant keeps its row in the rail.
        XCTAssertTrue(SettingsPanel.Page.blocks.contains { $0.contains(.chat) })
    }

    /// Every Assistant setting is found by the words someone would type.
    func testEveryAssistantSettingIsFoundFromTheFindField() {
        for words in ["assistant", "chat", "side panel", "sidebar panel", "sort tabs",
                      "suggestions", "pi", "acp", "always allow", "organize"] {
            let found = SettingsIndex.find(words)
            XCTAssertTrue(found.contains { assistant.contains($0.id) },
                          "“\(words)” found \(found.map(\.id))")
        }
        // And each row by its own words.
        for (words, id) in [("side panel", "assistant.panel"), ("agent chat", "assistant.panel"),
                            ("claude", "assistant.agents"), ("custom agent", "assistant.agents"),
                            ("model", "assistant.agents"), ("prompts", "assistant.suggests"),
                            ("pills", "assistant.suggests"), ("group tabs", "assistant.sortTabs"),
                            ("undo", "assistant.sortTabs"), ("permissions", "assistant.sites"),
                            ("act", "assistant.sites")] {
            XCTAssertTrue(SettingsIndex.find(words).contains { $0.id == id }, "\(words): \(id)")
        }
    }

    /// A result goes to its page, so each of these lands on Assistant, in
    /// the group the results draw it under.
    func testEveryAssistantResultLandsOnTheAssistantPage() throws {
        XCTAssertEqual(SettingsIndex.group("assistant")?.page, .chat)
        XCTAssertEqual(SettingsIndex.group("assistant")?.title, "Assistant")
        for id in assistant {
            let row = try XCTUnwrap(SettingsIndex.item(id), id)
            XCTAssertEqual(row.page, .chat, id)
            XCTAssertEqual(row.group, "assistant", id)
            XCTAssertTrue(row.findOnly, "\(id): drawn by ChatSettings, not twice")
            XCTAssertFalse(row.advanced, id)
            XCTAssertNil(row.within, id)
        }
        for typed in ["assistant", "chat", "sort tabs", "suggestions",
                      "model for new chats", "agent for suggestions",
                      "model for suggestions", "model for titles", "model for sorting tabs"] {
            let found = SettingsIndex.find(typed).filter { $0.group == "assistant" }
            XCTAssertFalse(found.isEmpty, typed)
            XCTAssertTrue(found.allSatisfy { $0.page == .chat }, typed)
        }
    }

    /// The index's rules for every row: one short line, and the jargon out.
    func testEveryRowIsOneShortLineInPlainWords() {
        let jargon = ["socket", "CSS", "keychain", "cross-site", "Global Privacy Control",
                      "http://", "Liquid Glass that"]
        for item in SettingsIndex.items {
            XCTAssertLessThanOrEqual(item.detail.count, 90, item.id)
            for word in jargon {
                XCTAssertFalse((item.title + " " + item.detail).localizedCaseInsensitiveContains(word),
                               "\(item.id): \(word)")
            }
        }
    }

    /// Settings cut in half: Assistant's rows are the find field's alone, so
    /// the pages' budget is what it was.
    func testAssistantRowsAreTheFindFieldsAndCostThePagesNothing() {
        let drawn = SettingsIndex.drawn
        XCTAssertFalse(drawn.contains { $0.group == "assistant" }, "not a row of any page")
        XCTAssertLessThanOrEqual(drawn.filter { !$0.advanced }.count, 163 / 2, "rows on the pages")
        XCTAssertLessThanOrEqual(drawn.count, 112, "rows with Advanced open")
        // The page draws its rows itself: no group of the index draws here.
        XCTAssertTrue(SettingsIndex.items(in: "assistant").isEmpty)
        XCTAssertTrue(SettingsIndex.advanced(of: .chat).isEmpty)
        for group in SettingsIndex.groups(of: .chat) {
            XCTAssertTrue(SettingsIndex.items(in: group.id).isEmpty, group.id)
        }
    }

    /// The row the find field draws for Assistant in Side Panel carries the
    /// switch (Settings' own chatControl), and the key it writes is off
    /// unless asked for.
    func testThePanelRowKeepsTheKeyTheSwitchWrites() throws {
        let row = try XCTUnwrap(SettingsIndex.item("assistant.panel"))
        XCTAssertEqual(row.title, "Assistant in Side Panel")
        XCTAssertEqual(row.keys, ["utility"])
        let saved = Store.settings.object(forKey: "utility")
        defer { Store.settings.set(saved, forKey: "utility") }
        Store.settings.removeObject(forKey: "utility")
        XCTAssertFalse(Preferences().utilitySidebar, "Assistant in the Side Panel is asked for")
    }
}
