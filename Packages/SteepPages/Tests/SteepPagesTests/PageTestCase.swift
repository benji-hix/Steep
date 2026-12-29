import SteepCore
import UIKit
import XCTest
@testable import SteepPages

/// Every test gets its own throwaway folder.
@MainActor
class PageTestCase: XCTestCase {
    var folder: PageFolder!

    override func setUp() async throws {
        SteepFont.register()
        folder = PageFolder(url: FileManager.default.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)"))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder.url)
    }

    @nonobjc func open(_ contents: Data, named name: String = "page.md") async throws -> Page {
        let url = folder.url.appending(path: name)
        try contents.write(to: url)
        return try await open(url)
    }

    @nonobjc func open(_ contents: String, named name: String = "page.md") async throws -> Page {
        try await open(Data(contents.utf8), named: name)
    }

    @nonobjc func open(_ url: URL) async throws -> Page {
        let page = Page(fileURL: url)
        let opened = await page.openPage()
        XCTAssertTrue(opened)
        addTeardownBlock { @MainActor in _ = await page.closePage() }
        return page
    }

    func type(_ text: String, in page: Page) {
        page.textStorage.append(NSAttributedString(string: text))
    }

    func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }
    func text(_ url: URL) -> String? { bytes(url).map { String(decoding: $0, as: UTF8.self) } }
    var fileNames: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path)) ?? []).sorted()
    }

    var contents: [String: String] {
        Dictionary(uniqueKeysWithValues: fileNames.map { ($0, text(folder.url.appending(path: $0)) ?? "unreadable") })
    }

    /// Waits for something that happens on its own, such as an autosave.
    @nonobjc func eventually(within seconds: Double = 6, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    /// Another program, or sync, writing the file properly.
    @nonobjc func writeFromOutside(_ text: String, to url: URL,
                                      options: NSFileCoordinator.WritingOptions) async {
        await Task.detached {
            var error: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &error) {
                try? Data(text.utf8).write(to: $0, options: .atomic)
            }
            XCTAssertNil(error)
        }.value
    }
}
