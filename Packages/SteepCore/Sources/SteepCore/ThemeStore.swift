import SwiftUI
import Observation

@Observable
@MainActor
public final class ThemeStore {
    public private(set) var current: Theme
    public private(set) var previous: Theme
    /// The two themes ⌘⇧D switches between. Always distinct, and `current` is
    /// always one of them.
    public private(set) var pair: [Theme]
    /// 0 = fully on `previous`, 1 = fully on `current`. Eased.
    public private(set) var transitionProgress: Double = 1.0

    private let defaults: UserDefaults
    private let key = "steep.theme"
    private let pairKey = "steep.themePair"
    private let transitionDuration: TimeInterval = 1.5
    private var animationTask: Task<Void, Never>?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedPair = (defaults.stringArray(forKey: pairKey) ?? []).compactMap(Theme.init(rawValue:))
        let pair = savedPair.count == 2 && savedPair[0] != savedPair[1] ? savedPair : [.jasmine, .oolong]
        let saved = defaults.string(forKey: key).flatMap(Theme.init(rawValue:))
        let initial = saved.flatMap { pair.contains($0) ? $0 : nil } ?? pair[0]
        self.pair = pair
        self.current = initial
        self.previous = initial
    }

    public func toggle() {
        set(current == pair[0] ? pair[1] : pair[0])
    }

    /// Puts `theme` in one of the two slots and shows it. Choosing the theme
    /// the other slot holds swaps the two.
    public func choose(_ theme: Theme, forSlot slot: Int) {
        if pair[1 - slot] == theme {
            pair.swapAt(0, 1)
        } else {
            pair[slot] = theme
        }
        defaults.set(pair.map(\.rawValue), forKey: pairKey)
        set(theme)
    }

    private func set(_ theme: Theme) {
        guard theme != current else { return }
        // A mid-transition toggle snaps "previous" to the un-blended outgoing
        // theme, so a rapid double-toggle visibly jumps before fading.
        // Accepted: starting from the on-screen blend would need a snapshot
        // of every derived color and gradient, not just a Theme value.
        previous = current
        current = theme
        defaults.set(theme.rawValue, forKey: key)
        startTransition()
    }

    private func startTransition() {
        animationTask?.cancel()
        let start = Date()
        transitionProgress = 0
        animationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                let raw = min(1.0, elapsed / self.transitionDuration)
                self.transitionProgress = ThemeStore.easeInOut(raw)
                if raw >= 1.0 {
                    self.previous = self.current
                    break
                }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }

    private static func easeInOut(_ t: Double) -> Double {
        t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }

    // MARK: - Interpolated Colors

    public var displayedBackgroundColor: PlatformColor {
        Self.lerp(previous.backgroundColor, current.backgroundColor, transitionProgress)
    }

    public var displayedTextColor: PlatformColor {
        Self.lerp(previous.textColor, current.textColor, transitionProgress)
    }

    public var displayedCursorColor: PlatformColor {
        Self.lerp(previous.cursorColor, current.cursorColor, transitionProgress)
    }

    public var displayedSelectionColor: PlatformColor {
        Self.lerp(previous.selectionColor, current.selectionColor, transitionProgress)
    }

    /// Linearly interpolate between two colours in sRGB. Public so other
    /// views (e.g. the shortcuts panel) can ride the same transition.
    public static func interpolate(_ a: PlatformColor, _ b: PlatformColor, _ t: Double) -> PlatformColor {
        lerp(a, b, t)
    }

    private static func lerp(_ a: PlatformColor, _ b: PlatformColor, _ t: Double) -> PlatformColor {
        let aRGB = a.srgbComponents
        let bRGB = b.srgbComponents
        let f = CGFloat(t)
        let r  = aRGB.red   + (bRGB.red   - aRGB.red)   * f
        let g  = aRGB.green + (bRGB.green - aRGB.green) * f
        let bl = aRGB.blue  + (bRGB.blue  - aRGB.blue)  * f
        let al = aRGB.alpha + (bRGB.alpha - aRGB.alpha) * f
        return PlatformColor(srgbRed: r, green: g, blue: bl, alpha: al)
    }
}
