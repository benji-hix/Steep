import XCTest
@testable import SteepDrive

final class SyncStepTests: XCTestCase {
    func testEveryCombination() {
        let cases: [(agreed: String?, local: String?, remote: String?, step: SyncStep)] = [
            ("a", "a", "a", .settle),
            ("a", "b", "a", .upload),
            ("a", "a", "b", .download),
            ("a", "b", "c", .keepBoth),
            ("a", "b", "b", .settle),
            ("a", nil, "a", .download),
            ("a", nil, "b", .download),
            ("a", nil, nil, .forget),
            ("a", "a", nil, .leave),
            ("a", "b", nil, .create),
            (nil, "a", "a", .settle),
            (nil, "a", "b", .keepBoth),
            (nil, "a", nil, .create),
            (nil, nil, "a", .download),
            (nil, nil, nil, .forget),
        ]
        for item in cases {
            XCTAssertEqual(SyncStep.next(agreed: item.agreed, local: item.local, remote: item.remote), item.step, "\(item)")
        }
    }
}
