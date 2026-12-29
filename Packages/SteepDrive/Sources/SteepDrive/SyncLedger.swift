import Foundation

/// What sync remembers between runs. Losing it loses no writing: every page is
/// then compared with Drive afresh, and where they differ both are kept.
struct SyncLedger: Codable, Equatable {
    struct Page: Codable, Equatable {
        var fileID: String
        var localName: String
        var driveName: String
        /// MD5 of what both sides held after the last sync.
        var agreed: String?
        var upload: Upload?
        /// Written down before the file here moves, so a move that was cut off
        /// is finished instead of being taken for a new page.
        var movingTo: String?
        /// Renamed here, and Drive has not been told yet.
        var renamedHere: Bool?
        /// Removed from Drive or out of reach; the only copy is here.
        var onlyHere: Bool?
        /// The writer has chosen another folder since. If this page is gone from
        /// Drive, it goes up again there without waiting for an edit.
        var folderChanged: Bool?
    }

    /// Written down before the bytes leave, so an upload whose answer was lost
    /// is recognised later instead of being taken for someone else's edit.
    struct Upload: Codable, Equatable {
        var md5: String
        /// The revisions Drive had before it. Anything else that turns up came
        /// from another device at the same moment.
        var earlierRevisions: Set<String>
    }

    /// File IDs mean nothing to another account.
    var account: String?
    var folderID: String?
    /// Picked by the writer and not yet brought over.
    var picked: [String] = []
    var pages: [Page] = []

    static func load(from url: URL) throws -> SyncLedger {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return SyncLedger()
        }
        return (try? JSONDecoder().decode(SyncLedger.self, from: data)) ?? SyncLedger()
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
