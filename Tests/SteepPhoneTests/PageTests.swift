import SteepCore
import XCTest
@testable import SteepPhone

@MainActor
final class PageTests: XCTestCase {
    private var window: UIWindow!
    private var page: PageViewController!
    private var defaults: UserDefaults!
    private let suite = "com.benji.SteepPhoneTests.page"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        page = PageViewController(
            themeStore: ThemeStore(defaults: defaults), preferences: PreferencesStore(defaults: defaults)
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

    func testChangingTheSizeRestylesWhatIsAlreadyWritten() throws {
        page.textView.insertText("Hello")
        let preferences = PreferencesStore(defaults: defaults)
        preferences.fontSize = 24
        let bigger = PageViewController(themeStore: ThemeStore(defaults: defaults), preferences: preferences)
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
}
