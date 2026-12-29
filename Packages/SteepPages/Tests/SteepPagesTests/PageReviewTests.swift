import SteepCore
import UIKit
import XCTest
@testable import SteepPages

/// Bold and italic on characters the page's font does not have. The system
/// swaps in another font for those, which says nothing about their face.
@MainActor
final class PageFaceTests: PageTestCase {
    private let mixed = "**日本語** plain *きつね* ***🦊 狐***\n\n**a 😀 b** Привет **Привет** 日本"

    func testFacesSurviveOnCharactersTheFontLacks() async throws {
        let page = try await open(mixed)
        XCTAssertFalse(page.isProtected)
        type("\n\nmore", in: page)
        await page.saveNow()
        XCTAssertEqual(text(page.fileURL), mixed + "\n\nmore")
    }

    func testFacesSurviveRestylingAndTypingInAView() async throws {
        let page = try await open(mixed)
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: 300, height: 300),
                              textContainer: page.makeTextContainer())
        page.textView = view
        for size in [20.0, 31] {
            TextStyling.Current(size: size, lineHeightMultiple: 1.4, color: .red).restyleStale(in: page.textStorage)
        }
        TextStyling.applyFont(size: 24, lineHeightMultiple: 1.2, to: page.textStorage)
        // Inside the first bold word, so what is typed is bold as well.
        view.selectedRange = NSRange(location: 2, length: 0)
        view.insertText("x")
        view.insertText("本")
        await page.saveNow()
        XCTAssertEqual(text(page.fileURL), mixed.replacingOccurrences(of: "日本語", with: "日本x本語"))
    }

    func testAFaceCanBeTakenOffAgain() async throws {
        let page = try await open("**日本語 😀**")
        TextStyling.dropFormatting(in: page.textStorage)
        page.noteChange()
        await page.saveNow()
        XCTAssertEqual(text(page.fileURL), "日本語 😀")
    }

    func testBoldAndItalicChangeOneAtATime() async throws {
        let page = try await open("**日本**語")
        let all = NSRange(location: 0, length: 3)
        TextStyling.FaceChange(toggling: .italic, from: nil).apply(to: page.textStorage, in: all)
        page.noteChange()
        await page.saveNow()
        let runs = StyledRun.runs(in: page.textStorage)
        XCTAssertEqual(runs, [StyledRun(text: "日本", bold: true, italic: true),
                              StyledRun(text: "語", bold: false, italic: true)])
        let again = try await open(XCTUnwrap(bytes(page.fileURL)), named: "again.md")
        XCTAssertEqual(StyledRun.runs(in: again.textStorage), runs)
    }
}

/// Reloads that overlap, fail or arrive late, and files renamed or named
/// awkwardly.
@MainActor
final class PageAwkwardFileTests: PageTestCase {
    func testAReloadArrivingAfterThePageClosedIsRefused() async throws {
        let page = try await open("one")
        await page.closePage()
        let refused = expectation(description: "answered")
        page.revert(toContentsOf: page.fileURL) { success in
            XCTAssertFalse(success)
            refused.fulfill()
        }
        await fulfillment(of: [refused], timeout: 3)
    }

    func testClosingJustAfterAnOutsideChange() async throws {
        for wait in [0, 50, 200, 500, 700] {
            let page = try await open("one", named: "closing-\(wait).md")
            await writeFromOutside("theirs", to: page.fileURL, options: .forReplacing)
            try await Task.sleep(for: .milliseconds(wait))
            await page.closePage()
        }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(Set(contents.values), ["theirs"])
    }

    func testWordsTypedBetweenOverlappingReloadsSurvive() async throws {
        let page = try await open("one")
        let url = page.fileURL
        try Data("theirs".utf8).write(to: url)
        page.revert(toContentsOf: url, completionHandler: nil)
        type(" mine", in: page)
        page.revert(toContentsOf: url, completionHandler: nil)
        let kept = await eventually { fileNames.count == 2 && text(url) == "one mine" }
        XCTAssertTrue(kept, "\(contents)")
        XCTAssertEqual(page.textStorage.string, "one mine")
    }

    func testAVersionArrivingDuringAReloadIsShown() async throws {
        let page = try await open("one")
        for turn in 1...20 {
            try Data("first \(turn)".utf8).write(to: page.fileURL)
            page.revert(toContentsOf: page.fileURL, completionHandler: nil)
            try Data("second \(turn)".utf8).write(to: page.fileURL)
            page.revert(toContentsOf: page.fileURL, completionHandler: nil)
            let shown = await eventually { page.textStorage.string == "second \(turn)" }
            XCTAssertTrue(shown)
        }
    }

    func testAnUnreadableNewVersionIsKeptAndThePageCarriesOn() async throws {
        let page = try await open("one")
        let url = page.fileURL
        let latin = Data([0x63, 0x61, 0x66, 0xE9])
        await writeFromOutside(latin, to: url)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(page.textStorage.string, "one")
        type(" two", in: page)
        let saved = await page.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(text(url), "one two")
        XCTAssertEqual(bytes(folder.url.appending(path: "page other version.md")), latin)

        await writeFromOutside("theirs", to: url, options: .forReplacing)
        let shown = await eventually { page.textStorage.string == "theirs" }
        XCTAssertTrue(shown, "still noticing")
        let closed = await page.closePage()
        XCTAssertTrue(closed)
    }

    /// The file cannot be read at all for a while.
    func testAReloadThatFailsLeavesAWorkingPage() async throws {
        let page = try await open("one")
        let url = page.fileURL
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let answered = expectation(description: "answered")
        page.revert(toContentsOf: url) { _ in answered.fulfill() }
        await fulfillment(of: [answered], timeout: 3)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        type(" two", in: page)
        let saved = await eventually { text(url) == "one two" }
        XCTAssertTrue(saved, "\(contents)")
        let closed = await page.closePage()
        XCTAssertTrue(closed)
    }

    /// The name no longer says markdown, but the file still is.
    func testRenamingToPlainTextKeepsTheFormatting() async throws {
        let page = try await open("a **b** c \\*")
        let new = folder.url.appending(path: "page.txt")
        await move(page.fileURL, to: new)
        let followed = await eventually { page.fileURL.lastPathComponent == "page.txt" }
        XCTAssertTrue(followed)
        type(" x", in: page)
        await page.saveNow()
        XCTAssertEqual(contents, ["page.txt": "a **b** c \\* x"])
    }

    /// UIDocument stops watching the file in the background, and on return it
    /// reloads from its own queue or, for a page never saved, not at all.
    func testReturningToTheAppShowsWhatChangedMeanwhile() async throws {
        let center = NotificationCenter.default, app = UIApplication.shared
        for hasSaved in [false, true] {
            let page = try await open("one", named: "away-\(hasSaved).md")
            if hasSaved {
                type(" two", in: page)
                await page.saveNow()
            }
            center.post(name: UIApplication.willResignActiveNotification, object: app)
            center.post(name: UIApplication.didEnterBackgroundNotification, object: app)
            try await Task.sleep(for: .milliseconds(300))
            await writeFromOutside("theirs", to: page.fileURL, options: .forReplacing)
            center.post(name: UIApplication.willEnterForegroundNotification, object: app)
            center.post(name: UIApplication.didBecomeActiveNotification, object: app)
            let shown = await eventually { page.textStorage.string == "theirs" }
            XCTAssertTrue(shown, "hasSaved: \(hasSaved)")
            type(" mine", in: page)
            await page.saveNow()
            XCTAssertEqual(text(page.fileURL), "theirs mine")
        }
        XCTAssertEqual(fileNames.count, 2)
    }

    func testAReloadAskedForOffTheMainThread() async throws {
        let page = try await open("one")
        try Data("theirs".utf8).write(to: page.fileURL)
        nonisolated(unsafe) let sent = page
        DispatchQueue.global().async { sent.revert(toContentsOf: sent.fileURL, completionHandler: nil) }
        let shown = await eventually { page.textStorage.string == "theirs" }
        XCTAssertTrue(shown)
    }

    func testCancelShowsAVersionThatArrivedDuringTheQuestion() async throws {
        let page = try await open("a [link](https://a.b)")
        type(" x", in: page)
        await writeFromOutside("newer [link](https://a.b)", to: page.fileURL, options: .forReplacing)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(page.textStorage.string, "a link x")
        page.discardEdits()
        let shown = await eventually { page.textStorage.string == "newer link" }
        XCTAssertTrue(shown)
    }

    func testTheCopyOfAnAddressIsNotProtected() async throws {
        let page = try await open("see https://a.b/c_d and `code`")
        XCTAssertTrue(page.isProtected)
        let copy = try await open(page.duplicate())
        XCTAssertFalse(copy.isProtected)
        XCTAssertEqual(copy.snapshot.runs, page.snapshot.runs)
    }

    func testTheCopyOfARenamedPageKeepsItsFormatting() async throws {
        let page = try await open("**this** and `code`")
        await move(page.fileURL, to: folder.url.appending(path: "page.txt"))
        let followed = await eventually { page.fileURL.lastPathComponent == "page.txt" }
        XCTAssertTrue(followed)
        let copy = try await open(page.duplicate())
        XCTAssertEqual(copy.fileURL.lastPathComponent, "page copy.md")
        XCTAssertEqual(copy.snapshot.runs, page.snapshot.runs)
    }

    func testAVeryLongNameStillKeepsBothVersions() async throws {
        for name in [String(repeating: "a", count: 245), String(repeating: "語", count: 80)] {
            let page = try await open("one", named: name + ".md")
            try Data("theirs".utf8).write(to: page.fileURL, options: .atomic)
            type(" mine", in: page)
            let saved = await page.saveNow()
            XCTAssertTrue(saved)
            XCTAssertEqual(text(page.fileURL), "one mine")
        }
        XCTAssertEqual(contents.values.filter { $0 == "theirs" }.count, 2)
    }

    /// A write that fails part way, as on a full phone, stood in for by a
    /// folder that takes no new files.
    func testAFailedNewFileLeavesNothingBehind() throws {
        let before = try FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        XCTAssertThrowsError(try folder.createFile(named: "page", extension: "md", contents: Data("x".utf8)))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path)
        XCTAssertEqual(fileNames, [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()).sorted(), before.sorted())
    }

    @nonobjc private func writeFromOutside(_ data: Data, to url: URL) async {
        await Task.detached {
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: nil) {
                try? data.write(to: $0, options: .atomic)
            }
        }.value
    }

    @nonobjc private func move(_ old: URL, to new: URL) async {
        await Task.detached {
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(writingItemAt: old, options: .forMoving,
                                   writingItemAt: new, options: .forReplacing, error: nil) {
                try? FileManager.default.moveItem(at: $0, to: $1)
                coordinator.item(at: $0, didMoveTo: $1)
            }
        }.value
    }
}
