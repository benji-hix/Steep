import XCTest
import UniformTypeIdentifiers
@testable import SteepCore

final class DocumentCodecTests: XCTestCase {
    private var markdown: UTType { DocumentCodec.markdownType }

    private func decode(_ string: String, as type: UTType? = nil) throws -> DocumentCodec.Decoded {
        try DocumentCodec.decode(Data(string.utf8), as: type ?? markdown)
    }

    /// Decode, then encode with the format read: the bytes a save would write.
    private func roundTrip(_ data: Data, as type: UTType) throws -> Data {
        let decoded = try DocumentCodec.decode(data, as: type)
        return DocumentCodec.encode(decoded.runs, as: type, format: decoded.format)
    }

    // MARK: - Encoding refusal

    func testRefusesLatin1WithAReadableError() {
        let latin1 = Data([0x68, 0xE9, 0x6C, 0x6C, 0x6F]) // "héllo" in Latin-1
        XCTAssertThrowsError(try DocumentCodec.decode(latin1, as: .plainText)) { error in
            let cocoa = error as? CocoaError
            XCTAssertEqual(cocoa?.code, .fileReadInapplicableStringEncoding)
            XCTAssertEqual(cocoa?.userInfo[NSLocalizedFailureReasonErrorKey] as? String,
                           "Steep opens only text saved as UTF-8.")
        }
    }

    func testRefusesUTF16EvenWithItsBOM() {
        let utf16 = "hi".data(using: .utf16)! // starts FF FE
        XCTAssertThrowsError(try DocumentCodec.decode(utf16, as: markdown))
    }

    // MARK: - Byte-exact round trips

    func testBOMIsReportedAndKept() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("hi".utf8)
        let decoded = try DocumentCodec.decode(data, as: markdown)
        XCTAssertEqual(decoded.runs.map(\.text).joined(), "hi", "the BOM is not content")
        XCTAssertTrue(decoded.format.hasBOM)
        XCTAssertTrue(decoded.isLossless)
        XCTAssertEqual(try roundTrip(data, as: markdown), data)
    }

    func testBOMOnlyFileIsEmptyAndLossless() throws {
        let data = Data([0xEF, 0xBB, 0xBF])
        let decoded = try DocumentCodec.decode(data, as: .plainText)
        XCTAssertEqual(decoded.runs, [])
        XCTAssertTrue(decoded.isLossless)
    }

    func testEmptyFileIsLossless() throws {
        let decoded = try DocumentCodec.decode(Data(), as: markdown)
        XCTAssertEqual(decoded.runs, [])
        XCTAssertEqual(decoded.format, TextFileFormat())
        XCTAssertTrue(decoded.isLossless)
    }

    func testUniformCRLFIsReportedAndKept() throws {
        for type in [markdown, .plainText] {
            let decoded = try decode("one\r\n**two**\r\n", as: type)
            XCTAssertEqual(decoded.format.lineEnding, .crlf)
            XCTAssertFalse(decoded.runs.map(\.text).joined().contains("\r"), "the storage holds LF only")
            XCTAssertTrue(decoded.isLossless, "\(type)")
        }
    }

    func testTrailingNewlinesSurvive() throws {
        for type in [markdown, .plainText] {
            for text in ["abc\n", "abc\n\n", "\n", "abc"] {
                let data = Data(text.utf8)
                XCTAssertEqual(try roundTrip(data, as: type), data, "\(text.debugDescription) as \(type)")
            }
        }
    }

    func testBOMCRLFAndTrailingNewlineTogether() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("*a*\r\nb\r\n".utf8)
        XCTAssertTrue(try DocumentCodec.decode(data, as: markdown).isLossless)
        XCTAssertEqual(try roundTrip(data, as: markdown), data)
    }

    func testMixedLineEndingsAreLossyAndSaveInTheMajorityStyle() throws {
        let decoded = try decode("a\r\nb\r\nc\nd", as: .plainText)
        XCTAssertFalse(decoded.isLossless)
        XCTAssertEqual(decoded.format.lineEnding, .crlf)
        XCTAssertFalse(try decode("a\rb", as: .plainText).isLossless, "a lone CR becomes LF")
    }

    /// Pasted text can carry CRs into the storage; the file still gets one style.
    func testEncodeNormalisesStrayCarriageReturns() {
        let runs = [StyledRun(text: "a\r\nb\nc", bold: false, italic: false)]
        let crlf = DocumentCodec.encode(runs, as: .plainText, format: TextFileFormat(lineEnding: .crlf))
        XCTAssertEqual(String(data: crlf, encoding: .utf8), "a\r\nb\r\nc")
        let lf = DocumentCodec.encode(runs, as: .plainText, format: TextFileFormat())
        XCTAssertEqual(String(data: lf, encoding: .utf8), "a\nb\nc")
    }

    // MARK: - What the dialect cannot keep

    func testForeignMarkdownIsLossy() throws {
        for foreign in ["[a](https://b)", "`code`", "_x_", "__x__", "~~x~~", "\\.", "\\#", "a\\\nb", "&amp;"] {
            XCTAssertFalse(try decode(foreign).isLossless, foreign)
        }
    }

    /// The plan listed `\[` as lossy, but the encoder escapes `[` itself, so
    /// it comes back as written.
    func testEscapesTheEncoderWritesAreLossless() throws {
        for own in ["\\[", "\\*", "\\_", "\\\\", "\\<", "\\~", "\\`", "\\&amp;"] {
            XCTAssertTrue(try decode(own).isLossless, own)
        }
    }

    func testPlainTextIsLosslessWhateverItContains() throws {
        XCTAssertTrue(try decode("[a](b) `c` _d_ &amp;", as: .plainText).isLossless)
    }

    // MARK: - The encoder's own output

    /// Measured before relying on it: own output is lossless for prose whose
    /// styled runs are separated by plain text. Seeded, so a failure repeats.
    func testOwnOutputIsLosslessForSeparatedEmphasis() throws {
        var rng = SplitMix64(seed: 0x5EED)
        let prose = Array("ab é😀\n.,;:!?'\"()-#&1*_\\`[]<>~")
        let letters = Array("abé😀")
        func text(from chars: [Character], _ count: ClosedRange<Int>) -> String {
            String((0..<Int.random(in: count, using: &rng)).map { _ in chars.randomElement(using: &rng)! })
        }
        for _ in 0..<3000 {
            // Any prose in plain runs; emphasis on letters, with plain spaces
            // either side. The shapes that can't be expressed are pinned below.
            var runs: [StyledRun] = []
            for index in 0..<Int.random(in: 1...5, using: &rng) {
                if index.isMultiple(of: 2), Bool.random(using: &rng) {
                    let bold = Bool.random(using: &rng)
                    runs.append(StyledRun(text: text(from: letters, 1...4), bold: bold,
                                          italic: !bold || Bool.random(using: &rng)))
                } else {
                    runs.append(StyledRun(text: " " + text(from: prose, 1...8) + " ", bold: false, italic: false))
                }
            }
            let bytes = Data(MarkdownText.encode(runs: runs).utf8)
            let decoded = try DocumentCodec.decode(bytes, as: markdown)
            XCTAssertTrue(decoded.isLossless, String(decoding: bytes, as: UTF8.self))
            XCTAssertEqual(decoded.runs.map(\.text).joined(), runs.map(\.text).joined(),
                           "the visible text must come back unchanged")
        }
    }

    /// Typed text that looks like an entity is escaped, so it reloads as typed.
    func testTypedEntitiesComeBackAsTyped() throws {
        let typed = "&amp; &#169; &#xA9; salt & pepper"
        let bytes = Data(MarkdownText.encode(runs: [StyledRun(text: typed, bold: false, italic: false)]).utf8)
        let decoded = try DocumentCodec.decode(bytes, as: markdown)
        XCTAssertEqual(decoded.runs.map(\.text).joined(), typed)
        XCTAssertTrue(decoded.isLossless)
    }

    /// Touching styled runs and punctuation at a styled edge, which plain `*`
    /// markers cannot express. Every sequence of up to four runs, over every
    /// face and the edges that matter.
    func testTouchingEmphasisReadsBackAsWritten() throws {
        let texts = ["a", "(b)", "\u{201C}c", "d."]
        let faces = [(false, false), (true, false), (false, true), (true, true)]
        var checked = 0
        func check(_ runs: [StyledRun]) throws {
            if !runs.isEmpty {
                let bytes = Data(MarkdownText.encode(runs: runs).utf8)
                let decoded = try DocumentCodec.decode(bytes, as: markdown)
                checked += 1
                if decoded.runs != runs || !decoded.isLossless {
                    XCTFail("\(runs) as \(String(decoding: bytes, as: UTF8.self))")
                }
            }
            guard runs.count < 4 else { return }
            for (bold, italic) in faces where runs.last.map({ $0.bold != bold || $0.italic != italic }) ?? true {
                for text in texts { try check(runs + [StyledRun(text: text, bold: bold, italic: italic)]) }
            }
        }
        try check([])
        XCTAssertEqual(checked, 30_160)
    }

    /// Any faces against any text, touching or not. Spaces at a styled edge
    /// move outside the markers, so the text is compared, not the faces.
    func testAnyMixOfFacesIsLossless() throws {
        var rng = SplitMix64(seed: 0xC7)
        let characters = Array("ab é😀👩‍👩‍👧日5 .,;:!?'\"()-—#&1*_\\`[]<>~\n$+=|^")
        for _ in 0..<5000 {
            var runs: [StyledRun] = []
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                let text = String((0..<Int.random(in: 1...4, using: &rng)).map { _ in characters.randomElement(using: &rng)! })
                runs.append(text, bold: Bool.random(using: &rng), italic: Bool.random(using: &rng))
            }
            let bytes = Data(MarkdownText.encode(runs: runs).utf8)
            let decoded = try DocumentCodec.decode(bytes, as: markdown)
            XCTAssertEqual(decoded.runs.map(\.text).joined(), runs.map(\.text).joined(), String(decoding: bytes, as: UTF8.self))
            XCTAssertTrue(decoded.isLossless, String(decoding: bytes, as: UTF8.self))
        }
    }

    func testAPastedCarriageReturnDoesNotCostTheLineItsBold() throws {
        let runs = [StyledRun(text: "a", bold: false, italic: false),
                    StyledRun(text: "(b)", bold: true, italic: false),
                    StyledRun(text: "\r\nc\rd", bold: false, italic: false)]
        let decoded = try DocumentCodec.decode(Data(MarkdownText.encode(runs: runs).utf8), as: markdown)
        XCTAssertEqual(decoded.runs, Array(runs[..<2]) + [StyledRun(text: "\nc\nd", bold: false, italic: false)])
    }

    /// The less readable spellings appear only where plain ones fail, so
    /// files already on disk keep their bytes.
    func testPlainMarkersAreKeptWhereverTheyWork() {
        func encode(_ runs: (String, Bool, Bool)...) -> String {
            MarkdownText.encode(runs: runs.map { StyledRun(text: $0.0, bold: $0.1, italic: $0.2) })
        }
        XCTAssertEqual(encode(("a", false, false), ("b", true, false), ("c", false, false)), "a**b**c")
        XCTAssertEqual(encode(("b", true, false), (" (c)", false, true)), "**b** *(c)*")
        XCTAssertEqual(encode(("a", true, false), ("b", true, true), ("c", false, true)), "**a**_**b**_*c*")
        XCTAssertEqual(encode(("a", false, false), ("(b)", true, false)), "&#97;**(b)**")
    }

    // MARK: - Web addresses

    func testAWebAddressReadsBackAsTyped() throws {
        for text in ["see https://a.b/c_d here", "https://a.b/c_d_e", "https://a.b/c*d*e", "www.a.com/c_d", "WWW.a.com/~x",
                     "me_too@a.com", "https://a.b/?a[0]=1&amp;b", "(https://a.b/c_d) _x_", "https://a.b/c\\_d", "note: a_b",
                     "*https://a.b/c_d\nhttps://a.b/c_d*", "`https://a.b/c_d\n`https://a.b/c_d"] {
            for bold in text.contains("\n") ? [false] : [false, true] {
                let runs = [StyledRun(text: text, bold: bold, italic: false)]
                let data = DocumentCodec.encode(runs, as: DocumentCodec.markdownType, format: TextFileFormat())
                let read = try DocumentCodec.decode(data, as: DocumentCodec.markdownType)
                XCTAssertEqual(read.runs, runs, String(decoding: data, as: UTF8.self))
                XCTAssertTrue(read.isLossless, String(decoding: data, as: UTF8.self))
            }
        }
        // Left as typed, so other editors still see a working address.
        XCTAssertEqual(MarkdownText.encode(runs: [StyledRun(text: "see https://a.b/c_d", bold: false, italic: false)]),
                       "see https://a.b/c_d")
    }

    func testAnyMixOfAddressesAndFacesIsLossless() throws {
        var random = SplitMix64(seed: 7)
        let pieces = ["https://", "http://", "www.", "a.b", "/", "_", "*", "~", "[", "]", "(", ")", "@", ":", "\\",
                      "`", "<", ">", "&amp;", "&", ".", "?x=1", "word", " ", " ", "é", "語", "\n", "https://a.b/c_d"]
        for _ in 0..<4000 {
            var runs: [StyledRun] = []
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let text = (0..<Int.random(in: 1...7, using: &random))
                    .map { _ in pieces.randomElement(using: &random)! }.joined()
                runs.append(StyledRun(text: text, bold: Bool.random(using: &random), italic: Bool.random(using: &random)))
            }
            let data = DocumentCodec.encode(runs, as: DocumentCodec.markdownType, format: TextFileFormat())
            let read = try DocumentCodec.decode(data, as: DocumentCodec.markdownType)
            XCTAssertEqual(read.runs.map(\.text).joined(), runs.map(\.text).joined(), String(decoding: data, as: UTF8.self))
            XCTAssertTrue(read.isLossless, String(decoding: data, as: UTF8.self))
        }
    }
}

/// A small seeded generator, so property tests repeat exactly.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E4B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
