import AuthenticationServices
import SteepDrive
import SwiftUI

/// Settings, on ⌘,. For now it holds only where pages are kept.
struct SettingsView: View {
    let drive: DriveConnection
    let close: () -> Void

    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var isBusy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !drive.isSetUp {
                        Text("Google Drive isn’t set up in this build.")
                    } else {
                        switch drive.outcome {
                        case nil, .signedOut, .noFolder:
                            Button("Choose a Folder in Google Drive") { ask(for: .folder) }
                        default:
                            Button("Add Pages from Google Drive") { ask(for: .pages) }
                            Button("Choose Another Folder") { ask(for: .folder) }
                            Button("Sign Out") { run { try await drive.signOut() } }
                        }
                    }
                } header: {
                    Text("Google Drive")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let problem { Text(problem) }
                        if drive.isSetUp { Text(status) }
                    }
                }
                .disabled(isBusy)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { close() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private var status: String {
        let summary = switch drive.outcome {
        case nil: "Checking Google Drive."
        case .upToDate: "Your pages are in Google Drive."
        case .signedOut: "Steep saves every page on this iPhone, and can keep a copy in Google Drive. It sees only the pages it makes and the ones you pick."
        case .noFolder: "Pick the folder your pages should go in."
        case .folderMissing: "Steep can’t find its folder in Google Drive. Your pages are safe on this iPhone. Choose a folder to carry on."
        case .waiting: "Google Drive can’t be reached. Your pages are safe on this iPhone and go up later."
        case .failed: "Something went wrong with Google Drive. Your pages are safe on this iPhone, and Steep keeps trying."
        case .stuck(let names): "These couldn’t be synced: \(names.formatted())."
        }
        let waiting = drive.waitingPages.isEmpty ? nil : "Waiting to go up: \(drive.waitingPages.formatted())."
        let alone = drive.pagesOnlyHere.isEmpty ? nil
            : "Only on this iPhone, because they are gone from Google Drive: \(drive.pagesOnlyHere.formatted())."
        return [summary, waiting, alone].compactMap(\.self).joined(separator: " ")
    }

    private func ask(for pick: GoogleSignIn.Pick) {
        run {
            let request = drive.google.request(picking: pick)
            let callback = try await webAuthenticationSession.authenticate(
                using: request.url, callback: .customScheme(drive.google.callbackScheme),
                preferredBrowserSession: nil, additionalHeaderFields: [:]
            )
            switch pick {
            case .folder: try await drive.chooseFolder(callback, for: request)
            case .pages: try await drive.addPages(callback, for: request)
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        problem = nil
        Task {
            do {
                try await work()
            } catch ASWebAuthenticationSessionError.canceledLogin, GoogleSignIn.Failure.declined {
                // The writer changed their mind.
            } catch DriveConnection.Setup.noFolderPicked {
                problem = "No folder was picked."
            } catch {
                problem = "That didn’t work. Check your connection and try again."
            }
            isBusy = false
        }
    }
}
