import SwiftUI

/// The face text was given, kept beside the font it is drawn in.
///
/// A text storage replaces the font of every character the page's font does
/// not have, such as emoji or Japanese, as each edit ends. The replacement
/// says nothing about bold or italic, so a save that looked only at the font
/// would drop them.
public enum WrittenFace {
    static let key = NSAttributedString.Key("steep.writtenFace")

    /// Call from the storage delegate's `willProcessEditing`, the last moment
    /// the font is still the one that was set. Only bold and italic need
    /// noting; a font that is not Steep's is already a replacement, and what
    /// was noted before still holds.
    public static func note(in text: NSMutableAttributedString, range: NSRange) {
        var changes: [(NSRange, PlatformFont?)] = []
        text.enumerateAttributes(in: range) { attrs, run, _ in
            guard let font = attrs[.font] as? PlatformFont, SteepFont.all.contains(font.fontName) else { return }
            let new = font.fontName == SteepFont.regular ? nil : font
            if (attrs[key] as? PlatformFont) != new { changes.append((run, new)) }
        }
        for (run, font) in changes {
            if let font {
                text.addAttribute(key, value: font, range: run)
            } else {
                text.removeAttribute(key, range: run)
            }
        }
    }

    /// The font these attributes were given, whatever they are drawn in.
    public static func font(in attrs: [NSAttributedString.Key: Any]) -> PlatformFont? {
        let drawn = attrs[.font] as? PlatformFont
        if let drawn, SteepFont.all.contains(drawn.fontName) { return drawn }
        return attrs[key] as? PlatformFont ?? drawn
    }
}
