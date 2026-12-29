import CoreText
import Foundation

public enum SteepFont {
    public static let regular       = "CrimsonPro-Light"
    public static let italic        = "CrimsonPro-LightItalic"
    public static let bold          = "CrimsonPro-Medium"
    public static let boldItalic    = "CrimsonPro-MediumItalic"

    static let all = [regular, italic, bold, boldItalic]

    static func fileURL(for name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: "ttf")
    }

    /// Makes the four faces available to this process. Call it before any
    /// document is read: faces are recognised by font name, so a read before
    /// this flattens bold and italic silently and then saves flat.
    public static func register() {
        for name in all {
            guard let url = fileURL(for: name) else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
