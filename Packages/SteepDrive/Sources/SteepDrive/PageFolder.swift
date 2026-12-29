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
    func freeName(for name: String, note: String? = nil, taken: some Sequence<String>) throws -> String {
        let used = Set((try names() + taken).map { $0.lowercased() })
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for number in 1... {
            let label = [note, number > 1 ? "\(number)" : nil].compactMap(\.self).joined(separator: " ")
            let candidate = label.isEmpty ? name : "\(stem) (\(label)).\(ext)"
            if !used.contains(candidate.lowercased()) { return candidate }
        }
        fatalError("unreachable")
    }

    /// Drive allows characters in a name that a file here cannot have.
    static func localName(for driveName: String) -> String {
        driveName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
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
