import XCTest
@testable import SteepPages

@MainActor
final class LastPageTests: PageTestCase {
    private var defaults: UserDefaults!
    private let suite = "com.benji.SteepPagesTests.last"
    private var last: LastPage { LastPage(folder: folder, defaults: defaults) }

    override func setUp() async throws {
        try await super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    func testTheFirstLaunchStartsAnEmptyPage() async throws {
        let page = try await last.open()
        XCTAssertEqual(page.textStorage.string, "")
        XCTAssertEqual(fileNames, [page.fileURL.lastPathComponent])
        await page.closePage()
    }

    func testTheNextLaunchReturnsToThePage() async throws {
        let page = try await last.open()
        type("half a sent", in: page)
        await page.closePage()
        let again = try await last.open()
        XCTAssertEqual(again.textStorage.string, "half a sent")
        XCTAssertEqual(fileNames.count, 1, "no second page")
        await again.closePage()
    }

    func testAPageThatCannotBeReadIsLeftAloneAndANewOneOpens() async throws {
        let page = try await last.open()
        await page.closePage()
        let unreadable = Data([0x68, 0xE9])
        try unreadable.write(to: page.fileURL)
        let fresh = try await last.open()
        XCTAssertNotEqual(fresh.fileURL.lastPathComponent, page.fileURL.lastPathComponent)
        XCTAssertEqual(bytes(page.fileURL), unreadable)
        await fresh.closePage()
    }
}
