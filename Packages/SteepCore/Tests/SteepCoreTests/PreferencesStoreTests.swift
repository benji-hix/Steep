import XCTest
@testable import SteepCore

@MainActor
final class PreferencesStoreTests: XCTestCase {
    var store: PreferencesStore!

    override func setUp() {
        super.setUp()
        store = PreferencesStore(defaults: UserDefaults(suiteName: "test-prefs")!)
    }

    override func tearDown() {
        UserDefaults(suiteName: "test-prefs")?.removePersistentDomain(forName: "test-prefs")
        super.tearDown()
    }

    func testDefaults() {
        XCTAssertEqual(store.fontSize, 18)
        XCTAssertEqual(store.lineHeightMultiple, 1.6)
        XCTAssertEqual(store.columnWidth, .medium)
    }

    func testNewDocumentTypeDefaultsToMarkdown() {
        XCTAssertEqual(store.newDocumentType, .markdown)
    }

    func testNewDocumentTypePersists() {
        store.newDocumentType = .plainText
        let store2 = PreferencesStore(defaults: UserDefaults(suiteName: "test-prefs")!)
        XCTAssertEqual(store2.newDocumentType, .plainText)
    }

    // MARK: - Flatten warning
    //
    // Stored inverted, under a *suppress* key, so an off-by-one in
    // the negation would silently disable the warning for everyone.

    private let suppressKey = "steep.prefs.suppressPlainTextConversionWarning"

    func testFlattenWarningIsOnByDefault() {
        XCTAssertTrue(store.warnBeforeFlatteningFormatting)
        XCTAssertFalse(UserDefaults(suiteName: "test-prefs")!
            .bool(forKey: suppressKey))
    }

    func testTurningTheWarningOffSuppressesTheGate() {
        store.warnBeforeFlatteningFormatting = false
        XCTAssertTrue(UserDefaults(suiteName: "test-prefs")!
            .bool(forKey: suppressKey))

        let reopened = PreferencesStore(defaults: UserDefaults(suiteName: "test-prefs")!)
        XCTAssertFalse(reopened.warnBeforeFlatteningFormatting)
    }

    func testTurningTheWarningBackOnClearsSuppression() {
        store.warnBeforeFlatteningFormatting = false
        store.warnBeforeFlatteningFormatting = true
        XCTAssertFalse(UserDefaults(suiteName: "test-prefs")!
            .bool(forKey: suppressKey))
    }

    func testShortcutPanelDelayIsClamped() {
        store.shortcutsAutoDismissDelay = .max
        XCTAssertEqual(store.shortcutsAutoDismissDelay, 600)
        store.shortcutsAutoDismissDelay = 0
        XCTAssertEqual(store.shortcutsAutoDismissDelay, 1)

        UserDefaults(suiteName: "test-prefs")!.set(Int.max, forKey: "steep.prefs.shortcutsAutoDismissDelay")
        XCTAssertEqual(PreferencesStore(defaults: UserDefaults(suiteName: "test-prefs")!).shortcutsAutoDismissDelay, 600,
                       "a value saved before the limit existed")
    }

    func testFontSizeClampedOnSave() {
        store.fontSize = 5
        XCTAssertEqual(store.fontSize, 12)
        store.fontSize = 99
        XCTAssertEqual(store.fontSize, 28)
    }

    func testPersists() {
        store.fontSize = 22
        let store2 = PreferencesStore(defaults: UserDefaults(suiteName: "test-prefs")!)
        XCTAssertEqual(store2.fontSize, 22)
    }

    func testColumnWidthPersists() {
        store.columnWidth = .wide
        let store2 = PreferencesStore(defaults: UserDefaults(suiteName: "test-prefs")!)
        XCTAssertEqual(store2.columnWidth, .wide)
    }

}
