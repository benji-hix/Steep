// Sources/Steep/Editor/ZenTextView.swift
import AppKit
import SteepCore

final class ZenTextView: NSTextView {
    var keybindingStore: KeybindingStore?

    /// Driven by the document's content type: markdown documents support
    /// bold/italic; plain-text documents consume the formatting chords
    /// silently and paste strips all styling.
    var formattingEnabled = true

    /// Multiplier for scroll-animation pace. Higher = faster, lower = slower.
    /// 1.0 is the tuned default; the Settings slider exposes 0.4 ... 2.0.
    var scrollSpeed: Double = 1.0

    // Last committed scroll target; NaN until the first recenter.
    //
    // Internal rather than private so tests can assert the recenter *decision*
    // without depending on the animation that applies it: `animator()` does not
    // commit when Core Animation is not stepping, which is the case whenever the
    // display is asleep. NaN there would mean no target was ever computed —
    // exactly the defect fixed on 2026-07-26.
    private(set) var currentScrollTarget: CGFloat = .nan

    // True while an animated scroll is on its way to `currentScrollTarget`.
    // The count tells a superseded animation's completion from the last one's.
    private var isScrolling = false
    private var scrollCount = 0

    // Between the start and end of a trackpad scroll, coasting included.
    private var isLiveScrolling = false
    private var recentersAfterLiveScroll = false

    // Document-character offset of the start of the paragraph currently
    // being held centered. nil means "no paragraph anchored — next recenter
    // treats the caret's paragraph as a fresh anchor."
    private var centeredParagraphOffset: Int?

    // Manual cursor blink. AppKit's built-in blink is unreliable when
    // NSTextView is SwiftUI-hosted, so we drive it ourselves.
    private var blinkTimer: Timer?
    private var cursorOn: Bool = true
    private var caretRepaintPending = false
    private static let blinkInterval: TimeInterval = 0.53

    /// Whether typing would land here. The caret shows only while it would:
    /// not in a window behind this one, nor behind the palette's search field.
    /// Tests replace it, because their windows are never key.
    var isTypingTarget: @MainActor (ZenTextView) -> Bool = { view in
        view.window?.isKeyWindow == true && view.window?.firstResponder === view
    }

    // Dedicated subview for our caret. Adding it as an NSView (rather than
    // drawing into NSTextView's draw(_:)) means AppKit handles dirty-rect
    // invalidation when the caret moves — no afterimages — and the caret
    // doesn't compete with TK2's text sublayers.
    private let cursorView: CursorBarView = {
        let v = CursorBarView()
        v.isHidden = true
        v.wantsLayer = true
        return v
    }()

    // MARK: - Init (TextKit 2 stack)

    override convenience init(frame: NSRect) {
        self.init(frame: frame, textStorage: NSTextStorage())
    }

    /// Builds the TextKit 2 stack on a text storage someone else owns — in the
    /// app, the document's. `NSTextContentStorage.textStorage` is settable, so
    /// the document's storage is the one the editor lays out and edits.
    convenience init(frame: NSRect, textStorage: NSTextStorage) {
        let contentStorage = NSTextContentStorage()
        contentStorage.textStorage = textStorage
        let layoutManager  = NSTextLayoutManager()
        let container = NSTextContainer(
            size: NSSize(width: frame.width, height: .greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        layoutManager.textContainer = container
        contentStorage.addTextLayoutManager(layoutManager)
        self.init(frame: frame, textContainer: container)
    }

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    // MARK: - Configuration

    private func configure() {
        allowsUndo                           = true
        isRichText                           = true
        importsGraphics                      = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled  = false
        isAutomaticDashSubstitutionEnabled   = false
        isAutomaticTextReplacementEnabled    = false
        isAutomaticTextCompletionEnabled     = false
        isGrammarCheckingEnabled             = false
        isContinuousSpellCheckingEnabled     = false
        // Suggestions the system draws on the page (DESIGN.md: only the words).
        inlinePredictionType                 = .no
        mathExpressionCompletionType         = .no
        writingToolsBehavior                 = .none
        drawsBackground                      = false
        backgroundColor                      = .clear
        textContainerInset                   = NSSize(width: 0, height: 48)
        isVerticallyResizable                = true
        isHorizontallyResizable              = false
        autoresizingMask                     = [.width]

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSelectionChange(_:)),
            name: NSTextView.didChangeSelectionNotification,
            object: self
        )

        // Undo restores deleted text with the attributes it had when deleted.
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoManagerDidRestore(_:)), name: name, object: nil
            )
        }

        addSubview(cursorView)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        // blinkTimer is invalidated in viewDidMoveToWindow when the window
        // becomes nil — we can't touch a non-Sendable Timer from a
        // nonisolated deinit under Swift 6 strict concurrency.
    }

    // MARK: - Typewriter mode (single scroll authority)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = window else {
            stopCursorBlink()
            return
        }
        // The typewriter inset is half the *viewport*, so it has to track the
        // scroll view's size — not the window's. NSWindow.didResizeNotification
        // arrives before AppKit has re-laid-out the scroll view: measured
        // entering fullscreen, the window already reported 1440 while
        // contentSize was still 486, so the inset was set from the old value and
        // the first line sat at 17% of the screen, inside the top fade, instead
        // of centred. The scroll view's own frame change is the honest signal.
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(viewportDidResize(_:)),
            name: NSWindow.didResizeNotification,
            object: window
        )
        if let scrollView = enclosingScrollView {
            scrollView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(viewportDidResize(_:)),
                name: NSView.frameDidChangeNotification,
                object: scrollView
            )
            for (name, selector) in [
                (NSScrollView.willStartLiveScrollNotification, #selector(liveScrollWillStart(_:))),
                (NSScrollView.didLiveScrollNotification, #selector(liveScrollDidMove(_:))),
                (NSScrollView.didEndLiveScrollNotification, #selector(liveScrollDidEnd(_:))),
            ] {
                NotificationCenter.default.addObserver(self, selector: selector, name: name, object: scrollView)
            }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowKeyStateDidChange(_:)), name: name, object: window
            )
        }
        // TK2 NSTextView renders its caret via an NSTextInsertionIndicator
        // subview, not via drawInsertionPoint. Hide any that are already
        // present so our custom draw can take over.
        hideSystemInsertionIndicators()
        updateCaretFocus()
        DispatchQueue.main.async { [weak self] in
            self?.claimUnusedKeyboard()
            self?.updateTypewriterInsets()
            self?.recenter(animated: false)
        }
    }

    /// Typing works as soon as a window opens. Asked for once the view is in
    /// its window: when a file is opened, that can be later than the run-loop
    /// turn after the view is made.
    private func claimUnusedKeyboard() {
        guard let window, window.firstResponder === window else { return }
        window.makeFirstResponder(self)
    }

    /// New insertion-indicator views can be added at any time. Catch each
    /// one and suppress it so only our custom cursor draws.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        suppressInsertionIndicators(in: subview)
    }

    /// Walk a view tree and hide any `NSTextInsertionIndicator` we find,
    /// including private subclasses. NSTextView frequently nests the
    /// indicator inside an internal container view, so a single-level
    /// `subviews` check misses it; matching by class-name string also
    /// catches `_NSTextInsertionIndicator`-style internal subclasses.
    /// Defense in depth: `displayMode = .hidden`, `isHidden = true`, and
    /// `frame = .zero` so even if NSTextView resets one, the others hold.
    private func suppressInsertionIndicators(in view: NSView) {
        let typeName = String(describing: type(of: view))
        if typeName.contains("InsertionIndicator") {
            if #available(macOS 14, *), let indicator = view as? NSTextInsertionIndicator {
                indicator.displayMode = .hidden
            }
            view.isHidden = true
            view.frame = .zero
            view.alphaValue = 0
            view.layer?.opacity = 0
        }
        for sub in view.subviews {
            suppressInsertionIndicators(in: sub)
        }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        // Last line of defense: re-suppress before every draw cycle so a
        // momentarily un-hidden indicator can't reach the screen.
        hideSystemInsertionIndicators()
    }

    override func mouseDown(with event: NSEvent) {
        // Suppress before super so the indicator can't flash during
        // super's caret-placement work. Also after, in case super un-hid it.
        hideSystemInsertionIndicators()
        super.mouseDown(with: event)
        hideSystemInsertionIndicators()
    }

    private func hideSystemInsertionIndicators() {
        // The indicator may be added as a sibling (in the clip view or
        // scroll view), not as a descendant of self. Walk the entire
        // window's content view to catch it wherever it lives.
        let root: NSView = window?.contentView ?? self
        suppressInsertionIndicators(in: root)
    }

    /// Fires for both the window resize and the scroll view's own frame
    /// change. The window notification is the earlier of the two and carries a
    /// stale viewport size; the scroll view's arrives once layout has settled
    /// and is the one that lands the correct inset. Doing the work twice is
    /// harmless — updateTypewriterInsets ignores sub-point changes.
    @objc private func viewportDidResize(_ note: Notification) {
        // Resize changes the inset and viewport dimensions — re-anchor the
        // paragraph as if it were a fresh selection so the caret lands at a
        // known position rather than wherever the deadzone math drifts to.
        invalidateScrollAnchor()
        updateTypewriterInsets()
        recenter(animated: false)
        // The text moved without an edit; the drawn caret would only follow at
        // the next blink.
        resetCursorBlink()
    }



    private func updateTypewriterInsets() {
        guard let scrollView = enclosingScrollView else { return }
        let half = scrollView.contentSize.height / 2
        guard abs(textContainerInset.height - half) > 1 else { return }
        textContainerInset = NSSize(width: 0, height: half)
    }

    /// Reset the cached scroll target and paragraph anchor. Call after
    /// wholesale text replacement (file open / new doc) so the next
    /// recenter is unconditional.
    func invalidateScrollAnchor() {
        // A scroll still under way is heading for a place in the old layout.
        stopScrolling()
        currentScrollTarget = .nan
        centeredParagraphOffset = nil
    }

    /// AppKit calls this when something asks the scroll view to bring a
    /// range into view (paste, find, programmatic caret moves, IME, …).
    /// We route everything through `recenter` so there is exactly one
    /// authority for viewport position. The default implementation would
    /// instant-scroll and fight our typewriter animation.
    override func scrollRangeToVisible(_ range: NSRange) {
        recenter(animated: true)
    }

    @objc private func handleSelectionChange(_ note: Notification) {
        resetCursorBlink()
        // Defer one runloop turn so layout from the triggering edit has
        // settled before we ask TK2 for the caret rect.
        DispatchQueue.main.async { [weak self] in
            self?.recenter(animated: true)
        }
    }

    /// The single source of truth for viewport position. Computes the
    /// target Y from the caret, then either snaps or animates the clip
    /// view's bounds origin. A target the page is already at, or already on
    /// its way to, is a no-op.
    private func recenter(animated: Bool) {
        // Active selection ranges shouldn't move the viewport — ⌘A,
        // shift-arrow, drag-select would otherwise jump us.
        if selectedRange().length > 0 { return }
        guard let target = caretCenterTargetY() else { return }

        scroll(to: target, animated: animated, correctionsLeft: 3)
    }

    private func scroll(to wanted: CGFloat, animated: Bool, correctionsLeft: Int) {
        guard let scrollView = enclosingScrollView else { return }
        let target = makeRoom(for: wanted)
        let caret = selectedRange()
        let intended = caretMidY().map { $0 - target }

        if !animated {
            snap(to: target)
            let thisScroll = scrollCount
            DispatchQueue.main.async { [weak self] in
                // A newer scroll, such as the second of a pair of resizes, has
                // its own place for the caret.
                guard let self, self.scrollCount == thisScroll else { return }
                self.correctLanding(of: caret, intended: intended, animated: false, left: correctionsLeft)
            }
            return
        }

        let currentY = scrollView.contentView.bounds.origin.y
        let needed = TypewriterScroll.needsScroll(
            to: target, viewportY: currentY, inFlightTarget: isScrolling ? currentScrollTarget : nil
        )
        currentScrollTarget = target
        guard needed else { return }
        if isLiveScrolling { recentersAfterLiveScroll = true }

        let distance = abs(target - currentY)
        isScrolling = true
        scrollCount += 1
        let thisScroll = scrollCount
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = kineticDuration(forDistance: distance)
            ctx.timingFunction = kineticTiming(forDistance: distance)
            ctx.allowsImplicitAnimation = true
            scrollView.contentView.animator().setBoundsOrigin(
                NSPoint(x: 0, y: target)
            )
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.scrollCount == thisScroll else { return }
                self.isScrolling = false
                self.correctLanding(of: caret, intended: intended, animated: true, left: correctionsLeft)
            }
        })
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// TextKit 2 only estimates the height of text it has not laid out, so a
    /// jump or a reload deep in a long file aims at a guess, and the caret's
    /// line moves once the text around it is real. Look again on arrival. Small
    /// differences are left alone, so ordinary typing never scrolls twice.
    private func correctLanding(of caret: NSRange, intended: CGFloat?, animated: Bool, left: Int) {
        guard left > 0, let intended, !isScrolling, !isLiveScrolling, selectedRange() == caret,
              let clip = enclosingScrollView?.contentView else { return }
        // Whether the viewport has been laid out by now is a race. Unless it
        // has, the caret still measures as the guess and the check passes.
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        // That can move the caret's line without an edit.
        updateCursorView()
        guard let caretY = caretMidY(),
              abs(caretY - clip.bounds.origin.y - intended) > clip.bounds.height * 0.1 else { return }
        // To the place in the window already chosen, not a fresh decision.
        scroll(to: max(0, (caretY - intended).rounded()), animated: animated, correctionsLeft: left - 1)
    }

    /// The view grows to fit its text on the next layout pass, and until then
    /// the clip view stops at the old bottom edge, which after a restyle or a
    /// resize can be screens short of the caret. Grow it now, but only as far
    /// as the text and its inset reach: past that the page would show blank
    /// space and then drop back. Returns the place the page can really go.
    private func makeRoom(for y: CGFloat) -> CGFloat {
        guard let clip = enclosingScrollView?.contentView, let tlm = textLayoutManager,
              y + clip.bounds.height > frame.height else { return y }
        let end = tlm.documentRange.endLocation
        ensureParagraphLayout(containing: end, tlm: tlm)
        guard let lastLine = caretSegmentFrame(at: end, tlm: tlm) else { return y }
        let bottom = max(frame.height, lastLine.maxY + textContainerOrigin.y + textContainerInset.height)
        let reachable = max(0, min(y, bottom - clip.bounds.height))
        let needed = reachable + clip.bounds.height
        if needed > frame.height { setFrameSize(NSSize(width: frame.width, height: needed)) }
        return reachable
    }

    /// Puts the viewport at `y` at once, replacing any scroll still under way.
    private func snap(to y: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let origin = NSPoint(x: 0, y: y)
        scrollCount += 1
        if isScrolling {
            isScrolling = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                clip.animator().setBoundsOrigin(origin)
            }
        }
        currentScrollTarget = y
        clip.setBoundsOrigin(origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    // The reader's hand wins over a scroll that is still settling. Typing wins
    // over the page coasting after the hand has gone.

    @objc private func liveScrollWillStart(_ note: Notification) {
        isLiveScrolling = true
        recentersAfterLiveScroll = false
        stopScrolling()
    }

    /// A mouse wheel without gestures sends only this, with no start or end.
    @objc private func liveScrollDidMove(_ note: Notification) {
        if !isLiveScrolling { stopScrolling() }
    }

    @objc private func liveScrollDidEnd(_ note: Notification) {
        isLiveScrolling = false
        guard recentersAfterLiveScroll else { return }
        recentersAfterLiveScroll = false
        // Coasting may have carried the page off since the keystroke.
        stopScrolling()
        recenter(animated: true)
    }

    private func stopScrolling() {
        guard isScrolling, let clip = enclosingScrollView?.contentView else { return }
        snap(to: clip.bounds.origin.y)
    }

    /// Where the caret's line sits below the top of the viewport, or nil when
    /// it is off screen or the typewriter inset is not in place yet. Mid-scroll
    /// it is measured from where the scroll is going.
    private func caretViewportOffset() -> CGFloat? {
        guard let scrollView = enclosingScrollView,
              abs(textContainerInset.height - scrollView.contentSize.height / 2) <= 1,
              let caretY = caretMidY() else { return nil }
        let top = isScrolling ? currentScrollTarget : scrollView.contentView.bounds.origin.y
        let offset = caretY - top
        return (0...scrollView.contentSize.height).contains(offset) ? offset : nil
    }

    private func caretMidY() -> CGFloat? {
        guard let tlm = textLayoutManager else { return nil }
        let caret = tlm.textSelections.first?.textRanges.first?.location ?? tlm.documentRange.location
        ensureParagraphLayout(containing: caret, tlm: tlm)
        return caretSegmentFrame(at: caret, tlm: tlm).map { $0.midY + textContainerOrigin.y }
    }

    /// Restyling grows or shrinks everything above the caret. Keep the line
    /// being written where the eye left it.
    private func holdCaret(at offset: CGFloat) {
        guard let caretY = caretMidY() else { return }
        scroll(to: max(0, (caretY - offset).rounded()), animated: false, correctionsLeft: 3)
    }

    /// Distance-scaled animation duration, divided by the user's
    /// scroll-speed multiplier (Settings → Editor → Scroll Speed).
    /// Constants below are the post-tuning baseline (formerly experienced
    /// as "0.62x" before the slider was zeroed to that value).
    private func kineticDuration(forDistance distance: CGFloat) -> TimeInterval {
        let scaled = TimeInterval(distance / 680)
        // The 0.68 floor applies at every distance, so a one-line move (~36pt)
        // still animates for 0.68s and each keystroke restarts it from wherever
        // it had reached. Measured in TypewriterRecenterTests: at 50 lines/sec
        // that compounds until the caret leaves the viewport entirely, but at
        // any realistic rate (0.35s and 1.4s per line, and continuous prose at
        // 20 insertions/sec) the caret holds ~50% and nothing drifts. Lowering
        // the floor fixes the synthetic case and changes the tuned feel of every
        // scroll, so it is left alone pending owner judgement — see
        // ARCHITECTURE.md §5.
        let base = min(1.13, max(0.68, scaled))
        return base / max(0.05, scrollSpeed)
    }

    /// Kinetic ease curve. Both curves bias the cubic-bezier's second
    /// control point toward `(0, 1)` so the animation spends a long tail
    /// approaching its final value — a slow, lingering settle.
    private func kineticTiming(forDistance distance: CGFloat) -> CAMediaTimingFunction {
        if distance < 150 {
            // Pronounced ease-in into a long soft tail.
            return CAMediaTimingFunction(controlPoints: 0.5, 0.0, 0.08, 1.0)
        } else {
            // Faster mid-travel, even longer settle.
            return CAMediaTimingFunction(controlPoints: 0.3, 0.5, 0.04, 1.0)
        }
    }

    /// Gather caret/paragraph geometry from TK2 and delegate the scroll
    /// decision to `TypewriterScroll.target(for:)`, which holds the (tested)
    /// placement and deadzone math. Returns nil to mean "don't scroll".
    private func caretCenterTargetY() -> CGFloat? {
        guard let tlm = textLayoutManager,
              let scrollView = enclosingScrollView,
              scrollView.contentSize.height > 0 else { return nil }

        let caret: NSTextLocation
        if let selection = tlm.textSelections.first?.textRanges.first {
            caret = selection.location
        } else {
            caret = tlm.documentRange.location
        }

        // TK2 layout is lazy. Force the caret region current before we
        // ask for geometry — otherwise we read pre-edit rects.
        tlm.ensureLayout(for: NSTextRange(location: caret))

        guard let caretFrame = caretSegmentFrame(at: caret, tlm: tlm),
              let fragment = layoutFragment(atOrBefore: caret, tlm: tlm),
              let elementRange = fragment.textElement?.elementRange else {
            return nil
        }

        let inset          = textContainerOrigin.y
        let visibleHeight  = scrollView.contentSize.height
        let currentY       = scrollView.contentView.bounds.origin.y
        let paragraphMidY  = fragment.layoutFragmentFrame.midY + inset
        let caretMinY      = caretFrame.minY + inset
        let caretMaxY      = caretFrame.maxY + inset
        let paragraphOffset = tlm.offset(
            from: tlm.documentRange.location,
            to: elementRange.location
        )

        let input = TypewriterScroll.Input(
            caretMinY: caretMinY,
            caretMaxY: caretMaxY,
            paragraphMidY: paragraphMidY,
            paragraphOffset: paragraphOffset,
            anchoredParagraphOffset: centeredParagraphOffset,
            viewportY: currentY,
            viewportHeight: visibleHeight
        )
        centeredParagraphOffset = paragraphOffset
        return TypewriterScroll.target(for: input)
    }

    // MARK: - Cursor

    /// Compute the cursor bar's rect in this text view's coordinate space.
    ///
    /// Two-tier strategy:
    /// 1. **Preferred:** read the baseline from TK2's actual rendered
    ///    layout via `NSTextLineFragment.glyphOrigin` (no font-metric
    ///    assumptions, baseline-correct by construction).
    /// 2. **Fallback:** if any of TK2's layout queries return nil/empty
    ///    (which happens at end-of-text and during early layout passes),
    ///    derive the baseline from the segment frame minus `|descender|`.
    ///    This is a few pixels off in worst cases but keeps the cursor
    ///    visible — much better than returning nil and hiding it.
    /// Internal rather than private so the baseline regression test can read
    /// the caret geometry directly; sampling `cursorView.frame` instead would
    /// race the blink timer.
    func currentCursorBarRect() -> NSRect? {
        guard selectedRange().length == 0,
              let tlm = textLayoutManager else { return nil }
        let caret = tlm.textSelections.first?.textRanges.first?.location
            ?? tlm.documentRange.location
        // TK2 layout is lazy. Ensuring only the zero-length caret *location*
        // is not enough right after an edit: the enclosing line's fragment
        // geometry stays stale for one runloop, which renders the caret a
        // fraction of a line too high until the next blink recomputes (first
        // glyph typed on a fresh line, or after ⌘Z). Force layout of the
        // caret's whole paragraph so the baseline read below reflects the
        // post-edit geometry on the first paint.
        ensureParagraphLayout(containing: caret, tlm: tlm)

        guard let caretFrame = caretSegmentFrame(at: caret, tlm: tlm) else { return nil }

        let font = typingAttributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 18)
        let baselineY = preciseBaselineY(at: caret, caretFrame: caretFrame, tlm: tlm)
            ?? (caretFrame.maxY + textContainerOrigin.y - abs(font.descender))

        // Span the font's full typographic extent: ascender above the
        // baseline, descender below. Measured against AppKit's own
        // NSTextInsertionIndicator, which fills the line box exactly —
        // ascender above, descender below — so this matches the system caret
        // and every editor that inherits it.
        //
        // Not the line-fragment height, which is what the system indicator
        // literally uses: lineHeightMultiple (1.6 by default here) inflates a
        // 20pt line box to ~32pt, and a caret that tall reads as a selection
        // block. The font's own extent is the part that tracks the glyphs.
        //
        // The previous fixed 2pt below baseline stopped 1.87pt short of the
        // descender at 18pt, so the caret visibly failed to reach the bottom
        // of p / y / j.
        let cursorBottomY = (baselineY + abs(font.descender)).rounded()
        let cursorTopY = (baselineY - font.ascender).rounded()
        let cursorX = (caretFrame.minX + textContainerOrigin.x + 1).rounded()

        return NSRect(
            x: cursorX,
            y: cursorTopY,
            width: 1.0,
            height: max(1, cursorBottomY - cursorTopY)
        )
    }

    /// The caret's line box in container coordinates.
    private func caretSegmentFrame(at caret: NSTextLocation, tlm: NSTextLayoutManager) -> CGRect? {
        var frame: CGRect?
        tlm.enumerateTextSegments(
            in: NSTextRange(location: caret),
            type: .selection,
            options: [.rangeNotRequired]
        ) { _, segmentFrame, _, _ in
            frame = segmentFrame
            return false
        }
        return frame
    }

    /// Force TK2 to lay out the *paragraph* containing `caret`, not just the
    /// zero-length caret location. After a content edit TK2 invalidates the
    /// affected line's layout, but `ensureLayout` over a zero-length range
    /// doesn't intersect that invalidated content, so the cached fragment
    /// geometry is read back stale. Ensuring the enclosing element range
    /// recomputes the line synchronously. When the paragraph is already valid
    /// (every blink tick on an idle caret) this is a cheap no-op.
    private func ensureParagraphLayout(containing caret: NSTextLocation, tlm: NSTextLayoutManager) {
        tlm.ensureLayout(for: NSTextRange(location: caret))
        if let elementRange = layoutFragment(atOrBefore: caret, tlm: tlm)?.textElement?.elementRange {
            tlm.ensureLayout(for: elementRange)
        }
    }

    /// TK2 returns no layout fragment for a location at end-of-text — which is
    /// exactly where the caret sits while you type. Step back one location to
    /// get the last real paragraph's fragment.
    ///
    /// Every caret-geometry path needs this. `caretCenterTargetY` was the one
    /// that didn't have it, and bailed instead: no fragment meant no scroll
    /// target, so the viewport stayed pinned while the caret walked off the
    /// bottom of the screen during sustained typing. Shared here so a fourth
    /// caller cannot reintroduce it.
    private func layoutFragment(
        atOrBefore location: NSTextLocation,
        tlm: NSTextLayoutManager
    ) -> NSTextLayoutFragment? {
        if let fragment = tlm.textLayoutFragment(for: location) { return fragment }
        return tlm.location(location, offsetBy: -1)
            .flatMap { tlm.textLayoutFragment(for: $0) }
    }

    /// Try to read the baseline Y from TK2's layout fragments. Returns nil
    /// if the fragment / line fragment lookup fails — caller falls back to
    /// segment-based approximation.
    private func preciseBaselineY(
        at caret: NSTextLocation,
        caretFrame: CGRect,
        tlm: NSTextLayoutManager
    ) -> CGFloat? {
        guard let layoutFragment = layoutFragment(atOrBefore: caret, tlm: tlm) else { return nil }

        let fragmentFrame = layoutFragment.layoutFragmentFrame
        let caretYInFragment = caretFrame.midY - fragmentFrame.origin.y
        let pickedLineFragment =
            layoutFragment.textLineFragments.first(where: { lf in
                lf.typographicBounds.minY <= caretYInFragment
                    && caretYInFragment <= lf.typographicBounds.maxY
            })
            ?? layoutFragment.textLineFragments.last
            ?? layoutFragment.textLineFragments.first
        guard let lineFragment = pickedLineFragment else { return nil }

        let baselineInFragment =
            lineFragment.typographicBounds.origin.y + lineFragment.glyphOrigin.y
        let baselineInContainer = fragmentFrame.origin.y + baselineInFragment
        return baselineInContainer + textContainerOrigin.y
    }

    /// Update `cursorView`'s frame and visibility from the current caret
    /// state. Call whenever the caret may have moved or the blink state
    /// toggled. AppKit invalidates the old + new frames automatically.
    ///
    /// Frame and hidden updates are wrapped in a no-actions CATransaction
    /// so the cursor snaps instantly between lines (e.g. after Enter)
    /// instead of sliding via CALayer's default ~0.25s implicit animation.
    private func updateCursorView() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // The timer runs only while this view has the keyboard.
        guard blinkTimer != nil, cursorOn, let bar = currentCursorBarRect() else {
            cursorView.isHidden = true
            return
        }
        cursorView.frame = bar
        cursorView.isHidden = false
    }

    /// Where the caret is drawn right now, or nil while it is hidden. Internal
    /// so tests can check the drawn caret follows changes that move the text
    /// without moving the selection.
    var displayedCursorFrame: NSRect? {
        cursorView.isHidden ? nil : cursorView.frame
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { updateCaretFocusSoon() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { updateCaretFocusSoon() }
        return accepted
    }

    /// The window records its new first responder only after these calls return.
    private func updateCaretFocusSoon() {
        DispatchQueue.main.async { [weak self] in self?.updateCaretFocus() }
    }

    @objc private func windowKeyStateDidChange(_ note: Notification) {
        updateCaretFocus()
    }

    /// Shows and blinks the caret while this view has the keyboard; hides it
    /// and stops the timer otherwise.
    func updateCaretFocus() {
        if window != nil, isTypingTarget(self) {
            startCursorBlink()
        } else {
            stopCursorBlink()
            updateCursorView()
        }
    }

    private func startCursorBlink() {
        guard blinkTimer == nil else { return resetCursorBlink() }
        cursorOn = true
        let timer = Timer(timeInterval: Self.blinkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.blinkTimer != nil else { return }
                self.cursorOn.toggle()
                self.updateCursorView()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        blinkTimer = timer
        updateCursorView()
    }

    private func stopCursorBlink() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        cursorOn = true
    }

    /// Re-phase the blink so the cursor is solid for a full on-cycle right
    /// after user activity (typing, clicking, arrow keys), and repaint it
    /// wherever the text now puts it.
    func resetCursorBlink() {
        guard let blinkTimer else { return }
        cursorOn = true
        blinkTimer.fireDate = Date(timeIntervalSinceNow: Self.blinkInterval)
        updateCursorView()
        // The synchronous paint above can read a stale line-fragment origin:
        // right after an edit TK2 has invalidated the caret line's layout but
        // hasn't run the viewport-layout pass that assigns the fragment's final
        // vertical position, so the caret renders a fraction of a line too high
        // until the next blink recomputes it (first glyph on a fresh line, ⌘Z).
        // ensureLayout doesn't force that pass; only getting off this callstack
        // does. Re-paint one runloop later — the same deferral handleSelection
        // change already uses for recenter — so the caret snaps to the correct
        // position within a frame instead of waiting half a second for a blink.
        // One keystroke resets twice (selection, then text); one repaint serves
        // both.
        guard !caretRepaintPending else { return }
        caretRepaintPending = true
        DispatchQueue.main.async { [weak self] in
            self?.caretRepaintPending = false
            self?.updateCursorView()
        }
    }

    // MARK: - Apply Theme/Prefs

    // The last values applied, so a wholesale content replacement can restyle
    // the new content the same way.
    private var appliedFont: (size: CGFloat, lineHeightMultiple: CGFloat)?
    private var appliedColors: (text: NSColor, cursor: NSColor, selection: NSColor)?

    /// The one setup path for a fresh editor: font, then colour, applied to
    /// the content already in the attached storage. `applyFont` once replaced
    /// `typingAttributes` wholesale, so colour applied first was dropped and a
    /// document opened in the dark theme drew in black. It merges now; the
    /// order is kept so setup never depends on that.
    func setUp(fontSize: CGFloat, lineHeightMultiple: CGFloat,
               text: NSColor, cursor: NSColor, selection: NSColor) {
        applyFont(size: fontSize, lineHeightMultiple: lineHeightMultiple)
        applyColors(text: text, cursor: cursor, selection: selection)
    }

    /// Re-applies the current font and colour to the whole storage, after its
    /// content was replaced wholesale (revert, restoration). The document
    /// stores faces only, so new content arrives without size, paragraph
    /// style or colour.
    func restyleContent() {
        if let font = appliedFont {
            // New content: the caret's old place in the window means nothing,
            // and the recenter that follows finds the new one.
            applyFont(size: font.size, lineHeightMultiple: font.lineHeightMultiple, holdsCaret: false)
        }
        if let colors = appliedColors {
            applyColors(text: colors.text, cursor: colors.cursor, selection: colors.selection)
        }
    }

    func applyTheme(_ theme: Theme) {
        applyColors(text: theme.textColor, cursor: theme.cursorColor, selection: theme.selectionColor)
    }

    func applyColors(text: NSColor, cursor: NSColor, selection: NSColor) {
        appliedColors = (text, cursor, selection)
        // The caret is ours; AppKit's own is hidden, and clear in case it
        // shows for a frame. 0.85 alpha softens the 1pt bar against the page;
        // the exact value is tuned by eye, not derived from the theme.
        insertionPointColor        = .clear
        cursorView.color           = cursor.withAlphaComponent(0.85)
        selectedTextAttributes     = [.backgroundColor: selection]
        var attrs = typingAttributes
        attrs[.foregroundColor] = text
        typingAttributes = attrs
        // Re-color any already-laid-out glyphs so the body text follows the
        // animated tint, not just future typing.
        if let storage = textStorage, storage.length > 0 {
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: text, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
    }

    func applyFont(size: CGFloat, lineHeightMultiple: CGFloat, holdsCaret: Bool = true) {
        appliedFont = (size, lineHeightMultiple)
        let heldOffset = holdsCaret ? caretViewportOffset() : nil
        // Restyling moves the text without an edit or a selection change, so
        // nothing else moves the page or repaints the drawn caret.
        defer {
            if let heldOffset {
                holdCaret(at: heldOffset)
                // Again once the viewport has laid out at the new size.
                DispatchQueue.main.async { [weak self] in self?.holdCaret(at: heldOffset) }
            }
            resetCursorBlink()
        }
        let pStyle = Self.paragraphStyle(size: size, lineHeightMultiple: lineHeightMultiple)
        // Merge, not replace: typing attributes also carry the theme colour
        // and any face ⌘B/⌘I armed for the next typing. Text typed after
        // ⌘+/⌘− would otherwise draw in default black, in the regular face.
        var attrs = typingAttributes
        attrs[.font] = appFont(like: attrs[.font] as? NSFont, size: size)
        attrs[.paragraphStyle] = pStyle
        typingAttributes = attrs
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            storage.addAttributes(
                [.font: appFont(like: value as? NSFont, size: size), .paragraphStyle: pStyle], range: range
            )
        }
        storage.endEditing()
    }

    private static func paragraphStyle(size: CGFloat, lineHeightMultiple: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        style.paragraphSpacing = 4
        style.firstLineHeadIndent = size * 2
        return style
    }

    /// The app's face with the same bold and italic as `font`.
    private func appFont(like font: NSFont?, size: CGFloat) -> NSFont {
        NSFont(name: fontName(bold: isBoldFont(font), italic: isItalicFont(font)), size: size)
            ?? NSFont.systemFont(ofSize: size)
    }

    @objc private func undoManagerDidRestore(_ note: Notification) {
        guard let manager = undoManager, note.object as? UndoManager === manager else { return }
        restyleRestoredText()
    }

    /// Theme and size changes restyle the text that is there at the time, so
    /// text brought back by undo still wears the old ones: Jasmine's ink is
    /// invisible on Oolong's page. Touches only what is out of date, so an
    /// ordinary undo changes nothing.
    private func restyleRestoredText() {
        guard let storage = textStorage, let appliedFont, let appliedColors else { return }
        let size = appliedFont.size
        let current: [NSAttributedString.Key: Any] = [
            .paragraphStyle: Self.paragraphStyle(size: size, lineHeightMultiple: appliedFont.lineHeightMultiple),
            .foregroundColor: appliedColors.text,
        ]
        func isCurrent(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
            (attrs[.font] as? NSFont)?.pointSize == size
                && current.allSatisfy { key, value in (attrs[key] as? NSObject) == (value as? NSObject) }
        }
        func updated(_ attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            var new = current
            new[.font] = appFont(like: attrs[.font] as? NSFont, size: size)
            return new
        }

        var stale: [(NSRange, [NSAttributedString.Key: Any])] = []
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, range, _ in
            if !isCurrent(attrs) { stale.append((range, updated(attrs))) }
        }
        if !stale.isEmpty {
            storage.beginEditing()
            for (range, attrs) in stale { storage.addAttributes(attrs, range: range) }
            storage.endEditing()
        }
        // NSTextView takes these from the text beside the caret.
        if !isCurrent(typingAttributes) {
            typingAttributes = typingAttributes.merging(updated(typingAttributes)) { $1 }
        }
        resetCursorBlink()
    }

    // MARK: - Bold / Italic

    private func isBoldFont(_ font: NSFont?) -> Bool { StyledRun.isBold(font) }
    private func isItalicFont(_ font: NSFont?) -> Bool { StyledRun.isItalic(font) }

    private func fontName(bold: Bool, italic: Bool) -> String {
        PasteNormalizer.fontName(bold: bold, italic: italic)
    }

    // Menu actions (Format menu). Plain-text documents ignore them with no
    // beep, so the items stay enabled there.
    @objc func toggleBold(_ sender: Any?) {
        let bold = !isBoldFont(selectedFont())
        applyFace { (bold, self.isItalicFont($0)) }
    }

    @objc func toggleItalic(_ sender: Any?) {
        let italic = !isItalicFont(selectedFont())
        applyFace { (self.isBoldFont($0), italic) }
    }

    private func selectedFont() -> NSFont? {
        let range = selectedRange()
        if range.length > 0 {
            return textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        }
        return typingAttributes[.font] as? NSFont
    }

    /// Gives the selection, run by run, and the next typing the face that
    /// `face` picks for their current font, so ⌘B leaves italics alone.
    private func applyFace(_ face: (NSFont?) -> (bold: Bool, italic: Bool)) {
        guard formattingEnabled else { return }
        func font(for old: NSFont?) -> NSFont? {
            let (bold, italic) = face(old)
            return NSFont(name: fontName(bold: bold, italic: italic), size: old?.pointSize ?? 16)
        }
        let range = selectedRange()
        if range.length > 0, let storage = textStorage {
            // An attribute-only edit still goes through NSTextView's change
            // contract; a nil replacement string is how AppKit is told
            // "attributes only". That registers undo, which is what NSDocument
            // counts, and lets a protected file's gate ask first.
            guard shouldChangeText(in: range, replacementString: nil) else { return }
            var faces: [(NSRange, NSFont)] = []
            storage.enumerateAttribute(.font, in: range) { value, run, _ in
                if let new = font(for: value as? NSFont) { faces.append((run, new)) }
            }
            storage.beginEditing()
            for (run, new) in faces { storage.addAttribute(.font, value: new, range: run) }
            storage.endEditing()
            didChangeText()
        }
        if let new = font(for: typingAttributes[.font] as? NSFont) { typingAttributes[.font] = new }
    }

    // MARK: - Paste / Drag normalization

    override func readSelection(from pboard: NSPasteboard) -> Bool {
        let source: NSAttributedString
        if let data = pboard.data(forType: .rtfd),
           let s = NSAttributedString(rtfd: data, documentAttributes: nil) {
            source = s
        } else if let data = pboard.data(forType: .rtf),
                  let s = NSAttributedString(rtf: data, documentAttributes: nil) {
            source = s
        } else if let data = pboard.data(forType: .html),
                  let s = try? NSAttributedString(
                      data: data,
                      options: [.documentType: NSAttributedString.DocumentType.html],
                      documentAttributes: nil) {
            source = s
        } else if let str = pboard.string(forType: .string) {
            source = NSAttributedString(string: str)
        } else {
            return super.readSelection(from: pboard)
        }

        var runs = PasteNormalizer.styledRuns(from: source)
        if !formattingEnabled {
            runs = runs.map { StyledRun(text: $0.text, bold: false, italic: false) }
        }
        let normalized = PasteNormalizer.attributedString(runs: runs, baseAttributes: typingAttributes)

        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: normalized.string) else { return false }
        textStorage?.replaceCharacters(in: range, with: normalized)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + normalized.length, length: 0))
        return true
    }

    // MARK: - keyDown

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Only chords with no menu equivalent live here — AppKit dispatches
        // menu key equivalents before keyDown, so menu-backed shortcuts
        // (⌘S, ⌘B, ⌘+, …) never reach this method.
        let pressed = ShortcutBinding(
            keyCode: event.keyCode,
            modifiers: UInt64(flags.rawValue) & ShortcutBinding.modifierMask
        )
        if let store = keybindingStore {
            for action in KeybindingAction.allCases {
                if store.binding(for: action) == pressed {
                    perform(action)
                    return
                }
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Text Manipulation

    private func perform(_ action: KeybindingAction) {
        switch action {
        case .deleteWordLeft:    deleteWordBackward(nil)
        case .deleteWordRight:   deleteWordForward(nil)
        case .deleteToLineStart: deleteToBeginningOfLine(nil)
        case .deleteToLineEnd:   deleteToEndOfLine(nil)
        case .killLine:          killLine()
        case .deleteCharForward: deleteForward(nil)
        }
    }

    private func killLine() {
        guard let storage = textStorage else { return }
        let str = storage.string as NSString
        let loc = selectedRange().location
        // Includes the newline, unlike macOS's ⌃K: kept by the owner's choice
        // (ARCHITECTURE.md §5).
        let lineRange = str.lineRange(for: NSRange(location: loc, length: 0))
        let restLength = lineRange.upperBound - loc
        guard restLength > 0 else { return }
        // Through the change contract, like any edit: that registers undo,
        // lets the document count it, and gives a protected file's gate the
        // chance to ask first.
        let range = NSRange(location: loc, length: restLength)
        guard shouldChangeText(in: range, replacementString: "") else { return }
        storage.replaceCharacters(in: range, with: "")
        didChangeText()
        setSelectedRange(NSRange(location: loc, length: 0))
    }

    override func didChangeText() {
        super.didChangeText()
        resetCursorBlink()
    }
}

/// Tiny NSView that draws a single colored bar filling its bounds.
/// Used as a sibling/subview overlay for the caret so AppKit handles
/// invalidation of the old + new frames automatically when the caret
/// moves — no afterimages, no fighting NSTextView's text sublayers.
final class CursorBarView: NSView {
    var color: NSColor = .black {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        color.set()
        bounds.fill()
    }
}
