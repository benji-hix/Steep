import SwiftUI

public struct StyledRun: Equatable, Sendable {
    public var text: String
    public var bold: Bool
    public var italic: Bool

    public init(text: String, bold: Bool, italic: Bool) {
        self.text = text
        self.bold = bold
        self.italic = italic
    }
}

extension [StyledRun] {
    /// Adds text, joining it to the last run when the faces match. Appends in
    /// place: copying the last run out and back copied all its text every
    /// time, so pasting a long manuscript took time in the square of its
    /// length.
    mutating func append(_ text: some StringProtocol, bold: Bool, italic: Bool) {
        if let last = indices.last, self[last].bold == bold, self[last].italic == italic {
            self[last].text.append(contentsOf: text)
        } else {
            append(StyledRun(text: String(text), bold: bold, italic: italic))
        }
    }
}

extension StyledRun {
    /// Faithful snapshot of an attributed string as styled runs — text
    /// verbatim (whitespace and newlines included), the app's font faces
    /// mapped back to flags. The document calls this at save time on its text
    /// storage; `PasteNormalizer.attributedString(runs:baseAttributes:)` is
    /// the reverse.
    ///
    /// Faces are recognised by font name, not traits: only the app's own
    /// faces count, which is what the storage holds.
    public static func runs(in attributed: NSAttributedString) -> [StyledRun] {
        guard attributed.length > 0 else { return [] }
        let nsString = attributed.string as NSString
        var runs: [StyledRun] = []
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            let font = value as? PlatformFont
            runs.append(nsString.substring(with: range), bold: isBold(font), italic: isItalic(font))
        }
        return runs
    }

    public static func isBold(_ font: PlatformFont?) -> Bool {
        guard let name = font?.fontName else { return false }
        return name == SteepFont.bold || name == SteepFont.boldItalic
    }

    public static func isItalic(_ font: PlatformFont?) -> Bool {
        guard let name = font?.fontName else { return false }
        return name == SteepFont.italic || name == SteepFont.boldItalic
    }
}

public enum PasteNormalizer {

    /// Canonical mapping from bold/italic flags to a SteepFont face name.
    public static func fontName(bold: Bool, italic: Bool) -> String {
        switch (bold, italic) {
        case (true,  true):  return SteepFont.boldItalic
        case (true,  false): return SteepFont.bold
        case (false, true):  return SteepFont.italic
        case (false, false): return SteepFont.regular
        }
    }

    /// Stage 1: classify the source into flag-only runs. Keeps only
    /// bold/italic, drops every other attribute by construction, strips
    /// leading tabs/spaces at each line start, and normalizes CR/CRLF to LF.
    public static func styledRuns(from source: NSAttributedString) -> [StyledRun] {
        var runs: [StyledRun] = []
        var atLineStart = true

        let full = NSRange(location: 0, length: source.length)
        let nsString = source.string as NSString

        source.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            let font = attrs[.font] as? PlatformFont
            let bold = font?.hasBoldTrait ?? false
            let italic = font?.hasItalicTrait ?? false

            for ch in nsString.substring(with: range) {
                switch ch {
                case "\n", "\r", "\r\n":
                    runs.append("\n", bold: false, italic: false)
                    atLineStart = true
                case "\u{2028}", "\u{2029}":
                    runs.append(String(ch), bold: false, italic: false)
                    atLineStart = true
                default:
                    if atLineStart, ch == " " || ch == "\t" {
                        continue  // drop leading whitespace
                    }
                    runs.append(String(ch), bold: bold, italic: italic)
                    atLineStart = false
                }
            }
        }
        return runs
    }

    /// Stage 2: rebuild an attributed string from flag-only runs, using the
    /// editor's current typing attributes as the base. Overrides only `.font`
    /// (the matching SteepFont face at the base size).
    public static func attributedString(runs: [StyledRun],
                                 baseAttributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let size = (baseAttributes[.font] as? PlatformFont)?.pointSize ?? 18
        let result = NSMutableAttributedString()

        for run in runs {
            let name = fontName(bold: run.bold, italic: run.italic)
            let font = PlatformFont(name: name, size: size)
                ?? PlatformFont(name: SteepFont.regular, size: size)
                ?? PlatformFont.systemFont(ofSize: size)

            var attrs = baseAttributes
            attrs[.font] = font
            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return result
    }
}
