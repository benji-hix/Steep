import CryptoKit
import Foundation

/// The addresses that make up signing in and picking: what to open in the
/// system's sign-in sheet, and what to make of the address it comes back with.
///
/// Google joins the two for the narrow `drive.file` permission. The same page
/// signs the writer in and lets them pick a folder or pages, and only what they
/// pick, plus what Steep creates, is ever within reach.
public struct GoogleSignIn: Sendable {
    public enum Pick: Sendable { case folder, pages }

    /// One trip to Google. The callback only counts against the request that
    /// opened it.
    public struct Request: Sendable {
        public let url: URL
        let state: String
        let verifier: String
    }

    public struct Grant: Sendable, Equatable {
        let code: String
        let verifier: String
        public let pickedIDs: [String]
    }

    public enum Failure: Error, Equatable {
        /// The writer closed or declined Google's page.
        case declined
        /// Not an answer to the request that was made.
        case unexpectedAnswer
    }

    static let scope = "https://www.googleapis.com/auth/drive.file"
    private static let clientSuffix = ".apps.googleusercontent.com"

    public let clientID: String

    /// The iOS client ID. It names the app and is not a secret.
    public init(clientID: String) {
        self.clientID = clientID
    }

    /// The scheme Google answers on for an iOS client: its ID, reversed.
    public var callbackScheme: String {
        "com.googleusercontent.apps." + clientID.replacingOccurrences(of: Self.clientSuffix, with: "")
    }

    var redirectURI: String { callbackScheme + ":/oauth2redirect" }

    public func request(picking pick: Pick) -> Request {
        let verifier = Self.randomToken(), state = Self.randomToken()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var items = [
            "client_id": clientID,
            "redirect_uri": redirectURI,
            "response_type": "code",
            "scope": Self.scope,
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
            "access_type": "offline",
            // Google requires both of these to show its picker.
            "prompt": "consent",
            "trigger_onepick": "true",
        ]
        switch pick {
        case .folder:
            items["allow_folder_selection"] = "true"
            items["mimetypes"] = DriveFile.folderType
        case .pages:
            items["allow_multiple"] = "true"
            items["mimetypes"] = "text/markdown,text/x-markdown,text/plain"
        }
        let url = URL(string: "https://accounts.google.com/o/oauth2/v2/auth?" + formEncoded(items))!
        return Request(url: url, state: state, verifier: verifier)
    }

    public func grant(from callback: URL, for request: Request) throws -> Grant {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.scheme?.lowercased() == callbackScheme.lowercased(), value("state") == request.state else {
            throw Failure.unexpectedAnswer
        }
        if value("error") != nil { throw Failure.declined }
        guard let code = value("code") else { throw Failure.unexpectedAnswer }
        let picked = (value("picked_file_ids") ?? "").split(separator: ",").map(String.init)
        return Grant(code: code, verifier: request.verifier, pickedIDs: picked)
    }

    private static func randomToken() -> String {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
    }
}

func formEncoded(_ items: [String: String]) -> String {
    let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return items.sorted { $0.key < $1.key }
        .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain)!)" }
        .joined(separator: "&")
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
