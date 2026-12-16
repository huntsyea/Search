import AppKit
import XCTest
@testable import Search

/// The side panel's keys and words: ⌥⌘S for Show Side Panel, beside ⌘S and
/// ⇧⌘S, a Show Assistant of its own, and the two named in the address field.
@MainActor
final class SidePanelShortcutsTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testShowSidePanelHasOptionCommandS() throws {
        let command = try XCTUnwrap(Command.named("view.sitePanel"))
        XCTAssertEqual(command.title, "Show Side Panel")
        XCTAssertEqual(command.section, .view)
        XCTAssertEqual(command.defaultKey, KeyCombo("s", option: true))
        XCTAssertEqual(command.defaultKey?.display, "⌥⌘S")
    }

    /// ⌥⌘S is the panel's alone: no two commands share a default key, with
    /// the spaces' numbers on ⌘ or on ⌃.
    func testNoTwoCommandsShareADefaultKey() {
        let settings = Store.settings
        let saved = (settings.object(forKey: "spaces"), settings.object(forKey: Preferences.spacesOnCommandKey))
        defer {
            settings.set(saved.0, forKey: "spaces")
            settings.set(saved.1, forKey: Preferences.spacesOnCommandKey)
        }
        settings.set(true, forKey: "spaces")
        for onCommand in [false, true] {
            settings.set(onCommand, forKey: Preferences.spacesOnCommandKey)
            var held: [KeyCombo: String] = [:]
            for command in Command.all {
                guard let key = command.defaultKey else { continue }
                if let other = held.updateValue(command.id, forKey: key) {
                    XCTFail("\(key.display) is both \(other) and \(command.id)")
                }
            }
            XCTAssertEqual(held[KeyCombo("s", option: true)], "view.sitePanel",
                           "⌥⌘S, with spaces on ⌘: \(onCommand)")
        }
    }

    func testShowAssistantHasNoKeyUntilOneIsGiven() throws {
        let command = try XCTUnwrap(Command.named("view.assistant"))
        XCTAssertEqual(command.title, "Show Assistant")
        XCTAssertEqual(command.section, .view)
        XCTAssertNil(command.defaultKey)
    }

    func testTheSidePanelsCommandsAreThereOnlyWhereTheMenuHasThem() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let prefs = browser.prefs
        let saved = (prefs.sitesInPanel, prefs.utilitySidebar)
        defer {
            (prefs.sitesInPanel, prefs.utilitySidebar) = saved
            browser.closeAll()
        }
        let panel = AddressCommand.menu("view.sitePanel")
        let assistant = AddressCommand.menu("view.assistant")

        // Both on: the menu's names, and the words people say for them.
        prefs.sitesInPanel = true
        prefs.utilitySidebar = true
        XCTAssertTrue(panel.available(in: browser))
        XCTAssertTrue(assistant.available(in: browser))
        XCTAssertEqual(AddressCommand.matching("side panel", in: browser), panel)
        XCTAssertEqual(AddressCommand.matching("show side panel", in: browser), panel)
        XCTAssertEqual(AddressCommand.matching("open assistant", in: browser), assistant)
        XCTAssertEqual(AddressCommand.matching("show assistant", in: browser), assistant)
        // Single words stay searches on Return, while offering Show Assistant in the list.
        XCTAssertNil(AddressCommand.matching("chat", in: browser))
        XCTAssertNil(AddressCommand.matching("assistant", in: browser))
        XCTAssertTrue(AddressCommand.listed("chat", in: browser).contains(assistant))
        XCTAssertEqual(AddressCommand.near("assistant", in: browser), assistant)
        XCTAssertEqual(assistant.title, "Show Assistant")

        // Site pages off, the assistant on: the panel is still there.
        prefs.sitesInPanel = false
        XCTAssertTrue(panel.available(in: browser), "the assistant keeps the panel in the menu")
        XCTAssertEqual(AddressCommand.matching("side panel", in: browser), panel)
        XCTAssertTrue(assistant.available(in: browser))

        // The assistant off, site pages on: the panel stays, the assistant goes.
        prefs.sitesInPanel = true
        prefs.utilitySidebar = false
        XCTAssertTrue(panel.available(in: browser))
        XCTAssertFalse(assistant.available(in: browser))
        XCTAssertEqual(AddressCommand.matching("side panel", in: browser), panel)
        XCTAssertNil(AddressCommand.matching("open assistant", in: browser))
        XCTAssertFalse(AddressCommand.listed("chat", in: browser).contains(assistant), "a search for chat, with no assistant")

        // Neither on: nothing of the panel's is offered.
        prefs.sitesInPanel = false
        XCTAssertFalse(panel.available(in: browser))
        XCTAssertFalse(assistant.available(in: browser))
        XCTAssertNil(AddressCommand.matching("side panel", in: browser))
        XCTAssertNil(AddressCommand.matching("open assistant", in: browser))
    }

    func testAFreshInstallHasNoAssistant() {
        let settings = Store.settings
        let saved = settings.object(forKey: "utility")
        settings.removeObject(forKey: "utility")
        defer {
            if let saved { settings.set(saved, forKey: "utility") }
            else { settings.removeObject(forKey: "utility") }
        }
        XCTAssertFalse(Preferences().utilitySidebar, "the assistant is asked for, not given")
    }

    func testSavedShortcutOwningOptionCommandSSuppressesSidePanelDefault() throws {
        let settings = Store.settings
        let saved = settings.object(forKey: "shortcuts")
        defer {
            if let saved { settings.set(saved, forKey: "shortcuts") }
            else { settings.removeObject(forKey: "shortcuts") }
        }
        let payload = try JSONEncoder().encode(["view.reader": ["key": KeyCombo("s", option: true)]])
        settings.set(payload, forKey: "shortcuts")
        let store = ShortcutStore()
        XCTAssertEqual(store.key(for: "view.reader"), KeyCombo("s", option: true))
        XCTAssertNil(store.key(for: "view.sitePanel"), "must not advertise a default already owned by a saved binding")
        XCTAssertEqual(store.customCommand(on: KeyCombo("s", option: true))?.id, "view.reader")
        XCTAssertTrue(store.isChanged("view.sitePanel"), "Reset to Default stays available when another binding holds its default")
        store.reset("view.sitePanel")
        XCTAssertEqual(store.key(for: "view.sitePanel"), KeyCombo("s", option: true))
        XCTAssertNil(store.key(for: "view.reader"))
    }

    func testMovingOptionCommandSFromSavedBrowserCommandToExtensionClearsSuppressedDefault() throws {
        let settings = Store.settings
        let saved = settings.object(forKey: "shortcuts")
        defer {
            if let saved { settings.set(saved, forKey: "shortcuts") }
            else { settings.removeObject(forKey: "shortcuts") }
        }
        let optionCommandS = KeyCombo("s", option: true)
        let payload = try JSONEncoder().encode(["view.reader": ["key": optionCommandS]])
        settings.set(payload, forKey: "shortcuts")
        let store = ShortcutStore()
        XCTAssertNil(store.key(for: "view.sitePanel"))
        // Reassign ⌥⌘S from the saved browser command to an extension command:
        // Side Panel's suppressed default must NOT revive and block the extension.
        store.assign(optionCommandS, to: "ext:test-ext:run")
        XCTAssertNil(store.key(for: "view.reader"))
        XCTAssertNil(store.key(for: "view.sitePanel"), "suppressed default must be cleared when transferring key to an extension")
        XCTAssertEqual(store.key(for: "ext:test-ext:run"), optionCommandS)
        XCTAssertFalse(store.keepsFromExtensions(optionCommandS), "extension must be allowed to receive its reassigned key")
    }
}
