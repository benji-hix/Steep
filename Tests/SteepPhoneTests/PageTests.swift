import SteepCore
import SteepPages
import XCTest
@testable import SteepPhone

@MainActor
final class PageTests: XCTestCase {
    private var window: UIWindow!
    private var page: PageViewController!
    private var defaults: UserDefaults!
    private var folder: URL!
    private let suite = "com.benji.SteepPhoneTests.page"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        folder = FileManager.default.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)")
        page = PageViewController(
            page: try await openPage(), themeStore: ThemeStore(defaults: defaults), preferences: PreferencesStore(defaults: defaults), drive: noDrive
        )
        window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        page.updatePropertiesIfNeeded()
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        page = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Pages are tested without Google Drive.
    private var noDrive: DriveConnection { DriveConnection() }

    private func openPage(_ contents: String = "") async throws -> Page {
        let url = try PageFolder(url: folder).createPage()
        try Data(contents.utf8).write(to: url)
        let page = Page(fileURL: url)
        let opened = await page.openPage()
        XCTAssertTrue(opened)
        return page
    }

    private func attribute(_ key: NSAttributedString.Key, at index: Int = 0) -> Any? {
        page.textView.textStorage.attribute(key, at: index, effectiveRange: nil)
    }

    /// A missing face would fall back to the system font without a word.
    func testTypedTextIsInCrimsonProAndTheThemesInk() throws {
        page.textView.insertText("Hello")
        let font = try XCTUnwrap(attribute(.font) as? UIFont)
        XCTAssertEqual(font.fontName, SteepFont.regular)
        XCTAssertEqual(font.pointSize, 18)
        XCTAssertEqual(attribute(.foregroundColor) as? UIColor, ThemeStore(defaults: defaults).displayedTextColor)
        let style = try XCTUnwrap(attribute(.paragraphStyle) as? NSParagraphStyle)
        XCTAssertEqual(style.lineHeightMultiple, 1.6, accuracy: 0.001)
    }

    func testAPageEmptiedByDeletingKeepsItsFace() throws {
        page.textView.insertText("a")
        page.textView.deleteBackward()
        XCTAssertEqual(page.textView.text, "")
        page.textView.insertText("b")
        XCTAssertEqual((attribute(.font) as? UIFont)?.fontName, SteepFont.regular)
        XCTAssertNotNil(attribute(.paragraphStyle))
    }

    func testChangingTheSizeRestylesWhatIsAlreadyWritten() async throws {
        page.textView.insertText("Hello")
        let preferences = PreferencesStore(defaults: defaults)
        preferences.fontSize = 24
        let bigger = PageViewController(
            page: try await openPage(), themeStore: ThemeStore(defaults: defaults), preferences: preferences, drive: noDrive
        )
        window.rootViewController = bigger
        bigger.updatePropertiesIfNeeded()
        bigger.textView.insertText("Hello")
        preferences.fontSize = 26
        bigger.updatePropertiesIfNeeded()
        let font = bigger.textView.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        XCTAssertEqual(font?.pointSize, 26)
        XCTAssertEqual(bigger.textView.text, "Hello")
    }

    func testTheCaretIsTheHeightOfTheLetters() throws {
        page.textView.insertText("Hello")
        let caret = page.textView.caretRect(for: page.textView.endOfDocument)
        let font = try XCTUnwrap(attribute(.font) as? UIFont)
        XCTAssertEqual(caret.height, font.lineHeight, accuracy: 0.5)
    }

    func testThePageTakesTheKeyboardWithoutATouch() {
        page.textView.resignFirstResponder()
        page.takeKeyboard()
        XCTAssertTrue(page.textView.isFirstResponder)
    }

    func testNothingIsCorrectedSuggestedOrMarked() {
        let view = page.textView
        XCTAssertEqual(view.autocorrectionType, .no)
        XCTAssertEqual(view.spellCheckingType, .no)
        XCTAssertEqual(view.grammarCheckingType, .no)
        XCTAssertEqual(view.inlinePredictionType, .no)
        XCTAssertEqual(view.writingToolsBehavior, .none)
        XCTAssertEqual(view.smartQuotesType, .no)
        XCTAssertEqual(view.smartDashesType, .no)
        XCTAssertNotNil(view.textLayoutManager, "the page should stay on TextKit 2")
    }

    // MARK: - Saving

    func testTypingOnThePageReachesTheFile() async throws {
        page.textView.insertText("Hello")
        let saved = await page.page.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: page.page.fileURL, encoding: .utf8), "Hello")
    }

    /// Restyling repaints everything; it must not lose a face or write a file.
    func testAnOpenedPageIsStyledWithoutCountingAsAnEdit() async throws {
        let opened = PageViewController(
            page: try await openPage("one **two**"),
            themeStore: ThemeStore(defaults: defaults), preferences: PreferencesStore(defaults: defaults), drive: noDrive
        )
        window.rootViewController = opened
        opened.updatePropertiesIfNeeded()
        let storage = opened.textView.textStorage
        let font = try XCTUnwrap(storage.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(font.fontName, SteepFont.bold)
        XCTAssertNotNil(storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil))
        XCTAssertFalse(opened.page.hasUnsavedChanges)
        XCTAssertEqual(opened.textView.selectedRange.location, 7, "ready to carry on writing")
    }

    /// Typed as a keyboard does it: UITextInput's own `insertText` skips the
    /// delegate, so the question is put to the delegate directly.
    func testEditingAProtectedPageAsksFirst() async throws {
        let lossy = "see [the site](https://example.com)"
        let opened = PageViewController(
            page: try await openPage(lossy),
            themeStore: ThemeStore(defaults: defaults), preferences: PreferencesStore(defaults: defaults), drive: noDrive
        )
        window.rootViewController = opened
        opened.updatePropertiesIfNeeded()
        let view = opened.textView
        let end = view.selectedRange
        func mayEdit() -> Bool? { view.delegate?.textView?(view, shouldChangeTextIn: end, replacementText: "x") }

        XCTAssertEqual(mayEdit(), false)
        let alert = try XCTUnwrap(opened.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.actions.map(\.title), ["Duplicate", "Edit Anyway", "Cancel"])
        XCTAssertEqual(view.text, "see the site")
        XCTAssertEqual(try String(contentsOf: opened.page.fileURL, encoding: .utf8), lossy)

        opened.page.editAnyway()
        XCTAssertEqual(mayEdit(), true)
    }

    // MARK: - Centring

    private var scrollView: PageScrollView { page.scrollView }

    private func layOut() {
        page.view.setNeedsLayout()
        scrollView.setNeedsLayout()
        window.layoutIfNeeded()
    }

    /// How far down the display the caret's line is, once the page arrives.
    private func caretFraction() throws -> CGFloat {
        let caret = try XCTUnwrap(page.textView.caretPlacement())
        return (caret.line.midY + page.textView.frame.minY - scrollView.target) / scrollView.bounds.height
    }

    private func write(paragraphs: Int) {
        let sentence = "The tea steeps slowly while the evening settles over the quiet rooftops. "
        page.textView.insertText((0..<paragraphs).map { _ in String(repeating: sentence, count: 3) }
            .joined(separator: "\n"))
        layOut()
    }

    func testAnEmptyPageHasItsCaretNearTheMiddle() throws {
        layOut()
        XCTAssertEqual(try caretFraction(), 0.45, accuracy: 0.05)
    }

    func testTheLineBeingWrittenStaysNearTheMiddle() throws {
        layOut()
        for _ in 0..<60 {
            page.textView.insertText("The tea steeps slowly.\n")
            XCTAssertTrue((0.25...0.75).contains(try caretFraction()))
        }
        page.textView.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertTrue((0.25...0.75).contains(try caretFraction()))
    }

    func testTextLongerThanTheDisplayIsAllThere() {
        write(paragraphs: 40)
        XCTAssertGreaterThan(page.textView.bounds.height, 3 * scrollView.bounds.height)
        XCTAssertGreaterThan(page.textView.caretRect(for: page.textView.endOfDocument).minY, scrollView.bounds.height)
    }

    /// Without this every keystroke lays out the whole page.
    func testOnlyTheVisiblePartOfALongPageIsLaidOut() throws {
        write(paragraphs: 200)
        let viewport = try XCTUnwrap(page.textView.textLayoutManager).textViewportLayoutController.viewportBounds
        XCTAssertLessThanOrEqual(viewport.height, 2 * scrollView.bounds.height + 1)
        XCTAssertGreaterThan(page.textView.bounds.height, 10 * viewport.height)
    }

    /// TextKit's estimate of a long page changes as it is measured, which once
    /// left the page far above a big paste's caret.
    func testABigPasteEndsWithTheCaretInView() throws {
        write(paragraphs: 40)
        for _ in 0..<7 {
            page.textView.insertText(page.textView.text)
            XCTAssertTrue((0.15...0.85).contains(try caretFraction()))
        }
    }

    func testDoublingAVeryLongPageEndsWithTheCaretInView() throws {
        page.textView.insertText(
            String(repeating: "steeping slowly ", count: 17) + "\n" + String(repeating: "steeping slowly ", count: 18) + "\n\n"
        )
        while page.textView.textStorage.length < 500_000 {
            let text = page.textView.text!
            page.textView.selectAll(nil)
            page.textView.insertText(text)
            page.textView.insertText(text)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
        XCTAssertEqual(scrollView.contentOffset.y, scrollView.target, accuracy: 1)
        XCTAssertTrue((0.15...0.85).contains(try caretFraction()))
    }

    func testSelectingDoesNotMoveThePage() {
        write(paragraphs: 40)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        let place = scrollView.target
        page.textView.selectedRange = NSRange(location: 200, length: 900)
        XCTAssertEqual(scrollView.target, place)
        page.textView.selectAll(nil)
        scrollView.scrollRectToVisible(CGRect(x: 0, y: 0, width: 1, height: 1), animated: false)
        XCTAssertEqual(scrollView.contentOffset.y, scrollView.target)
        XCTAssertEqual(scrollView.target, place)
    }

    func testTheKeyboardComingOrGoingLeavesASelectionInPlace() {
        write(paragraphs: 40)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        page.textView.selectAll(nil)
        let place = scrollView.contentOffset.y - page.textView.frame.minY
        window.frame.size.height -= 330
        layOut()
        XCTAssertEqual(scrollView.contentOffset.y - page.textView.frame.minY, place, accuracy: 1)
    }

    func testTheKeyboardGoingLeavesASelectionAtTheEndInView() throws {
        window.frame.size.height = 678
        write(paragraphs: 40)
        window.frame.size.height -= 330
        layOut()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        page.textView.selectedRange = NSRange(location: page.textView.textStorage.length - 8, length: 7)
        window.frame.size.height += 330
        layOut()
        XCTAssertTrue((0.3...0.7).contains(try caretFraction()))
        XCTAssertLessThanOrEqual(
            scrollView.contentOffset.y, scrollView.contentSize.height - scrollView.bounds.height
        )
    }

    func testTypingOnAnOverscrolledPageBringsItBack() {
        page.textView.insertText("tea")
        layOut()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        scrollView.contentOffset.y = -40
        page.textView.insertText("s")
        XCTAssertGreaterThanOrEqual(scrollView.target, 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        XCTAssertGreaterThanOrEqual(scrollView.contentOffset.y, 0)
    }

    func testSelectingEverythingOnAnOverscrolledPageBringsItBack() {
        write(paragraphs: 40)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        scrollView.contentOffset.y = -40
        page.textView.selectAll(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
        XCTAssertEqual(scrollView.contentOffset.y, 0)
    }

    func testChangingTheSizeAwayFromTheCaretKeepsTheLineBeingRead() throws {
        writeAnUnevenPage()
        let textView = page.textView
        scrollView.contentOffset.y = scrollView.contentSize.height / 4
        layOut()
        let middle = { self.scrollView.contentOffset.y + self.scrollView.bounds.height / 2 - textView.frame.minY }
        for everything in [false, true] {
            if everything { textView.selectAll(nil) }
            let read = textView.offset(atHeight: middle())
            page.makeTextBigger()
            layOut()
            let line = try XCTUnwrap(textView.caretPlacement(at: read)).line
            XCTAssertEqual(line.midY, middle(), accuracy: 60)
        }
    }

    func testKillLineLeavesUnfinishedInputItsKeys() {
        let hasKillLine = { self.page.textView.keyCommands?.contains { $0.input == "k" } ?? false }
        XCTAssertTrue(hasKillLine())
        page.textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertFalse(hasKillLine())
        page.textView.unmarkText()
        XCTAssertTrue(hasKillLine())
    }

    func testADisplayOfAnotherSizeCentresTheCaretAgain() throws {
        write(paragraphs: 40)
        let middle = NSRange(location: page.textView.textStorage.length / 2, length: 0)
        page.textView.selectedRange = middle
        for size in [CGSize(width: 669, height: 475), CGSize(width: 678, height: 466), CGSize(width: 466, height: 678)] {
            window.frame.size = size
            layOut()
            XCTAssertTrue((0.15...0.85).contains(try caretFraction()), "\(size)")
            XCTAssertEqual(page.textView.selectedRange, middle)
        }
    }

    /// Paragraphs of every length, so TextKit's guesses at their height are wrong.
    private func writeAnUnevenPage() {
        let paragraphs = (0..<700).map { String(repeating: "steeping slowly ", count: [2, 60, 8, 30, 4, 16, 45][$0 % 7]) }
        page.textView.insertText(paragraphs.joined(separator: "\n"))
        layOut()
        page.textView.selectedRange = NSRange(location: page.textView.textStorage.length * 2 / 3, length: 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
    }

    /// The tops of the paragraphs on the display that are drawn somewhere else.
    private func misdrawnParagraphs() throws -> [CGFloat] {
        let textView = page.textView
        let layout = try XCTUnwrap(textView.textLayoutManager)
        var views = textView.subviews
        var drawn: [CGFloat] = []
        while let view = views.popLast() {
            if "\(type(of: view))".contains("LayoutFragmentView") { drawn.append(view.frame.minY) }
            views += view.subviews
        }
        XCTAssertFalse(drawn.isEmpty, "UIKit draws paragraphs in some other view now")
        let display = textView.convert(scrollView.bounds, from: scrollView)
        let caret = try XCTUnwrap(layout.location(layout.documentRange.location, offsetBy: textView.selectedRange.location))
        var misdrawn: [CGFloat] = []
        for direction: NSTextLayoutFragment.EnumerationOptions in [[], .reverse] {
            layout.enumerateTextLayoutFragments(from: caret, options: direction) { fragment in
                let frame = fragment.layoutFragmentFrame
                guard frame.intersects(display) else { return false }
                if !drawn.contains(where: { abs($0 - frame.minY) < 1 }) { misdrawn.append(frame.minY) }
                return true
            }
        }
        return misdrawn
    }

    func testUnfoldingALongPageDrawsTheLinesWhereTheCaretExpectsThem() throws {
        writeAnUnevenPage()
        for size in [CGSize(width: 951, height: 1100), CGSize(width: 669, height: 1100), CGSize(width: 466, height: 678)] {
            // Animated, as when the phone turns.
            UIView.animate(withDuration: 0.3) {
                self.window.frame.size = size
                self.window.layoutIfNeeded()
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
            XCTAssertEqual(try misdrawnParagraphs(), [], "\(size)")
            XCTAssertTrue((0.1...0.9).contains(try caretFraction()), "\(size)")
        }
    }

    func testTheFirstKeyAfterUnfoldingDoesNotSendALongPageFlying() throws {
        writeAnUnevenPage()
        for width in [951.0, 669, 951] {
            window.frame.size = CGSize(width: width, height: 1100)
            window.layoutIfNeeded()
            page.textView.insertText("W")
            XCTAssertLessThan(abs(scrollView.target - scrollView.contentOffset.y), scrollView.bounds.height, "\(width)")
            XCTAssertTrue((0.1...0.9).contains(try caretFraction()), "\(width)")
        }
    }

    func testTypingAfterAChangeOfSizeLeavesThePageAlone() throws {
        write(paragraphs: 40)
        // Inside a paragraph's second line, well within the middle of the display.
        let text = page.textView.textStorage.mutableString
        let start = text.lineRange(for: NSRange(location: text.length / 2, length: 0)).location
        page.textView.selectedRange = NSRange(location: start + 65, length: 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        for _ in 0..<3 {
            page.makeTextBigger()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        let place = scrollView.contentOffset.y
        page.textView.insertText("W")
        XCTAssertEqual(scrollView.contentOffset.y, place)
        XCTAssertEqual(scrollView.target, place)
    }

    func testDraggingOneEndOfASelectionKeepsTheOther() throws {
        write(paragraphs: 3)
        let textView = page.textView
        func caret(_ offset: Int) throws -> CGRect {
            textView.caretRect(for: try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: offset)))
        }
        let line = try caret(4)
        textView.selectedRange = NSRange(location: 4, length: 3)
        let end = CGPoint(x: try caret(7).midX, y: line.maxY + 6)
        let start = CGPoint(x: line.midX, y: line.minY - 6)
        XCTAssertEqual(textView.fixedEnd(whenGrabbedAt: end, within: 40), 4)
        XCTAssertEqual(textView.fixedEnd(whenGrabbedAt: start, within: 40), 7)
        XCTAssertNil(textView.fixedEnd(whenGrabbedAt: CGPoint(x: end.x, y: end.y + 60), within: 40))

        let far = try caret(300)
        textView.select(from: 4, to: CGPoint(x: far.midX, y: far.midY))
        XCTAssertEqual(textView.selectedRange, NSRange(location: 4, length: 296))
        textView.select(from: 300, to: CGPoint(x: line.midX, y: line.midY))
        XCTAssertEqual(textView.selectedRange, NSRange(location: 4, length: 296))
        textView.select(from: 4, to: CGPoint(x: line.midX, y: line.midY))
        XCTAssertEqual(textView.selectedRange.length, 296, "a drag never ends in no selection")
    }

    func testSelectingStopsAPageThatIsStillMoving() {
        write(paragraphs: 40)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.3))
        page.textView.selectedRange = NSRange(location: 0, length: 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertNotEqual(scrollView.target, scrollView.contentOffset.y, "the page should be on its way")
        page.textView.selectedRange = NSRange(location: 0, length: 30)
        XCTAssertEqual(scrollView.target, scrollView.contentOffset.y)
    }

    func testTypingWhileThePageMovesStillEndsWithTheCaretInView() throws {
        writeAnUnevenPage()
        page.textView.selectedRange = NSRange(location: page.textView.textStorage.length / 5, length: 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        page.textView.insertText("W")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.5))
        XCTAssertTrue((0.15...0.85).contains(try caretFraction()))
        XCTAssertEqual(scrollView.target, scrollView.contentOffset.y, accuracy: 1)
    }

    func testChangingTheSizeKeepsTheLineWhereItWas() throws {
        write(paragraphs: 40)
        page.textView.selectedRange = NSRange(location: page.textView.textStorage.length / 2, length: 0)
        let before = try caretFraction()
        for _ in 0..<5 { page.makeTextBigger() }
        page.updatePropertiesIfNeeded()
        XCTAssertEqual((attribute(.font) as? UIFont)?.pointSize, 23)
        XCTAssertEqual(try caretFraction(), before, accuracy: 0.05)
    }

    // MARK: - Keys

    /// Undo groups edits by turn of the event loop, which a test doesn't have.
    private func endEvent() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }

    func testKillLineTakesTheRestOfTheParagraphAndItsNewline() {
        let view = page.textView
        view.insertText("one two\nthree")
        endEvent()
        view.selectedRange = NSRange(location: 4, length: 0)
        view.killLine()
        endEvent()
        XCTAssertEqual(view.text, "one three")
        XCTAssertEqual(view.selectedRange, NSRange(location: 4, length: 0))
        view.undoManager?.undo()
        XCTAssertEqual(view.text, "one two\nthree")
        view.selectedRange = NSRange(location: 13, length: 0)
        view.killLine()
        XCTAssertEqual(view.text, "one two\nthree")
    }

    /// The delegate is where a file Steep can't save back exactly is protected.
    func testKillLineAsksTheDelegateFirst() {
        final class Refusal: NSObject, UITextViewDelegate {
            func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool { false }
        }
        page.textView.insertText("one two")
        page.textView.selectedRange = NSRange(location: 0, length: 0)
        let refusal = Refusal()
        page.textView.delegate = refusal
        page.textView.killLine()
        XCTAssertEqual(page.textView.text, "one two")
    }

    /// The same on a real protected page, where the question is what stops it.
    func testKillLineOnAProtectedPageAsksAndChangesNothing() async throws {
        let opened = PageViewController(
            page: try await openPage("see [the site](https://example.com)"),
            themeStore: ThemeStore(defaults: defaults), preferences: PreferencesStore(defaults: defaults), drive: noDrive
        )
        window.rootViewController = opened
        opened.textView.selectedRange = NSRange(location: 0, length: 0)
        opened.textView.killLine()
        XCTAssertEqual(opened.textView.text, "see the site")
        XCTAssertFalse(opened.page.hasUnsavedChanges)
        XCTAssertTrue(opened.presentedViewController is UIAlertController)
    }

    func testKillLineReachesTheFile() async throws {
        page.textView.insertText("one two\nthree")
        page.textView.selectedRange = NSRange(location: 4, length: 0)
        page.textView.killLine()
        let saved = await page.page.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: page.page.fileURL, encoding: .utf8), "one three")
    }

    // MARK: - A long page and its file

    private let paragraph = String(repeating: "The tea steeps slowly while the evening settles. ", count: 5)

    func testALongPageOpensAtItsEndAndAllThere() async throws {
        let text = (0..<200).map { "\($0) \(paragraph)" }.joined(separator: "\n")
        page = PageViewController(
            page: try await openPage(text),
            themeStore: ThemeStore(defaults: defaults), preferences: PreferencesStore(defaults: defaults), drive: noDrive
        )
        window.rootViewController = page
        page.updatePropertiesIfNeeded()
        layOut()
        XCTAssertGreaterThan(page.textView.bounds.height, 10 * scrollView.bounds.height)
        XCTAssertTrue((0.15...0.85).contains(try caretFraction()))
        XCTAssertEqual(scrollView.contentOffset.y, scrollView.target, accuracy: 1)
        XCTAssertFalse(page.page.hasUnsavedChanges)
    }

    /// Sync replaces the words under a page nobody is typing on.
    func testANewVersionFromOutsideKeepsTheCaretInView() async throws {
        write(paragraphs: 40)
        await page.page.saveNow()
        let url = page.page.fileURL
        for count in [120, 2] {
            let text = (0..<count).map { "\($0) \(paragraph)" }.joined(separator: "\n")
            try Data(text.utf8).write(to: url)
            await withCheckedContinuation { done in
                page.page.revert(toContentsOf: url) { _ in done.resume() }
            }
            page.updatePropertiesIfNeeded()
            layOut()
            try await Task.sleep(for: .seconds(1.5))
            XCTAssertEqual(page.textView.text, text)
            let place = try caretFraction()
            XCTAssertTrue((0.15...0.85).contains(place), "\(place) with \(count) paragraphs")
            XCTAssertEqual(scrollView.contentOffset.y, scrollView.target, accuracy: 1)
            XCTAssertEqual((attribute(.font) as? UIFont)?.pointSize, 18)
            XCTAssertFalse(page.page.hasUnsavedChanges)
        }
    }

    func testTextBroughtBackByUndoWearsTheCurrentSize() {
        page.textView.insertText("one two")
        endEvent()
        page.textView.selectAll(nil)
        page.textView.deleteBackward()
        endEvent()
        page.makeTextBigger()
        page.updatePropertiesIfNeeded()
        page.textView.undoManager?.undo()
        page.updatePropertiesIfNeeded()
        XCTAssertEqual(page.textView.text, "one two")
        XCTAssertEqual((attribute(.font) as? UIFont)?.pointSize, 19)
    }
}
