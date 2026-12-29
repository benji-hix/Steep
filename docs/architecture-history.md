# Steep — architecture history

What changed and why, moved out of `ARCHITECTURE.md` so that file holds only current rules and open items. Entries describe the code as it was on their date. Section numbers (§) refer to `ARCHITECTURE.md`.

## What the engagement changed

| | Change |
|---|---|
| R1 | Undo enabled; undo stack cleared on wholesale content replacement |
| R2 | Dead command-layer code deleted (menu-duplicate `keyDown` branches never ran) |
| R3 | FileStore data-safety trio *(later superseded by NSDocument in P3.3)* |
| R4 | Palette/overlay real menu items; working palette keys; focus returns to editor |
| R5 | Auto-save policy into the store *(superseded by NSDocument autosave in P3.3)* |
| R6 | Scroll math extracted into `TypewriterScroll` with characterization tests |
| R7 | Keybinding Record button wired (NSEvent monitor, conflict surfacing) |
| R8 | Local cleanups; panel ink into `Theme`; first `ARCHITECTURE.md` |
| P3.1–2 | `MarkdownText` encoder/decoder, round-trip tested |
| P3.3 | NSDocument architecture adopted (`feat/nsdocument-markdown` reconciled; FileStore/FileBuffer retired) |
| P3.4 | Documents carry `[StyledRun]`; editor syncs attributed content |
| P3.5 | Per-type editor modes; underline removed app-wide |
| P3.6 | New-file type preference (.md default) |
| P3.7 | Plain-text conversion warning with suppression |
| Shell | `DocumentGroup` replaced by an owned `NSDocument` shell: document-owned text storage, AppKit lifecycle, window controllers, `MainMenu.xib`; dark-launch colour fixed (2026-11-18) |
| Codec | `DocumentCodec`: UTF-8 only (Latin-1 fallback deleted), BOM and CRLF kept, lossy files protected from overwrite; typed entities escaped (2026-11-19) |

## Fixed bugs and live checks

**Fixed 2026-12-29 — findings of the architecture review.** One pull request:

- Undo brought deleted text back in the theme and size it had when deleted, invisible after Jasmine → Oolong. The editor now restyles what is out of date after every undo and redo.
- Scrolling up to reread twice from the same line, then typing, left the page away from the caret: the recenter compared its target with the last one, not with where the page was. `TypewriterScroll.needsScroll` decides now, and a scroll by hand stops one that is still settling.
- ⌘B on a mixed selection gave every character the first one's face, dropping italics (and ⌘I dropped bold). Each run now keeps its other trait.
- ⌘+/⌘− and line height left the caret's line wherever the restyled text put it. The line now holds its place in the window.
- The caret blinked in windows without the keyboard and behind the palette, and trailed the theme fade by up to a blink.
- Paste copied all text gathered so far for each character, so its time grew with the square of the length.
- ⌘B, ⌘I, ⌘+ and ⌘− moved from hard-coded key codes in `keyDown` to a Format menu, so they follow the keyboard layout.
- A shortcut-panel delay above about 18 billion seconds overflowed the timer and crashed. It is limited to 600.

**No longer reproduces — the Settings window exposed no accessibility elements.** Recorded earlier as zero elements over the accessibility API. Re-checked 2026-11-18 on both the old shell and the new `SettingsWindowController`: 36 elements each, every control reachable. Cause of the earlier reading unknown; re-check if assistive tooling reports it again.

**Not a gap — ⌘B is independently undoable.** Recorded earlier as open: ⌘Z after ⌘B seemed to unwind the typing rather than the formatting. That came from a test with no event loop, where the typing and the ⌘B landed in one undo group. Framed as separate events, as the app's event loop frames them, the first ⌘Z removes the bold and keeps the text (`testUndoAfterBoldTakesBackTheBoldOnly`); the owner saw the same in the installed app 2026-11-22. The old test pinning the gap is removed.

**Fixed 2026-11-18 — documents opened in the dark theme drew in black.** `makeNSView` applied colours, then `applyFont` replaced `typingAttributes` wholesale, dropping the foreground colour, and the content was built from those attributes. Fixed in the shell move by the single `setUp` entry point (font → colour); see §1 Editor. ⌘+/⌘− had the same cause: text typed after them lost the colour until the next theme change. Fixed 2026-11-19 by making `applyFont` merge into `typingAttributes`; pinned by the two font-size tests in `ZenTextViewSetUpTests` (an empty document included, where no neighbouring character supplies a colour) and seen on screen in the Debug build. The same replacement reset the typing face to regular, so a size change while ⌘B or ⌘I was armed for new typing dropped the bold or italic; observed by the owner 2026-11-20. `applyFont` now keeps the armed face at the new size; pinned by `testArmedFaceSurvivesAFontSizeChange`.

**Fixed 2026-11-21 — the caret blinked out of place on ⌘+/⌘−.** Reported by the owner 2026-11-20: with the wrong timing, a size change drew the caret at a wrong position for one blink. `applyFont` restyles the storage without an edit or a selection change, so nothing repainted the drawn caret (`cursorView`), and it stayed where the old size put it until the next blink tick, up to 0.53 s. Present since before the colour fix, which left the restyle untouched. `applyFont` now ends with `resetCursorBlink()`, the same immediate-plus-next-runloop repaint typing uses. Pinned by the two `testDrawnCaretFollowsAFontSizeChange` tests, through the internal `displayedCursorFrame`; like the rest of `ZenTextViewCaretBaselineTests` they can't see on-screen timing, only that the repaint is asked for.

**Fixed 2026-11-21 — `dropFormatting()` had the same gap.** After a plain-text save it swaps bold and italic faces in place, which narrows the text, and nothing repainted the caret, so it sat stale for up to one blink. Found by reading the code; `testDrawnCaretFollowsTheDroppedFormatting` measured it (the drawn caret 5 pt right of the text's end) and failed before the fix. It now ends with `resetCursorBlink()`, as `applyFont` does. Measured in a test, and seen on screen by the owner 2026-11-22: the caret moved cleanly to the narrowed line's end.

**Fixed 2026-11-18 — typing after a save was never counted.** Found during the shell move: NSTextView coalesces consecutive typing into one undo action, and AppKit opens an undo group only when something registers, so a keystroke continuing after an autosave joined the action from before it. NSDocument saw no edit, never autosaved again, and would close without asking. Every save now calls `breakUndoCoalescing()`. Pinned by `testASaveBreaksTypingCoalescing`, which checks the coalescing state because tests have no event loop to group by event.

**Fixed 2026-11-21 — kill-line skipped the change contract.** `killLine()` edited the storage with `NSText.replaceCharacters`, skipping `shouldChangeText`/`didChangeText`. On a protected document it changed the text without asking; it registered no undo, so ⌘Z couldn't bring the text back, the document never turned dirty, and closing discarded the kill silently (observed 2026-11-19; the original file stayed byte-identical). It now edits through the contract like the paste path: the gate asks, and the kill is its own undo step. The kill registers with the undo manager (`testKillLineRegistersWithTheUndoManager`), which is what NSDocument counts. The change count itself can't be checked in a test: it moves when an event's undo group closes, which needs a real event loop. Confirmed in the installed app 2026-11-22 instead: after ⌃K and ⌘W, the reopened file no longer had the killed text. The other five delete keybindings use NSTextView's own delete methods and already honoured the contract; `testEveryDeleteKeybindingIsUndoable` and `testEveryDeleteKeybindingAsks` loop over every `KeybindingAction` so a new one is covered too. Kill-line's range is the rest of the line *including* its newline (`lineRange`), so a kill mid-line also joins the next line on. Seen in a saved file 2026-11-21. macOS's own ⌃K stops before the newline. Kept on purpose (owner, 2026-11-21): in prose most lines on screen are soft wraps, not line breaks, so this isn't a code editor's line kill.

**Fixed 2026-11-19 — autosave re-asked after Save Anyway to `.txt`.** The warning ran inside `data(ofType:)`, so every write asked, autosaves included; after Save Anyway the storage still held bold, the next autosave (about 30 s after an edit) raised the warning again, and Cancel there left the edit unsaved. Measured on `main` before the fix. The gate now asks only for a user Save or Save As, before the write, and the storage drops its formatting after a plain-text save. Pinned by `PlainTextConversionGateTests`.

**Fixed 2026-11-19 — Save crashed after an in-place write.** `SteepDocument.preservesVersions` was main-actor isolated; AppKit reads it on a background queue once an in-place save has written the file, so Swift's isolation check trapped and the app crashed on every Save of an edited file, just after the bytes reached disk. Present since the shell move, found while checking the flatten gate live; the suite missed it because nothing read the property off the main thread. Pinned by `testPreservesVersionsCanBeReadOffTheMainThread`, which crashes the test host without the fix.

**Fixed 2026-07-27 — ⌘B/⌘I on a selection never reached the document.** `applyFontVariant` mutated the text storage directly, skipping `shouldChangeText`/`didChangeText`, so the delegate never fired, `currentStyledRuns()` never ran, and the document's runs stayed plain. The bold rendered on screen and existed nowhere else: absent from the save, absent from the flatten warning's formatting check, and the document not even marked dirty. (Since the shell move the storage is the document, so the bold always reaches the save; the change contract still matters for undo grouping and for the dirty mark.) Present since P3.4. It hid because the only coverage pressed ⌘B with *no selection* and then typed — `insertText` fires `didChangeText` for its own reasons, so that path always worked. **Any attribute-only edit must go through the change contract.**

**Fixed 2026-07-26 — typewriter recentering didn't follow sustained typing.** Cause: `caretCenterTargetY` required `textLayoutFragment(for:)`, which TK2 returns as nil at end-of-text — exactly where the caret sits while drafting. No fragment meant no scroll target, so the viewport stayed pinned and the caret walked off the bottom. The decision math was never at fault, and neither was the `currentScrollTarget` cache; both suspects are cleared. The end-of-text fallback now lives in one place, `layoutFragment(atOrBefore:)`, shared by all three caret-geometry paths. Covered by `TypewriterRecenterTests` (reverting the fallback puts the caret at 126% of the viewport).

**Verified live 2026-11-19, fullscreen chrome** — in the Debug build on a 14″ notched display, with the owner's settings: menu bar shown on the desktop and hidden in fullscreen, Dock auto-hiding. `main` already looked the same in fullscreen: AppKit proposed `[.fullScreen, .autoHideMenuBar, .autoHideDock]`, and no traffic lights appeared at rest or at the top edge. So the change makes no visible difference here; it pins that behaviour. With the change: at rest there is no menu bar and there are no traffic lights. At the top edge the menu bar slides in and its menus work; no traffic lights appear. The traffic lights are still hidden after exit. The first line of an empty document sat at 52% of the screen height in fullscreen and 51% of the window after exit. Screenshots in `docs/screenshots/2026-11-19-fullscreen/`.

**Verified live 2026-11-19, after the gate moved before the write** — the P3.7 matrix re-run in the Debug build: the warning arrives as a sheet after the save panel closes; Cancel writes no file and keeps the bold and the `.md`; Save Anyway writes flattened bytes and the window drops its bold; an edit after that autosaves in place about 30 s later with no prompt; a ticked suppression box persists across a relaunch; an unformatted file is never asked. Screenshots in `docs/screenshots/2026-11-19-flatten-gate/`.

**Verified live 2026-07-27** — the P3.7 conversion matrix: warns once, Cancel aborts leaving no file, **Save Anyway writes flattened bytes** (this was broken from P3.7 until that date — see §2), suppression persists and still honours the clicked button, unformatted content is never asked. Only Settings ▸ Documents ▸ Flatten Warning is unconfirmed on screen; its logic is covered by `PreferencesStoreTests`. P3.6's save-sheet default was owner-verified.
