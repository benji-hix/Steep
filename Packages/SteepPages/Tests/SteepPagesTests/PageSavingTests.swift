import SteepCore
import UIKit
import XCTest
@testable import SteepPages

@MainActor
final class PageSavingTests: PageTestCase {
    // MARK: - Round trips

    /// BOM, CRLF, bold, italic and a trailing newline, through the storage and
    /// a real save.
    func testFormattingAndFileFormatSurviveASave() async throws {
        let original = Data([0xEF, 0xBB, 0xBF]) + Data("one\r\n**two** *three* ***four***\r\n".utf8)
        let page = try await open(original)
        XCTAssertTrue(page.isMarkdown)
        XCTAssertFalse(page.isProtected)
        XCTAssertEqual(page.textStorage.string, "one\ntwo three four\n")

        type("five 😀\n", in: page)
        let saved = await page.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(bytes(page.fileURL), original + Data("five 😀\r\n".utf8))
    }

    func testPlainTextKeepsItsCharactersExactly() async throws {
        let page = try await open("a * b _c_ [d](e)", named: "page.txt")
        XCTAssertFalse(page.isMarkdown)
        XCTAssertFalse(page.isProtected)
        type(" **f**", in: page)
        await page.saveNow()
        XCTAssertEqual(text(page.fileURL), "a * b _c_ [d](e) **f**")
    }

    func testASavedPageReopensWithTheSameRuns() async throws {
        let page = try await open("plain **bold** *lean* ***both***")
        type("\nmore", in: page)
        await page.saveNow()
        let again = try await open(folder.createFile(named: "again", extension: "md", contents: bytes(page.fileURL)!))
        XCTAssertEqual(again.snapshot.runs, page.snapshot.runs)
        XCTAssertFalse(again.isProtected)
    }

    func testOpeningAndClosingWritesNothing() async throws {
        let page = try await open("untouched")
        let before = try FileManager.default.attributesOfItem(atPath: page.fileURL.path)[.modificationDate] as? Date
        try await Task.sleep(for: .seconds(1.5))
        _ = await page.closePage()
        let after = try FileManager.default.attributesOfItem(atPath: page.fileURL.path)[.modificationDate] as? Date
        XCTAssertEqual(before, after)
    }

    func testAFileThatIsNotUTF8DoesNotOpenAndIsUntouched() async throws {
        let latin1 = Data([0x68, 0xE9])
        let url = folder.url.appending(path: "latin.md")
        try latin1.write(to: url)
        let opened = await Page(fileURL: url).openPage()
        XCTAssertFalse(opened)
        XCTAssertEqual(bytes(url), latin1)
    }

    // MARK: - Autosave

    /// Nothing asks for a save and nothing closes the page.
    func testWordsReachTheDiskOnTheirOwn() async throws {
        let page = try await open("")
        type("a", in: page)
        let saved = await eventually(within: 4) { text(page.fileURL) == "a" }
        XCTAssertTrue(saved)
    }

    /// Steady typing never leaves a pause. The disk must keep up anyway, and
    /// typing that carries on after a save must still count.
    func testSavingKeepsUpWithTypingThatNeverPauses() async throws {
        let page = try await open("")
        var longestGap = 0
        for _ in 0..<50 {
            type("a", in: page)
            try await Task.sleep(for: .milliseconds(100))
            longestGap = max(longestGap, page.textStorage.length - (bytes(page.fileURL)?.count ?? 0))
        }
        XCTAssertLessThan(longestGap, 25, "characters at risk, at ten a second")
        let caughtUp = await eventually(within: 4) { bytes(page.fileURL)?.count == 50 }
        XCTAssertTrue(caughtUp)
    }

    func testAnEditMadeDuringASaveIsSavedToo() async throws {
        let page = try await open("")
        type("one", in: page)
        let first = Task { await page.saveNow() }
        await Task.yield()
        type(" two", in: page)
        _ = await first.value
        let saved = await eventually(within: 4) { text(page.fileURL) == "one two" }
        XCTAssertTrue(saved)
    }

    /// UIDocument does this itself; pinned because the app relies on it.
    func testLeavingTheAppSavesAtOnce() async throws {
        let page = try await open("")
        type("mid-sent", in: page)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        let saved = await eventually(within: 0.7) { text(page.fileURL) == "mid-sent" }
        XCTAssertTrue(saved, "sooner than the ordinary delay")
    }

    func testClosingSavesTheLastWords() async throws {
        let page = try await open("")
        type("the end", in: page)
        let closed = await page.closePage()
        XCTAssertTrue(closed)
        XCTAssertEqual(text(page.fileURL), "the end")
        let closedAgain = await page.closePage()
        XCTAssertTrue(closedAgain, "a second close answers rather than hanging")
    }

    func testAPageNobodyHoldsStillSavesItsWords() async throws {
        let url = try folder.createPage()
        do {
            let page = Page(fileURL: url)
            _ = await page.openPage()
            type("let go", in: page)
        }
        let saved = await eventually(within: 4) { text(url) == "let go" }
        XCTAssertTrue(saved)
    }

    func testAFailedSaveKeepsTheWordsAndTriesAgain() async throws {
        let page = try await open("")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        type("keep me", in: page)
        let saved = await page.saveNow()
        let closed = await page.closePage()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path)
        XCTAssertFalse(saved)
        XCTAssertFalse(closed, "a page whose words are not on disk stays open")
        XCTAssertEqual(page.textStorage.string, "keep me")
        XCTAssertTrue(page.hasUnsavedChanges)
        let savedLater = await eventually(within: 20) { text(page.fileURL) == "keep me" }
        XCTAssertTrue(savedLater, "nobody asked again")
    }

    func testEachSaveIsReportedOnce() async throws {
        let page = try await open("")
        var saves = 0
        page.onSave = { saves += 1 }
        type("a", in: page)
        await page.saveNow()
        XCTAssertEqual(saves, 1)
        await page.saveNow()
        XCTAssertEqual(saves, 1, "nothing to save, nothing to report")
    }

    // MARK: - Through a real text view

    /// Typing, deleting and undoing in a UITextView laid out on the page's own
    /// storage all reach the file.
    func testEditsInATextViewReachTheFile() async throws {
        let page = try await open("one")
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 300),
                              textContainer: page.makeTextContainer())
        page.textView = view
        XCTAssertNotNil(view.textLayoutManager, "the page stays on TextKit 2")
        XCTAssertTrue(view.textStorage === page.textStorage)

        view.selectedRange = NSRange(location: 3, length: 0)
        view.insertText(" two")
        XCTAssertTrue(page.hasUnsavedChanges)
        await page.saveNow()
        XCTAssertEqual(text(page.fileURL), "one two")

        view.deleteBackward()
        XCTAssertTrue(page.hasUnsavedChanges, "an edit after a save counts")
        await page.saveNow()
        XCTAssertEqual(text(page.fileURL), "one tw")
    }

    func testRepaintingIsNotAnEdit() async throws {
        let page = try await open("one **two**")
        page.textStorage.addAttribute(.foregroundColor, value: UIColor.red, range: NSRange(location: 0, length: 7))
        XCTAssertFalse(page.hasUnsavedChanges)
    }

    // MARK: - Names

    func testNewPagesAreNamedByDateAndNeverCollide() throws {
        let date = Date(timeIntervalSince1970: 1_798_533_000) // 2026-12-29 08:30 UTC
        let utc = TimeZone(identifier: "UTC")!
        let first = try folder.createPage(at: date, in: utc)
        try Data("kept".utf8).write(to: first)
        let second = try folder.createPage(at: date, in: utc)
        XCTAssertEqual(first.lastPathComponent, "2026-12-29 0830.md")
        XCTAssertEqual(second.lastPathComponent, "2026-12-29 0830 2.md")
        XCTAssertEqual(text(first), "kept")
    }
}
