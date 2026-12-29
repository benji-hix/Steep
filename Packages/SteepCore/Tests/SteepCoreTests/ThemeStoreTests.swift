import XCTest
@testable import SteepCore

@MainActor
final class ThemeStoreTests: XCTestCase {
    var store: ThemeStore!

    override func setUp() {
        super.setUp()
        store = ThemeStore(defaults: UserDefaults(suiteName: "test-theme")!)
    }

    override func tearDown() {
        UserDefaults(suiteName: "test-theme")?.removePersistentDomain(forName: "test-theme")
        super.tearDown()
    }

    func testDefaultIsJasmine() {
        XCTAssertEqual(store.current, .jasmine)
    }

    func testToggleSwitchesToOolong() {
        store.toggle()
        XCTAssertEqual(store.current, .oolong)
    }

    func testToggleTwiceReturnsToJasmine() {
        store.toggle()
        store.toggle()
        XCTAssertEqual(store.current, .jasmine)
    }

    func testPersistsAcrossInstances() {
        store.toggle()
        let store2 = ThemeStore(defaults: UserDefaults(suiteName: "test-theme")!)
        XCTAssertEqual(store2.current, .oolong)
    }

    /// The settings saved before the themes were named after teas.
    func testThemesSavedUnderTheirOldNamesStillLoad() {
        let defaults = UserDefaults(suiteName: "test-theme")!
        defaults.set("dark", forKey: "steep.theme")
        XCTAssertEqual(ThemeStore(defaults: defaults).current, .oolong)
        defaults.set("paper", forKey: "steep.theme")
        XCTAssertEqual(ThemeStore(defaults: defaults).current, .jasmine)
    }

    func testChoosingAThemeShowsItAndToggleUsesTheNewPair() {
        store.choose(.matcha, forSlot: 0)
        XCTAssertEqual(store.current, .matcha)
        store.toggle()
        XCTAssertEqual(store.current, .oolong)
        store.toggle()
        XCTAssertEqual(store.current, .matcha)
    }

    func testChoosingTheOtherSlotsThemeSwapsThem() {
        store.choose(.oolong, forSlot: 0)
        XCTAssertEqual(store.pair, [.oolong, .jasmine])
        XCTAssertEqual(store.current, .oolong)
    }

    func testPairPersistsAcrossInstances() {
        store.choose(.earlGrey, forSlot: 0)
        store.choose(.matcha, forSlot: 1)
        let store2 = ThemeStore(defaults: UserDefaults(suiteName: "test-theme")!)
        XCTAssertEqual(store2.pair, [.earlGrey, .matcha])
        XCTAssertEqual(store2.current, .matcha)
    }

    func testAnUnusableSavedPairFallsBackToTheDefault() {
        let defaults = UserDefaults(suiteName: "test-theme")!
        for bad in [["matcha"], ["matcha", "matcha"], ["matcha", "chai"]] {
            defaults.set(bad, forKey: "steep.themePair")
            XCTAssertEqual(ThemeStore(defaults: defaults).pair, [.jasmine, .oolong])
        }
    }
}
