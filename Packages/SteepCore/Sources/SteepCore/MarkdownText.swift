import Foundation

/// Markdown (de)serialization for the document layer. Storage format only —
/// the user always sees rendered styles, never syntax. Only bold and italic
/// exist in this dialect; underline is dropped by design (markdown cannot
/// express it).
public enum MarkdownText {

    /// Characters that can open an inline construct under AttributedString's
    /// inline-only markdown parsing (emphasis, code spans, links, raw HTML,
    /// strikethrough, or an escape). Escaping them guarantees prose
    /// round-trips verbatim.
    private static let escapables: Set<Character> = ["\\", "*", "_", "`", "[", "<", "~"]

    public static func encode(runs: [StyledRun]) -> String {
        // CommonMark emphasis does not survive a line break, so the markers
        // close before each newline and reopen after.
        var lines: [[StyledRun]] = [[]]
        for run in runs {
            // Pasted text can carry CRs. Swift counts "\r\n" as one character,
            // which would not split here and never reads back.
            let text = run.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            for (index, text) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { lines.append([]) }
                addHoistingSpaces(String(text), bold: run.bold, italic: run.italic, to: &lines[lines.count - 1])
            }
        }
        let typed = lines.map { encodeLine($0, addresses: [.escaped, .asTyped, .broken]) }.joined(separator: "\n")
        let safe = lines.map { encodeLine($0, addresses: [.escaped, .broken]) }.joined(separator: "\n")
        // A marker left bare in an address can pair with one on another line,
        // which only reading the whole text shows.
        return typed == safe || decode(typed) == joined(lines) ? typed : safe
    }

    private static func joined(_ lines: [[StyledRun]]) -> [StyledRun] {
        var all: [StyledRun] = []
        for (index, line) in lines.enumerated() {
            if index > 0 { all.append("\n", bold: false, italic: false) }
            for run in line { all.append(run.text, bold: run.bold, italic: run.italic) }
        }
        return all
    }

    /// Emphasis cannot wrap whitespace ("** bold **" does not parse), so
    /// spaces at either end of a styled run go outside its markers.
    private static func addHoistingSpaces(_ text: String, bold: Bool, italic: Bool, to line: inout [StyledRun]) {
        let core = text.drop(while: isSpace)
        let trailing = core.reversed().prefix(while: isSpace).count
        for (part, styled) in [(text.prefix(text.count - core.count), false),
                               (core.dropLast(trailing), true),
                               (core.suffix(trailing), false)] where !part.isEmpty {
            line.append(part, bold: styled && bold, italic: styled && italic)
        }
    }

    private static func isSpace(_ ch: Character) -> Bool { ch == " " || ch == "\t" }

    /// Plain `*` markers wherever they read back as written. They do not when
    /// styled runs touch (bold straight into bold italic) or when a styled
    /// edge is punctuation touching a letter; those lines take the first of
    /// the less readable spellings that does.
    ///
    /// Nor do web addresses: the parser takes one whole, backslashes included,
    /// so `https://a.b/c\_d` would show its backslash.
    private static func encodeLine(_ runs: [StyledRun], addresses: [Addresses]) -> String {
        let plain = spell(runs, alternating: false, namingNeighbours: false, addresses: .escaped)
        let touching = hasTouchingEmphasis(runs), address = runs.contains { mayHoldAddress($0.text) }
        guard touching || address, decode(plain) != runs else { return plain }
        for addresses in address ? addresses : [.escaped] {
            for (alternating, namingNeighbours) in [(false, false), (true, false), (true, true)] {
                let spelling = spell(runs, alternating: alternating, namingNeighbours: namingNeighbours,
                                     addresses: addresses)
                if decode(spelling) == runs { return spelling }
            }
        }
        return plain
    }

    /// How to write a word that may be a web or mail address: escaped like any
    /// other, left exactly as typed, or with the characters that make it an
    /// address escaped too, so that it is not taken for one.
    private enum Addresses { case escaped, asTyped, broken }

    private static func mayHoldAddress(_ text: some StringProtocol) -> Bool {
        text.contains(":") || text.contains("@") || text.range(of: "www.", options: .caseInsensitive) != nil
    }

    /// Markers with a space or the end of the line outside them always parse,
    /// so only the rest need checking.
    private static func hasTouchingEmphasis(_ runs: [StyledRun]) -> Bool {
        zip(runs, runs.dropFirst()).contains { before, after in
            !(isStyled(before) ? after.text.first : before.text.last).map(isSpace)!
        }
    }

    private static func isStyled(_ run: StyledRun) -> Bool { run.bold || run.italic }

    /// `alternating` gives every second styled run in a row `_` markers, so
    /// the markers of touching runs cannot merge. `namingNeighbours` writes a
    /// plain letter touching a marker as a character reference (`&#97;`),
    /// which CommonMark counts as punctuation, so the marker still works.
    private static func spell(_ runs: [StyledRun], alternating: Bool, namingNeighbours: Bool,
                              addresses: Addresses) -> String {
        func escaped(_ text: String) -> String { Self.escaped(text, addresses: addresses) }
        var out = ""
        var underscore = false
        for (index, run) in runs.enumerated() {
            guard isStyled(run) else {
                underscore = false
                var text = Substring(run.text), head = "", tail = ""
                if namingNeighbours, index > 0, let first = text.first, !isSpace(first), !first.isPunctuation {
                    head = characterReference(first)
                    text = text.dropFirst()
                }
                if namingNeighbours, index < runs.count - 1, let last = text.last, !isSpace(last), !last.isPunctuation {
                    tail = characterReference(last)
                    text = text.dropLast()
                }
                out += head + escaped(String(text)) + tail
                continue
            }
            let bold = underscore ? "__" : "**", italic = underscore ? "_" : "*"
            switch (run.bold, run.italic) {
            // `_**b**_`: three underscores in a row would merge again.
            case (true, true): out += underscore ? "_**\(escaped(run.text))**_" : "***\(escaped(run.text))***"
            case (true, false): out += bold + escaped(run.text) + bold
            default: out += italic + escaped(run.text) + italic
            }
            if alternating { underscore.toggle() }
        }
        return out
    }

    private static func characterReference(_ ch: Character) -> String {
        ch.unicodeScalars.map { "&#\($0.value);" }.joined()
    }

    private static func escaped(_ text: String, addresses: Addresses) -> String {
        guard addresses != .escaped, mayHoldAddress(text) else { return escaped(text) }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word in
            guard mayHoldAddress(word) else { return escaped(String(word)) }
            return addresses == .asTyped ? String(word) : escaped(String(word), also: [":", "@", "."])
        }.joined(separator: " ")
    }

    private static func escaped(_ text: String, also extra: Set<Character> = []) -> String {
        let chars = Array(text)
        var out = ""
        for (index, ch) in chars.enumerated() {
            if escapables.contains(ch) || extra.contains(ch) || (ch == "&" && startsEntity(chars[(index + 1)...])) {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }

    /// "&amp;", "&#169;", "&#xA9;": the parser would turn typed text like this
    /// into the character it names. A bare "&" is left alone so prose like
    /// "salt & pepper" stays readable in other editors.
    private static func startsEntity(_ rest: ArraySlice<Character>) -> Bool {
        let body = rest.drop(while: { $0 == "#" })
        let name = body.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) })
        return !name.isEmpty && body.dropFirst(name.count).first == ";"
    }

    /// Inline-only parsing keeps newlines literal and ignores block syntax;
    /// emphasis arrives as presentation intents, which map straight onto
    /// StyledRun flags. A file that fails to parse is treated as plain text
    /// rather than rejected — this is a boundary, not a validator.
    public static func decode(_ markdown: String) -> [StyledRun] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.isEmpty else { return [] }

        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        guard let attributed = try? AttributedString(markdown: normalized, options: options) else {
            return [StyledRun(text: normalized, bold: false, italic: false)]
        }

        var runs: [StyledRun] = []
        for run in attributed.runs {
            let intent = run.inlinePresentationIntent ?? []
            let bold = intent.contains(.stronglyEmphasized)
            let italic = intent.contains(.emphasized)
            let text = String(attributed.characters[run.range])
            guard !text.isEmpty else { continue }
            runs.append(text, bold: bold, italic: italic)
        }
        return runs
    }
}
