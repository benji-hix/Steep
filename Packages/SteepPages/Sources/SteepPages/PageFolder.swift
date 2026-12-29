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
    func createFile(named name: String, extension ext: String, contents: Data) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var number = 1
        while true {
            let candidate = url.appending(path: number == 1 ? "\(name).\(ext)" : "\(name) \(number).\(ext)")
            do {
                try contents.write(to: candidate, options: .withoutOverwriting)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }
}
