import SwiftUI
import XCTest
@testable import SteepCore

final class TextStylingTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        SteepFont.register()
    }

    private let mixed = [
        StyledRun(text: "one ", bold: false, italic: false),
        StyledRun(text: "two", bold: false, italic: true),
        StyledRun(text: " three", bold: true, italic: false),
    ]

    /// As the storage is after a read: faces only.
    private func text(_ runs: [StyledRun]) -> NSMutableAttributedString {
        NSMutableAttributedString(attributedString: PasteNormalizer.attributedString(runs: runs, baseAttributes: [:]))
    }

    private func all(_ text: NSAttributedString) -> NSRange { NSRange(location: 0, length: text.length) }

    func testSizeAndLineHeightReachAllTextAndKeepItsFaces() {
        let text = text(mixed)
        TextStyling.applyFont(size: 24, lineHeightMultiple: 1.8, to: text)
        XCTAssertEqual(StyledRun.runs(in: text), mixed)
        text.enumerateAttributes(in: all(text)) { attrs, _, _ in
            XCTAssertEqual((attrs[.font] as? PlatformFont)?.pointSize, 24)
            let style = attrs[.paragraphStyle] as? NSParagraphStyle
            XCTAssertEqual(style?.lineHeightMultiple, 1.8)
            XCTAssertEqual(style?.firstLineHeadIndent, 48)
        }
    }

    func testTogglingBoldFollowsTheFirstCharacterAndKeepsItalic() {
        let text = text(mixed)
        let first = text.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont
        TextStyling.FaceChange(toggling: .bold, from: first).apply(to: text, in: all(text))
        XCTAssertEqual(StyledRun.runs(in: text), [
            StyledRun(text: "one ", bold: true, italic: false),
            StyledRun(text: "two", bold: true, italic: true),
            StyledRun(text: " three", bold: true, italic: false),
        ])
    }

    func testTogglingItalicOffKeepsBoldAndLeavesTheRestAlone() {
        let text = text([
            StyledRun(text: "both", bold: true, italic: true),
            StyledRun(text: " lean", bold: false, italic: true),
        ])
        let first = text.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont
        TextStyling.FaceChange(toggling: .italic, from: first).apply(to: text, in: NSRange(location: 0, length: 4))
        XCTAssertEqual(StyledRun.runs(in: text), [
            StyledRun(text: "both", bold: true, italic: false),
            StyledRun(text: " lean", bold: false, italic: true),
        ])
    }

    func testRestylingReachesOnlyOutOfDateTextAndKeepsItsFace() {
        let ink = Theme.oolong.textColor
        let current = TextStyling.Current(size: 18, lineHeightMultiple: 1.6, color: ink)
        let text = text(mixed)
        TextStyling.applyFont(size: 18, lineHeightMultiple: 1.6, to: text)
        TextStyling.applyColor(ink, to: text)
        let upToDate = NSAttributedString(attributedString: text)

        let restored = self.text([StyledRun(text: "back", bold: true, italic: false)])
        TextStyling.applyFont(size: 14, lineHeightMultiple: 1.6, to: restored)
        TextStyling.applyColor(Theme.jasmine.textColor, to: restored)
        text.append(restored)
        current.restyleStale(in: text)

        XCTAssertEqual(text.attributedSubstring(from: all(upToDate)), upToDate)
        text.enumerateAttributes(in: all(text)) { attrs, _, _ in XCTAssertTrue(current.matches(attrs)) }
        XCTAssertEqual(StyledRun.runs(in: text).last, StyledRun(text: " threeback", bold: true, italic: false))
    }

    func testDroppingFormattingKeepsTheWordsAndSaysWhetherItChangedAnything() {
        let text = text(mixed)
        XCTAssertTrue(TextStyling.dropFormatting(in: text))
        XCTAssertEqual(StyledRun.runs(in: text), [StyledRun(text: "one two three", bold: false, italic: false)])
        XCTAssertFalse(TextStyling.dropFormatting(in: text))
    }
}
