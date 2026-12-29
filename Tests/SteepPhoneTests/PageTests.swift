import SteepCore
import SteepDrive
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
    private var noDrive: DriveConnection { DriveConnection(google: GoogleSignIn(clientID: ""), sync: nil) }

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
}
