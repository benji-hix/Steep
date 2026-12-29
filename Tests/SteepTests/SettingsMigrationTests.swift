// Tests/SteepTests/SettingsMigrationTests.swift
import SteepCore
import XCTest
@testable import Steep

@MainActor
final class SettingsMigrationTests: XCTestCase {
    private let oldName = "test-migration-old"
    private let newName = "test-migration-new"
    private var old: UserDefaults!
    private var new: UserDefaults!

    override func setUp() async throws {
        old = UserDefaults(suiteName: oldName)
        new = UserDefaults(suiteName: newName)
    }

    override func tearDown() async throws {
        old.removePersistentDomain(forName: oldName)
        new.removePersistentDomain(forName: newName)
    }

    private func migrate() {
        SettingsMigration.runIfNeeded(from: oldName, to: new)
    }

    /// Literal old keys, as the last Whitespace build wrote them, read back
    /// through the real stores: a key renamed in only one place fails here.
    func testEveryOldSettingReachesTheStores() throws {
        old.set(22, forKey: "whitespace.prefs.fontSize")
        old.set(1.8, forKey: "whitespace.prefs.lineHeight")
        old.set("wide", forKey: "whitespace.prefs.columnWidth")
        old.set(1.5, forKey: "whitespace.prefs.scrollSpeed")
        old.set("plainText", forKey: "whitespace.prefs.newDocumentType")
        old.set(true, forKey: "whitespace.prefs.suppressPlainTextConversionWarning")
        old.set(true, forKey: "whitespace.prefs.shortcutsAutoDismissEnabled")
        old.set(9, forKey: "whitespace.prefs.shortcutsAutoDismissDelay")
        old.set("dark", forKey: "whitespace.theme")
        // Each action takes its neighbour's default, so every one differs from its own.
        let actions = KeybindingAction.allCases
        let expected = actions.indices.map { actions[($0 + 1) % actions.count].defaultBinding }
        for (action, binding) in zip(actions, expected) {
            old.set(try JSONEncoder().encode(binding), forKey: "whitespace.keybinding.\(action.rawValue)")
        }

        migrate()

        let prefs = PreferencesStore(defaults: new)
        XCTAssertEqual(prefs.fontSize, 22)
        XCTAssertEqual(prefs.lineHeightMultiple, 1.8)
        XCTAssertEqual(prefs.columnWidth, .wide)
        XCTAssertEqual(prefs.scrollSpeed, 1.5)
        XCTAssertEqual(prefs.newDocumentType, .plainText)
        XCTAssertFalse(prefs.warnBeforeFlatteningFormatting)
        XCTAssertTrue(prefs.shortcutsAutoDismissEnabled)
        XCTAssertEqual(prefs.shortcutsAutoDismissDelay, 9)
        XCTAssertEqual(ThemeStore(defaults: new).current, .oolong)
        let keys = KeybindingStore(defaults: new)
        XCTAssertEqual(actions.map { keys.binding(for: $0) }, expected)
    }

    func testOldSettingsAreLeftAsTheyWere() throws {
        old.set(22, forKey: "whitespace.prefs.fontSize")
        old.set("kept", forKey: "NSNavLastRootDirectory")
        let before = try XCTUnwrap(old.persistentDomain(forName: oldName)) as NSDictionary
        migrate()
        XCTAssertEqual(old.persistentDomain(forName: oldName) as NSDictionary?, before)
        XCTAssertNil(new.persistentDomain(forName: newName)?["NSNavLastRootDirectory"],
                     "only the app's own settings are copied")
    }

    func testRunsOnlyOnce() {
        old.set("dark", forKey: "whitespace.theme")
        migrate()
        new.removeObject(forKey: "steep.theme")
        migrate()
        XCTAssertNil(new.object(forKey: "steep.theme"), "a reset setting came back")
    }

    func testNeverOverwritesASteepSetting() {
        old.set("dark", forKey: "whitespace.theme")
        new.set("paper", forKey: "steep.theme")
        migrate()
        XCTAssertEqual(new.string(forKey: "steep.theme"), "paper")
    }

    func testAFreshInstallKeepsTheDefaults() {
        migrate()
        XCTAssertEqual(PreferencesStore(defaults: new).fontSize, 18)
        XCTAssertTrue(new.bool(forKey: SettingsMigration.doneKey))
    }
}
