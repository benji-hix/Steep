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

    /// The words are typed before the file is replaced, so UIDocument alone
    /// would drop them. The writer stays on them, and both versions are kept.
    func testUnsavedWordsSurviveTheFileBeingReplaced() async throws {
        let page = try await open("one")
        type(" mine", in: page)
        await writeFromOutside("theirs", to: page.fileURL, options: .forReplacing)
        let kept = await eventually { fileNames.count == 2 && text(page.fileURL) == "one mine" }
        XCTAssertTrue(kept, "\(contents)")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(contents, ["page.md": "one mine", "page other version.md": "theirs"])
        XCTAssertEqual(page.textStorage.string, "one mine")
    }

    /// UIDocument reads the file in the background. Typing does not wait.
    func testWordsTypedDuringAReloadSurvive() async throws {
        let page = try await open("one")
        let url = page.fileURL
        try Data("theirs".utf8).write(to: url)
        page.revert(toContentsOf: url, completionHandler: nil)
        type(" mine", in: page)
        let kept = await eventually { fileNames.count == 2 && text(url) == "one mine" }
        XCTAssertTrue(kept, "\(contents)")
        XCTAssertEqual(contents, ["page.md": "one mine", "page other version.md": "theirs"])
        XCTAssertEqual(page.textStorage.string, "one mine")
    }

    /// Left to itself, UIDocument stops noticing once it has saved the page,
    /// and its next save replaces the newer file.
    func testAPageThatHasSavedStillShowsTheNewVersion() async throws {
        for options in [NSFileCoordinator.WritingOptions.forReplacing, .forMerging, []] {
            let page = try await open("one", named: "saved-\(options.rawValue).md")
            type(" two", in: page)
            await page.saveNow()
            var reloads = 0
            page.onReload = { reloads += 1 }
            await writeFromOutside("theirs", to: page.fileURL, options: options)
            let reloaded = await eventually { page.textStorage.string == "theirs" }
            XCTAssertTrue(reloaded, "\(options)")
            type(" and mine", in: page)
            await page.saveNow()
            XCTAssertEqual(text(page.fileURL), "theirs and mine")
            XCTAssertEqual(reloads, 1)
        }
        XCTAssertEqual(fileNames.count, 3, "nothing needed keeping apart")
    }

    /// Nothing announces an uncoordinated write.
    func testASaveNeverReplacesAVersionThePageHasNotShown() async throws {
        let page = try await open("one")
        type(" two", in: page)
        await page.saveNow()
        try Data("theirs".utf8).write(to: page.fileURL, options: .atomic)
        type(" three", in: page)
        let saved = await page.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(contents, ["page.md": "one two three", "page other version.md": "theirs"])
    }

    /// Keeping the other version needs somewhere to put it. Until there is,
    /// neither version replaces the other.
    func testWhenTheOtherVersionCannotBeKeptNothingIsReplaced() async throws {
        let page = try await open("one")
        try Data("theirs".utf8).write(to: page.fileURL)
        type(" mine", in: page)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        let saved = await page.saveNow()
        let onDisk = text(page.fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path)
        XCTAssertFalse(saved)
        XCTAssertEqual(onDisk, "theirs")
        XCTAssertEqual(page.textStorage.string, "one mine")
        await page.saveNow()
        XCTAssertEqual(contents, ["page.md": "one mine", "page other version.md": "theirs"])
    }

    /// The page's own saves are never mistaken for someone else's.
    func testManyQuickSavesLeaveOnePage() async throws {
        let page = try await open("")
        var reloads = 0
        page.onReload = { reloads += 1 }
        for _ in 0..<60 {
            type("a", in: page)
            await page.saveNow()
        }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(contents, ["page.md": String(repeating: "a", count: 60)])
        XCTAssertEqual(reloads, 0)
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
        var movedTo: String?
        page.onMove = { movedTo = $0.lastPathComponent }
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
        XCTAssertEqual(movedTo, "moved.md")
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
