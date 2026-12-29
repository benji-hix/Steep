import Foundation

/// The folder of pages on the phone: flat, and nothing in it but pages.
public struct PageFolder: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// Every page is saved here first, wherever else it is sent.
    public static var local: PageFolder {
        PageFolder(url: URL.documentsDirectory.appending(path: "Pages", directoryHint: .isDirectory))
    }

    /// A new, empty page named after the moment it was started, such as
    /// `2026-12-29 0830.md`.
    public func createPage(at date: Date = Date(), in timeZone: TimeZone = .current) throws -> URL {
        // Fixed digits and calendar, whatever the phone's region uses.
        let style = Date.VerbatimFormatStyle(
            format: """
                \(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)
                """,
            locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone,
            calendar: Calendar(identifier: .gregorian)
        )
        return try createFile(named: date.formatted(style), extension: "md", contents: Data())
    }

    /// Writes a file under the first free name (`name`, `name 2`, `name 3`),
    /// never over one that exists.
    ///
    /// It is written elsewhere and then linked into place, so a full phone
    /// leaves no half-written page behind, and a name taken meanwhile is
    /// refused rather than replaced.
    func createFile(named name: String, suffix: String = "", extension ext: String, contents: Data) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        let draft = files.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? files.removeItem(at: draft) }
        try contents.write(to: draft)
        var number = 1
        while true {
            let ending = suffix + (number == 1 ? "" : " \(number)") + ".\(ext)"
            let candidate = url.appending(path: Self.shortened(name, toFit: ending) + ending)
            do {
                try files.linkItem(at: draft, to: candidate)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }

    /// A file name holds at most 255 bytes, ending included.
    private static func shortened(_ name: String, toFit ending: String) -> String {
        var name = name
        while name.count > 1, name.utf8.count + ending.utf8.count > 255 { name.removeLast() }
        return name
    }
}
