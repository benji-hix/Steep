// Tests/SteepTests/TestHostTests.swift
import SteepCore
import XCTest
import AppKit
@testable import Steep

/// The hosted test bundle launches the real app, under the owner's bundle id,
/// so it can see the owner's saved window state and autosaved drafts.
@MainActor
final class TestHostTests: XCTestCase {
    func testHostKnowsItIsUnderTest() {
        XCTAssertTrue(AppDelegate.isRunningTests)
    }

    /// If restoration ran, the owner's last session would reopen inside the
    /// test host. Tests create their documents directly and never add them to
    /// the controller, so the controller should hold none.
    func testHostRestoredNoDocuments() {
        XCTAssertEqual(NSDocumentController.shared.documents.map(\.displayName), [])
    }

    /// The menu item names its action as a string in the xib, which the
    /// compiler does not check.
    func testSwitchThemeMenuItemReachesTheApp() throws {
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        let item = try XCTUnwrap(items.first { $0.title == "Switch Theme" })
        XCTAssertEqual(item.keyEquivalent, "d")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
        let action = try XCTUnwrap(item.action)
        XCTAssertNotNil(NSApp.target(forAction: action, to: item.target, from: item))
    }
}
