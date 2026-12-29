import CryptoKit
import Foundation

/// The pages on this device. Every change goes through file coordination, so a
/// page open in the editor saves first and then follows the change.
struct PageFolder: Sendable {
    private static let extensions: Set<String> = ["md", "markdown", "mdown", "txt"]

    let url: URL

    static func isPage(_ name: String) -> Bool {
        !name.hasPrefix(".") && extensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
            .map(\.lastPathComponent).filter(Self.isPage).sorted()
    }

    /// Nil when there is no such page. Any other trouble throws, so an
    /// unreadable page is never mistaken for a missing one.
    func read(_ name: String) throws -> Data? {
        try coordinate { coordinator, error in
            var result: Result<Data?, Error>?
            coordinator.coordinate(readingItemAt: file(name), options: .withoutChanges, error: error) { url in
                result = Result {
                    do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
                }
            }
            return result
        }
    }

    /// Writes only if the page still holds `expected` (nil: does not exist),
    /// checked after any open document has saved. False means it has moved on.
    func write(_ data: Data, to name: String, ifStill expected: String?) throws -> Bool {
        try coordinate { coordinator, error in
            var result: Result<Bool, Error>?
            coordinator.coordinate(writingItemAt: file(name), options: .forMerging, error: error) { url in
                result = Result {
                    let current: Data?
                    do { current = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { current = nil }
                    guard current.map(Self.md5) == expected else { return false }
                    try data.write(to: url, options: .atomic)
                    return true
                }
            }
            return result
        }
    }

    /// An open document follows its page to the new name.
    func move(_ name: String, to newName: String) throws {
        try coordinate { coordinator, error in
            var result: Result<Void, Error>?
            coordinator.coordinate(writingItemAt: file(name), options: .forMoving,
                                   writingItemAt: file(newName), options: [], error: error) { from, to in
                result = Result {
                    coordinator.item(at: from, willMoveTo: to)
                    try FileManager.default.moveItem(at: from, to: to)
                    coordinator.item(at: from, didMoveTo: to)
                }
            }
            return result
        }
    }

    /// `name`, or `name` with a note and then a number, whichever is free. Case
    /// is ignored: the Mac takes "Page.md" and "page.md" for the same file.
    /// `own` is the page's present name, which it may keep.
    func freeName(for name: String, note: String? = nil, own: String? = nil,
                  taken: some Sequence<String>) throws -> String {
        let used = Set((try names().filter { $0 != own } + taken).map { $0.lowercased() })
        let ext = (name as NSString).pathExtension
        var stem = (name as NSString).deletingPathExtension
        // A file name holds 255 bytes; this leaves room for the note.
        while stem.utf8.count + ext.utf8.count > 220 { stem.removeLast() }
        for number in 1... {
            let label = [note, number > 1 ? "\(number)" : nil].compactMap(\.self).joined(separator: " ")
            let candidate = label.isEmpty ? "\(stem).\(ext)" : "\(stem) (\(label)).\(ext)"
            if !used.contains(candidate.lowercased()) { return candidate }
        }
        fatalError("unreachable")
    }

    /// What a file in Drive is called here, or nil if it is not a page. Drive
    /// allows characters that a file here cannot have, and text with no
    /// extension or an unknown one.
    static func localName(for file: DriveFile) -> String? {
        let name = file.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard file.md5Checksum != nil else { return nil }
        let visible = name.hasPrefix(".") ? "_" + name.dropFirst() : name
        if extensions.contains((visible as NSString).pathExtension.lowercased()) { return visible }
        switch file.mimeType {
        case "text/plain": return visible + ".txt"
        case "text/markdown", "text/x-markdown": return visible + ".md"
        default: return nil
        }
    }

    private func file(_ name: String) -> URL { url.appending(path: name, directoryHint: .notDirectory) }

    private func coordinate<Value>(
        _ body: (NSFileCoordinator, NSErrorPointer) -> Result<Value, Error>?
    ) throws -> Value {
        var error: NSError?
        let result = body(NSFileCoordinator(), &error)
        if let error { throw error }
        return try result!.get()
    }
}
