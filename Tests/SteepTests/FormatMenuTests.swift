// Tests/SteepTests/FormatMenuTests.swift
import XCTest
import AppKit
@testable import Steep

/// The Format menu is the only route to ⌘B, ⌘I, ⌘+ and ⌘−, and names its
/// actions as strings the compiler does not check.
@MainActor
final class FormatMenuTests: XCTestCase {
    private func formatItems() throws -> [NSMenuItem] {
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == "Format" }?.submenu)
        return menu.items.filter { !$0.isSeparatorItem }
    }

    func testChordsAndActions() throws {
        let items = try formatItems()
        XCTAssertEqual(items.map(\.keyEquivalent), ["b", "i", "+", "=", "-"])
        XCTAssertTrue(items.allSatisfy { $0.keyEquivalentModifierMask == .command })
        XCTAssertEqual(items.map(\.action), [
            #selector(ZenTextView.toggleBold(_:)), #selector(ZenTextView.toggleItalic(_:)),
            #selector(AppDelegate.increaseFontSize(_:)), #selector(AppDelegate.increaseFontSize(_:)),
            #selector(AppDelegate.decreaseFontSize(_:)),
        ])
        // ⌘= without Shift, for the same command; only one shows in the menu.
        XCTAssertEqual(items.map(\.isHidden), [false, false, false, true, false])
        XCTAssertTrue(items[3].allowsKeyEquivalentWhenHidden)
    }

    func testRecorderSeesMenuChords() {
        func title(_ key: String, _ flags: NSEvent.ModifierFlags) -> String? {
            MenuShortcut.title(matching: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 0)!, in: NSApp.mainMenu)
        }
        XCTAssertEqual(title("s", [.command]), "Save")
        XCTAssertEqual(title("S", [.command, .shift]), "Duplicate")
        XCTAssertEqual(title("b", [.command]), "Bold")
        XCTAssertEqual(title("+", [.command, .shift]), "Bigger")
        XCTAssertNil(title("k", [.control]))
        XCTAssertNil(title("f", [.control]), "Globe-Control-F, the system's Fill, is a different chord")
        XCTAssertNil(title("b", [.command, .control]))
        XCTAssertNil(title("\u{7F}", [.option]), "the default delete chords stay recordable")
    }
}
