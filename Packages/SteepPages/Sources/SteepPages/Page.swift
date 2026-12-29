import SteepCore
import Synchronization
import UIKit
import UniformTypeIdentifiers

/// One page on the phone. As on the Mac, the document owns its text:
/// `textStorage` is the single source of truth, edited directly by the text
/// view, and markdown exists only at read and save time.
///
/// Open an existing file with `openPage()`. A page that was only saved, never
/// opened, does not notice when its file changes outside the app (measured on
/// iOS 27.3), so a new page is a new empty file that is then opened.
///
/// UIKit declares UIDocument nonisolated. It reads, snapshots and reports on
/// the main thread and writes on a background one; what the write needs
/// crosses over in `Snapshot` and `writeGuard`. It is also marked as not
/// Sendable, so its own async methods cannot be called from the main actor;
/// use `openPage`, `saveNow` and `closePage`.
public final class Page: UIDocument, NSTextStorageDelegate {
    /// Longest wait between a keystroke and the start of its save.
    static let saveDelay = Duration.seconds(1)

    @MainActor public let textStorage = NSTextStorage()

    /// The view showing this page. A reload keeps its caret.
    @MainActor public weak var textView: UITextView?

    /// Called after the content is replaced wholesale. It arrives as bare
    /// faces, so the page has to be given its size, spacing and colour again.
    @MainActor public var onReload: (() -> Void)?

    /// Called after each successful save.
    @MainActor public var onSave: (() -> Void)?

    @MainActor private var format = TextFileFormat()
    @MainActor private var isReplacing = false
    @MainActor private var scheduledSave: Task<Void, Never>?

    public override init(fileURL url: URL) {
        super.init(fileURL: url)
        onMain { $0.textStorage.delegate = $0 }
    }

    /// For UIKit's calls that arrive on the main thread without saying so.
    private func onMain<T: Sendable>(_ body: @MainActor (Page) throws -> T) rethrows -> T {
        nonisolated(unsafe) let page = self
        return try MainActor.assumeIsolated { try body(page) }
    }

    private var contentType: UTType { fileType.flatMap { UTType($0) } ?? .plainText }
    public var isMarkdown: Bool { contentType.conforms(to: DocumentCodec.markdownType) }

    /// A TextKit 2 container laying out this page's own storage, for
    /// `UITextView(frame:textContainer:)`. The page keeps the stack alive:
    /// every link from the view back to the storage is weak.
    @MainActor public func makeTextContainer() -> NSTextContainer {
        let content = NSTextContentStorage()
        content.textStorage = textStorage
        let layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        layout.textContainer = container
        contentStorage = content
        return container
    }

    @MainActor private var contentStorage: NSTextContentStorage?

    // MARK: - Opening and closing

    @MainActor public func openPage() async -> Bool {
        await withCheckedContinuation { done in open { done.resume(returning: $0) } }
    }

    /// Saves anything unsaved first. False means the last words could not be
    /// saved, and the page stays open holding them: UIDocument would close
    /// anyway. It also never answers a second close, so that is answered here.
    @MainActor @discardableResult public func closePage() async -> Bool {
        let saved = await saveNow()
        guard saved || isProtected else { return false }
        guard !isClosed else { return saved }
        isClosed = true
        return await withCheckedContinuation { done in close { done.resume(returning: $0) } }
    }

    @MainActor private var isClosed = false

    // MARK: - Reading

    public override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data else { throw CocoaError(.fileReadUnknown) }
        let decoded = try DocumentCodec.decode(data, as: typeName.flatMap { UTType($0) } ?? .plainText)
        onMain { page in
            page.format = decoded.format
            page.isProtected = !decoded.isLossless
            page.replaceContent(with: decoded.runs)
        }
    }

    /// The only way content is replaced wholesale. The undo stack refers to
    /// the old content, and the caret keeps its place as nearly as the new
    /// text allows.
    @MainActor func replaceContent(with runs: [StyledRun]) {
        let caret = textView?.selectedRange.location
        isReplacing = true
        textStorage.setAttributedString(PasteNormalizer.attributedString(runs: runs, baseAttributes: [:]))
        isReplacing = false
        textView?.undoManager?.removeAllActions()
        if let caret {
            let text = textStorage.string as NSString
            // Never inside an emoji or an accented letter.
            let place = caret < text.length ? text.rangeOfComposedCharacterSequence(at: caret).location : text.length
            textView?.selectedRange = NSRange(location: place, length: 0)
        }
        onReload?()
    }

    // MARK: - Counting edits

    /// Counted from the text itself, so typing, paste, dictation and undo all
    /// count however they arrive. Never give this document an undo manager as
    /// well: UIDocument would count each edit twice, and it counts undo
    /// groups, which typing that carries on after a save does not add to.
    public func textStorage(_ textStorage: NSTextStorage,
                            didProcessEditing editedMask: NSTextStorage.EditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        onMain { page in
            if !page.isReplacing { page.noteChange() }
        }
    }

    /// Bold and italic change only attributes, as repainting a theme does, so
    /// whatever changes a face says so here.
    @MainActor public func noteChange() {
        updateChangeCount(.done)
        scheduleSave()
    }

    // MARK: - Saving

    /// UIDocument saves by itself about every 15 seconds and when the app
    /// stops being active. This covers the time between, for a crash or a dead
    /// battery. It is timed from the first unsaved edit, not the last:
    /// steady typing must not put it off.
    @MainActor private func scheduleSave() {
        guard scheduledSave == nil else { return }
        // Holds on to the page until its words are down, even if everything
        // else has let go of it.
        scheduledSave = Task { [self] in
            try? await Task.sleep(for: Self.saveDelay)
            scheduledSave = nil
            _ = await saveNow()
        }
    }

    /// Saves if there is anything to save. False means the words are not on
    /// disk; they stay on the page, and UIDocument keeps trying.
    @MainActor @discardableResult public func saveNow() async -> Bool {
        guard hasUnsavedChanges else { return true }
        return await withCheckedContinuation { done in
            save(to: fileURL, for: .forOverwriting) { done.resume(returning: $0) }
        }
    }

    /// What a save writes, taken on the main thread. Encoding a long page
    /// takes long enough to feel in the typing, so it happens with the write.
    struct Snapshot: Sendable {
        var runs: [StyledRun]
        var type: UTType
        var format: TextFileFormat

        var data: Data { DocumentCodec.encode(runs, as: type, format: format) }
    }

    @MainActor var snapshot: Snapshot {
        Snapshot(runs: StyledRun.runs(in: textStorage), type: contentType, format: format)
    }

    public override func contents(forType typeName: String) throws -> Any {
        onMain { $0.snapshot }
    }

    /// Refused here rather than by throwing from `contents(forType:)`, so the
    /// caller, `close` included, always hears back.
    public override func save(to url: URL, for saveOperation: UIDocument.SaveOperation,
                              completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        guard !refusesWrite(to: url) else {
            completionHandler?(false)
            return
        }
        nonisolated(unsafe) weak let page = self
        super.save(to: url, for: saveOperation) { success in
            if success { page?.onMain { $0.onSave?() } }
            completionHandler?(success)
        }
    }

    /// Every write passes through here, so this is the guarantee.
    public override func writeContents(_ contents: Any, andAttributes attributes: [AnyHashable: Any]?,
                                       safelyTo url: URL, for saveOperation: UIDocument.SaveOperation) throws {
        guard !refusesWrite(to: url), let snapshot = contents as? Snapshot else {
            throw CocoaError(.fileWriteUnknown)
        }
        try super.writeContents(snapshot.data, andAttributes: attributes, safelyTo: url, for: saveOperation)
    }

    // MARK: - Protection

    /// The file holds something a save would not write back byte for byte (see
    /// `DocumentCodec`). Until the owner chooses Edit Anyway, edits ask first
    /// and nothing is written over the original.
    @MainActor public private(set) var isProtected: Bool {
        get { writeGuard.withLock { $0 } }
        set { writeGuard.withLock { $0 = newValue } }
    }

    private let writeGuard = Mutex(false)

    private func refusesWrite(to url: URL) -> Bool {
        writeGuard.withLock { $0 } && url.standardizedFileURL == fileURL.standardizedFileURL
    }

    @MainActor public func editAnyway() { isProtected = false }

    /// A new page beside this one holding what is on screen, for editing while
    /// the original stays as it is. Open it to use it.
    @MainActor public func duplicate() throws -> URL {
        try writeCopy(named: "copy")
    }

    @MainActor private func writeCopy(named suffix: String) throws -> URL {
        let name = fileURL.deletingPathExtension().lastPathComponent
        return try PageFolder(url: fileURL.deletingLastPathComponent())
            .createFile(named: "\(name) \(suffix)", extension: fileURL.pathExtension, contents: snapshot.data)
    }

    // MARK: - Changes from outside

    /// UIDocument reloads when its file changes outside the app. A writer that
    /// says it is replacing the file does not get unsaved edits saved first,
    /// and the reload would then drop them (measured on iOS 27.3), so they
    /// become a page of their own.
    public override func revert(toContentsOf url: URL, completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        let mayReload = onMain { page in
            guard page.hasUnsavedChanges else { return true }
            return (try? page.writeCopy(named: "unsaved")) != nil
        }
        guard mayReload else {
            completionHandler?(false)
            return
        }
        super.revert(toContentsOf: url, completionHandler: completionHandler)
    }
}
