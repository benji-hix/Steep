import XCTest
@testable import SteepDrive

final class GoogleSignInTests: XCTestCase {
    private let google = GoogleSignIn(clientID: "123-abc.apps.googleusercontent.com")

    private func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            .map { ($0.name, $0.value!) })
    }

    func testAsksOnlyForTheNarrowPermissionAndShowsThePicker() {
        let folder = query(google.request(picking: .folder).url)
        XCTAssertEqual(folder["scope"], "https://www.googleapis.com/auth/drive.file")
        XCTAssertEqual(folder["trigger_onepick"], "true")
        XCTAssertEqual(folder["prompt"], "consent")
        XCTAssertEqual(folder["allow_folder_selection"], "true")
        XCTAssertEqual(folder["redirect_uri"], "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(folder["code_challenge_method"], "S256")
        let pages = query(google.request(picking: .pages).url)
        XCTAssertEqual(pages["allow_multiple"], "true")
        XCTAssertNil(pages["allow_folder_selection"])
    }

    func testReadsThePickedFilesFromTheAnswer() throws {
        let request = google.request(picking: .pages)
        let url = URL(string: "\(google.redirectURI)?state=\(request.state)&code=4%2Fxyz&picked_file_ids=one,two")!
        let grant = try google.grant(from: url, for: request)
        XCTAssertEqual(grant.code, "4/xyz")
        XCTAssertEqual(grant.pickedIDs, ["one", "two"])
        XCTAssertEqual(grant.verifier, request.verifier)
    }

    func testRefusesAnAnswerToAnotherRequest() {
        let request = google.request(picking: .pages)
        let other = google.request(picking: .pages)
        let url = URL(string: "\(google.redirectURI)?state=\(other.state)&code=x")!
        XCTAssertThrowsError(try google.grant(from: url, for: request)) {
            XCTAssertEqual($0 as? GoogleSignIn.Failure, .unexpectedAnswer)
        }
    }

    func testDecliningIsNotAnError() {
        let request = google.request(picking: .folder)
        let url = URL(string: "\(google.redirectURI)?state=\(request.state)&error=access_denied")!
        XCTAssertThrowsError(try google.grant(from: url, for: request)) {
            XCTAssertEqual($0 as? GoogleSignIn.Failure, .declined)
        }
    }

    func testValuesAreEscapedForTheAddress() {
        XCTAssertEqual(formEncoded(["a": "x+y/z=&'é"]), "a=x%2By%2Fz%3D%26%27%C3%A9")
    }
}
