import SwiftUI

public enum Theme: String, Codable, CaseIterable, Sendable {
    // Saved under the names these two had before the themes were teas.
    case jasmine = "paper"
    case oolong = "dark"
    case earlGrey
    case matcha

    public var displayName: String {
        switch self {
        case .jasmine:  return "Jasmine"
        case .oolong:   return "Oolong"
        case .earlGrey: return "Earl Grey"
        case .matcha:   return "Matcha"
        }
    }

    public var backgroundColor: PlatformColor {
        switch self {
        case .jasmine: return PlatformColor(red: 0.843, green: 0.808, blue: 0.804, alpha: 1)  // #D7CECD
        case .oolong:  return PlatformColor(red: 0.090, green: 0.063, blue: 0.071, alpha: 1)  // #171012
        case .earlGrey: return PlatformColor(srgbRed: 0xA4/255, green: 0xA4/255, blue: 0xA6/255, alpha: 1)
        case .matcha: return PlatformColor(srgbRed: 0x1B/255, green: 0x22/255, blue: 0x1A/255, alpha: 1)
        }
    }

    public var textColor: PlatformColor {
        switch self {
        case .jasmine: return PlatformColor(red: 0.118, green: 0.059, blue: 0.067, alpha: 1)  // #1E0F11
        case .oolong:  return PlatformColor(red: 0.596, green: 0.533, blue: 0.533, alpha: 1)  // #988888
        case .earlGrey: return PlatformColor(srgbRed: 0x17/255, green: 0x15/255, blue: 0x1B/255, alpha: 1)
        case .matcha: return PlatformColor(srgbRed: 0x9C/255, green: 0x9E/255, blue: 0x9B/255, alpha: 1)
        }
    }

    /// Tracks `textColor`: the caret marks where the next glyph lands, so it
    /// should not be dimmer than the glyphs around it. Earl Grey's violet is the
    /// one exception, chosen by eye.
    public var cursorColor: PlatformColor {
        switch self {
        case .jasmine: return PlatformColor(red: 0.118, green: 0.059, blue: 0.067, alpha: 1)  // #1E0F11
        case .oolong:  return PlatformColor(red: 0.596, green: 0.533, blue: 0.533, alpha: 1)  // #988888
        case .earlGrey: return PlatformColor(srgbRed: 0x3D/255, green: 0x2F/255, blue: 0x6B/255, alpha: 1)
        case .matcha: return PlatformColor(srgbRed: 0x9C/255, green: 0x9E/255, blue: 0x9B/255, alpha: 1)
        }
    }

    public var selectionColor: PlatformColor {
        switch self {
        case .jasmine: return PlatformColor(red: 0.545, green: 0.451, blue: 0.333, alpha: 0.25)
        case .oolong:  return PlatformColor(red: 0.769, green: 0.659, blue: 0.510, alpha: 0.25)
        case .earlGrey: return PlatformColor(srgbRed: 0x54/255, green: 0x48/255, blue: 0x7A/255, alpha: 0.25)
        case .matcha: return PlatformColor(srgbRed: 0xA9/255, green: 0xB8/255, blue: 0x92/255, alpha: 0.17)
        }
    }

    /// Ink for the shortcuts panel. Deliberately brighter than textColor in
    /// dark mode so the panel reads against the page.
    public var panelInkColor: PlatformColor {
        switch self {
        case .jasmine: return PlatformColor(srgbRed: 0x1E/255, green: 0x0F/255, blue: 0x11/255, alpha: 1)
        case .oolong:  return PlatformColor(srgbRed: 0x7D/255, green: 0x6D/255, blue: 0x6C/255, alpha: 1)
        case .earlGrey: return PlatformColor(srgbRed: 0x17/255, green: 0x15/255, blue: 0x1B/255, alpha: 1)
        case .matcha: return PlatformColor(srgbRed: 0x9C/255, green: 0x9E/255, blue: 0x9B/255, alpha: 1)
        }
    }

    var grainIsLight: Bool { self == .oolong || self == .matcha }

    @ViewBuilder
    var gradientOverlay: some View {
        switch self {
        case .jasmine, .earlGrey:
            RadialGradient(
                colors: [Color.clear, Color.black.opacity(0.05)],
                center: .center,
                startRadius: 250,
                endRadius: 900
            )
        case .oolong, .matcha:
            Color.clear
        }
    }
}
