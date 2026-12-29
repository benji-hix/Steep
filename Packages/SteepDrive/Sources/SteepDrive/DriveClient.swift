import Foundation

/// Sends one web request. The app passes a URLSession; tests pass a stand-in
/// for Google Drive, so everything above this line runs the same in both.
public typealias HTTPSend = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum DriveError: Error, Equatable {
    /// Never signed in, or Google no longer accepts the sign-in.
    case signedOut
    /// Google asked to be left alone for a while, or had a fault of its own.
    case busy
    /// Google failed to answer this one request. The next may well work.
    case faulty
    case refused(status: Int, reason: String)
    /// What arrived is not what Google said it would send.
    case garbled
}

struct DriveFile: Codable, Equatable, Sendable {
    static let folderType = "application/vnd.google-apps.folder"
    static let fields = "id,name,mimeType,md5Checksum,trashed"

    var id: String
    var name: String
    var mimeType: String
    /// Absent for folders and for Google's own document types.
    var md5Checksum: String?
    var trashed: Bool?

    var isTrashed: Bool { trashed ?? false }
}

struct DriveRevision: Codable, Equatable, Sendable {
    var id: String
    var md5Checksum: String?
    /// Always UTC and to the millisecond, so it sorts as text.
    var modifiedTime: String
}

/// The few Google Drive requests that sync needs.
actor DriveClient {
    private static let files = "https://www.googleapis.com/drive/v3/files"
    private static let uploads = "https://www.googleapis.com/upload/drive/v3/files"

    private let clientID: String
    private let store: TokenStore
    private let send: HTTPSend
    private var refreshing: Task<Tokens, Error>?

    init(clientID: String, store: TokenStore, send: @escaping HTTPSend) {
        self.clientID = clientID
        self.store = store
        self.send = send
    }

    // MARK: - Signing in

    func signIn(with grant: GoogleSignIn.Grant, redirectURI: String) async throws {
        let answer = try await token([
            "grant_type": "authorization_code", "code": grant.code, "code_verifier": grant.verifier,
            "redirect_uri": redirectURI, "client_id": clientID,
        ])
        // Google lets the writer sign in yet untick the permission.
        guard answer.scope?.split(separator: " ").contains(Substring(GoogleSignIn.scope)) ?? true else {
            throw GoogleSignIn.Failure.declined
        }
        guard let refresh = try answer.refresh_token ?? store.load()?.refresh else { throw DriveError.garbled }
        try store.save(answer.tokens(refresh: refresh))
    }

    func signOut() throws { try store.save(nil) }

    nonisolated func isSignedIn() throws -> Bool { try store.load() != nil }

    private struct TokenAnswer: Decodable {
        var access_token: String
        var expires_in: Double
        var refresh_token: String?
        var scope: String?

        func tokens(refresh: String) -> Tokens {
            Tokens(refresh: refresh_token ?? refresh, access: access_token,
                   expires: Date().addingTimeInterval(expires_in - 60))
        }
    }

    private func token(_ form: [String: String]) async throws -> TokenAnswer {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncoded(form).utf8)
        let (data, response) = try await send(request)
        if response.statusCode == 200 { return try JSONDecoder().decode(TokenAnswer.self, from: data) }
        struct Problem: Decodable { var error: String? }
        let reason = (try? JSONDecoder().decode(Problem.self, from: data))?.error ?? ""
        if reason == "invalid_grant" { throw DriveError.signedOut }
        if response.statusCode == 429 || response.statusCode >= 500 { throw DriveError.busy }
        throw DriveError.refused(status: response.statusCode, reason: reason)
    }

    /// `rejected` is an access token Google has just turned down.
    private func accessToken(rejected: String? = nil) async throws -> String {
        guard let held = try store.load() else { throw DriveError.signedOut }
        if held.access != rejected, held.expires > Date() { return held.access }
        if let refreshing { return try await refreshing.value.access }
        let task = Task {
            let answer = try await token([
                "grant_type": "refresh_token", "refresh_token": held.refresh, "client_id": clientID,
            ])
            let fresh = answer.tokens(refresh: held.refresh)
            // A new sign-in may have landed while this was out; it wins.
            if try store.load()?.refresh == held.refresh { try store.save(fresh) }
            return fresh
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value.access
    }

    /// Which Google account this is, as an ID that means nothing elsewhere.
    func account() async throws -> String {
        struct Answer: Decodable { struct User: Decodable { var permissionId: String }; var user: User }
        let answer: Answer = try await json("GET", "https://www.googleapis.com/drive/v3/about",
                                            ["fields": "user(permissionId)"])
        return answer.user.permissionId
    }

    // MARK: - Files

    /// Nil when the file is gone, or out of reach of the permission: Google
    /// does not say which.
    func file(_ id: String) async throws -> DriveFile? {
        do {
            return try await json("GET", "\(Self.files)/\(id)", ["fields": DriveFile.fields])
        } catch DriveError.refused(status: 404, reason: _) {
            return nil
        }
    }

    /// Everything in the folder that Steep is allowed to see.
    func files(in folderID: String) async throws -> [DriveFile] {
        struct Page: Decodable { var files: [DriveFile]; var nextPageToken: String? }
        var found: [DriveFile] = [], next: String?
        repeat {
            var query = [
                "q": "'\(folderID)' in parents and trashed = false", "pageSize": "1000",
                "fields": "nextPageToken,files(\(DriveFile.fields))", "includeItemsFromAllDrives": "true",
            ]
            query["pageToken"] = next
            let page: Page = try await json("GET", Self.files, query)
            found += page.files
            next = page.nextPageToken
        } while next != nil
        return found
    }

    func download(_ id: String) async throws -> Data {
        try await data("GET", "\(Self.files)/\(id)", ["alt": "media"])
    }

    /// An ID to create a file under. Asking first means a create whose answer
    /// was lost can be sent again without making a second file.
    func newID() async throws -> String {
        struct Answer: Decodable { var ids: [String] }
        let answer: Answer = try await json("GET", "\(Self.files)/generateIds",
                                            ["count": "1", "space": "drive", "type": "files"])
        guard let id = answer.ids.first else { throw DriveError.garbled }
        return id
    }

    /// False when the ID is taken: an earlier try got through and only its
    /// answer was lost.
    func create(_ id: String, named name: String, in folderID: String, holding content: Data) async throws -> Bool {
        struct Metadata: Encodable { var id, name, mimeType: String; var parents: [String] }
        let type = Self.contentType(for: name)
        let boundary = "steep-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try JSONEncoder().encode(Metadata(id: id, name: name, mimeType: type, parents: [folderID]))
        body += Data("\r\n--\(boundary)\r\nContent-Type: \(type)\r\n\r\n".utf8)
        body += content
        body += Data("\r\n--\(boundary)--".utf8)
        do {
            _ = try await data("POST", Self.uploads, ["uploadType": "multipart", "fields": "id"],
                               body: body, type: "multipart/related; boundary=\(boundary)")
            return true
        } catch DriveError.refused(status: 409, reason: _) {
            return false
        }
    }

    func createFolder(named name: String) async throws -> DriveFile {
        try await json("POST", Self.files, ["fields": DriveFile.fields],
                       body: JSONEncoder().encode(["name": name, "mimeType": DriveFile.folderType]),
                       type: "application/json")
    }

    /// Replaces the content. Google has no "only if unchanged" for this, so the
    /// caller looks before and checks the revisions after.
    func update(_ file: DriveFile, to content: Data) async throws {
        _ = try await data("PATCH", "\(Self.uploads)/\(file.id)", ["uploadType": "media", "fields": "id"],
                           body: content, type: file.mimeType)
    }

    func rename(_ id: String, to name: String) async throws {
        _ = try await data("PATCH", "\(Self.files)/\(id)", ["fields": "id"],
                           body: JSONEncoder().encode(["name": name]), type: "application/json")
    }

    func revisions(of id: String) async throws -> [DriveRevision] {
        struct Page: Decodable { var revisions: [DriveRevision]; var nextPageToken: String? }
        var found: [DriveRevision] = [], next: String?
        repeat {
            var query = ["pageSize": "1000", "fields": "nextPageToken,revisions(id,md5Checksum,modifiedTime)"]
            query["pageToken"] = next
            let page: Page = try await json("GET", "\(Self.files)/\(id)/revisions", query)
            found += page.revisions
            next = page.nextPageToken
        } while next != nil
        return found
    }

    /// Google only hands over an old revision once it is marked to be kept.
    func download(revision: String, of id: String) async throws -> Data {
        _ = try await data("PATCH", "\(Self.files)/\(id)/revisions/\(revision)", ["fields": "id"],
                           body: Data(#"{"keepForever":true}"#.utf8), type: "application/json")
        return try await data("GET", "\(Self.files)/\(id)/revisions/\(revision)", ["alt": "media"])
    }

    private static func contentType(for name: String) -> String {
        (name as NSString).pathExtension.lowercased() == "txt" ? "text/plain" : "text/markdown"
    }

    // MARK: - Requests

    private func json<Answer: Decodable>(_ method: String, _ address: String, _ query: [String: String],
                                         body: Data? = nil, type: String? = nil) async throws -> Answer {
        try JSONDecoder().decode(Answer.self, from: await data(method, address, query, body: body, type: type))
    }

    private func data(_ method: String, _ address: String, _ query: [String: String],
                      body: Data? = nil, type: String? = nil) async throws -> Data {
        let query = query.merging(["supportsAllDrives": "true"]) { $1 }
        var request = URLRequest(url: URL(string: address + "?" + formEncoded(query))!)
        request.httpMethod = method
        request.httpBody = body
        if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        var access = try await accessToken()
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        var (data, response) = try await send(request)
        if response.statusCode == 401 {
            access = try await accessToken(rejected: access)
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            (data, response) = try await send(request)
        }
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw DriveError.signedOut
        case 429: throw DriveError.busy
        case 500...: throw DriveError.faulty
        default:
            let reason = Self.reason(in: data)
            if reason == "rateLimitExceeded" || reason == "userRateLimitExceeded" { throw DriveError.busy }
            throw DriveError.refused(status: response.statusCode, reason: reason)
        }
    }

    private static func reason(in data: Data) -> String {
        struct Problem: Decodable {
            struct Body: Decodable {
                struct Item: Decodable { var reason: String? }
                var errors: [Item]?
            }
            var error: Body
        }
        return (try? JSONDecoder().decode(Problem.self, from: data))?.error.errors?.first?.reason ?? ""
    }
}
