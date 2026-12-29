import Foundation

/// Keeps the pages on this device and the ones in Google Drive in step.
///
/// The rules it holds to:
/// - Nothing is written over unless its replacement was made from it. If both
///   sides changed, both are kept as separate pages.
/// - Nothing is deleted, on either side.
/// - Every step can be cut off anywhere and picked up by the next run.
public actor DriveSync {
    public enum Outcome: Equatable, Sendable {
        case upToDate
        case signedOut
        case noFolder
        /// The chosen folder was removed, or is out of reach.
        case folderMissing
        /// No connection, or Google is busy. Worth trying again later.
        case waiting
        /// Something that trying again will not fix by itself.
        case failed(String)
        /// These pages could not be synced; the rest were.
        case stuck([String])
    }

    private struct StillChanging: Error {}
    private struct NotAPage: Error {}

    private let signIn: GoogleSignIn
    private let client: DriveClient
    private let folder: PageFolder
    private let ledgerURL: URL
    private var ledger: SyncLedger
    private var running: Task<Outcome, Never>?
    private var runAgain = false
    private var isSigningIn = false

    /// `pages` is the folder the editor saves into. `ledger` is sync's own
    /// notebook, and belongs outside it.
    public init(signIn: GoogleSignIn, pages: URL, ledger: URL, tokens: TokenStore = .keychain(),
                send: @escaping HTTPSend = DriveSync.overTheNetwork) throws {
        self.signIn = signIn
        client = DriveClient(clientID: signIn.clientID, store: tokens, send: send)
        folder = PageFolder(url: pages)
        ledgerURL = ledger
        self.ledger = try SyncLedger.load(from: ledger)
    }

    public static let overTheNetwork: HTTPSend = { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw DriveError.garbled }
        return (data, response)
    }

    /// Ephemeral, so no page and no sign-in is left in a cache on disk.
    private static let session = URLSession(configuration: .ephemeral)

    // MARK: - Setting up

    public nonisolated var isSignedIn: Bool { get throws { try client.isSignedIn() } }

    public var hasFolder: Bool { ledger.folderID != nil }

    /// Signs in, and takes the picked folder as the place for new pages. False
    /// when no folder was picked.
    public func useFolder(from grant: GoogleSignIn.Grant) async throws -> Bool {
        try await signIn(with: grant)
        for id in grant.pickedIDs {
            guard let file = try await client.file(id), file.mimeType == DriveFile.folderType else { continue }
            try use(folder: id)
            return true
        }
        return false
    }

    /// Makes a folder in Drive and uses that.
    public func useNewFolder(named name: String) async throws {
        let made = try await client.createFolder(named: name)
        try use(folder: made.id)
    }

    /// Pages that are still in Drive stay where they are and keep syncing.
    private func use(folder id: String) throws {
        guard id != ledger.folderID else { return }
        try change { ledger in
            ledger.folderID = id
            for index in ledger.pages.indices { ledger.pages[index].folderChanged = true }
        }
    }

    /// Signs in, and brings over the picked pages on the next sync.
    public func addPages(from grant: GoogleSignIn.Grant) async throws {
        try await signIn(with: grant)
        try change { ledger in
            ledger.picked += grant.pickedIDs.filter { id in
                !ledger.picked.contains(id) && !ledger.pages.contains { $0.fileID == id }
            }
        }
    }

    /// With another account the pages here are new to Drive, and go up afresh.
    /// A run under way finishes first: it must not carry one account's files
    /// into another's ledger.
    private func signIn(with grant: GoogleSignIn.Grant) async throws {
        isSigningIn = true
        defer { isSigningIn = false }
        _ = await running?.value
        try await client.signIn(with: grant, redirectURI: signIn.redirectURI)
        let account = try await client.account()
        try change { ledger in
            if let known = ledger.account, known != account { ledger = SyncLedger() }
            ledger.account = account
        }
    }

    /// The pages stay where they are, on both sides.
    public func signOut() async throws { try await client.signOut() }

    // MARK: - Syncing

    /// Pages with words that Drive does not have yet.
    public func waitingPages() throws -> [String] {
        let agreed = Dictionary(ledger.pages.map { ($0.localName, $0.agreed) }, uniquingKeysWith: { $1 })
        return try folder.names().filter { name in
            guard let data = try folder.read(name) else { return false }
            if let known = agreed[name] { return known != PageFolder.md5(data) }
            return !data.isEmpty
        }
    }

    /// Pages that were in Drive and are not any more, or are out of Steep's
    /// reach. They go up again when they are next written in.
    public func pagesOnlyHere() -> [String] {
        ledger.pages.filter { $0.onlyHere == true }.map(\.localName)
    }

    /// Call it after a save, on opening the app and when a connection returns.
    /// Calls during a run join it, and it then goes round once more.
    @discardableResult
    public func sync() async -> Outcome {
        guard !isSigningIn else { return .waiting }
        if let running {
            runAgain = true
            return await running.value
        }
        let task = Task {
            var outcome: Outcome
            repeat {
                runAgain = false
                outcome = await run()
            } while runAgain
            running = nil
            return outcome
        }
        running = task
        return await task.value
    }

    private func run() async -> Outcome {
        do {
            guard let folderID = ledger.folderID else { return try client.isSignedIn() ? .noFolder : .signedOut }
            guard let home = try await client.file(folderID), !home.isTrashed else { return .folderMissing }
            return try await run(in: folderID)
        } catch DriveError.signedOut {
            return .signedOut
        } catch let error where Self.passes(error) {
            return .waiting
        } catch {
            return .failed(String(describing: error))
        }
    }

    /// Trouble with the connection or with Google, not with a page.
    private static func passes(_ error: Error) -> Bool {
        error is URLError || error is CancellationError || error as? DriveError == .busy
            || error as? DriveError == .faulty
    }

    private func run(in folderID: String) async throws -> Outcome {
        let listed = try await client.files(in: folderID)
        let known = Set(ledger.pages.map(\.fileID))
        var report = Report()

        for id in ledger.pages.map(\.fileID) {
            let name = page(id)?.localName ?? id
            let done = try await attempt {
                // The list can lag behind the file itself, so it is only
                // trusted when it says that nothing has changed.
                let page = page(id)
                var remote = listed.first { $0.id == id }
                if page?.upload != nil || remote?.md5Checksum != page?.agreed || remote?.name != page?.driveName {
                    remote = try await client.file(id)
                }
                try await reconcile(id, remote: remote, folderID: folderID)
            }
            report.add(name, done)
        }
        for id in ledger.picked {
            let done = try await attempt {
                let file = try await client.file(id)
                guard let file, !file.isTrashed, PageFolder.localName(for: file) != nil else {
                    try change { $0.picked.removeAll { $0 == id } }
                    throw NotAPage()
                }
                try await bringOver(file, folderID: folderID)
                try change { $0.picked.removeAll { $0 == id } }
            }
            report.add(id, done)
        }
        // The list is from the start of the run. A page dropped since then is not
        // a new one.
        for file in listed where !known.contains(file.id) {
            let done = try await attempt { try await bringOver(file, folderID: folderID) }
            report.add(file.name, done)
        }
        for name in try folder.names() where !takenNames().contains(name) {
            let done = try await attempt {
                guard let content = try folder.read(name), !content.isEmpty else { return }
                try await create(named: name, holding: content, in: folderID)
            }
            report.add(name, done)
        }
        return report.outcome
    }

    private enum Attempt { case done, stuck, later }

    private struct Report {
        private var stuck: [String] = []
        private var isWaiting = false

        mutating func add(_ name: String, _ attempt: Attempt) {
            switch attempt {
            case .done: break
            case .stuck: stuck.append(name)
            case .later: isWaiting = true
            }
        }

        var outcome: Outcome { !stuck.isEmpty ? .stuck(stuck) : isWaiting ? .waiting : .upToDate }
    }

    /// One page's trouble must not hold up the others. A lost connection or
    /// sign-in is everyone's trouble, and ends the run.
    private func attempt(_ work: () async throws -> Void) async throws -> Attempt {
        do {
            try await work()
            return .done
        } catch DriveError.faulty, URLError.timedOut {
            return .later
        } catch let error where Self.passes(error) || error as? DriveError == .signedOut {
            throw error
        } catch {
            return .stuck
        }
    }

    /// A page in Drive that this device does not have yet.
    private func bringOver(_ file: DriveFile, folderID: String) async throws {
        guard let wanted = PageFolder.localName(for: file), page(file.id) == nil else { return }
        let known = takenNames()
        let untracked = try folder.names().filter { !known.contains($0) }
        // A page of the same name that sync has never seen is compared, not
        // assumed to be the same one.
        let name = untracked.contains(wanted) ? wanted : try folder.freeName(for: wanted, taken: known)
        try change {
            $0.pages.append(.init(fileID: file.id, localName: name, driveName: file.name))
        }
        try await reconcile(file.id, remote: file, folderID: folderID)
    }

    private func reconcile(_ id: String, remote listed: DriveFile?, folderID: String) async throws {
        var remote = listed
        try finishMove(id)
        // The page can change on either side while this works. Each round looks
        // again; a page that will not hold still waits for the next run.
        for _ in 0..<4 {
            let isTrashed = remote?.isTrashed == true
            if isTrashed { remote = nil }
            if let remote {
                guard remote.md5Checksum != nil else { throw DriveError.garbled }
                if page(id)?.upload != nil { try await confirmUpload(id, remote: remote) }
                try followRename(id, to: remote)
            }
            try noticeRenameHere(id)
            if remote != nil { try await sendRename(id) }
            guard let page = page(id) else { return }
            let content = try folder.read(page.localName)
            let local = content.map(PageFolder.md5)
            switch SyncStep.next(agreed: page.agreed, local: local, remote: remote?.md5Checksum) {
            case .leave where page.folderChanged == true:
                try await create(named: page.localName, holding: content!, in: folderID, replacing: id)
                return
            case .leave:
                try change(id) { $0.onlyHere = true }
                return
            case .forget:
                try change { $0.pages.removeAll { $0.fileID == id } }
                return
            case .settle:
                try change(id) { $0.agreed = local; $0.onlyHere = nil; $0.folderChanged = nil }
                return
            case .create:
                // A first try that never arrived goes again under its own ID;
                // a file that was removed from Drive needs a new one.
                let neverArrived = page.agreed == nil && !isTrashed
                try await create(named: page.localName, holding: content!, in: folderID,
                                 as: neverArrived ? id : nil, replacing: id)
                return
            case .download:
                if try await download(remote!, to: page.localName, ifStill: local) { return }
            case .upload:
                try await upload(content!, to: id, expecting: page.agreed!)
            case .keepBoth:
                // The page here moves aside, taking an open document with it,
                // and goes up as a page of its own. Drive's keeps the name.
                let aside = try folder.freeName(for: page.localName, note: "iPhone copy", taken: takenNames())
                // Nothing is agreed any more. Otherwise a page that happens to
                // hold the old words would be taken for this one, renamed.
                try change(id) { $0.agreed = nil }
                try folder.move(page.localName, to: aside)
            }
            remote = try await client.file(id)
        }
        throw StillChanging()
    }

    private func create(named name: String, holding content: Data, in folderID: String,
                        as existing: String? = nil, replacing old: String? = nil) async throws {
        let id: String
        if let existing { id = existing } else { id = try await client.newID() }
        let upload = SyncLedger.Upload(md5: PageFolder.md5(content), earlierRevisions: [])
        try change {
            $0.pages.removeAll { $0.fileID == id || $0.fileID == old }
            $0.pages.append(.init(fileID: id, localName: name, driveName: name, upload: upload))
        }
        let isNew = try await client.create(id, named: name, in: folderID, holding: content)
        guard let made = try await client.file(id) else {
            guard !isNew else { throw DriveError.garbled }
            // The earlier try got through, and is out of reach since.
            try await create(named: name, holding: content, in: folderID, replacing: id)
            return
        }
        try await confirmUpload(id, remote: made)
    }

    private func upload(_ content: Data, to id: String, expecting agreed: String) async throws {
        // In this order: whatever arrives after the first look is either seen
        // by the second or is a revision the first did not have.
        let earlier = Set(try await client.revisions(of: id).map(\.id))
        guard let current = try await client.file(id), current.md5Checksum == agreed, !current.isTrashed else { return }
        try change(id) { $0.upload = .init(md5: PageFolder.md5(content), earlierRevisions: earlier) }
        try await client.update(current, to: content)
    }

    /// Settles an upload that was sent, whether or not its answer came back.
    private func confirmUpload(_ id: String, remote: DriveFile) async throws {
        guard let upload = page(id)?.upload else { return }
        let new = try await client.revisions(of: id).filter { !upload.earlierRevisions.contains($0.id) }
            .sorted { $0.modifiedTime < $1.modifiedTime }
        // Another device saved in the moment between looking and sending. The
        // upload buried its words in the file's history; bring them back. What
        // came after the upload was made from it, or is still the head.
        // The other device may have saved the same words as well, so it is the
        // last such revision that counts.
        let landed = new.lastIndex { $0.md5Checksum == upload.md5 } ?? 0
        for revision in new[..<landed] where ![remote.md5Checksum, upload.md5].contains(revision.md5Checksum) {
            let content = try await client.download(revision: revision.id, of: id)
            try writeCopy(of: page(id)?.localName ?? remote.name, holding: content)
            try change(id) { $0.upload?.earlierRevisions.insert(revision.id) }
        }
        try change(id) {
            // If Drive holds something else by now, the other device never saw
            // this upload, and both are kept.
            if remote.md5Checksum == upload.md5 { $0.agreed = upload.md5 }
            $0.upload = nil
        }
    }

    /// Another app can take a name between finding it free and writing to it.
    private func writeCopy(of name: String, holding content: Data) throws {
        var tried: [String] = []
        repeat {
            tried.append(try folder.freeName(for: name, note: "other copy", taken: takenNames() + tried))
        } while try !folder.write(content, to: tried.last!, ifStill: nil)
    }

    /// False when the page here changed in the meantime.
    private func download(_ file: DriveFile, to name: String, ifStill local: String?) async throws -> Bool {
        let content = try await client.download(file.id)
        let md5 = PageFolder.md5(content)
        guard md5 == file.md5Checksum else { return false }
        guard try folder.write(content, to: name, ifStill: local) else { return false }
        try change(file.id) { $0.agreed = md5; $0.onlyHere = nil; $0.folderChanged = nil }
        return true
    }

    // MARK: - Names

    /// Names that belong to a page, or are about to.
    private func takenNames(except id: String? = nil) -> [String] {
        ledger.pages.filter { $0.fileID != id }.flatMap { [$0.localName, $0.movingTo].compactMap(\.self) }
    }

    /// The page keeps its extension. An open page takes its format from it, and
    /// one that turned from .md to .txt would lose its bold and italic at the
    /// next save.
    private func followRename(_ id: String, to file: DriveFile) throws {
        guard let page = page(id), page.driveName != file.name, var wanted = PageFolder.localName(for: file) else { return }
        let own = (page.localName as NSString).pathExtension, new = (wanted as NSString).pathExtension
        if own.lowercased() != new.lowercased() { wanted = (wanted as NSString).deletingPathExtension + "." + own }
        let name = try folder.freeName(for: wanted, own: page.localName, taken: takenNames(except: id))
        try change(id) { $0.movingTo = name; $0.driveName = file.name; $0.renamedHere = nil }
        try finishMove(id)
    }

    private func finishMove(_ id: String) throws {
        guard let page = page(id), var name = page.movingTo else { return }
        if name != page.localName, try folder.names().contains(page.localName) {
            // Another page can have taken the name since it was chosen.
            name = try folder.freeName(for: name, own: page.localName, taken: takenNames(except: id))
            try change(id) { $0.movingTo = name }
            try folder.move(page.localName, to: name)
        }
        try change(id) { $0.localName = name; $0.movingTo = nil }
    }

    /// A page that is gone while a new one holds exactly its words was renamed.
    private func noticeRenameHere(_ id: String) throws {
        guard let page = page(id), let agreed = page.agreed, agreed != PageFolder.md5(Data()) else { return }
        let names = try folder.names(), known = ledger.pages.map(\.localName)
        guard !names.contains(page.localName) else { return }
        let match = try names.first { try !known.contains($0) && folder.read($0).map(PageFolder.md5) == agreed }
        if let match { try change(id) { $0.localName = match; $0.renamedHere = true } }
    }

    private func sendRename(_ id: String) async throws {
        guard let page = page(id), page.renamedHere == true else { return }
        try await client.rename(id, to: page.localName)
        try change(id) { $0.driveName = page.localName; $0.renamedHere = nil }
    }

    // MARK: - The ledger

    private func page(_ id: String) -> SyncLedger.Page? { ledger.pages.first { $0.fileID == id } }

    private func change(_ edit: (inout SyncLedger) -> Void) throws {
        var next = ledger
        edit(&next)
        guard next != ledger else { return }
        try next.save(to: ledgerURL)
        ledger = next
    }

    private func change(_ id: String, _ edit: (inout SyncLedger.Page) -> Void) throws {
        try change { ledger in
            guard let index = ledger.pages.firstIndex(where: { $0.fileID == id }) else { return }
            edit(&ledger.pages[index])
        }
    }
}
