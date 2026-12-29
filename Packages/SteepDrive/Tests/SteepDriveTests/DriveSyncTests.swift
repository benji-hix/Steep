import XCTest
@testable import SteepDrive

final class DriveSyncTests: XCTestCase {
    private var root: URL!
    private var pages: URL { root.appending(path: "Pages") }
    private var ledger: URL { root.appending(path: "State/ledger.json") }
    private let drive = FakeDrive()
    private let tokens = MemoryTokens(Tokens(refresh: "refresh", access: "old", expires: .distantPast))

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SteepDriveTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        var start = SyncLedger()
        start.folderID = FakeDrive.folder
        try start.save(to: ledger)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: root) }

    /// A new one stands for the app being closed and opened again.
    private func open() throws -> DriveSync {
        try DriveSync(signIn: GoogleSignIn(clientID: "1.apps.googleusercontent.com"), pages: pages, ledger: ledger,
                      tokens: tokens.store, send: drive.send)
    }

    private func phoneSaves(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: pages.appending(path: name), options: .atomic)
    }
    private func phone(_ name: String) -> String? {
        (try? Data(contentsOf: pages.appending(path: name))).map { String(decoding: $0, as: UTF8.self) }
    }
    private func phoneNames() throws -> [String] { try PageFolder(url: pages).names() }

    private func assertSyncs(_ sync: DriveSync, file: StaticString = #filePath, line: UInt = #line) async {
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .upToDate, file: file, line: line)
    }

    /// One page that both sides hold.
    private func startWith(_ text: String, named name: String = "page.md") async throws -> DriveSync {
        try phoneSaves(name, text)
        let sync = try open()
        await assertSyncs(sync)
        return sync
    }

    // MARK: - There and back

    func testAPageGoesToTheMacAndBack() async throws {
        let sync = try await startWith("one")
        var remote = await drive.text("page.md")
        XCTAssertEqual(remote, "one")
        await drive.macSaves("page.md", "one two")
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "one two")
        try phoneSaves("page.md", "one two three")
        await assertSyncs(sync)
        remote = await drive.text("page.md")
        XCTAssertEqual(remote, "one two three")
        let names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    func testEveryByteSurvivesBothWays() async throws {
        let odd: [Data] = [
            Data([0xEF, 0xBB, 0xBF]) + Data("bom\r\nand crlf\r\n".utf8),
            Data("mixed\r\nend\nings\r".utf8),
            Data("\r\n--steep-boundary\r\n\r\n--".utf8),
            Data("**bold***both* \\* é e\u{301} 👩‍👩‍👧 \u{0}\u{2028}".utf8),
            Data([0xFF, 0xFE, 0x00, 0x80]),
            Data(repeating: 0x61, count: 2_000_000),
        ]
        let sync = try open()
        for (index, content) in odd.enumerated() {
            let name = "page\(index).md"
            try content.write(to: pages.appending(path: name))
            await assertSyncs(sync)
            let sent = await drive.content(name)
            XCTAssertEqual(sent, content)
            // An edit, so the update path carries the bytes too, both ways.
            let edited = content + Data("!".utf8)
            try edited.write(to: pages.appending(path: name))
            await assertSyncs(sync)
            let updated = await drive.content(name)
            XCTAssertEqual(updated, edited)
            await drive.macSaves(name, content)
            await assertSyncs(sync)
            XCTAssertEqual(try Data(contentsOf: pages.appending(path: name)), content)
        }
    }

    func testNothingIsSentWhenNothingChanged() async throws {
        let sync = try await startWith("one")
        await drive.clearLog()
        await assertSyncs(sync)
        let log = await drive.log
        XCTAssertEqual(log, ["GET /drive/v3/files/FOLDER", "GET /drive/v3/files"])
    }

    func testAnEmptyNewPageStaysHome() async throws {
        _ = try await startWith("")
        let names = await drive.names()
        XCTAssertEqual(names, [])
    }

    func testClearingAPageReachesDrive() async throws {
        let sync = try await startWith("one")
        try phoneSaves("page.md", "")
        await assertSyncs(sync)
        let remote = await drive.text("page.md")
        XCTAssertEqual(remote, "")
    }

    // MARK: - The narrow permission

    func testAMacPageArrivesOncePicked() async throws {
        await drive.macSaves("mac.md", "from the mac")
        let sync = try open()
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), [])
        await drive.pick("mac.md")
        let id = await drive.id(of: "mac.md")!
        try await sync.addPages(from: .init(code: "c", verifier: "v", pickedIDs: [id]))
        await assertSyncs(sync)
        XCTAssertEqual(phone("mac.md"), "from the mac")
        await drive.macSaves("mac.md", "saved again")
        await assertSyncs(sync)
        XCTAssertEqual(phone("mac.md"), "saved again")
    }

    func testChoosingAFolder() async throws {
        try FileManager.default.removeItem(at: ledger)
        let sync = try open()
        var outcome = await sync.sync()
        XCTAssertEqual(outcome, .noFolder)
        var chose = try await sync.useFolder(from: .init(code: "c", verifier: "v", pickedIDs: []))
        XCTAssertFalse(chose)
        chose = try await sync.useFolder(from: .init(code: "c", verifier: "v", pickedIDs: [FakeDrive.folder]))
        XCTAssertTrue(chose)
        try phoneSaves("page.md", "one")
        outcome = await sync.sync()
        XCTAssertEqual(outcome, .upToDate)
        let names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    // MARK: - Both sides

    func testEditsOnBothSidesKeepBoth() async throws {
        let sync = try await startWith("start")
        try phoneSaves("page.md", "phone words")
        await drive.macSaves("page.md", "mac words")
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "phone words")
        let there = await drive.text("page.md"), aside = await drive.text("page (iPhone copy).md")
        XCTAssertEqual(there, "mac words")
        XCTAssertEqual(aside, "phone words")
    }

    func testTheSameEditOnBothSidesIsOnePage() async throws {
        let sync = try await startWith("start")
        try phoneSaves("page.md", "same")
        await drive.macSaves("page.md", "same")
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), ["page.md"])
    }

    func testAMacSaveAsTheUploadIsPreparedStopsIt() async throws {
        let sync = try await startWith("start")
        try phoneSaves("page.md", "phone words")
        await drive.before("/revisions") { $0.macSaves("page.md", "mac words") }
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "phone words")
    }

    func testAMacSaveJustBeforeTheUploadIsNotBuried() async throws {
        let sync = try await startWith("start")
        try phoneSaves("page.md", "phone words")
        await drive.before("PATCH") {
            $0.macSaves("page.md", "mac draft")
            $0.macSaves("page.md", "mac words")
        }
        // Cut off between the two rescues, neither may be done twice.
        await drive.before("PATCH /drive/v3/files/") { $0.before("PATCH /drive/v3/files/") { $0.fail("PATCH", .offline) } }
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .waiting)
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "phone words")
        XCTAssertEqual(phone("page (other copy).md"), "mac draft")
        XCTAssertEqual(phone("page (other copy 2).md"), "mac words")
        let names = await drive.names()
        XCTAssertEqual(names, ["page (other copy 2).md", "page (other copy).md", "page.md"])
    }

    func testAMacSaveJustAfterTheUploadKeepsBoth() async throws {
        let sync = try await startWith("start")
        try phoneSaves("page.md", "phone words")
        await drive.before("PATCH") { drive in
            // Runs when the upload has landed and sync looks at the file again.
            drive.before("GET /drive/v3/files/phone") { $0.macSaves("page.md", "mac words") }
        }
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "phone words")
    }

    func testTypingDuringADownloadIsKept() async throws {
        let sync = try await startWith("start")
        await drive.macSaves("page.md", "mac words")
        let page = pages.appending(path: "page.md")
        await drive.before("GET /drive/v3/files/phone") { drive in
            drive.before("GET /drive/v3/files/phone") { _ in try! Data("typed meanwhile".utf8).write(to: page) }
        }
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "typed meanwhile")
    }

    /// A page open in the editor with typing not yet on disk, the way
    /// UIDocument behaves: it saves when asked, and follows a move.
    private final class OpenPage: NSObject, NSFilePresenter, @unchecked Sendable {
        var presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        var unsaved: String?
        init(_ url: URL, unsaved: String?) { presentedItemURL = url; self.unsaved = unsaved }
        func savePresentedItemChanges(completionHandler: @escaping @Sendable (Error?) -> Void) {
            save()
            completionHandler(nil)
        }
        func presentedItemDidMove(to newURL: URL) { presentedItemURL = newURL }
        func save() {
            if let unsaved { try! Data(unsaved.utf8).write(to: presentedItemURL!, options: .atomic) }
            unsaved = nil
        }
    }

    func testTypingInAnOpenPageSurvivesAMacEdit() async throws {
        let sync = try await startWith("start")
        let open = OpenPage(pages.appending(path: "page.md"), unsaved: "typed, not saved")
        NSFileCoordinator.addFilePresenter(open)
        defer { NSFileCoordinator.removeFilePresenter(open) }
        await drive.macSaves("page.md", "mac words")
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "typed, not saved")
        // The next save from the editor goes to the page it is now showing.
        await withCheckedContinuation { done in open.presentedItemOperationQueue.addBarrierBlock { done.resume() } }
        open.unsaved = "typed on"
        open.save()
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "typed on")
    }

    func testAnUnknownPageOfTheSameNameIsNotAssumedToBeTheSame() async throws {
        await drive.macSaves("page.md", "mac words")
        await drive.pick("page.md")
        try phoneSaves("page.md", "phone words")
        await assertSyncs(try open())
        XCTAssertEqual(phone("page.md"), "mac words")
        XCTAssertEqual(phone("page (iPhone copy).md"), "phone words")
    }

    func testLosingTheLedgerLosesNothing() async throws {
        _ = try await startWith("one")
        try Data("not json".utf8).write(to: ledger)
        let sync = try open()
        try await _ = sync.useFolder(from: .init(code: "c", verifier: "v", pickedIDs: [FakeDrive.folder]))
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), ["page.md"])
        let names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    // MARK: - Removed and renamed

    func testAPageRemovedOnTheMacStaysOnThePhone() async throws {
        let sync = try await startWith("one")
        await drive.macTrashes("page.md")
        await assertSyncs(sync)
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "one")
        var names = await drive.names()
        XCTAssertEqual(names, [])
        // Writing in it says it is still wanted.
        try phoneSaves("page.md", "one more")
        await assertSyncs(sync)
        names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    func testAPageMissingOnThePhoneIsNotRemovedFromDrive() async throws {
        let sync = try await startWith("one")
        try FileManager.default.removeItem(at: pages.appending(path: "page.md"))
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "one")
    }

    func testARenameOnTheMacIsFollowed() async throws {
        let sync = try await startWith("one")
        await drive.macRenames("page.md", to: "a/b.md")
        try phoneSaves("page.md", "edited too")
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), ["a-b.md"])
        let remote = await drive.text("a/b.md")
        XCTAssertEqual(remote, "edited too")
    }

    func testTwoDrivePagesWithOneNameBothArrive() async throws {
        await drive.macSaves("page.md", "first")
        await drive.pick("page.md")
        let sync = try open()
        await assertSyncs(sync)
        await drive.macRenames("page.md", to: "other.md")
        await drive.macSaves("PAGE.md", "second")
        await drive.pick("PAGE.md")
        await drive.macRenames("other.md", to: "page.md")
        await assertSyncs(sync)
        XCTAssertEqual(Set(try phoneNames().compactMap(phone)), ["first", "second"])
    }

    func testChangingOnlyTheCapitalsAddsNoNumber() async throws {
        let sync = try await startWith("one")
        await drive.macRenames("page.md", to: "Page.md")
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), ["Page.md"])
    }

    func testARenameOnThePhoneReachesDrive() async throws {
        let sync = try await startWith("one")
        try FileManager.default.moveItem(at: pages.appending(path: "page.md"), to: pages.appending(path: "Letter.md"))
        await drive.fail("PATCH", .offline)
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .waiting)
        await assertSyncs(try open())
        XCTAssertEqual(try phoneNames(), ["Letter.md"])
        let names = await drive.names()
        XCTAssertEqual(names, ["Letter.md"])
    }

    func testARenameCutOffHalfWayIsFinished() async throws {
        _ = try await startWith("one")
        await drive.macRenames("page.md", to: "new.md")
        // The app was closed after the file moved and before that was noted.
        var state = try SyncLedger.load(from: ledger)
        state.pages[0].movingTo = "new.md"
        state.pages[0].driveName = "new.md"
        try state.save(to: ledger)
        try FileManager.default.moveItem(at: pages.appending(path: "page.md"), to: pages.appending(path: "new.md"))
        try phoneSaves("new.md", "one, and typed since")
        await assertSyncs(try open())
        XCTAssertEqual(try phoneNames(), ["new.md"])
        let names = await drive.names()
        XCTAssertEqual(names, ["new.md"])
    }

    func testAPageRemovedDuringTheRunDoesNotComeBackOld() async throws {
        let sync = try await startWith("old words")
        try phoneSaves("page.md", "new words")
        await drive.before("/revisions") { $0.macTrashes("page.md") }
        await assertSyncs(sync)
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames().compactMap(phone), ["new words"])
        let count = await drive.names().count
        XCTAssertEqual(count, 1)
    }

    func testANewPageRemovedBeforeItsAnswerCameBackGoesUpAgain() async throws {
        try phoneSaves("page.md", "one")
        await drive.fail("POST /upload", .loseAnswer)
        _ = await (try open()).sync()
        await drive.macTrashes("page.md")
        try phoneSaves("page.md", "one two")
        await assertSyncs(try open())
        await assertSyncs(try open())
        let names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    func testAVeryLongNameStillGetsItsCopy() async throws {
        let name = String(repeating: "é", count: 120) + ".md"
        let sync = try await startWith("start", named: name)
        try phoneSaves(name, "phone words")
        await drive.macSaves(name, "mac words")
        await assertSyncs(sync)
        XCTAssertEqual(Set(try phoneNames().compactMap(phone)), ["phone words", "mac words"])
    }

    // MARK: - Out of reach

    func testAnotherAccountGetsAllThePages() async throws {
        let sync = try await startWith("one")
        _ = try await sync.useFolder(from: .init(code: "c", verifier: "v", pickedIDs: [FakeDrive.folder]))
        try await sync.signOut()
        await drive.changeAccount()
        _ = try await sync.useFolder(from: .init(code: "c", verifier: "v", pickedIDs: [FakeDrive.folder]))
        await assertSyncs(sync)
        let names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    func testAPageOutOfReachIsReported() async throws {
        let sync = try await startWith("one")
        await drive.forgetPermission("page.md")
        await assertSyncs(sync)
        var alone = await sync.pagesOnlyHere()
        XCTAssertEqual(alone, ["page.md"])
        await drive.pick("page.md")
        await assertSyncs(sync)
        alone = await sync.pagesOnlyHere()
        XCTAssertEqual(alone, [])
    }

    func testPickedTextWithoutAnExtensionArrivesAndAPictureIsReported() async throws {
        await drive.macSaves("notes", "plain words")
        await drive.setType("notes", "text/plain")
        await drive.macSaves("photo.png", "not text")
        await drive.setType("photo.png", "image/png")
        await drive.pick("notes")
        await drive.pick("photo.png")
        let notes = await drive.id(of: "notes")!, photo = await drive.id(of: "photo.png")!
        let sync = try open()
        try await sync.addPages(from: .init(code: "c", verifier: "v", pickedIDs: [notes, photo]))
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .stuck([photo]))
        XCTAssertEqual(try phoneNames(), ["notes.txt"])
        await assertSyncs(sync)
    }

    // MARK: - Interruptions

    func testMacAutosavesAfterALostAnswerMakeNoPile() async throws {
        let sync = try await startWith("start")
        try phoneSaves("page.md", "phone words")
        await drive.fail("PATCH", .loseAnswer)
        _ = await sync.sync()
        for count in 1...5 { await drive.macSaves("page.md", "phone words and \(count)") }
        await assertSyncs(try open())
        // One copy, because the last word on both sides differs and sync cannot
        // tell that the Mac had seen the phone's.
        XCTAssertEqual(try phoneNames(), ["page (iPhone copy).md", "page.md"])
        XCTAssertEqual(phone("page.md"), "phone words and 5")
    }

    func testAListThatLagsAfterALostAnswerIsNotAConflict() async throws {
        let sync = try await startWith("one")
        try phoneSaves("page.md", "two")
        await drive.fail("PATCH", .loseAnswer)
        _ = await sync.sync()
        try phoneSaves("page.md", "three")
        await drive.listNextAs("page.md", "one")
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), ["page.md"])
        let remote = await drive.text("page.md")
        XCTAssertEqual(remote, "three")
    }

    func testOfflineEditsGoUpLater() async throws {
        let sync = try await startWith("one")
        await drive.setOffline(true)
        try phoneSaves("page.md", "written on a plane")
        try phoneSaves("new.md", "new on a plane")
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .waiting)
        var waiting = try await sync.waitingPages()
        XCTAssertEqual(waiting, ["new.md", "page.md"])
        await drive.setOffline(false)
        // The app was closed in between.
        let reopened = try open()
        await assertSyncs(reopened)
        waiting = try await reopened.waitingPages()
        XCTAssertEqual(waiting, [])
        let page = await drive.text("page.md"), new = await drive.text("new.md")
        XCTAssertEqual(page, "written on a plane")
        XCTAssertEqual(new, "new on a plane")
    }

    func testALostAnswerToAnUploadIsNotAConflict() async throws {
        let sync = try await startWith("one")
        try phoneSaves("page.md", "two")
        await drive.fail("PATCH", .loseAnswer)
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .waiting)
        try phoneSaves("page.md", "three")
        await assertSyncs(try open())
        XCTAssertEqual(try phoneNames(), ["page.md"])
        let remote = await drive.text("page.md")
        XCTAssertEqual(remote, "three")
    }

    func testALostAnswerToANewPageMakesNoSecondFile() async throws {
        try phoneSaves("page.md", "one")
        await drive.fail("POST /upload", .loseAnswer)
        let outcome = await (try open()).sync()
        XCTAssertEqual(outcome, .waiting)
        try phoneSaves("page.md", "one two")
        await assertSyncs(try open())
        let names = await drive.names(), text = await drive.text("page.md")
        XCTAssertEqual(names, ["page.md"])
        XCTAssertEqual(text, "one two")
    }

    /// Cuts the connection at every request in turn, before it arrives and
    /// after, on the busiest run there is. Whatever happens, no words are lost
    /// and the next run puts things right.
    func testCutOffAnywhereNothingIsLost() async throws {
        for loseAnswer in [false, true] {
            for cut in 0..<40 {
                try await tearDown()
                try await setUp()
                let drive = FakeDrive()
                func open() throws -> DriveSync {
                    try DriveSync(signIn: GoogleSignIn(clientID: "1"), pages: pages, ledger: ledger,
                                  tokens: MemoryTokens(Tokens(refresh: "r", access: "", expires: .distantPast)).store,
                                  send: drive.send)
                }
                try phoneSaves("both.md", "start"); try phoneSaves("up.md", "start"); try phoneSaves("down.md", "start")
                await assertSyncs(try open())
                try phoneSaves("both.md", "phone both"); await drive.macSaves("both.md", "mac both")
                try phoneSaves("up.md", "phone up")
                await drive.macSaves("down.md", "mac down")
                try phoneSaves("new.md", "phone new")
                await drive.cut(after: cut, losingAnswer: loseAnswer)
                let outcome = await (try open()).sync()
                if cut == 39 { XCTAssertEqual(outcome, .upToDate, "cuts no longer reach the end of the run") }
                await drive.stopCutting()
                await assertSyncs(try open())
                await assertSyncs(try open())
                let words: Set = ["phone both", "mac both", "phone up", "mac down", "phone new"]
                XCTAssertEqual(Set(try phoneNames().compactMap(phone)), words, "phone, cut \(cut) \(loseAnswer)")
                var there: Set<String> = []
                for name in await drive.names() { there.insert(await drive.text(name)!) }
                XCTAssertEqual(there, words, "drive, cut \(cut) \(loseAnswer)")
                XCTAssertEqual(try phoneNames().count, 5, "copies, cut \(cut) \(loseAnswer)")
                let filesThere = await drive.names().count
                XCTAssertEqual(filesThere, 5, "Drive copies, cut \(cut) \(loseAnswer)")
            }
        }
    }

    func testOnePageRefusedDoesNotStopTheOthers() async throws {
        try phoneSaves("a.md", "a")
        try phoneSaves("b.md", "b")
        await drive.fail("POST /upload", .status(403, "storageQuotaExceeded"))
        let outcome = await (try open()).sync()
        XCTAssertEqual(outcome, .stuck(["a.md"]))
        let names = await drive.names()
        XCTAssertEqual(names, ["b.md"])
    }

    func testAMissingFolderStopsEverything() async throws {
        let sync = try await startWith("one")
        await drive.trashFolder()
        try phoneSaves("page.md", "two")
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .folderMissing)
        XCTAssertEqual(phone("page.md"), "two")
    }

    func testCallsDuringARunJoinIt() async throws {
        try phoneSaves("page.md", "one")
        let sync = try open()
        await withTaskGroup(of: DriveSync.Outcome.self) { group in
            for _ in 0..<8 { group.addTask { await sync.sync() } }
            for await outcome in group { XCTAssertEqual(outcome, .upToDate) }
        }
        let names = await drive.names()
        XCTAssertEqual(names, ["page.md"])
    }

    // MARK: - Rare turns

    /// The editor keeps an unseen version as a page of its own, holding exactly
    /// the words sync last agreed on. It is not the page itself, renamed.
    func testAPageHoldingTheOldWordsIsNotTakenForTheOneMovedAside() async throws {
        let sync = try await startWith("first")
        try phoneSaves("page other version.md", "first")
        try phoneSaves("page.md", "phone")
        await drive.macSaves("page.md", "mac")
        await assertSyncs(sync)
        XCTAssertEqual(phone("page.md"), "mac")
        XCTAssertEqual(phone("page (iPhone copy).md"), "phone")
        XCTAssertEqual(phone("page other version.md"), "first")
        let there = await drive.text("page.md")
        XCTAssertEqual(there, "mac")
    }

    private func pick(_ ids: String...) -> GoogleSignIn.Grant {
        GoogleSignIn.Grant(code: "code", verifier: "verifier", pickedIDs: ids)
    }

    func testPagesRemovedWithTheirFolderGoToTheNextOne() async throws {
        let sync = try await startWith("one")
        await drive.trashFolder()
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .folderMissing)
        await drive.addFolder("NEXT")
        let used = try await sync.useFolder(from: pick("NEXT"))
        XCTAssertTrue(used)
        await assertSyncs(sync)
        let parent = await drive.parent(of: "page.md"), alone = await sync.pagesOnlyHere()
        XCTAssertEqual(parent, "NEXT")
        XCTAssertEqual(alone, [])
    }

    func testPagesStillInTheOldFolderStayThere() async throws {
        let sync = try await startWith("one")
        await drive.addFolder("NEXT")
        _ = try await sync.useFolder(from: pick("NEXT"))
        try phoneSaves("page.md", "two")
        await assertSyncs(sync)
        let parent = await drive.parent(of: "page.md"), there = await drive.text("page.md")
        XCTAssertEqual(parent, FakeDrive.folder)
        XCTAssertEqual(there, "two")
    }

    func testAPageKeepsItsFormatWhenRenamedOnTheMac() async throws {
        let sync = try await startWith("**bold**")
        await drive.macRenames("page.md", to: "Letter.txt")
        await assertSyncs(sync)
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames(), ["Letter.md"])
        let names = await drive.names()
        XCTAssertEqual(names, ["Letter.txt"])
    }

    func testANewPageOutOfReachBeforeItsAnswerCameBackGoesUpAgain() async throws {
        try phoneSaves("page.md", "one")
        await drive.fail("POST /upload", .loseAnswer)
        _ = await (try open()).sync()
        await drive.forgetPermission("page.md")
        let sync = try open()
        await assertSyncs(sync)
        await drive.clearLog()
        await assertSyncs(sync)
        let log = await drive.log
        XCTAssertFalse(log.contains { $0.hasPrefix("POST /upload") })
    }

    func testANameTakenDuringAMoveDoesNotStopThePage() async throws {
        _ = try await startWith("one")
        await drive.macRenames("page.md", to: "new.md")
        var state = try SyncLedger.load(from: ledger)
        state.pages[0].movingTo = "new.md"
        state.pages[0].driveName = "new.md"
        try state.save(to: ledger)
        try phoneSaves("new.md", "someone else")
        try phoneSaves("page.md", "one two")
        await assertSyncs(try open())
        XCTAssertEqual(phone("new.md"), "someone else")
        XCTAssertEqual(phone("new (2).md"), "one two")
        let there = await drive.files.values.compactMap { $0.revisions.last.map { String(decoding: $0.content, as: UTF8.self) } }
        XCTAssertEqual(Set(there), ["someone else", "one two"])
    }

    func testAPageGoogleFailsOnDoesNotStopTheOthers() async throws {
        try phoneSaves("a.md", "a")
        try phoneSaves("b.md", "b")
        await drive.fail("POST /upload", .status(503, "backendError"))
        let sync = try open()
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .waiting)
        var names = await drive.names()
        XCTAssertEqual(names, ["b.md"])
        await assertSyncs(sync)
        names = await drive.names()
        XCTAssertEqual(names, ["a.md", "b.md"])
    }

    func testAMacSaveIsNotBuriedWhenItsNameIsTakenMeanwhile() async throws {
        let sync = try await startWith("one")
        try phoneSaves("page.md", "phone")
        await drive.before("PATCH /upload") { $0.macSaves("page.md", "mac") }
        // Not listed among the pages, as with one that appears a moment later.
        let link = pages.appending(path: "page (other copy).md")
        let elsewhere = root.appending(path: "elsewhere.md")
        try Data("in the way".utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        await assertSyncs(sync)
        XCTAssertEqual(phone("page (other copy 2).md"), "mac")
        XCTAssertEqual(phone("page (other copy).md"), "in the way")
    }

    func testAMacSaveBetweenTwoOfTheSameWordsIsNotBuried() async throws {
        let sync = try await startWith("one")
        try phoneSaves("page.md", "phone")
        await drive.before("PATCH /upload") {
            $0.macSaves("page.md", "phone")
            $0.macSaves("page.md", "mac")
        }
        await assertSyncs(sync)
        await assertSyncs(sync)
        XCTAssertEqual(Set(try phoneNames().compactMap(phone)), ["phone", "mac"])
        XCTAssertEqual(try phoneNames().count, 2)
    }

    func testThePhonesOwnWordsAreNotBroughtBackAsACopy() async throws {
        let sync = try await startWith("one")
        try phoneSaves("page.md", "phone")
        await drive.before("PATCH /upload") {
            $0.macSaves("page.md", "phone")
            $0.macSaves("page.md", "mac")
            $0.before("GET /drive") { $0.macSaves("page.md", "mac later") }
        }
        await assertSyncs(sync)
        await assertSyncs(sync)
        XCTAssertEqual(try phoneNames().compactMap(phone).sorted(), ["mac", "mac later", "phone"])
    }

    /// The new account's sign-in lands in the middle of a run.
    func testChangingAccountWaitsForTheRun() async throws {
        _ = try await startWith("one")
        var known = try SyncLedger.load(from: ledger)
        known.account = "me"
        try known.save(to: ledger)
        try phoneSaves("page.md", "phone")
        await drive.before("PATCH /upload") { $0.macSaves("page.md", "mac") }
        let box = Box()
        let sync = try DriveSync(
            signIn: GoogleSignIn(clientID: "1"), pages: pages, ledger: ledger, tokens: tokens.store
        ) { [drive, grant = pick()] request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if body.contains("authorization_code") { await drive.changeAccount() }
            if request.url!.path.contains("/revisions/"), request.httpMethod == "GET" {
                await box.start(grant)
                try await Task.sleep(for: .milliseconds(300))
            }
            return try await drive.send(request)
        }
        await box.set(sync)
        await sync.sync()
        try await box.signingIn?.value
        XCTAssertEqual(Set(try phoneNames().compactMap(phone)), ["phone", "mac"])
        let state = try SyncLedger.load(from: ledger)
        XCTAssertEqual(state.account, "someone else")
        XCTAssertEqual(state.pages, [])
    }

    private actor Box {
        private var sync: DriveSync?
        private(set) var signingIn: Task<Void, Error>?
        func set(_ sync: DriveSync) { self.sync = sync }
        func start(_ grant: GoogleSignIn.Grant) {
            signingIn = Task { [sync] in try await sync!.addPages(from: grant) }
        }
    }

    // MARK: - The sign-in

    func testAnExpiredSignInRenewsItself() async throws {
        let sync = try await startWith("one")
        await drive.expireAccess()
        try phoneSaves("page.md", "two")
        await assertSyncs(sync)
    }

    func testAWithdrawnSignInIsReportedAndKeepsThePages() async throws {
        let sync = try await startWith("one")
        await drive.revokeSignIn()
        try phoneSaves("page.md", "two")
        let outcome = await sync.sync()
        XCTAssertEqual(outcome, .signedOut)
        XCTAssertEqual(phone("page.md"), "two")
    }
}
