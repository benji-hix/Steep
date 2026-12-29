import XCTest
@testable import SteepCore

final class EdgeScrollTests: XCTestCase {
    func testAFingerAwayFromTheEdgesDoesNotMoveThePage() {
        for y: CGFloat in [40, 200, 360] {
            XCTAssertEqual(EdgeScroll.speed(fingerY: y, viewportHeight: 400), 0)
        }
    }

    func testThePageMovesTowardsTheEdgeTheFingerIsAt() {
        XCTAssertLessThan(EdgeScroll.speed(fingerY: 10, viewportHeight: 400), 0)
        XCTAssertGreaterThan(EdgeScroll.speed(fingerY: 390, viewportHeight: 400), 0)
    }

    func testDeeperIsFasterUpToALimit() {
        let shallow = EdgeScroll.speed(fingerY: 370, viewportHeight: 400)
        XCTAssertGreaterThan(EdgeScroll.speed(fingerY: 395, viewportHeight: 400), shallow)
        XCTAssertEqual(EdgeScroll.speed(fingerY: 900, viewportHeight: 400), EdgeScroll.topSpeed)
        XCTAssertEqual(EdgeScroll.speed(fingerY: -900, viewportHeight: 400), -EdgeScroll.topSpeed)
    }

    func testADisplayThatIsAllEdgeDoesNotMove() {
        XCTAssertEqual(EdgeScroll.speed(fingerY: 10, viewportHeight: 60), 0)
    }
}
