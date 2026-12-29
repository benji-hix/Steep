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
/// crosses over in `Snapshot` and `disk`. It is also marked as not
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

    /// Called when the file is renamed or moved while the page is open.
    @MainActor public var onMove: ((URL) -> Void)?

    /// Called when a protected page is changed anyway. Text views ask their
    /// delegate about most edits first, but not all.
    @MainActor public var onProtectedEdit: (() -> Void)?

    /// What is known about the file, shared with the writing thread.
    private struct Disk {
        /// The bytes last read from the file or written to it. Anything else
        /// found there came from outside and has not been shown.
        var bytes: Data?
        var isProtected = false
        /// What the file was read as. A rename changes the name, not what is
        /// in the file, so the page goes on writing what it read: following
        /// the name to `.txt` would drop every bold and italic.
        var type: UTType?
    }

    private let disk = Mutex(Disk())

    @MainActor private var edits = 0
    @MainActor private var format = TextFileFormat()
    @MainActor private var isReplacing = false
    @MainActor private var scheduledSave: Task<Void, Never>?

    public override init(fileURL url: URL) {
        super.init(fileURL: url)
        onMain { $0.textStorage.delegate = $0 }
        NotificationCenter.default.addObserver(
            self, selector: #selector(lookForOutsideChange), name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    /// For UIKit's calls that arrive on the main thread without saying so.
    private func onMain<T: Sendable>(_ body: @MainActor (Page) throws -> T) rethrows -> T {
        nonisolated(unsafe) let page = self
        return try MainActor.assumeIsolated { try body(page) }
    }

    private var contentType: UTType {
        disk.withLock { $0.type } ?? fileType.flatMap { UTType($0) } ?? .plainText
    }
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
    /// saved, and the page is still open holding them: UIDocument would close
    /// anyway. It also never answers a second close, so that is answered here.
    @MainActor @discardableResult public func closePage() async -> Bool {
        // Typing can carry on during a save. Closing starts in the same turn
        // that finds nothing unsaved.
        while hasUnsavedChanges {
            guard await saveNow() else { return false }
        }
        guard !isClosed, !documentState.contains(.closed) else { return true }
        isClosed = true
        return await withCheckedContinuation { done in close { done.resume(returning: $0) } }
    }

    @MainActor private var isClosed = false

    // MARK: - Reading

    public override func load(fromContents contents: Any, ofType typeName: String?) throws {
        guard let data = contents as? Data else { throw CocoaError(.fileReadUnknown) }
        let type = disk.withLock { $0.type } ?? typeName.flatMap { UTType($0) } ?? .plainText
        let decoded: DocumentCodec.Decoded
        do {
            decoded = try DocumentCodec.decode(data, as: type)
        } catch {
            // A failed reload would close the page. It carries on with what it
            // shows instead, and the next save keeps the file it found.
            if disk.withLock({ $0.bytes }) != nil { return }
            throw error
        }
        onMain { page in
            // Words typed while the file was being read stay. The next save
            // finds the other version there and keeps it too.
            guard page.edits == page.editsBeforeReload, data != page.disk.withLock({ $0.bytes }) else { return }
            page.show(decoded, from: data, as: type)
        }
    }

    @MainActor private func show(_ decoded: DocumentCodec.Decoded, from data: Data, as type: UTType) {
        format = decoded.format
        disk.withLock { $0 = Disk(bytes: data, isProtected: !decoded.isLossless, type: type) }
        replaceContent(with: decoded.runs)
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

    public func textStorage(_ textStorage: NSTextStorage,
                            willProcessEditing editedMask: NSTextStorage.EditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {
        WrittenFace.note(in: textStorage, range: editedRange)
    }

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
        edits += 1
        updateChangeCount(.done)
        if isProtected {
            onProtectedEdit?()
        } else {
            scheduleSave()
        }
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

    /// Every write passes through here, so these are the guarantees: a
    /// protected file is never written over, and neither is a version from
    /// outside that the page has not shown. That one gets a page of its own,
    /// and if it cannot, this save fails and both are left as they are.
    ///
    /// Compared by content, not date: UIDocument stops reloading once it has
    /// saved, though the file it saved has changed since (measured on iOS
    /// 27.3), so nothing else can be relied on to have noticed.
    public override func writeContents(_ contents: Any, andAttributes attributes: [AnyHashable: Any]?,
                                       safelyTo url: URL, for saveOperation: UIDocument.SaveOperation) throws {
        guard !refusesWrite(to: url), let snapshot = contents as? Snapshot else {
            throw CocoaError(.fileWriteUnknown)
        }
        let data = snapshot.data
        if let found = try contentsOfFile(at: url), !found.isEmpty,
           found != data, found != disk.withLock({ $0.bytes }) {
            _ = try createFile(beside: url, suffix: "other version", contents: found)
            // Kept now, so trying this save again must not keep it twice.
            disk.withLock { $0.bytes = found }
        }
        try super.writeContents(data, andAttributes: attributes, safelyTo: url, for: saveOperation)
        disk.withLock { $0.bytes = data }
    }

    /// Nil when there is no file. A file that is there but cannot be read
    /// stops the save rather than counting as nothing to lose.
    private func contentsOfFile(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    // MARK: - Protection

    /// The file holds something a save would not write back byte for byte (see
    /// `DocumentCodec`). Until the owner chooses Edit Anyway, edits ask first
    /// and nothing is written over the original.
    @MainActor public var isProtected: Bool { disk.withLock { $0.isProtected } }

    private func refusesWrite(to url: URL) -> Bool {
        disk.withLock { $0.isProtected } && url.standardizedFileURL == fileURL.standardizedFileURL
    }

    @MainActor public func editAnyway() {
        disk.withLock { $0.isProtected = false }
        if hasUnsavedChanges { scheduleSave() }
    }

    /// Puts a protected page back to what its file holds.
    @MainActor public func discardEdits() {
        guard isProtected, hasUnsavedChanges, let data = disk.withLock({ $0.bytes }),
              let decoded = try? DocumentCodec.decode(data, as: contentType) else { return }
        show(decoded, from: data, as: contentType)
        updateChangeCount(.cleared)
        // A version that arrived meanwhile was not shown over the edits.
        lookForOutsideChange()
    }

    /// A new page beside this one holding what is on screen, for editing while
    /// the original stays as it is. Open it to use it.
    @MainActor public func duplicate() throws -> URL {
        try createFile(beside: fileURL, suffix: "copy", contents: snapshot.data)
    }

    /// The extension says what the contents are, which the page's own may not
    /// after a rename.
    private func createFile(beside url: URL, suffix: String, contents: Data) throws -> URL {
        let named = UTType(filenameExtension: url.pathExtension)
        let isNamedMarkdown = named?.conforms(to: DocumentCodec.markdownType) ?? false
        let ext = isNamedMarkdown == isMarkdown ? url.pathExtension : isMarkdown ? "md" : "txt"
        return try PageFolder(url: url.deletingLastPathComponent()).createFile(
            named: url.deletingPathExtension().lastPathComponent, suffix: " \(suffix)",
            extension: ext, contents: contents
        )
    }

    // MARK: - Changes from outside

    @MainActor private var editsBeforeReload = 0
    @MainActor private var isReloading = false
    @MainActor private var looksAgain = false

    /// UIDocument reloads by calling this. A page with unsaved words does not
    /// reload: the writer stays on them, and saving keeps both versions. Nor
    /// does a closed one, or one already reloading: UIDocument answers both
    /// with a crash. The second reload becomes another look at the file.
    ///
    /// On returning to the app UIDocument calls this from its own queue
    /// (measured on iOS 27.3), where the page cannot be read.
    public override func revert(toContentsOf url: URL, completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        guard Thread.isMainThread else {
            nonisolated(unsafe) let page = self
            DispatchQueue.main.async { page.revert(toContentsOf: url, completionHandler: completionHandler) }
            return
        }
        let mayReload = onMain { page in
            guard !page.isReloading else {
                page.looksAgain = true
                return false
            }
            guard !page.isClosed, !page.documentState.contains(.closed), !page.hasUnsavedChanges else { return false }
            page.editsBeforeReload = page.edits
            page.isReloading = true
            return true
        }
        guard mayReload else {
            completionHandler?(false)
            return
        }
        nonisolated(unsafe) let page = self
        super.revert(toContentsOf: url) { success in
            page.onMain { page in
                page.isReloading = false
                // UIDocument takes the page to match its file now. Words typed
                // during the reload are not in it.
                if page.edits != page.editsBeforeReload {
                    page.updateChangeCount(.done)
                    page.scheduleSave()
                }
                if page.looksAgain {
                    page.looksAgain = false
                    page.lookForOutsideChange()
                }
            }
            completionHandler?(success)
        }
    }

    public override func presentedItemDidChange() {
        super.presentedItemDidChange()
        lookForOutsideChange()
    }

    /// Looks for itself as well, because UIDocument misses changes to a file
    /// it has saved, and changes made while the app is in the background to
    /// one it has not. In turn with the page's own saves, so one of those is
    /// never mistaken for someone else's.
    @objc private func lookForOutsideChange() {
        // Nothing to compare with until the page has been read.
        guard disk.withLock({ $0.bytes }) != nil else { return }
        nonisolated(unsafe) let page = self
        performAsynchronousFileAccess {
            var found: Data?
            NSFileCoordinator(filePresenter: page).coordinate(readingItemAt: page.fileURL, error: nil) {
                found = try? Data(contentsOf: $0)
            }
            guard let found, found != page.disk.withLock({ $0.bytes }) else { return }
            DispatchQueue.main.async { page.revert(toContentsOf: page.fileURL) }
        }
    }

    public override func presentedItemDidMove(to newURL: URL) {
        super.presentedItemDidMove(to: newURL)
        nonisolated(unsafe) let page = self
        DispatchQueue.main.async { page.onMain { $0.onMove?(newURL) } }
    }
}
