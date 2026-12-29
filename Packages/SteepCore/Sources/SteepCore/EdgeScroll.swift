import Foundation

/// How fast the page moves while a selection is dragged to the edge of the display.
public enum EdgeScroll {
    /// How close to the edge a finger has to be.
    public static let zone: CGFloat = 40
    static let topSpeed: CGFloat = 700

    /// Points per second, negative towards the top of the page. It grows as the
    /// finger goes deeper, and `fingerY` may be past the edge.
    public static func speed(fingerY: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let above = zone - fingerY
        let below = fingerY - (viewportHeight - zone)
        guard max(above, below) > 0, viewportHeight > 2 * zone else { return 0 }
        let depth = min(max(above, below) / (2 * zone), 1)
        return (below > above ? 1 : -1) * depth * topSpeed
    }
}
