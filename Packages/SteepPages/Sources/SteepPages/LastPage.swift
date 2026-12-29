import Foundation

/// Which page the app opens on: the one that was open last, or a new one.
@MainActor
public struct LastPage {
    private static let key = "steep.pages.lastOpen"

    private let folder: PageFolder
    private let defaults: UserDefaults

    public init(folder: PageFolder = .local, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
    }

    /// By name, since the app's folder can move between launches.
    public func remember(_ url: URL) {
        defaults.set(url.lastPathComponent, forKey: Self.key)
    }

    /// A page that is gone or can no longer be read is left alone, and a new
    /// one opens instead. `unreadable` names one that is there but would not
    /// open.
    public func open() async throws -> (page: Page, unreadable: String?) {
        var unreadable: String?
        if let name = defaults.string(forKey: Self.key) {
            let url = folder.url.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) {
                let page = Page(fileURL: url)
                if await page.openPage() { return (page, nil) }
                unreadable = url.deletingPathExtension().lastPathComponent
            }
        }
        let page = Page(fileURL: try folder.createPage())
        guard await page.openPage() else { throw CocoaError(.fileReadUnknown) }
        remember(page.fileURL)
        return (page, unreadable)
    }
}
