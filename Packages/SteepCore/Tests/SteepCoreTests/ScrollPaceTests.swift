import XCTest
@testable import SteepCore

final class ScrollPaceTests: XCTestCase {
    func testDurationGrowsWithDistanceBetweenItsLimits() {
        XCTAssertEqual(ScrollPace.duration(forDistance: 29, speed: 1), 0.68)
        XCTAssertEqual(ScrollPace.duration(forDistance: 680, speed: 1), 1, accuracy: 0.001)
        XCTAssertEqual(ScrollPace.duration(forDistance: 300_000, speed: 1), 1.13)
        XCTAssertEqual(ScrollPace.duration(forDistance: 29, speed: 2), 0.34, accuracy: 0.001)
    }

    func testProgressRunsFromStartToEndWithoutGoingBack() {
        for distance: CGFloat in [29, 900] {
            let steps = stride(from: 0, through: 1.2, by: 0.01).map {
                ScrollPace.progress(elapsed: $0, distance: distance, speed: 1)
            }
            XCTAssertEqual(steps.first ?? 1, 0, accuracy: 0.001)
            XCTAssertEqual(steps.last, 1)
            XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 })
        }
    }

    /// A line's move starts gently, so a second tap lands where the first did.
    func testAShortMoveHasBarelyBegunAfterATenthOfItsTime() {
        XCTAssertLessThan(ScrollPace.progress(elapsed: 0.068, distance: 29, speed: 1), 0.05)
    }
}
