import Foundation
@testable import SteepDrive

/// Stands in for Google at the level of web requests, so the code under test
/// builds real requests and reads real answers. It keeps every revision, hides
/// files the app was not given, and can fail on cue.
actor FakeDrive {
    struct Revision { var id: String, content: Data, time: String, kept = false }

    struct File {
        var name: String, mimeType: String, parent: String? = nil
        var revisions: [Revision] = []
        var trashed = false
        /// The narrow permission: Steep sees what it made and what was picked.
        var visible = true
    }

    enum Fault { case offline, loseAnswer, status(Int, String) }

    static let folder = "FOLDER"

    private(set) var files: [String: File] = [
        FakeDrive.folder: File(name: "Pages", mimeType: DriveFile.folderType),
    ]
    private(set) var log: [String] = []
    private var count = 0
    private var account = "me"
    private var staleList: [[String: String]]?
    private var validAccess: Set<String> = []
    private var refreshWorks = true
    private var faults: [(matching: String, fault: Fault)] = []
    private var hooks: [(matching: String, action: @Sendable (isolated FakeDrive) -> Void)] = []
    private var offline = false
    private var cut: (after: Int, losingAnswer: Bool)?

    // MARK: - What a test does to it

    func setOffline(_ value: Bool) { offline = value }
    /// The connection goes for good after `count` more requests. The last one
    /// either never arrives, or arrives and its answer is lost.
    func cut(after count: Int, losingAnswer: Bool) { cut = (count, losingAnswer) }
    func stopCutting() { cut = nil }
    func expireAccess() { validAccess = [] }
    func revokeSignIn() { validAccess = []; refreshWorks = false }
    /// The next request whose "METHOD path" contains `matching` fails.
    func fail(_ matching: String, _ fault: Fault) { faults.append((matching, fault)) }
    /// Runs just before the next matching request is answered.
    func before(_ matching: String, _ action: @escaping @Sendable (isolated FakeDrive) -> Void) {
        hooks.append((matching, action))
    }

    /// A save on the Mac: Google Drive keeps the file's ID and adds a revision.
    func macSaves(_ name: String, _ text: String) { macSaves(name, Data(text.utf8)) }
    func macSaves(_ name: String, _ content: Data) {
        let id = files.first { $0.value.name == name && !$0.value.trashed }?.key ?? {
            let id = nextID("mac")
            files[id] = File(name: name, mimeType: "text/markdown", parent: Self.folder, visible: false)
            return id
        }()
        files[id]!.revisions.append(revision(content))
    }
    func macRenames(_ name: String, to new: String) { files[id(of: name)!]!.name = new }
    func macTrashes(_ name: String) { files[id(of: name)!]!.trashed = true }
    func pick(_ name: String) { files[id(of: name)!]!.visible = true }
    /// Another account: none of the first one's files exist here.
    func changeAccount() {
        account = "someone else"
        files = [Self.folder: File(name: "Pages", mimeType: DriveFile.folderType)]
    }
    func forgetPermission(_ name: String) { files[id(of: name)!]!.visible = false }
    /// The next list shows `name` holding `text`, whatever it holds by then.
    func listNextAs(_ name: String, _ text: String) {
        staleList = [["id": id(of: name)!, "name": name, "mimeType": "text/markdown",
                      "md5Checksum": PageFolder.md5(Data(text.utf8))]]
    }
    func setType(_ name: String, _ type: String) { files[id(of: name)!]!.mimeType = type }
    func trashFolder() {
        for (id, file) in files where id == Self.folder || file.parent == Self.folder { files[id]!.trashed = true }
    }
    func addFolder(_ id: String) { files[id] = File(name: id, mimeType: DriveFile.folderType) }
    func parent(of name: String) -> String? { files.values.first { $0.name == name && !$0.trashed }?.parent }

    func id(of name: String) -> String? { files.first { $0.value.name == name }?.key }
    func content(_ name: String) -> Data? { id(of: name).flatMap { files[$0]!.revisions.last?.content } }
    func text(_ name: String) -> String? { content(name).map { String(decoding: $0, as: UTF8.self) } }
    func names() -> [String] {
        files.values.filter { $0.parent == Self.folder && !$0.trashed }.map(\.name).sorted()
    }
    func clearLog() { log = [] }

    // MARK: - Answering

    nonisolated var send: HTTPSend { { try await self.answer($0) } }

    private func revision(_ content: Data) -> Revision {
        count += 1
        return Revision(id: "rev\(count)", content: content,
                        time: "2026-12-29T00:00:00.\(String(format: "%05d", count))Z")
    }

    private func nextID(_ kind: String) -> String { count += 1; return "\(kind)\(count)" }

    private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let call = "\(request.httpMethod!) \(request.url!.path)"
        if offline { throw URLError(.notConnectedToInternet) }
        if let cut {
            if cut.after < 0 || (cut.after == 0 && !cut.losingAnswer) {
                self.cut = (-1, false)
                throw URLError(.networkConnectionLost)
            }
            self.cut = (cut.after - 1, cut.losingAnswer)
        }
        if let index = hooks.firstIndex(where: { call.contains($0.matching) }) {
            hooks.remove(at: index).action(self)
        }
        log.append(call)
        var loseAnswer = cut?.after == -1
        if let index = faults.firstIndex(where: { call.contains($0.matching) }) {
            switch faults.remove(at: index).fault {
            case .offline: throw URLError(.networkConnectionLost)
            case .status(let code, let reason): return reply(["error": ["errors": [["reason": reason]]]], code)
            case .loseAnswer: loseAnswer = true
            }
        }
        let result = respond(request)
        if loseAnswer { throw URLError(.networkConnectionLost) }
        return result
    }

    private func reply(_ body: Any, _ code: Int = 200) -> (Data, HTTPURLResponse) {
        let data = body as? Data ?? (try! JSONSerialization.data(withJSONObject: body))
        return (data, HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: code,
                                      httpVersion: nil, headerFields: nil)!)
    }

    private func respond(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let missing = reply(["error": ["errors": [["reason": "notFound"]]]], 404)
        let url = request.url!
        if url.host() == "oauth2.googleapis.com" {
            guard refreshWorks else { return reply(["error": "invalid_grant"], 400) }
            let access = nextID("access")
            validAccess.insert(access)
            return reply(["access_token": access, "expires_in": 3600, "refresh_token": "refresh",
                          "scope": GoogleSignIn.scope])
        }
        let bearer = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        guard let bearer, validAccess.contains(bearer) else { return reply([:] as [String: String], 401) }

        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!
            .queryItems!.map { ($0.name, $0.value!) })
        if url.path == "/drive/v3/about" { return reply(["user": ["permissionId": account]]) }
        // Google's list can be behind the files themselves.
        if url.path == "/drive/v3/files", request.httpMethod == "GET", let staleList {
            self.staleList = nil
            return reply(["files": staleList])
        }
        let isUpload = url.path.hasPrefix("/upload")
        let path = url.path.components(separatedBy: "/drive/v3/files").last!.split(separator: "/").map(String.init)

        switch (request.httpMethod!, path.count) {
        case ("GET", 0):
            let parent = query["q"]!.split(separator: "'")[0]
            return reply(["files": files.filter { $0.value.parent == String(parent) && $0.value.visible && !$0.value.trashed }
                .map { describe($0.key) }])
        case ("GET", 1) where path[0] == "generateIds":
            return reply(["ids": [nextID("phone")]])
        case ("POST", 0) where isUpload:
            let (metadata, content) = multipart(request)
            let id = metadata["id"] as! String
            guard files[id] == nil else { return reply(["error": ["errors": [["reason": "fileIdInUse"]]]], 409) }
            files[id] = File(name: metadata["name"] as! String, mimeType: metadata["mimeType"] as! String,
                             parent: (metadata["parents"] as! [String])[0], revisions: [revision(content)])
            return reply(["id": id])
        case ("POST", 0):
            let id = nextID("folder")
            let metadata = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: String]
            files[id] = File(name: metadata["name"]!, mimeType: metadata["mimeType"]!)
            return reply(describe(id))
        default: break
        }

        guard let file = files[path[0]], file.visible else { return missing }
        switch (request.httpMethod!, path.count) {
        case ("PATCH", 1) where isUpload:
            files[path[0]]!.revisions.append(revision(request.httpBody!))
            return reply(["id": path[0]])
        case ("GET", 1):
            return query["alt"] == "media" ? reply(file.revisions.last!.content) : reply(describe(path[0]))
        case ("GET", 2):
            return reply(["revisions": file.revisions.map { ["id": $0.id, "md5Checksum": PageFolder.md5($0.content), "modifiedTime": $0.time] }])
        case ("GET", 3):
            guard let revision = file.revisions.first(where: { $0.id == path[2] }) else { return missing }
            // As Google does: an old revision must be marked before it is read.
            return revision.kept ? reply(revision.content)
                : reply(["error": ["errors": [["reason": "fileNotDownloadable"]]]], 403)
        case ("PATCH", 3):
            guard let index = file.revisions.firstIndex(where: { $0.id == path[2] }) else { return missing }
            files[path[0]]!.revisions[index].kept = true
            return reply(["id": path[2]])
        case ("PATCH", 1):
            files[path[0]]!.name = (try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: String])["name"]!
            return reply(["id": path[0]])
        default:
            return reply([:] as [String: String], 400)
        }
    }

    private func describe(_ id: String) -> [String: Any] {
        let file = files[id]!
        var described: [String: Any] = ["id": id, "name": file.name, "mimeType": file.mimeType, "trashed": file.trashed]
        described["md5Checksum"] = file.revisions.last.map { PageFolder.md5($0.content) }
        return described
    }

    private func multipart(_ request: URLRequest) -> ([String: Any], Data) {
        let boundary = request.value(forHTTPHeaderField: "Content-Type")!.components(separatedBy: "boundary=")[1]
        let body = request.httpBody!, blank = Data("\r\n\r\n".utf8), end = Data("\r\n--\(boundary)".utf8)
        let first = body.range(of: blank)!.upperBound
        let firstEnd = body.range(of: end, in: first..<body.endIndex)!
        let second = body.range(of: blank, in: firstEnd.upperBound..<body.endIndex)!.upperBound
        let secondEnd = body.range(of: end, options: .backwards)!.lowerBound
        let metadata = try! JSONSerialization.jsonObject(with: body[first..<firstEnd.lowerBound]) as! [String: Any]
        return (metadata, body[second..<secondEnd])
    }
}

final class MemoryTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Tokens?
    init(_ tokens: Tokens?) { held = tokens }
    var tokens: Tokens? { lock.withLock { held } }
    var store: TokenStore {
        TokenStore(load: { self.lock.withLock { self.held } }, save: { new in self.lock.withLock { self.held = new } })
    }
}
