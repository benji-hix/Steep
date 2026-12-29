import Foundation
import Observation
import SteepDrive
import SteepPages
import UIKit

/// The app's side of Google Drive sync: when it runs, and what Settings says
/// about it. What happens to a page is decided in `DriveSync`.
@MainActor
@Observable
final class DriveConnection {
    /// Names the app to Google. Not a secret. Empty until the client exists,
    /// and Settings then says that Google Drive is not set up.
    static let clientID = ""

    /// How often Drive is asked for news while Steep is on screen. The same
    /// look sends what was typed, and retries after a lost connection.
    static let interval = Duration.seconds(20)

    /// Nil until the first look.
    private(set) var outcome: DriveSync.Outcome?
    private(set) var waitingPages: [String] = []
    private(set) var pagesOnlyHere: [String] = []

    let google: GoogleSignIn
    private let sync: DriveSync?
    private var looking: Task<Void, Never>?

    init(google: GoogleSignIn, sync: DriveSync?) {
        self.google = google
        self.sync = sync
    }

    convenience init() {
        let google = GoogleSignIn(clientID: Self.clientID)
        let ledger = URL.applicationSupportDirectory.appending(path: "Drive/ledger.json")
        let sync = Self.clientID.isEmpty ? nil : try? DriveSync(signIn: google, pages: PageFolder.local.url, ledger: ledger)
        self.init(google: google, sync: sync)
    }

    var isSetUp: Bool { sync != nil }

    // MARK: - When it runs

    func start() {
        guard looking == nil, sync != nil else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncNow()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// Stops looking, and uses the moments iOS allows after the app is left to
    /// send the last words. What does not make it goes up next time.
    func finish(afterSaving save: @escaping @MainActor () async -> Void) {
        looking?.cancel()
        looking = nil
        guard sync != nil else { return }
        let app = UIApplication.shared
        var pass = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor () -> Void = {
            app.endBackgroundTask(pass)
            pass = .invalid
        }
        pass = app.beginBackgroundTask { MainActor.assumeIsolated(end) }
        Task {
            await save()
            await syncNow()
            end()
        }
    }

    func syncNow() async {
        guard let sync else { return }
        outcome = await sync.sync()
        waitingPages = (try? await sync.waitingPages()) ?? []
        pagesOnlyHere = await sync.pagesOnlyHere()
    }

    // MARK: - Setting up

    enum Setup: Error { case noFolderPicked }

    func chooseFolder(_ callback: URL, for request: GoogleSignIn.Request) async throws {
        guard let sync else { return }
        let grant = try google.grant(from: callback, for: request)
        guard try await sync.useFolder(from: grant) else { throw Setup.noFolderPicked }
        await syncNow()
    }

    func addPages(_ callback: URL, for request: GoogleSignIn.Request) async throws {
        guard let sync else { return }
        try await sync.addPages(from: google.grant(from: callback, for: request))
        await syncNow()
    }

    func signOut() async throws {
        try await sync?.signOut()
        await syncNow()
    }
}
