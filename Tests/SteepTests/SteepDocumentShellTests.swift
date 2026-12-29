// Tests/SteepTests/SteepDocumentShellTests.swift
import SteepCore
import XCTest
import AppKit
import UniformTypeIdentifiers
@testable import Steep

/// The document as NSDocument drives it: the storage is the truth, saves read
/// it, revert replaces it, and edits reach the change count.
///
/// Every document that can be edited gets a temporary file URL and is closed
/// in tearDown. An edited untitled document would autosave into the owner's
/// real ~/Library/Autosave Information, which the test host shares.
@MainActor
final class SteepDocumentShellTests: XCTestCase {
    private var markdown: UTType { SteepDocument.markdownType }

    private func tempURL(_ ext: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("shell-\(UUID().uuidString).\(ext)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// A markdown document read from a real temp file, so autosave has a home.
    private func openFile(_ contents: String, type: UTType? = nil) throws -> (SteepDocument, URL) {
        let type = type ?? markdown
        let url = tempURL(type == markdown ? "md" : "txt")
        try Data(contents.utf8).write(to: url)
        let doc = try SteepDocument(contentsOf: url, ofType: type.identifier)
        addTeardownBlock { @MainActor in doc.close() }
        return (doc, url)
    }

    /// An editor wired to the document the way the window wires it.
    private func attachEditor(to doc: SteepDocument) -> ZenTextView {
        let tv = ZenTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), textStorage: doc.textStorage)
        tv.delegate = doc
        tv.formattingEnabled = doc.isMarkdown
        tv.setUp(fontSize: 18, lineHeightMultiple: 1.6, text: .black, cursor: .black, selection: .gray)
        doc.editor = tv
        return tv
    }

    /// The production path: the document's own window and hosted editor.
    private func openInWindow(_ contents: String) throws -> (SteepDocument, ZenTextView) {
        let (doc, _) = try openFile(contents)
        doc.makeWindowControllers()
        let window = try XCTUnwrap(doc.windowControllers.first?.window)
        window.contentView?.layoutSubtreeIfNeeded()
        spinRunLoop()
        let editor = try XCTUnwrap(doc.editor, "the hosted editor should register with its document")
        window.makeFirstResponder(editor)
        doc.undoManager?.groupsByEvent = false
        return (doc, editor)
    }

    /// One keyboard event, as AppKit's event loop frames it: an undo group
    /// opened before the action and closed after. NSDocument counts an edit
    /// when a non-empty group closes. Tests have no event loop, so the test
    /// window's undo manager groups explicitly (see `openInWindow`).
    private func asOneEvent(_ doc: SteepDocument, _ action: () -> Void) {
        let undo = doc.undoManager!
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
        spinRunLoop()
    }

    /// A plain keystroke through `keyDown`, the path NSTextView coalesces
    /// typing on (programmatic `insertText` does not coalesce).
    private func typeKey(_ tv: ZenTextView, _ character: String, keyCode: UInt16) {
        tv.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)!)
    }

    // MARK: - Reading and writing

    func testOpenLoadsStorageForMarkdownAndPlainText() throws {
        let (md, _) = try openFile("plain **bold**")
        XCTAssertEqual(md.runs, [StyledRun(text: "plain ", bold: false, italic: false),
                                 StyledRun(text: "bold", bold: true, italic: false)])
        let (txt, _) = try openFile("plain **bold**", type: .plainText)
        XCTAssertEqual(txt.textStorage.string, "plain **bold**")
        XCTAssertEqual(txt.runs.count, 1)
    }

    /// The bytes NSDocument writes come from the storage, encoded exactly as
    /// the old struct's `encodedData` did.
    func testStorageEditReachesTheSavedBytes() throws {
        let (doc, _) = try openFile("say ")
        let bold = try XCTUnwrap(NSFont(name: SteepFont.bold, size: 18))
        doc.textStorage.append(NSAttributedString(string: "it", attributes: [.font: bold]))

        let md = try doc.data(ofType: markdown.identifier)
        XCTAssertEqual(String(data: md, encoding: .utf8), "say **it**")
        XCTAssertEqual(md, try doc.encodedData(for: markdown))
    }

    func testAutosaveInPlaceWritesTheStorage() throws {
        let (doc, url) = try openFile("old")
        let bold = try XCTUnwrap(NSFont(name: SteepFont.bold, size: 18))
        doc.textStorage.append(NSAttributedString(string: " new", attributes: [.font: bold]))

        let saved = expectation(description: "autosave finished")
        doc.save(to: url, ofType: markdown.identifier, for: .autosaveInPlaceOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "old **new**")
    }

    /// ⌘W on an edited file that already has a home asks nothing: with
    /// autosave in place, NSDocument writes the edit and closes. Closed through
    /// the window, the way ⌘W does, and checked on disk.
    func testClosingAnEditedFileWritesTheEditWithoutAsking() throws {
        let (doc, url) = try openFile("draft")
        doc.makeWindowControllers()
        let window = try XCTUnwrap(doc.windowControllers.first?.window)
        window.contentView?.layoutSubtreeIfNeeded()
        spinRunLoop()
        let tv = try XCTUnwrap(doc.editor)
        window.makeFirstResponder(tv)
        doc.undoManager?.groupsByEvent = false
        asOneEvent(doc) { tv.insertText(" two", replacementRange: NSRange(location: 5, length: 0)) }
        XCTAssertTrue(doc.isDocumentEdited)

        window.performClose(nil)
        let deadline = Date().addingTimeInterval(5)
        while doc.windowControllers.isEmpty == false, Date() < deadline { spinRunLoop() }

        XCTAssertTrue(doc.windowControllers.isEmpty, "the window should close without a sheet")
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "draft two")
    }

    /// AppKit reads `preservesVersions` on a background queue after an
    /// in-place save. As a main-actor member it trapped there and crashed the
    /// app on every Save of an edited file. Read the way AppKit reads it,
    /// through Objective-C, off the main thread: before the fix this crashes
    /// the test host.
    func testPreservesVersionsCanBeReadOffTheMainThread() {
        let read = expectation(description: "read off main")
        DispatchQueue.global().async {
            let value = (SteepDocument.self as AnyObject).value(forKey: "preservesVersions") as? Bool
            XCTAssertEqual(value, false, "off under XCTest")
            read.fulfill()
        }
        wait(for: [read], timeout: 5)
    }

    func testRevertReplacesTheStorageAndRestylesTheEditor() throws {
        let (doc, url) = try openFile("*lean* text")
        let tv = attachEditor(to: doc)
        tv.insertText("junk ", replacementRange: NSRange(location: 0, length: 0))

        try doc.revert(toContentsOf: url, ofType: markdown.identifier)

        XCTAssertEqual(doc.runs, [StyledRun(text: "lean", bold: false, italic: true),
                                  StyledRun(text: " text", bold: false, italic: false)])
        XCTAssertEqual(tv.undoManager?.canUndo, false, "undo must not reach into the replaced content")
        let storage = doc.textStorage
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, _, _ in
            XCTAssertEqual((attrs[.font] as? NSFont)?.pointSize, 18, "reverted content must take the editor's size")
            XCTAssertEqual(attrs[.foregroundColor] as? NSColor, .black, "and its colour")
            XCTAssertNotNil(attrs[.paragraphStyle])
        }
    }

    // MARK: - Change count

    /// ⌘B on a selection changes no text, but registers undo through the change
    /// contract, and that is what NSDocument counts.
    func testBoldOnASelectionMarksTheDocumentEdited() throws {
        let (doc, tv) = try openInWindow("hello")
        XCTAssertFalse(doc.isDocumentEdited)

        tv.setSelectedRange(NSRange(location: 0, length: 5))
        asOneEvent(doc) { tv.toggleBold(nil) }

        XCTAssertEqual(doc.runs, [StyledRun(text: "hello", bold: true, italic: false)])
        XCTAssertTrue(doc.isDocumentEdited)
    }

    /// The document's delegate once counted ⌘B as well, so undoing it left the
    /// document edited while it matched its file.
    func testUndoingBoldReturnsTheDocumentToClean() throws {
        let (doc, tv) = try openInWindow("hello")
        tv.setSelectedRange(NSRange(location: 0, length: 5))
        asOneEvent(doc) { tv.toggleBold(nil) }
        XCTAssertTrue(doc.isDocumentEdited)

        doc.undoManager?.undo()
        spinRunLoop()
        XCTAssertEqual(doc.runs, [StyledRun(text: "hello", bold: false, italic: false)])
        XCTAssertFalse(doc.isDocumentEdited)

        doc.undoManager?.redo()
        spinRunLoop()
        XCTAssertTrue(doc.isDocumentEdited, "redo is a change again")
    }

    /// With typing and ⌘B as separate events, as the event loop frames them,
    /// ⌘Z takes back the bold and leaves the typing.
    func testUndoAfterBoldTakesBackTheBoldOnly() throws {
        let (doc, tv) = try openInWindow("")
        asOneEvent(doc) { tv.insertText("hello", replacementRange: NSRange(location: 0, length: 0)) }
        tv.setSelectedRange(NSRange(location: 0, length: 5))
        asOneEvent(doc) { tv.toggleBold(nil) }
        XCTAssertEqual(doc.runs, [StyledRun(text: "hello", bold: true, italic: false)])

        doc.undoManager?.undo()
        XCTAssertEqual(doc.runs, [StyledRun(text: "hello", bold: false, italic: false)],
                       "the first ⌘Z should remove the bold and keep the text")

        doc.undoManager?.undo()
        XCTAssertEqual(doc.textStorage.string, "", "the second ⌘Z removes the typing")
    }

    // MARK: - Opening

    /// Opening a file once left the window itself with the keyboard, so typing
    /// went nowhere until a click: the editor can be made well before it joins
    /// its window.
    func testAnEditorThatJoinsItsWindowLateTakesTheKeyboard() throws {
        let (doc, _) = try openFile("hello")
        let editor = attachEditor(to: doc)
        spinRunLoop()

        let content = NSView(frame: editor.frame)
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        content.addSubview(editor)
        spinRunLoop()
        XCTAssertTrue(window.firstResponder === editor)
    }

    /// But never from something already using it, such as the palette's field.
    func testAnEditorDoesNotTakeTheKeyboardFromAnotherView() throws {
        let (doc, _) = try openFile("hello")
        let editor = attachEditor(to: doc)
        let content = NSView(frame: editor.frame)
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        let other = NSTextView(frame: editor.frame)
        content.addSubview(other)
        window.makeFirstResponder(other)
        content.addSubview(editor)
        spinRunLoop()
        XCTAssertTrue(window.firstResponder === other)
    }

    /// TextKit estimates the height of text it has not laid out. A jump deep
    /// into a long file aimed at the estimate and stopped screens away.
    func testAFarJumpEndsWithTheCaretInView() throws {
        let paragraph = "The quick brown fox jumps over the lazy dog while the kettle warms and the leaves open slowly in the cup, and nobody is in a hurry to pour it."
        let (doc, tv) = try openInWindow((1...200).map { "\($0). \(paragraph)" }.joined(separator: "\n\n"))
        doc.windowControllers.first?.window?.orderFrontRegardless()
        tv.scrollSpeed = 2
        spinRunLoop(0.3)
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count - 400, length: 0))
        spinRunLoop(2.5)

        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        let caret = try XCTUnwrap(tv.currentCursorBarRect())
        let place = (caret.midY - tv.currentScrollTarget) / clip.bounds.height
        XCTAssertTrue((0.15...0.85).contains(place), "caret at \(place) of the viewport")
    }

    /// The same estimates mislead a text size change near the end of a long
    /// file. Nothing here forces layout, since that would hide the problem.
    func testATextSizeChangeDeepInALongFileKeepsTheCaretInPlace() throws {
        let paragraph = "The quick brown fox jumps over the lazy dog while the kettle warms and the leaves open slowly in the cup, and nobody is in a hurry to pour it."
        let (doc, tv) = try openInWindow((1...200).map { "\($0). \(paragraph)" }.joined(separator: "\n\n"))
        let window = try XCTUnwrap(doc.windowControllers.first?.window)
        window.orderFrontRegardless()
        spinRunLoop(0.3)
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count - 400, length: 0))
        // A resize goes to the caret without an animation, which would not
        // finish while the display sleeps.
        window.setContentSize(NSSize(width: window.frame.width, height: window.frame.height + 40))
        spinRunLoop(0.5)

        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        // The page itself, not `currentScrollTarget`: AppKit also moves it to
        // hold the text still when layout revises the estimates.
        func place() throws -> CGFloat {
            (try XCTUnwrap(tv.currentCursorBarRect()).midY - clip.bounds.origin.y) / clip.bounds.height
        }
        let before = try place()
        XCTAssertTrue((0.15...0.85).contains(before), "starts at \(before)")
        for size: CGFloat in [22, 26, 30] {
            tv.applyFont(size: size, lineHeightMultiple: 1.6)
            spinRunLoop(0.5)
            XCTAssertEqual(try place(), before, accuracy: 0.12, "at size \(size)")
        }
    }

    /// Writing at the end of a document. The page must not run past the text
    /// into blank space, nor go down and come back up.
    func testWritingAtTheEndNeverOvershoots() throws {
        let (doc, tv) = try openInWindow((1...12).map { "opening line \($0)" }.joined(separator: "\n"))
        doc.windowControllers.first?.window?.orderFrontRegardless()
        tv.scrollSpeed = 100
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        spinRunLoop(0.5)

        let clip = try XCTUnwrap(tv.enclosingScrollView?.contentView)
        var tops = [clip.bounds.origin.y]
        clip.postsBoundsChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
        ) { _ in MainActor.assumeIsolated { tops.append(clip.bounds.origin.y) } }
        defer { NotificationCenter.default.removeObserver(observer) }

        func write(_ text: String) throws {
            doc.undoManager?.beginUndoGrouping()
            tv.insertText(text, replacementRange: tv.selectedRange())
            doc.undoManager?.endUndoGrouping()
            spinRunLoop(0.04)
            tops.append(tv.currentScrollTarget)
            let tlm = try XCTUnwrap(tv.textLayoutManager)
            tlm.ensureLayout(for: tlm.documentRange)
            let end = tlm.usageBoundsForTextContainer.maxY + tv.textContainerOrigin.y + tv.textContainerInset.height
            XCTAssertLessThanOrEqual(tops.max()! + clip.bounds.height, end + 1, "past the end after \(text.debugDescription)")
        }
        try write("\n")
        for _ in 1...60 { try write("the kettle warms ") }
        for _ in 1...8 { try write("\n"); try write("a short line") }

        XCTAssertGreaterThan(tops.last! - tops[0], 100, "the page should have followed the writing")
        for (y, next) in zip(tops, tops.dropFirst()) {
            XCTAssertGreaterThanOrEqual(next, y - 1, "the page went back up: \(y) then \(next)")
        }
    }

    // MARK: - Undo and the current look

    /// Undo brings text back as it looked when it was deleted. After a theme
    /// change that is the old ink, all but invisible on the new page.
    func testUndoneTextWearsTheCurrentThemeAndSize() throws {
        let (doc, tv) = try openInWindow("keep *lost* words")
        tv.applyColors(text: Theme.jasmine.textColor, cursor: .black, selection: .gray)
        tv.setSelectedRange(NSRange(location: 5, length: 5))
        asOneEvent(doc) { tv.delete(nil) }
        XCTAssertEqual(doc.textStorage.string, "keep words")

        tv.applyColors(text: Theme.oolong.textColor, cursor: .white, selection: .gray)
        tv.applyFont(size: 24, lineHeightMultiple: 1.4)
        doc.undoManager?.undo()
        spinRunLoop()

        XCTAssertEqual(doc.runs, [StyledRun(text: "keep ", bold: false, italic: false),
                                  StyledRun(text: "lost", bold: false, italic: true),
                                  StyledRun(text: " words", bold: false, italic: false)])
        assertUniformLook(tv, size: 24, colour: Theme.oolong.textColor)

        // Redo removes it again; what undo brings back next must match too.
        doc.undoManager?.redo()
        tv.applyColors(text: Theme.matcha.textColor, cursor: .white, selection: .gray)
        doc.undoManager?.undo()
        spinRunLoop()
        assertUniformLook(tv, size: 24, colour: Theme.matcha.textColor)
    }

    private func assertUniformLook(_ tv: ZenTextView, size: CGFloat, colour: NSColor,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let storage = tv.textStorage!
        var styles = Set<NSParagraphStyle>()
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
            XCTAssertEqual((attrs[.font] as? NSFont)?.pointSize, size, "\(range)", file: file, line: line)
            XCTAssertEqual(attrs[.foregroundColor] as? NSColor, colour, "\(range)", file: file, line: line)
            if let style = attrs[.paragraphStyle] as? NSParagraphStyle { styles.insert(style) }
        }
        XCTAssertEqual(styles.count, 1, file: file, line: line)
        XCTAssertEqual(tv.typingAttributes[.foregroundColor] as? NSColor, colour, "typing", file: file, line: line)
        XCTAssertEqual((tv.typingAttributes[.font] as? NSFont)?.pointSize, size, "typing", file: file, line: line)
    }

    // MARK: - Reloading keeps the writer's place

    /// Another device can change an open file; NSDocument then reverts to it.
    func testRevertKeepsTheCaret() throws {
        let (doc, tv) = try openInWindow("one two three")
        let url = try XCTUnwrap(doc.fileURL)
        tv.setSelectedRange(NSRange(location: 7, length: 0))
        try Data("one two three, and four".utf8).write(to: url)
        try doc.revert(toContentsOf: url, ofType: markdown.identifier)
        XCTAssertEqual(tv.string, "one two three, and four")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 7, length: 0))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "one two three, and four", "the file is untouched")

        try Data("one".utf8).write(to: url)
        try doc.revert(toContentsOf: url, ofType: markdown.identifier)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 3, length: 0), "a shorter file puts it at the end")

        try Data("\u{1F375}\u{1F375}".utf8).write(to: url)
        try doc.revert(toContentsOf: url, ofType: markdown.identifier)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 0), "never inside a character")
    }

    // MARK: - Delete keybindings (the change contract)

    /// Kill-line edited the storage without `shouldChangeText`/`didChangeText`:
    /// nothing reached undo, so ⌘Z could not bring the text back and NSDocument
    /// never knew. Single-line content, so this pins the contract and not
    /// whether a kill also takes the line's newline.
    func testKillLineIsUndoable() throws {
        let (doc, tv) = try openInWindow("hello world")
        let store = makeTestKeybindingStore(for: self)
        tv.setSelectedRange(NSRange(location: 5, length: 0))

        asOneEvent(doc) { press(.killLine, on: tv, store: store) }
        XCTAssertEqual(doc.textStorage.string, "hello")

        tv.undoManager?.undo()
        spinRunLoop()
        XCTAssertEqual(doc.textStorage.string, "hello world", "⌘Z should bring the killed text back")
        XCTAssertFalse(doc.isDocumentEdited, "undoing the only edit returns the document to clean")
    }

    /// A kill after typing is its own undo step: one ⌘Z restores the killed
    /// text and keeps the typing.
    func testKillAfterTypingIsItsOwnUndoStep() throws {
        let (doc, tv) = try openInWindow("hello world")
        let store = makeTestKeybindingStore(for: self)
        tv.setSelectedRange(NSRange(location: 5, length: 0))

        asOneEvent(doc) { typeKey(tv, "s", keyCode: 1) }
        asOneEvent(doc) { press(.killLine, on: tv, store: store) }
        XCTAssertEqual(doc.textStorage.string, "hellos")

        tv.undoManager?.undo()
        spinRunLoop()
        XCTAssertEqual(doc.textStorage.string, "hellos world", "one ⌘Z undoes the kill, not the typing")
    }

    /// The audit: every delete keybinding edits through the change contract,
    /// so each one can be undone back to a clean document.
    func testEveryDeleteKeybindingIsUndoable() throws {
        for action in KeybindingAction.allCases {
            let (doc, tv) = try openInWindow("hello world")
            let store = makeTestKeybindingStore(for: self)
            tv.setSelectedRange(NSRange(location: 5, length: 0))

            asOneEvent(doc) { press(action, on: tv, store: store) }
            XCTAssertNotEqual(doc.textStorage.string, "hello world", "\(action) deleted nothing")

            tv.undoManager?.undo()
            spinRunLoop()
            XCTAssertEqual(doc.textStorage.string, "hello world", "\(action) is not undoable")
            XCTAssertFalse(doc.isDocumentEdited, "\(action) left the document dirty after undo")
        }
    }

    /// Typing is counted through the undo manager only. Counting it a second
    /// time would leave the document dirty after undoing back to the save.
    func testTypingThenUndoingReturnsTheDocumentToClean() throws {
        let (doc, tv) = try openInWindow("hello")

        asOneEvent(doc) { tv.insertText("!", replacementRange: NSRange(location: 5, length: 0)) }
        XCTAssertTrue(doc.isDocumentEdited)

        tv.undoManager?.undo()
        spinRunLoop()
        XCTAssertEqual(doc.textStorage.string, "hello")
        XCTAssertFalse(doc.isDocumentEdited)
    }

    /// NSTextView folds consecutive typing into one undo action. Typing that
    /// continues after a save would join the action registered before it.
    /// AppKit opens an undo group only when something registers, so no group
    /// opens, NSDocument hears of no edit, and the document stays clean: never
    /// autosaved, and closable without a prompt. Seen in the running app.
    ///
    /// Tested through the coalescing state rather than the change count,
    /// because a test has no event loop to open and close groups by event.
    func testASaveBreaksTypingCoalescing() throws {
        let (doc, tv) = try openInWindow("hello")
        let url = try XCTUnwrap(doc.fileURL)

        tv.setSelectedRange(NSRange(location: 5, length: 0))
        asOneEvent(doc) { typeKey(tv, "a", keyCode: 0) }
        XCTAssertTrue(tv.isCoalescingUndo, "precondition: keyboard typing coalesces")

        let saved = expectation(description: "autosave finished")
        doc.save(to: url, ofType: markdown.identifier, for: .autosaveInPlaceOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)

        XCTAssertFalse(tv.isCoalescingUndo, "the next keystroke after a save must register a new edit")
    }

    /// Paste and drop go through the editor's own `readSelection`. With
    /// grouping by event (as in the app), an edit is only counted if it
    /// registers with the undo manager, so this checks that it does.
    func testPasteRegistersAnUndoableEdit() throws {
        let (doc, tv) = try openInWindow("hello")
        let undo = try XCTUnwrap(doc.undoManager)
        undo.groupsByEvent = true
        XCTAssertFalse(undo.canUndo)

        let board = NSPasteboard(name: NSPasteboard.Name("steep-test-\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        board.clearContents()
        board.setString(", world", forType: .string)
        tv.setSelectedRange(NSRange(location: 5, length: 0))
        XCTAssertTrue(tv.readSelection(from: board))

        XCTAssertEqual(doc.textStorage.string, "hello, world")
        XCTAssertTrue(undo.canUndo, "a paste must register with the undo manager or NSDocument never counts it")
    }

    /// The paste test's twin for kill-line, without an explicit undo group:
    /// an explicit group counts as an edit even when nothing registers, so
    /// only grouping by event shows whether the kill itself registered.
    /// NSDocument counts an edit when the event's group closes, which needs a
    /// real event loop, so the change count itself is not checkable here;
    /// registration is what it counts.
    func testKillLineRegistersWithTheUndoManager() throws {
        let (doc, tv) = try openInWindow("hello world")
        let undo = try XCTUnwrap(doc.undoManager)
        undo.groupsByEvent = true
        XCTAssertFalse(undo.canUndo)
        let store = makeTestKeybindingStore(for: self)
        tv.setSelectedRange(NSRange(location: 5, length: 0))

        press(.killLine, on: tv, store: store)
        spinRunLoop()

        XCTAssertEqual(doc.textStorage.string, "hello")
        XCTAssertTrue(undo.canUndo, "a kill must register with the undo manager or NSDocument never counts it")
    }

    /// Appearance repaints rewrite attributes across the whole storage. They
    /// are not edits: no dirty mark, nothing to undo.
    func testThemeAndFontRepaintsAreNotEdits() throws {
        let (doc, _) = try openFile("hello **bold**")
        let tv = attachEditor(to: doc)

        tv.applyColors(text: .white, cursor: .white, selection: .darkGray)
        tv.applyFont(size: 24, lineHeightMultiple: 1.4)
        spinRunLoop()

        XCTAssertFalse(doc.isDocumentEdited)
        XCTAssertEqual(tv.undoManager?.canUndo, false)
    }

    // MARK: - Shell wiring

    /// The real window: the editor inside the hosting view edits the document's
    /// storage and undoes through the document's undo manager.
    func testWindowEditorSharesTheDocumentStorageAndUndoManager() throws {
        let (doc, editor) = try openInWindow("hello")
        XCTAssertTrue(editor.window === doc.windowControllers.first?.window)
        XCTAssertTrue(editor.textStorage === doc.textStorage)
        XCTAssertNotNil(editor.textLayoutManager, "must stay on TextKit 2")
        XCTAssertTrue(editor.undoManager === doc.undoManager)
    }

    func testFileTypeChangeSwitchesTheEditorFormattingMode() throws {
        let (doc, _) = try openFile("hello")
        let tv = attachEditor(to: doc)
        XCTAssertTrue(tv.formattingEnabled)

        doc.fileType = UTType.plainText.identifier
        XCTAssertFalse(tv.formattingEnabled)
        XCTAssertFalse(tv.isRichText)
    }

    /// Bold and italic are recognised by font name; if a face fails to
    /// resolve, formatting flattens on read and is saved flat.
    func testCrimsonProFacesResolve() {
        for name in [SteepFont.regular, SteepFont.italic, SteepFont.bold, SteepFont.boldItalic] {
            XCTAssertEqual(NSFont(name: name, size: 18)?.fontName, name)
        }
    }
}
