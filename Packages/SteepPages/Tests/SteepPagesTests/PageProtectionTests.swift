import SteepCore
import UIKit
import XCTest
@testable import SteepPages

/// Files a save would not write back byte for byte, as in the Mac's
/// `SteepDocumentProtectionTests`.
@MainActor
final class PageProtectionTests: PageTestCase {
    private let lossy = "see [the site](https://example.com) and **this**"

    func testLossyFileOpensReadableAndProtected() async throws {
        let page = try await open(lossy)
        XCTAssertTrue(page.isProtected)
        XCTAssertEqual(page.textStorage.string, "see the site and this")
    }

    /// Even if an edit got past the gate, no kind of save touches the
    /// original, and each one reports back rather than hanging.
    func testNoSaveWritesOverAProtectedOriginal() async throws {
        let page = try await open(lossy)
        type(" more", in: page)
        let saved = await page.saveNow()
        XCTAssertFalse(saved)
        let autosaved = await withCheckedContinuation { done in page.autosave { done.resume(returning: $0) } }
        XCTAssertFalse(autosaved)
        XCTAssertThrowsError(try page.writeContents(page.snapshot, andAttributes: nil,
                                                    safelyTo: page.fileURL, for: .forOverwriting))
        let closed = await page.closePage()
        XCTAssertFalse(closed, "still open, holding words that are nowhere else")
        XCTAssertEqual(text(page.fileURL), lossy)

        page.discardEdits()
        XCTAssertEqual(page.textStorage.string, "see the site and this")
        XCTAssertTrue(page.isProtected)
        let closedNow = await page.closePage()
        XCTAssertTrue(closedNow)
        XCTAssertEqual(text(page.fileURL), lossy)
    }

    /// An edit that no delegate was asked about is not left unsaved in silence.
    func testAnEditThatSkippedTheQuestionStillRaisesIt() async throws {
        let page = try await open(lossy)
        var asked = 0
        page.onProtectedEdit = { asked += 1 }
        type(" more", in: page)
        XCTAssertEqual(asked, 1)
        page.editAnyway()
        let saved = await eventually { text(page.fileURL) == "see the site and **this** more" }
        XCTAssertTrue(saved)
    }

    func testDuplicateHoldsWhatIsShownAndIsNotProtected() async throws {
        let page = try await open(lossy)
        let copy = try await open(page.duplicate())
        XCTAssertEqual(copy.fileURL.lastPathComponent, "page copy.md")
        XCTAssertFalse(copy.isProtected)
        XCTAssertEqual(copy.snapshot.runs, page.snapshot.runs)
        XCTAssertEqual(text(page.fileURL), lossy)
        XCTAssertTrue(page.isProtected)
    }

    func testEditAnywaySaves() async throws {
        let page = try await open(lossy)
        page.editAnyway()
        type(".", in: page)
        let saved = await page.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(text(page.fileURL), "see the site and **this**.")
    }
}
