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

    private let signIn: GoogleSignIn
    private let client: DriveClient
    private let folder: PageFolder
    private let ledgerURL: URL
    private var ledger: SyncLedger
    private var running: Task<Outcome, Never>?
    private var runAgain = false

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
        try await client.signIn(with: grant, redirectURI: signIn.redirectURI)
        for id in grant.pickedIDs {
            guard let file = try await client.file(id), file.mimeType == DriveFile.folderType else { continue }
            try change { $0.folderID = id }
            return true
        }
        return false
    }

    /// Makes a folder in Drive and uses that.
    public func useNewFolder(named name: String) async throws {
        let made = try await client.createFolder(named: name)
        try change { $0.folderID = made.id }
    }

    /// Signs in, and brings over the picked pages on the next sync.
    public func addPages(from grant: GoogleSignIn.Grant) async throws {
        // Noted first: if signing in fails half way, the pick is not lost.
        try change { ledger in
            ledger.picked += grant.pickedIDs.filter { id in
                !ledger.picked.contains(id) && !ledger.pages.contains { $0.fileID == id }
            }
        }
        try await client.signIn(with: grant, redirectURI: signIn.redirectURI)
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

    /// Call it after a save, on opening the app and when a connection returns.
    /// Calls during a run join it, and it then goes round once more.
    @discardableResult
    public func sync() async -> Outcome {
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
    }

    private func run(in folderID: String) async throws -> Outcome {
        let listed = try await client.files(in: folderID)
        var stuck: [String] = []

        for id in ledger.pages.map(\.fileID) {
            let name = page(id)?.localName ?? id
            let done = try await attempt {
                // The list can lag behind the file itself, so it is only
                // trusted when it says that nothing has changed.
                let page = page(id)
                var remote = listed.first { $0.id == id }
                if remote?.md5Checksum != page?.agreed || remote?.name != page?.driveName {
                    remote = try await client.file(id)
                }
                try await reconcile(id, remote: remote, folderID: folderID)
            }
            if !done { stuck.append(name) }
        }
        for id in ledger.picked {
            let done = try await attempt {
                if let file = try await client.file(id), !file.isTrashed { try await bringOver(file, folderID: folderID) }
                try change { $0.picked.removeAll { $0 == id } }
            }
            if !done { stuck.append(id) }
        }
        for file in listed {
            let done = try await attempt { try await bringOver(file, folderID: folderID) }
            if !done { stuck.append(file.name) }
        }
        for name in try folder.names() where !ledger.pages.contains(where: { $0.localName == name }) {
            let done = try await attempt {
                guard let content = try folder.read(name), !content.isEmpty else { return }
                try await create(named: name, holding: content, in: folderID)
            }
            if !done { stuck.append(name) }
        }
        return stuck.isEmpty ? .upToDate : .stuck(stuck)
    }

    /// One page's trouble must not hold up the others. A lost connection or
    /// sign-in is everyone's trouble, and ends the run.
    private func attempt(_ work: () async throws -> Void) async throws -> Bool {
        do {
            try await work()
            return true
        } catch let error where Self.passes(error) || error as? DriveError == .signedOut {
            throw error
        } catch {
            return false
        }
    }

    /// A page in Drive that this device does not have yet.
    private func bringOver(_ file: DriveFile, folderID: String) async throws {
        guard PageFolder.isPage(file.name), file.md5Checksum != nil, page(file.id) == nil else { return }
        let wanted = PageFolder.localName(for: file.name)
        let known = ledger.pages.map(\.localName)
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
        // The page can change on either side while this works. Each round looks
        // again; a page that will not hold still waits for the next run.
        for _ in 0..<4 {
            if remote?.isTrashed == true { remote = nil }
            if let remote {
                guard remote.md5Checksum != nil else { throw DriveError.garbled }
                if page(id)?.upload != nil { try await confirmUpload(id, remote: remote) }
                try followRename(id, to: remote.name)
            }
            guard let page = page(id) else { return }
            let content = try folder.read(page.localName)
            let local = content.map(PageFolder.md5)
            switch SyncStep.next(agreed: page.agreed, local: local, remote: remote?.md5Checksum) {
            case .leave:
                return
            case .forget:
                try change { $0.pages.removeAll { $0.fileID == id } }
                return
            case .settle:
                if page.agreed != local { try change(id) { $0.agreed = local } }
                return
            case .create:
                // A first try that never arrived goes again under its own ID;
                // a file that was removed from Drive needs a new one.
                if page.agreed != nil { try change { $0.pages.removeAll { $0.fileID == id } } }
                try await create(named: page.localName, holding: content!, in: folderID,
                                 as: page.agreed == nil ? id : nil)
                return
            case .download:
                if try await download(remote!, to: page.localName, ifStill: local) { return }
            case .upload:
                try await upload(content!, to: id, expecting: page.agreed!)
            case .keepBoth:
                // The page here moves aside, taking an open document with it,
                // and goes up as a page of its own. Drive's keeps the name.
                let aside = try folder.freeName(for: page.localName, note: "iPhone copy",
                                                taken: ledger.pages.map(\.localName))
                try folder.move(page.localName, to: aside)
            }
            remote = try await client.file(id)
        }
        throw StillChanging()
    }

    private func create(named name: String, holding content: Data, in folderID: String,
                        as existing: String? = nil) async throws {
        let id: String
        if let existing { id = existing } else { id = try await client.newID() }
        let upload = SyncLedger.Upload(md5: PageFolder.md5(content), earlierRevisions: [])
        try change {
            $0.pages.removeAll { $0.fileID == id }
            $0.pages.append(.init(fileID: id, localName: name, driveName: name, upload: upload))
        }
        try await client.create(id, named: name, in: folderID, holding: content)
        guard let made = try await client.file(id) else { throw DriveError.garbled }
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
        // Another device saved in the moment between looking and sending. The
        // upload buried its words in the file's history; bring them back.
        for revision in new where revision.md5Checksum != upload.md5 && revision.md5Checksum != remote.md5Checksum {
            let content = try await client.download(revision: revision.id, of: id)
            let name = try folder.freeName(for: page(id)!.localName, note: "other copy",
                                           taken: ledger.pages.map(\.localName))
            _ = try folder.write(content, to: name, ifStill: nil)
        }
        try change(id) {
            // If Drive holds something else by now, the other device never saw
            // this upload, and both are kept.
            if remote.md5Checksum == upload.md5 { $0.agreed = upload.md5 }
            $0.upload = nil
        }
    }

    /// False when the page here changed in the meantime.
    private func download(_ file: DriveFile, to name: String, ifStill local: String?) async throws -> Bool {
        let content = try await client.download(file.id)
        let md5 = PageFolder.md5(content)
        guard md5 == file.md5Checksum else { return false }
        guard try folder.write(content, to: name, ifStill: local) else { return false }
        try change(file.id) { $0.agreed = md5 }
        return true
    }

    private func followRename(_ id: String, to driveName: String) throws {
        guard let page = page(id), page.driveName != driveName, PageFolder.isPage(driveName) else { return }
        let others = ledger.pages.filter { $0.fileID != id }.map(\.localName)
        let name = try folder.freeName(for: PageFolder.localName(for: driveName), taken: others)
        if try folder.names().contains(page.localName) { try folder.move(page.localName, to: name) }
        try change(id) { $0.localName = name; $0.driveName = driveName }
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
