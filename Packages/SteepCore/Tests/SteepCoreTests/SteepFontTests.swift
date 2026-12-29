import XCTest
@testable import SteepCore

final class SteepFontTests: XCTestCase {
    /// Checks the bundled files, not only the registered names: a Mac with
    /// Crimson Pro installed resolves the names even if the files are missing.
    func testEveryFaceShipsInThePackageUnderItsOwnName() throws {
        for name in SteepFont.all {
            let url = try XCTUnwrap(SteepFont.fileURL(for: name), "\(name) is not in the bundle")
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
            let names = descriptors?.map { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
            XCTAssertEqual(names, [name])
        }
    }

    func testEveryFaceResolvesOnceRegistered() {
        SteepFont.register()
        for name in SteepFont.all {
            XCTAssertEqual(PlatformFont(name: name, size: 18)?.fontName, name)
        }
    }

    /// The faces are how bold and italic are remembered, so runs must survive
    /// being put into the storage and read back out for a save.
    func testFacesSurviveTheTripThroughAnAttributedString() {
        SteepFont.register()
        let runs = [
            StyledRun(text: "plain ", bold: false, italic: false),
            StyledRun(text: "bold ", bold: true, italic: false),
            StyledRun(text: "italic ", bold: false, italic: true),
            StyledRun(text: "both", bold: true, italic: true),
        ]
        XCTAssertEqual(StyledRun.runs(in: PasteNormalizer.attributedString(runs: runs, baseAttributes: [:])), runs)
    }
}
