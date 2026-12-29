import SwiftUI

/// How the page's text is styled: size, line height, colour, bold and italic.
/// The rules act on the text storage, which both platforms have, so a draft
/// looks the same on each.
///
/// What stays with each editor is everything about being an editor: asking
/// before a change, registering undo, typing attributes, caret and scrolling.
public enum TextStyling {

    // MARK: - Size and line height

    public static func applyFont(size: CGFloat, lineHeightMultiple: CGFloat, to text: NSMutableAttributedString) {
        let style = paragraphStyle(size: size, lineHeightMultiple: lineHeightMultiple)
        text.beginEditing()
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            text.addAttributes(
                [.font: font(like: value as? PlatformFont, size: size), .paragraphStyle: style], range: range
            )
        }
        text.endEditing()
    }

    public static func paragraphStyle(size: CGFloat, lineHeightMultiple: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        style.paragraphSpacing = 4
        style.firstLineHeadIndent = size * 2
        return style
    }

    /// The app's face with the same bold and italic as `font`.
    public static func font(like font: PlatformFont?, size: CGFloat) -> PlatformFont {
        let name = PasteNormalizer.fontName(bold: StyledRun.isBold(font), italic: StyledRun.isItalic(font))
        return PlatformFont(name: name, size: size) ?? PlatformFont.systemFont(ofSize: size)
    }

    // MARK: - Colour

    public static func applyColor(_ color: PlatformColor, to text: NSMutableAttributedString) {
        text.beginEditing()
        text.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: text.length))
        text.endEditing()
    }

    // MARK: - Text brought back by undo

    /// The style the page has now. Theme and size changes restyle the text that
    /// is there at the time, so text brought back by undo still wears the old
    /// ones: Jasmine's ink is invisible on Oolong's page.
    public struct Current {
        private let size: CGFloat
        private let attributes: [NSAttributedString.Key: Any]

        public init(size: CGFloat, lineHeightMultiple: CGFloat, color: PlatformColor) {
            self.size = size
            attributes = [
                .paragraphStyle: paragraphStyle(size: size, lineHeightMultiple: lineHeightMultiple),
                .foregroundColor: color,
            ]
        }

        public func matches(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
            (attrs[.font] as? PlatformFont)?.pointSize == size
                && attributes.allSatisfy { key, value in (attrs[key] as? NSObject) == (value as? NSObject) }
        }

        /// The current style, in the face `attrs` has.
        public func restyled(_ attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            var new = attributes
            new[.font] = font(like: attrs[.font] as? PlatformFont, size: size)
            return new
        }

        /// Touches only what is out of date, so an ordinary undo changes nothing.
        public func restyleStale(in text: NSMutableAttributedString) {
            var stale: [(NSRange, [NSAttributedString.Key: Any])] = []
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
                if !matches(attrs) { stale.append((range, restyled(attrs))) }
            }
            guard !stale.isEmpty else { return }
            text.beginEditing()
            for (range, attrs) in stale { text.addAttributes(attrs, range: range) }
            text.endEditing()
        }
    }

    // MARK: - Bold and italic

    /// Turning bold or italic on or off, leaving the other one alone.
    public struct FaceChange {
        public enum Trait: Sendable { case bold, italic }

        private let trait: Trait
        private let isOn: Bool

        /// `font` is the one at the start of the selection, or the one the next
        /// typing would have: whether it has the trait decides on or off for
        /// the whole selection.
        public init(toggling trait: Trait, from font: PlatformFont?) {
            self.trait = trait
            isOn = switch trait {
            case .bold: !StyledRun.isBold(font)
            case .italic: !StyledRun.isItalic(font)
            }
        }

        public func font(for old: PlatformFont?) -> PlatformFont? {
            let bold = trait == .bold ? isOn : StyledRun.isBold(old)
            let italic = trait == .italic ? isOn : StyledRun.isItalic(old)
            return PlatformFont(name: PasteNormalizer.fontName(bold: bold, italic: italic), size: old?.pointSize ?? 16)
        }

        /// Run by run, so ⌘B on a sentence keeps its italic word italic.
        public func apply(to text: NSMutableAttributedString, in range: NSRange) {
            replaceFonts(in: text, range: range) { font(for: $0) }
        }
    }

    // MARK: - Dropping formatting

    /// Turns every bold or italic run regular, for text whose file has just
    /// been saved without formatting. Returns whether anything changed.
    @discardableResult
    public static func dropFormatting(in text: NSMutableAttributedString) -> Bool {
        replaceFonts(in: text, range: NSRange(location: 0, length: text.length), with: regularFont)
    }

    /// The regular face at the same size, or nil when `font` is already plain.
    public static func regularFont(for font: PlatformFont?) -> PlatformFont? {
        guard let font, StyledRun.isBold(font) || StyledRun.isItalic(font) else { return nil }
        return PlatformFont(name: SteepFont.regular, size: font.pointSize)
    }

    @discardableResult
    private static func replaceFonts(in text: NSMutableAttributedString, range: NSRange,
                                     with replacement: (PlatformFont?) -> PlatformFont?) -> Bool {
        var changes: [(NSRange, PlatformFont)] = []
        text.enumerateAttribute(.font, in: range) { value, run, _ in
            if let new = replacement(value as? PlatformFont) { changes.append((run, new)) }
        }
        guard !changes.isEmpty else { return false }
        text.beginEditing()
        for (run, new) in changes { text.addAttribute(.font, value: new, range: run) }
        text.endEditing()
        return true
    }
}
