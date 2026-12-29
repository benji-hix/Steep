import XCTest
@testable import SteepCore

/// The colours both apps draw, as sRGB numbers, so neither platform's colour
/// class can shift one unnoticed.
final class ThemeColorTests: XCTestCase {
    private func assert(_ color: PlatformColor, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat,
                        _ alpha: CGFloat = 1, line: UInt = #line) {
        let c = color.srgbComponents
        for (got, want) in [(c.red, red), (c.green, green), (c.blue, blue), (c.alpha, alpha)] {
            XCTAssertEqual(got, want, accuracy: 0.0001, line: line)
        }
    }

    func testBackgrounds() {
        assert(Theme.jasmine.backgroundColor, 0.843, 0.808, 0.804)
        assert(Theme.oolong.backgroundColor, 0.090, 0.063, 0.071)
        assert(Theme.earlGrey.backgroundColor, 164/255, 164/255, 166/255)
        assert(Theme.matcha.backgroundColor, 27/255, 34/255, 26/255)
    }

    func testText() {
        assert(Theme.jasmine.textColor, 0.118, 0.059, 0.067)
        assert(Theme.oolong.textColor, 0.596, 0.533, 0.533)
        assert(Theme.earlGrey.textColor, 23/255, 21/255, 27/255)
        assert(Theme.matcha.textColor, 156/255, 158/255, 155/255)
    }

    func testCaretAndSelection() {
        assert(Theme.earlGrey.cursorColor, 61/255, 47/255, 107/255)
        assert(Theme.jasmine.selectionColor, 0.545, 0.451, 0.333, 0.25)
        assert(Theme.oolong.selectionColor, 0.769, 0.659, 0.510, 0.25)
        assert(Theme.earlGrey.selectionColor, 84/255, 72/255, 122/255, 0.25)
        assert(Theme.matcha.selectionColor, 169/255, 184/255, 146/255, 0.17)
    }

    @MainActor
    func testHalfwayThroughAFadeIsHalfwayBetweenTheColours() {
        assert(ThemeStore.interpolate(Theme.earlGrey.textColor, Theme.matcha.textColor, 0.5),
               89.5/255, 89.5/255, 91/255)
    }
}
