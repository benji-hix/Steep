# Steep — Architecture

*Final document of the fable-review-1 engagement: Phase 1 audit (`a204d70`), Phase 2 refactors (R1–R8), Phase 3 markdown documents (P3.1–P3.8). Supersedes `ARCHITECTURE_REVIEW.md` and the Phase 3 plan (both in git history). Written for future development sessions, including AI sessions on weaker models: the conventions in §4 are rules, not suggestions. When this document and the code disagree, fix one of them in the same change.*

---

## 1. Structure

Steep is a macOS writing app with a small iPhone app beside it (below); everything in this document is about the Mac app unless it says otherwise. The Mac app is an AppKit `NSDocument` shell around one substantial AppKit editor view, with SwiftUI views hosted inside it.

**Shared code.** `Packages/SteepCore` is a local Swift package holding what both apps use: the document codec and markdown, `TypewriterScroll`, `ScrollPace`, `EdgeScroll` and `EndlessTextContainer` (both iPhone only), `PasteNormalizer`, `TextStyling`, `EdgeFade`, `SteepFont` with the font files, `Theme`, `ThemeStore`, `PreferencesStore` and `GrainBackground`. Nothing in it knows about windows, menus, documents or editor views. `Platform.swift` is the one file that says whether a colour, font or image is AppKit's or UIKit's; everything else uses `PlatformColor` and `PlatformFont`. What an app calls is `public`, and value types say `Sendable` themselves because the compiler does not infer it across modules. The app links the package; `SteepTests` must not, because it runs inside the app and would get a second copy of every store.

### The iPhone app

`SteepPhone` (`Sources/SteepPhone`, iOS 27.1+, its own scheme and `SteepPhoneTests`) is a second app target with the Mac app's name and bundle id; its module is `SteepPhone`. It is UIKit over `SteepCore`: `AppDelegate` registers the fonts and owns the stores, `SceneDelegate` makes the window, and `PageViewController` puts one `PageTextView` (a `UITextView` on TextKit 2), inside a `PageScrollView`, on `GrainBackground`.

- **Typing never needs a touch.** The page takes the keyboard when it appears and each time the scene becomes active.
- **It corrects, suggests and marks nothing.** Autocorrect, spelling and grammar marks, capitals, smart punctuation, predictions and Writing Tools are off. One system setting still applies, because UIKit has no text trait for it: the "." Shortcut makes two spaces a full stop. A Bluetooth keyboard has its own switch, at Settings ▸ General ▸ Keyboard ▸ Hardware Keyboard.
- **Styling goes through `updateProperties()`**, where UIKit tracks the stores it reads, and `TextStyling.Current`.
- **`PageScrollView` alone decides where the page goes.** The text view sits inside it with its own scrolling off, because half a display of inset inside a `UITextView` makes the page jump while text is selected. `TypewriterScroll` makes the decision, `ScrollPace` gives the glide the Mac's timing, and a display link moves the page frame by frame. A selection dragged to the edge scrolls the page (`EdgeScroll`) and is carried along, because UIKit only does that for a text view that scrolls itself. UIKit's own scroll-to-caret is ignored unless part of the text is selected; Select All stays where it is. The page keeps still under a finger and settles when it lifts. A display of another size settles it at once, except that a selection keeps its place when only the height changes, as when the keyboard comes or goes.
- **When a new version of the file replaces the text, the page settles on the caret at once** (`settleOnNewText`). The old text's place means nothing in the new one.
- **A text view that doesn't scroll needs two things from the page.** `EndlessTextContainer`, or UIKit cuts the text off at the view's height; anything that supplies the page's storage must use it. And `viewportBounds(for:)` narrowed to the display, or every keystroke lays out the whole page (0.4 s in 60,000 words).
- **On a long page every height is TextKit's estimate until it has been measured**, and measuring one place moves the rest. So `textHeight` lays out the whole page, not just its end, or the page stops thousands of points short after a very big paste (TextKit skips what is already measured, so a key still takes 4 to 6 ms in 60,000 words). `PageScrollView` also measures before and after finding the caret, moves with the text when the estimates above it change, looks again on arrival, and sets the container's width itself: the text view passes it on late while the phone turns. Test changes here on a page of 90,000 words or more, turning and unfolding it.
- The column sits inside the safe area, which on a closed iPhone Duo keeps it beside the camera, and ends at the on-screen keyboard when there is one. Half folded like a laptop, the page is the upright half (`reservedRegions(kind: .division)`); folded like a book, the column stays put.
- **Keys.** ⌃K, ⌘+ and ⌘− are ours; the other editing keys are iOS's own. ⌃K asks the delegate first, because `replace(_:withText:)` does not, and is left to iOS while Japanese and the like is being composed.
- The caret is trimmed to the letters in `caretRect(for:)`; the system's fills the line spacing too.

**Pages on the phone** live in `Packages/SteepPages`, built on UIDocument, with tests that need a simulator but not the app. `PageFolder.local` is `Documents/Pages`, flat, holding only pages named by date. `LastPage` reopens the page that was open last, or starts one. `Page` is the phone's `SteepDocument`: it owns the text storage the text view edits, and markdown exists only at read and save time. Its rules, each measured on iOS 27.3 and pinned by a test:

- **Every page is saved within about a second of its first unsaved edit**, timed from the first so steady typing cannot put it off. UIDocument's own autosave waits up to 15 seconds; it still covers leaving the app and retries after a failure.
- **Edits are counted from the storage, never through an undo manager.** Giving the document one as well would count twice. Bold and italic change only attributes, as a theme does, so a face change calls `noteChange()` itself.
- **Saving encodes off the main thread.** `contents(forType:)` takes a `Snapshot`; `writeContents` encodes it. At 50,000 words the encoding takes about 0.2 s in a debug build.
- **A protected file (§1) is refused in `save` and again in `writeContents`**, not by throwing from `contents(forType:)`, so every caller hears back. The first edit asks: Duplicate, Edit Anyway or Cancel.
- **Neither side of a conflict is dropped.** What is in the file is compared by content with the bytes the page last read or wrote, because UIDocument stops reloading a page once it has saved it. A page with nothing unsaved shows the new version. A page with unsaved words keeps them on screen, and its next save first keeps the version it found as "name other version.md"; if that cannot be written, the save fails and both stay as they are. Words typed during a reload stay too. Sync should coordinate with `.forMerging`, which makes the page save first; `.forReplacing` does not. A write that is not coordinated is noticed only at the next save.
- **Bold and italic are read from `WrittenFace`, not the drawn font.** A text storage swaps the font of every character Crimson Pro lacks (emoji, Japanese) as each edit ends, and the replacement forgets the face. `Page` notes the face just before, in `willProcessEditing`. The Mac does not yet (§5).
- **Returning to the app looks at the file again.** In the background UIDocument stops watching it, and on return it calls `revert` from its own queue, or for a page never saved not at all. UIDocument also crashes on a revert of a closed page or during another reload; `revert` refuses both.
- **The page keeps the type it was read as.** Renaming `.md` to `.txt` while it is open does not flatten it. A new version that is not UTF-8 is not shown; the next save keeps it beside the page.
- **Close with `closePage()`.** UIDocument closes even when the last save failed, and never answers a second close; `closePage` stays open holding the words, and answers.
- Open a new page with `openPage()` after creating its file. A page that was only saved, never opened, does not reload.

### Documents (data layer)

`SteepDocument` (an `NSDocument` subclass) is the only document model. It owns an `NSTextStorage`, **the single source of truth**: the window's `ZenTextView` lays out and edits that storage directly. Styled runs and markdown exist only at read and save time. `read(from:ofType:)` decodes through `DocumentCodec` into the storage; `data(ofType:)` snapshots runs with `StyledRun.runs(in:)` and encodes them, nothing more. A user Save or Save As that would flatten formatting into plain text asks first, in `save(to:ofType:for:completionHandler:)`, through `PlainTextConversionGate` (§2). The type is `fileType`; a Save As that changes it switches the editor's formatting mode.

**Reading is UTF-8 only, and byte-exact or protected.** `DocumentCodec.decode` refuses anything that is not UTF-8 (`fileReadInapplicableStringEncoding`, with a reason NSDocument shows under its "could not be opened" line), keeps a BOM and uniform CRLF in `TextFileFormat` so the save writes them back, and reports `isLossless`: whether encoding what it decoded gives back the same bytes. A document read from a lossy file is **protected** (`isProtected`), in two layers:

- **Write refusal, the guarantee.** `writeSafely(to:ofType:for:)`, which every NSDocument write passes through, throws while the document is protected and the destination is its original file (compared by file identity, so a differently cased path counts). Save As or export elsewhere is allowed; a successful Save As ends protection, because the document now refers to a file it wrote.
- **Edit gate, the UX.** The document's `textView(_:shouldChangeTextIn:replacementString:)` refuses the first edit (typing, paste, ⌘B on a selection) and asks: Duplicate, Cancel, or Edit Anyway. Edit Anyway clears protection; the asking keystroke is dropped. Duplicate opens an untitled, unprotected copy holding the runs on screen (`duplicate()` sets them, because re-reading NSDocument's copy can come back different). Revert re-reads, so it restores protection.

The storage holds **faces only** (regular, bold, italic, bold-italic). Size, paragraph style and colour belong to the editor, which restyles the storage when it attaches and after any wholesale replacement.

NSDocument provides — natively, do not hand-roll any of these — untitled documents, save/Save As panels with the format picker, close/quit review sheets, autosave in place, unsaved-state restoration across relaunch, window-per-document, and Open Recent.

**Shell.** AppKit runs the lifecycle directly. `main.swift` sets `AppDelegate` and calls `NSApplicationMain`, which loads `MainMenu.xib` (the menu bar, nothing else). `AppDelegate.applicationWillFinishLaunching` registers the Crimson Pro faces **first** (`SteepFont.register()`, from the package's own resources) — faces are recognised by font name, so a read before registration flattens bold and italic silently — then instantiates `SteepDocumentController`, which becomes `shared` and types untitled documents from the New Files preference. `applicationShouldOpenUntitledFile` is a real delegate method now and a cold launch lands on a blank page. Under XCTest the delegate opens no untitled window and neither saves nor restores window state, because the hosted test bundle launches the real app with the owner's bundle id.

**App icon.** `Resources/AppIcon.icon` is an Icon Composer document: one vector bowl with the tag cut out of it, in the Jasmine and Oolong theme colours. The build setting `ASSETCATALOG_COMPILER_APPICON_NAME` in `project.yml` names it. The bowl also has a white fill for the tinted and clear icon styles; without it the ink bowl all but disappears there.

`DocumentWindowController` builds each document window once: hidden title bar and traffic lights, `fullSizeContentView`, tabs disallowed, cascaded. As the window delegate it also owns fullscreen. It returns `FullscreenPresentation.options` (`[.fullScreen, .autoHideMenuBar, .autoHideDock]`) from `window(_:willUseFullScreenPresentationOptions:)`, so the menu bar and Dock stay out of sight but slide in at the screen edge and menus stay reachable by mouse. It also re-hides the traffic lights in `windowWillEnterFullScreen`, because fullscreen slides the title bar down with the menu bar. Both pin what macOS 27 already did on the owner's settings, measured on `main` before this change: AppKit proposed the same set, and the buttons hidden at creation stayed hidden. They make the behaviour ours rather than a system default that a setting or release could change. The set is fixed, not derived from AppKit's proposal: AppKit raises an exception for an invalid combination, and `FullscreenPresentation.isValid` encodes the documented rules, pinned by `FullscreenPresentationTests`. `.hideMenuBar` was tried and rejected: menus become unreachable by mouse, and in one trial an accessibility press of View ▸ Toggle Full Screen did not leave fullscreen. It hosts `CanvasView` in an `NSHostingView` and owns that window's `CanvasUIState`. `SettingsWindowController` hosts `PreferencesView` at the pane's designed size; Escape and ⌘, close it as well as ⌘W (⌘, brings it forward instead when it is behind a document window).

### Stores (state layer)

Three `@Observable @MainActor final class`es owned by `AppDelegate`, injected into the hosted SwiftUI views via `.environment()`:

| Store | Owns | Persistence |
|---|---|---|
| `PreferencesStore` | font size, line height, column width, scroll speed, overlay settings, new-document type | UserDefaults |
| `ThemeStore` | current/previous `Theme`, the pair ⌘⇧D switches between, manual ~60 fps transition loop, color interpolation | UserDefaults |
| `KeybindingStore` | 6 customizable editor delete actions | UserDefaults (JSON `ShortcutBinding`) |

`CanvasUIState` (palette/overlay visibility) is **per-window**: each `DocumentWindowController` owns one and passes it to its `CanvasView`. The View menu's Command Palette and Shortcut Overlay items are nil-targeted, so the responder chain delivers them to the key window's controller only. Stores never import views and never reference each other directly.

### Views

`CanvasView` (per document window) = `GrainBackground` + centered `ZenTextViewRepresentable` + `CommandPaletteView` (an action palette: New/Open via `NSDocumentController` send-actions) + `ShortcutOverlayView`. `PreferencesView` lives in the Settings window. Window chrome is set once, when `DocumentWindowController` creates the window; nothing re-asserts it.

### Editor

`ZenTextView` (NSTextView subclass, TextKit 2) owns: typewriter scrolling (single scroll authority — `scrollRangeToVisible` routes through `recenter`; TextKit 2 only estimates the height of text it has not laid out, so `correctLanding` checks a long jump or a reload on arrival and scrolls again if the caret missed, and `makeRoom` grows the view before a scroll past its old bottom edge, but never past the end of the text), custom caret (`CursorBarView` + blink + system-indicator suppression, shown only while typing would land in that view), `keyDown` dispatch for the rebindable delete chords, bold/italic in markdown mode (`formattingEnabled`), and paste normalization. `init(frame:textStorage:)` builds its TextKit 2 stack on the document's storage through `NSTextContentStorage.textStorage`.

A fresh editor is configured through one entry point, `setUp(...)`: **font, then colour**, applied to the content already in the storage. `applyFont` once replaced `typingAttributes` wholesale, so colour applied first was dropped and a document opened in the dark theme drew in black. It merges now (font and paragraph style only, everything else kept), and the order is kept so setup never depends on that. `restyleContent()` re-applies the last font and colour after a wholesale replacement, and undo and redo restyle whatever they brought back in an older theme or size. A size or line-height change holds the caret's line at the same height in the window. Pinned by `ZenTextViewSetUpTests`. Pure logic lives in `SteepCore`:

- `TypewriterScroll.target(for:)` — scroll placement/deadzone decision; `needsScroll` — whether the page has to move at all, measured from where it is, not from the last target

Typewriter centring depends on `textContainerInset.height` being **half the current viewport**, which is what puts the first line of an empty document in the middle of the screen. It must be driven by the scroll view's own `frameDidChangeNotification`, never by `NSWindow.didResizeNotification` alone: the window notification arrives before AppKit re-lays-out the scroll view. Measured entering fullscreen — the window already reported 1440 while `contentSize` was still 486, so the inset was computed from the old value and the first line sat at 17% of the screen, inside the top fade.

- `PasteNormalizer` — staged paste/drag normalization
- `TextStyling` — size, line height, colour, bold/italic and dropping formatting, applied to the text storage. The editor keeps the change contract, typing attributes, caret and scrolling
- `MarkdownText` — markdown encode/decode of the text
- `DocumentCodec` — bytes ↔ runs for both types: UTF-8 check, BOM and line endings, the lossless check
- `StyledRun.runs(in:)` — the faithful storage → runs snapshot taken at save time (text verbatim; the app's faces mapped back to flags)

### Google Drive sync (`Packages/SteepDrive`)

For the iPhone app; the Mac app does not use it, and opens the same files through Google's own Drive app. It is a separate Swift package with no third-party code and no knowledge of documents: it keeps one flat folder of pages in step with one Drive folder, as bytes.

- **Permission** is `drive.file`: Steep reaches the files it made and the ones picked in Google's picker, which is part of the sign-in page (`GoogleSignIn`). A page started on the Mac must be picked once. The sign-in is kept in the Keychain (`TokenStore`).
- **What to do with a page** is decided by `SyncStep`, a pure function of three MD5s: here, in Drive, and what both held after the last sync.
- **Both sides changed** means two pages. The phone's moves aside as "(iPhone copy)", taking an open document with it, and Drive's keeps the name.
- **Nothing is deleted**, on either side. A page removed in Drive stays on the phone, is listed by `pagesOnlyHere()`, and goes back up if it is written in again.
- **Drive has no "write only if unchanged".** `DriveSync.upload` looks at the file just before sending, and `confirmUpload` reads the revisions afterwards. Another device's save caught in between is brought back as "(other copy)". Google hands over an old revision only once it is marked `keepForever`.
- **Any step can be cut off.** What is about to be sent goes in the ledger first, and new files get their ID in advance, so a lost answer causes neither a false conflict nor a second file. `testCutOffAnywhereNothingIsLost` cuts the connection at every request in turn.
- **A renamed page keeps its extension on the phone.** The extension decides how a page is read, so a Markdown page that became .txt would show its asterisks the next time it was opened.
- **Choosing another folder moves nothing.** Pages still in Drive keep syncing where they are; new pages, and pages that are gone from Drive, go to the new folder.
- **Every local write is coordinated**, with `.forMerging`. `.forReplacing` does not ask an open document to save first, and its unsaved typing would be lost.

- **In the app**, `DriveConnection` decides when: every 20 seconds while Steep is on screen, and once more, after a save, when it leaves. Settings (⌘,) holds sign-in, the folder and what went wrong, and is the only place sync is ever mentioned. With no `clientID`, sync is off and Settings says so.

Tests run without the app: `swift test --package-path Packages/SteepDrive`. `DriveAndOpenPageTests`, in the iPhone app's tests, runs sync against a page that is open. `FakeDrive` stands in for Google at the level of web requests.

### Data flow for text

Keystroke → `ZenTextView` → the document's `NSTextStorage`. That is the whole path while writing: no per-keystroke extraction, no binding. NSDocument counts edits through the undo manager it shares with the editor (the document is the text view's delegate and answers `undoManager(for:)`), and autosaves in place. Save → `data(ofType:)` → `StyledRun.runs(in:)` → `DocumentCodec.encode` (markdown or plain text, in the file's own format). Open, revert and restoration → `read(from:ofType:)` → `DocumentCodec.decode` → `replaceContent(with:)`, which **must** keep the reset block together (§4.4).

```mermaid
graph TD
    Main[main.swift] --> AD[AppDelegate]
    AD -->|first instance = shared| DC[SteepDocumentController]
    AD --> TH[ThemeStore] & PS[PreferencesStore] & KS[KeybindingStore]
    AD --> SWC[SettingsWindowController] --> Prefs[PreferencesView]
    Nib[MainMenu.xib] -.->|nil-targeted actions| AD & DWC
    DC --> Doc[SteepDocument - NSDocument]
    Doc -->|owns| TS[(NSTextStorage)]
    Doc --> DWC[DocumentWindowController]
    DWC -->|owns| UI[CanvasUIState]
    DWC -->|NSHostingView| Canvas[CanvasView]
    Canvas --> Rep[ZenTextViewRepresentable] --> Zen[ZenTextView - TextKit 2]
    Zen -->|edits| TS
    Zen -.->|delegate, undo manager| Doc
    Zen --> TS2[TypewriterScroll - pure] & PN[PasteNormalizer - pure]
    Doc --> Codec[DocumentCodec - pure] & Gate[PlainTextConversionGate]
    Codec --> MD[MarkdownText - pure]
    TH & PS & KS -->|persist| UD[(UserDefaults)]
    Doc -->|md or txt files| Disk[(Disk)]
```

## 2. The document dialect (normative)

| | `.md` (markdown) | `.txt` (plain) |
|---|---|---|
| ⌘B / ⌘I | Toggle bold/italic | **Silently inert** — no beep, no reaction (owner decision) |
| Paste | Keeps bold/italic, strips everything else | Strips all styling |
| On disk | `**bold**`, `*italic*`, `***both***`; prose `\`-escapes `` \ * _ ` [ < ~ ``, and `&` where it would start an entity (`&amp;`) | Exactly the characters on screen |
| Encoding | UTF-8, BOM kept if present; LF, or CRLF if the file used it | Same |
| `isRichText` | true | false |

Rules that must not regress:
- **The user never sees markdown syntax in a markdown document** — it is a storage format only.
- **Underline does not exist anywhere in the app.** `StyledRun` has no underline field; do not add one (markdown cannot express it).
- New documents default to `.md`; Settings ▸ Documents ▸ New Files switches the default (`steep.prefs.newDocumentType`). `SteepDocumentController.defaultType` reads it from `PreferencesStore`; without the override AppKit would take the first Editor type in Info.plist, which is Plain Text. The save panel's format picker offers exactly Markdown Document and Plain Text (`writableTypes(for:)`), although the Plain Text document type lists three text UTIs for opening.
- Saving formatted content to `.plainText` triggers one warning via `PlainTextConversionGate` (suppression: `PreferencesStore.warnBeforeFlatteningFormatting`, the only code that reads or writes the setting; resettable at Settings ▸ Documents ▸ Flatten Warning). **The gate asks before the save, never inside the write.** `SteepDocument.save(to:ofType:for:completionHandler:)` asks `PlainTextConversionGate.shouldAsk(before:to:runs:preferences:)`, which says yes only for `.saveOperation` and `.saveAsOperation` (an allow-list, so autosaves, Save To and any operation AppKit adds later stay silent) to a non-markdown type with bold or italic and no suppression. The warning is a sheet on the window. The save is held, not aborted: Save Anyway carries on with the URL and type chosen in the save panel, and Cancel ends it with `userCancelled`, which NSDocument treats as quiet. Either way the completion handler runs exactly once; NSDocument queues every later save and autosave behind an unanswered one. NSDocument.h warns that a new activity begun during file access deadlocks; the sheet runs inside the save activity but before `super.save` starts file access, the same place the save panel runs. Do not reinstate the old abort-and-resume shape: throwing discards the destination chosen in the save panel, and the only way back in, re-sending `save:`, targets the document's existing URL and is a no-op outright on a clean document, so "Save Anyway" silently wrote nothing from P3.7 until 2026-07-27.
- After a successful user save to plain text the document drops bold and italic from its storage (`dropFormatting()`), so the window shows what the file holds. Faces are swapped in place, outside the undo manager and the change count, so selection, scroll and undo history survive and the document stays clean. Undo can still bring back text that was bold before the save: an autosave writes it flattened without asking, and the next Save or Save As asks again, as for any formatted content (`testUndoCanBringBoldBackAutosaveStaysQuietSaveAsks`).
- Dialect limits (accepted): only bold/italic round-trip; foreign markdown constructs (links, code spans, `_x_`, needless escapes like `\.`; block syntax is never interpreted) flatten to their visible text on load, and such a file is protected (§1) until the owner chooses. Trailing newlines survive (measured 2026-11-19; the old "dropped on first load" note no longer holds).
- Styled text that touches other styled text, or whose edge is punctuation touching a letter, cannot always be written with plain `*` markers: `**a***b**` runs together. `MarkdownText` writes the plain form wherever it reads back as written. Where it does not, it tries `_` markers on every second run (`**a**_**b**_*c*`), then also writes the plain letter touching a marker as a character reference (`&#97;**(b)**`). Only lines that need it change, so existing files keep their bytes. Every sequence of up to four runs is lossless (`testTouchingEmphasisReadsBackAsWritten`), as is a random mix of faces and text (`testAnyMixOfFacesIsLossless`).

## 3. History

What each phase changed, the bugs fixed since and what was checked live are in `docs/architecture-history.md`. Read it when a rule below looks arbitrary: most of them were a bug first.

## 4. Conventions for new code (rules)

1. **New shared state** = `@Observable @MainActor final class`, UserDefaults injected through `init(defaults:)` for testability, keys namespaced `steep.<area>.<name>`. The app was called Whitespace until December 2026: `SettingsMigration` copies `whitespace.*` from the old `com.benji.Whitespace` domain once, before the stores are created, and leaves the old domain as a backup. No singletons, no Combine, no protocol-for-one-implementation.
2. **New command/shortcut**: add a real menu item — that is the single dispatch point for any chord a menu can express. Never add a disabled placeholder menu item. Never duplicate a menu chord in `keyDown` (dead code; the menu intercepts first). `keyDown` is only for the rebindable `KeybindingStore` chords, and the recorder refuses a chord the menu already answers (`MenuShortcut`). The formatting items stay enabled in plain-text documents, where they do nothing, so the chords stay silent. Menu items live in `MainMenu.xib` with nil-targeted actions: window state is reached through the responder chain (`DocumentWindowController`), app state through `AppDelegate` — never a shared app-wide UI-state object. The menu bar is hand-built, so nothing appears for free: diff it against the previous menu (accessibility dump) when changing it. A ⌃⌘F key equivalent declared in the nib is rewritten by AppKit to the Globe key, so the two full-screen chords are assigned in `applicationDidFinishLaunching`. When adding an app-level shortcut, also update `ShortcutOverlayView.appShortcuts`.
3. **Keyboard handling in SwiftUI overlays**: `.onKeyPress`/`.onMoveCommand`/`.onExitCommand` do NOT fire while an AppKit field editor has focus. Use the `CommandPaletteView` patterns: `.onSubmit` for Return, invisible `Button` + bare `.keyboardShortcut` for arrows, local `NSEvent` monitor (installed `onAppear`, removed `onDisappear`) for Escape.
4. **Wholesale content replacement** goes only through `SteepDocument.replaceContent(with:)`, which keeps the reset block together: `invalidateScrollAnchor()` → `undoManager?.removeAllActions()` → rebuild the storage's faces via `PasteNormalizer.attributedString(runs:baseAttributes:)` → put the caret back where it was → `restyleContent()`. Breaking it up reintroduces stale-anchor scrolling, cross-document undo, or unstyled text.
5. **Document I/O**: serialization lives in `DocumentCodec`/`MarkdownText` (pure, testable), and any change to it comes with a byte-exact round-trip test; `read(from:ofType:)` and `data(ofType:)` stay thin and UI-free. `read` is nonisolated in the SDK but runs on main (`canConcurrentlyReadDocuments` is false), hence `MainActor.assumeIsolated`. Edit counting: NSDocument counts edits registered with the undo manager; ⌘B/⌘I on a selection register too, through `shouldChangeText` with a nil replacement string. Do not also call `updateChangeCount` for an edit that registers undo: it counts twice, and the document stays edited after undoing back to its file. Every save breaks the editor's typing coalescing (`SteepDocument.save(to:ofType:for:completionHandler:)`); without it, typing that continues after a save registers no new undo group and is never counted. Anything destructive at save time asks at the save operation, before `super.save` (see `PlainTextConversionGate` and §2), never with a dialog inside `data(ofType:)` or the write; the held save must call its completion handler exactly once on every path. NSDocument class properties AppKit reads during a save (`preservesVersions`) must be `nonisolated`: AppKit reads some on a background queue after an in-place write, and a main-actor override traps there. A new write path must reach `writeSafely(to:ofType:for:)`, where the protected-file refusal lives; a new edit path must go through `shouldChangeText`, where the edit gate lives.
6. **Editor logic** that is decision-shaped (geometry, classification, normalization, serialization) lives in a pure type with value inputs and unit tests — `TypewriterScroll`, `PasteNormalizer`, `MarkdownText` are the exemplars. It goes in `SteepCore` when the iPhone app needs it too, with its tests in the package. TK2/AppKit calls stay in the view; decisions move out.
7. **Tests**: XCTest; stores with `UserDefaults(suiteName:)` + domain wipe in tearDown; `ZenTextView` behavior via offscreen `NSWindow` hosting (`ZenTextViewUndoTests`); document behaviour through the real window (`makeWindowControllers()`, see `SteepDocumentShellTests`). Typing opens an undo group that only the app's event loop closes, so tests close it before asserting the change count. Any document a test edits gets a temporary file URL and is closed in teardown: an edited untitled document would autosave into the owner's real Autosave Information, which the test host shares. For the same reason `SteepDocument.preservesVersions` is off under XCTest: saving a file in the temporary folder otherwise leaves a `.genstore.noindex` version store in that folder on every run; `keyDown` via constructed `NSEvent.keyEvent` chords; round-trip tests for any serialization. **Offscreen hosting cannot reproduce TK2 stale-layout bugs** — it settles layout synchronously, so anything that depends on the viewport layout pass (caret baseline, recentering) passes with or without the fix. Measured in `ZenTextViewCaretBaselineTests`: reverting the fix, and forcing `invalidateLayout(for:)` before the read, both still passed. Write those tests as characterization and verify the actual behavior on screen. **Never assert on an animated result either** — `animator().setBoundsOrigin` does not commit while the display is asleep, so a suite that checks the scrolled position turns red overnight with numbers identical to a real regression. Assert the decision (`currentScrollTarget`) and let AppKit own applying it.
8. **Adding files**: the pbxproj and `Info.plist` are generated — run `xcodegen generate` after creating a file; declare Info.plist keys (document types, UTIs) in `project.yml`. Never edit either artifact by hand.
9. **Definition of done**: clean build + full suite green (`xcodebuild -project Steep.xcodeproj -scheme Steep -destination 'platform=macOS' test`) and the package's tests (`swift test` in `Packages/SteepCore`) + for UI changes, the behavior observed in the running app. One concern per commit.
10. **Product philosophy**: read `DESIGN.md` before adding any UI. No visible chrome in the writing surface, no color-as-affordance. If a feature's value is "lets the user fiddle with presentation," it is the wrong feature.
11. **Verifying UI on this machine**: synthetic keystrokes are unreliable (keyboard remappers) — prefer AX menu clicks and `key code N` over `keystroke`; read state via accessibility values; screen capture requires the display awake.

## 5. Deliberate debt and open items

**Scroll animation duration — a known limit, deliberately unchanged.** `kineticDuration` floors at 0.68s at every distance, so a one-line move still animates for 0.68s and each keystroke restarts it. Measured: harmless at any realistic rate (lines every 0.35s and 1.4s, continuous prose at 20 insertions/sec all hold the caret near 50%), but at ~50 lines/sec the deficit compounds until the caret leaves the viewport. Lowering the floor would change the tuned feel of every scroll, so it waits on owner judgement.

**Known bug: the Mac drops bold and italic on characters Crimson Pro lacks.** Opening and saving `**日本語**` writes `日本語`, and `**a 😀 b**` becomes `**a** 😀 **b**` (measured through `SteepDocument`, 2026-12-29). The words are never lost. The fix is the phone's: note the face with `WrittenFace` from a storage delegate in `SteepDocument`, and read `typingAttributes` and the selection through it in `ZenTextView`.

**Kept as-is, on purpose:**
- Kill-line takes the newline too, unlike macOS's own ⌃K (owner, 2026-11-21): in prose most lines on screen are soft wraps.
- **Panel ink is now dimmer than body text in Oolong.** `panelInkColor` (`#7D6D6C`, 3.82:1) was chosen to sit *brighter* than the old `textColor` (`#6B5B5E`, 2.93:1) so the shortcuts panel read against the page; its doc comment still says so. Raising text to `#988888` (5.55:1) inverted that relationship. The panel is a transient overlay so it is not urgent, but either the colour or the comment is now wrong — owner call, since it is a taste value.
- Shortcut-overlay right padding is still `geo.size.width / 18` — 50pt at 900 wide, 140pt at 2560. Checked against a real fullscreen capture and it reads correctly, so it was left proportional rather than re-tuned blind.
- Column width tops out at 820pt (`medium` is 680), so fullscreen at 2560 leaves ~900pt of margin per side. Verified centered and correct; whether that reads as generous or lost is an owner call.
- Open Recent is wired (`systemMenu="recentDocuments"` in `MainMenu.xib`; a code-built submenu only fills through a private AppKit call) but cannot be observed on the owner's Mac, where System Settings keeps no recent items. Verified on a scratch bundle id with a recent-documents limit set.
- In fullscreen, the menu bar's top-edge reveal brings down AppKit's empty title-bar strip under it: a faint band with no buttons, gone when the pointer leaves. It was there before the fullscreen change too. It is the system's fullscreen title bar, and removing it would mean fighting AppKit's fullscreen window, so it stays unless the owner finds it distracting.
- First render of loaded content can flash dimmed momentarily; document proxy-icon ghost faintly visible top-left — cosmetic.
- ⌘W on an edited document that already has a file asks nothing: with `autosavesInPlace`, NSDocument writes the edit and closes, as TextEdit and Pages do. Only an untitled document asks. The system setting Desktop & Dock ▸ "Ask to keep changes when closing documents" turns the prompt on for every document app, this one included; it is off on the owner's Mac. Pinned on disk by `testClosingAnEditedFileWritesTheEditWithoutAsking`, which marks the edit through an explicit undo group; the owner confirmed in the installed app 2026-11-22 that typing after a ⌘S reaches disk on ⌘W.
- Re-saving formatted content as `.txt` without suppression warns on every save — matches "warn per destructive save"; revisit if it annoys.
- Full-storage `foregroundColor` repaint ~94×/theme toggle — imperceptible at prose scale; revisit only with profiling evidence.
- `try?`/silent failure on some I/O paths — NSDocument surfaces most errors natively now; remaining gaps acceptable.
- Brute-force insertion-indicator suppression (view-tree walk + class-name matching) — fragile by necessity against TK2's private indicator; re-verify after macOS updates.
- Manual ~60 fps theme-transition Task loop; mid-transition toggle jump (rapid double-toggle only) — documented at `ThemeStore.set`.
- `ShortcutBinding.displayString` renders some keyCodes oddly under keyboard remappers (UCKeyTranslate quirk) — environmental; the data layer is correct.
