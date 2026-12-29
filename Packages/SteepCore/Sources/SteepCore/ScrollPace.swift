import SwiftUI

/// How the page glides to a new place: how long it takes, and how far along it
/// is at each moment. The numbers are the ones the Mac's editor was tuned to
/// (`ZenTextView.kineticDuration` and `kineticTiming`).
public enum ScrollPace {
    /// `speed` is the Scroll Speed setting; higher is faster.
    public static func duration(forDistance distance: CGFloat, speed: Double) -> TimeInterval {
        min(1.13, max(0.68, TimeInterval(distance / 680))) / max(0.05, speed)
    }

    /// The two control points of the ease. Both curves spend a long tail
    /// approaching the end: a slow, lingering settle.
    public static func controlPoints(forDistance distance: CGFloat) -> (UnitPoint, UnitPoint) {
        distance < 150
            ? (UnitPoint(x: 0.5, y: 0), UnitPoint(x: 0.08, y: 1))
            : (UnitPoint(x: 0.3, y: 0.5), UnitPoint(x: 0.04, y: 1))
    }

    /// Where the page is, from 0 to 1, `elapsed` seconds into a glide.
    public static func progress(elapsed: TimeInterval, distance: CGFloat, speed: Double) -> Double {
        let time = elapsed / duration(forDistance: distance, speed: speed)
        guard time < 1 else { return 1 }
        let (start, end) = controlPoints(forDistance: distance)
        return UnitCurve.bezier(startControlPoint: start, endControlPoint: end).value(at: max(0, time))
    }
}
