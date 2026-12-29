import SteepPages
import UIKit
import XCTest
@testable import SteepPhone
@testable import SteepDrive

/// Sync against a page that is open in the real document class.
@MainActor
final class DriveAndOpenPageTests: XCTestCase {
    private var root: URL!
    private var pages: URL { root.appending(path: "Pages") }
    private let drive = FakeDrive()
    private var sync: DriveSync!
    private var page: Page!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "drive-\(UUID().uuidString)")
        let ledger = root.appending(path: "ledger.json")
        var start = SyncLedger()
        start.folderID = FakeDrive.folder
        try start.save(to: ledger)
        sync = try DriveSync(
            signIn: GoogleSignIn(clientID: "1"), pages: pages, ledger: ledger,
            tokens: MemoryTokens(Tokens(refresh: "refresh", access: "", expires: .distantPast)).store, send: drive.send
        )
        page = Page(fileURL: try SteepPages.PageFolder(url: pages).createPage())
        let opened = await page.openPage()
        XCTAssertTrue(opened)
        type("start")
        let saved = await page.saveNow()
        XCTAssertTrue(saved)
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .upToDate)
    }

    override func tearDown() async throws {
        await page.closePage()
        try FileManager.default.removeItem(at: root)
    }

    private var pageName: String { page.fileURL.lastPathComponent }

    private func type(_ text: String) {
        page.textStorage.append(NSAttributedString(string: text))
    }

    private func text(_ name: String) throws -> String {
        String(decoding: try Data(contentsOf: pages.appending(path: name)), as: UTF8.self)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: pages.path).sorted()
    }

    /// UIDocument reacts to outside changes in its own time.
    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done())
    }

    func testAnOpenPageShowsWhatTheMacWrote() async throws {
        await drive.macSaves(pageName, "start, and the Mac")
        await sync.sync()
        try await wait { page.textStorage.string == "start, and the Mac" }
        type("!")
        await page.saveNow()
        await sync.sync()
        let there = await drive.text(pageName)
        XCTAssertEqual(there, "start, and the Mac!")
        XCTAssertEqual(try names().count, 1)
    }

    func testTypingWhileTheMacEditsKeepsBoth() async throws {
        let original = pageName
        await drive.macSaves(original, "mac words")
        type(", typed and not saved")
        await sync.sync()
        try await wait { pageName != original }
        // The writer stays on their own words, under the new name.
        XCTAssertEqual(page.textStorage.string, "start, typed and not saved")
        type(", and on")
        await page.saveNow()
        await sync.sync()
        XCTAssertEqual(try text(original), "mac words")
        XCTAssertEqual(try text(pageName), "start, typed and not saved, and on")
        XCTAssertEqual(try names().count, 2)
        let mac = await drive.text(original), phone = await drive.text(pageName)
        XCTAssertEqual(mac, "mac words")
        XCTAssertEqual(phone, "start, typed and not saved, and on")
    }

    func testAnOpenPageFollowsARenameOnTheMac() async throws {
        await drive.macRenames(pageName, to: "Letter.md")
        await sync.sync()
        try await wait { pageName == "Letter.md" }
        type(" again")
        await page.saveNow()
        await sync.sync()
        XCTAssertEqual(try names(), ["Letter.md"])
        let there = await drive.text("Letter.md")
        XCTAssertEqual(there, "start again")
    }

    /// iOS can start the app before sync's notes can be read.
    func testSyncRecoversOnceItsNotesCanBeRead() async throws {
        let notes = root.appending(path: "blocked.json")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        let google = GoogleSignIn(clientID: "1")
        let connection = DriveConnection(google: google) { [pages, drive] in
            try DriveSync(signIn: google, pages: pages, ledger: notes, tokens: MemoryTokens(nil).store, send: drive.send)
        }
        XCTAssertTrue(connection.isSetUp)
        await connection.syncNow()
        guard case .failed = connection.outcome else { return XCTFail("\(String(describing: connection.outcome))") }
        try FileManager.default.removeItem(at: notes)
        await connection.syncNow()
        XCTAssertEqual(connection.outcome, .signedOut)
    }
}
