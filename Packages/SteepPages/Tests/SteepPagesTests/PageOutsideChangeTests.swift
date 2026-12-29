import SteepCore
import UIKit
import XCTest
@testable import SteepPages

/// The file changing under an open page, as Google Drive sync will do.
@MainActor
final class PageOutsideChangeTests: PageTestCase {
    func testAnUntouchedPageShowsTheNewVersionAndKeepsTheCaret() async throws {
        let page = try await open("one two three")
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 300),
                              textContainer: page.makeTextContainer())
        page.textView = view
        view.selectedRange = NSRange(location: 7, length: 0)
        var reloads = 0
        page.onReload = { reloads += 1 }

        await writeFromOutside("one two three four", to: page.fileURL, options: .forReplacing)
        let reloaded = await eventually { page.textStorage.string == "one two three four" }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(view.selectedRange, NSRange(location: 7, length: 0))
        XCTAssertEqual(reloads, 1)
        XCTAssertFalse(page.hasUnsavedChanges, "a reload is not an edit")
        XCTAssertEqual(fileNames, ["page.md"])
    }

    /// A writer that replaces the file does not wait for unsaved words, and
    /// UIDocument alone would drop them.
    func testUnsavedWordsSurviveTheFileBeingReplaced() async throws {
        let page = try await open("one")
        type(" mine", in: page)
        await writeFromOutside("theirs", to: page.fileURL, options: .forReplacing)
        let kept = await eventually {
            Set(fileNames.compactMap { text(folder.url.appending(path: $0)) }).isSuperset(of: ["one mine", "theirs"])
        }
        XCTAssertTrue(kept, "\(fileNames.map { ($0, text(folder.url.appending(path: $0)) ?? "") })")
        // And it stays that way once the scheduled save has had its turn.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(Set(fileNames.compactMap { text(folder.url.appending(path: $0)) }), ["one mine", "theirs"])
    }

    /// The options sync uses: the page is asked to save first.
    func testAMergingWriterSeesUnsavedWords() async throws {
        let page = try await open("one")
        type(" mine", in: page)
        let url = page.fileURL
        let seen = await Task.detached { () -> String in
            var error: NSError?
            var seen = ""
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forMerging, error: &error) {
                seen = (try? String(contentsOf: $0, encoding: .utf8)) ?? ""
            }
            return seen
        }.value
        XCTAssertEqual(seen, "one mine")
    }

    func testThePageFollowsItsFileToANewName() async throws {
        let page = try await open("one")
        type(" mine", in: page)
        let old = page.fileURL
        let new = folder.url.appending(path: "moved.md")
        await Task.detached {
            var error: NSError?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(writingItemAt: old, options: .forMoving,
                                   writingItemAt: new, options: .forReplacing, error: &error) { from, to in
                try? FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
                try? Data("theirs".utf8).write(to: from)
            }
        }.value
        let saved = await eventually { text(new) == "one mine" }
        XCTAssertTrue(saved)
        XCTAssertEqual(text(old), "theirs")
        XCTAssertEqual(page.fileURL.lastPathComponent, "moved.md")
        XCTAssertEqual(page.textStorage.string, "one mine")
    }

    /// Deleting the file elsewhere must not take away words typed since.
    func testWordsTypedAfterTheFileIsDeletedAreStillSaved() async throws {
        let page = try await open("one")
        let url = page.fileURL
        await Task.detached {
            var error: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &error) {
                try? FileManager.default.removeItem(at: $0)
            }
        }.value
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(page.textStorage.string, "one")
        type(" more", in: page)
        let saved = await eventually { fileNames.contains { text(folder.url.appending(path: $0)) == "one more" } }
        XCTAssertTrue(saved, "state \(page.documentState), files \(fileNames)")
    }
}
