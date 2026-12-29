import Foundation

public enum ColumnWidth: String, CaseIterable, Codable, Sendable {
    case narrow, medium, wide

    public var maxPoints: CGFloat {
        switch self {
        case .narrow: return 560
        case .medium: return 680
        case .wide:   return 820
        }
    }
}

public enum NewDocumentType: String, CaseIterable, Codable, Sendable {
    case markdown, plainText
}

@Observable
@MainActor
public final class PreferencesStore {
    private let defaults: UserDefaults
    private var _fontSize: Int
    private var _shortcutsAutoDismissDelay: Int

    public var newDocumentType: NewDocumentType {
        didSet { defaults.set(newDocumentType.rawValue, forKey: Keys.newDocumentType) }
    }

    /// Stored inverted, as the *suppress* flag NSAlert's suppression button
    /// once wrote directly. Settings shows the positive sense.
    public var warnBeforeFlatteningFormatting: Bool {
        didSet { defaults.set(!warnBeforeFlatteningFormatting, forKey: Keys.suppressFlattenWarning) }
    }

    public var fontSize: Int {
        get { _fontSize }
        set {
            let clamped = min(28, max(12, newValue))
            _fontSize = clamped
            defaults.set(clamped, forKey: Keys.fontSize)
        }
    }

    public var lineHeightMultiple: Double {
        didSet { defaults.set(lineHeightMultiple, forKey: Keys.lineHeight) }
    }
    public var columnWidth: ColumnWidth {
        didSet { defaults.set(columnWidth.rawValue, forKey: Keys.columnWidth) }
    }
    public var scrollSpeed: Double {
        didSet { defaults.set(scrollSpeed, forKey: Keys.scrollSpeed) }
    }

    public var shortcutsAutoDismissEnabled: Bool {
        didSet { defaults.set(shortcutsAutoDismissEnabled, forKey: Keys.shortcutsAutoDismissEnabled) }
    }

    public var shortcutsAutoDismissDelay: Int {
        get { _shortcutsAutoDismissDelay }
        set {
            let clamped = Self.clampedDismissDelay(newValue)
            _shortcutsAutoDismissDelay = clamped
            defaults.set(clamped, forKey: Keys.shortcutsAutoDismissDelay)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let rawFontSize = defaults.object(forKey: Keys.fontSize) != nil
            ? defaults.integer(forKey: Keys.fontSize) : 18
        self._fontSize = min(28, max(12, rawFontSize))
        let rawLineHeight = defaults.object(forKey: Keys.lineHeight) != nil
            ? defaults.double(forKey: Keys.lineHeight) : 1.6
        self.lineHeightMultiple = rawLineHeight
        if let raw = defaults.string(forKey: Keys.columnWidth),
           let cw = ColumnWidth(rawValue: raw) {
            self.columnWidth = cw
        } else {
            self.columnWidth = .medium
        }
        let rawSpeed = defaults.object(forKey: Keys.scrollSpeed) != nil
            ? defaults.double(forKey: Keys.scrollSpeed) : 1.0
        self.scrollSpeed = min(2.0, max(0.4, rawSpeed))
        if let raw = defaults.string(forKey: Keys.newDocumentType),
           let type = NewDocumentType(rawValue: raw) {
            self.newDocumentType = type
        } else {
            self.newDocumentType = .markdown
        }
        self.warnBeforeFlatteningFormatting = !defaults.bool(forKey: Keys.suppressFlattenWarning)
        self.shortcutsAutoDismissEnabled = defaults.bool(forKey: Keys.shortcutsAutoDismissEnabled)
        let rawShortcutDelay = defaults.object(forKey: Keys.shortcutsAutoDismissDelay) != nil
            ? defaults.integer(forKey: Keys.shortcutsAutoDismissDelay) : 4
        self._shortcutsAutoDismissDelay = Self.clampedDismissDelay(rawShortcutDelay)
    }

    /// Seconds. The ceiling keeps a mistyped number from overflowing the timer.
    private static func clampedDismissDelay(_ seconds: Int) -> Int {
        min(600, max(1, seconds))
    }

    private enum Keys {
        static let fontSize        = "steep.prefs.fontSize"
        static let lineHeight      = "steep.prefs.lineHeight"
        static let columnWidth     = "steep.prefs.columnWidth"
        static let scrollSpeed     = "steep.prefs.scrollSpeed"
        static let newDocumentType = "steep.prefs.newDocumentType"
        static let suppressFlattenWarning = "steep.prefs.suppressPlainTextConversionWarning"
        static let shortcutsAutoDismissEnabled = "steep.prefs.shortcutsAutoDismissEnabled"
        static let shortcutsAutoDismissDelay   = "steep.prefs.shortcutsAutoDismissDelay"
    }
}

extension PreferencesStore {
    public func setFontSize(_ size: Int) {
        fontSize = size  // clamping happens in the setter
    }
}
