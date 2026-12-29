import SteepCore
import UIKit

/// The page. Nothing typed on it is corrected, suggested or marked, as on the
/// Mac.
final class PageTextView: UITextView {
    convenience init() {
        let stack = EndlessTextContainer.onNewStack()
        self.init(container: stack.container)
        // The container holds the rest of its stack only weakly, so keep it
        // until the text view has it.
        withExtendedLifetime(stack.content) {}
    }

    init(container: NSTextContainer) {
        super.init(frame: .zero, textContainer: container)
        autocorrectionType = .no
        spellCheckingType = .no
        grammarCheckingType = .no
        autocapitalizationType = .none
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        mathExpressionCompletionType = .no
        writingToolsBehavior = .none

        backgroundColor = .clear
        // PageScrollView moves the page.
        isScrollEnabled = false
        textContainer.lineFragmentPadding = 0
        textContainerInset = .zero
    }

    // MARK: - Geometry for PageScrollView

    /// The caret's line and paragraph, in this view's coordinates.
    struct CaretPlacement {
        /// The whole line box, spacing included.
        var line: CGRect
        var paragraphMinY: CGFloat
        var paragraphMidY: CGFloat
        /// Characters before the paragraph, which tells one from another.
        var paragraphStart: Int
    }

    func caretPlacement() -> CaretPlacement? { caretPlacement(at: selectedRange.location) }

    func caretPlacement(at offset: Int) -> CaretPlacement? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let caret = content.location(layout.documentRange.location, offsetBy: offset)
        else { return nil }
        // Layout is lazy, and after an edit the paragraph's old geometry is
        // still there until the whole of it is laid out again.
        layout.ensureLayout(for: NSTextRange(location: caret))
        if let paragraph = fragment(atOrBefore: caret, in: layout)?.textElement?.elementRange {
            layout.ensureLayout(for: paragraph)
        }
        guard let fragment = fragment(atOrBefore: caret, in: layout),
              let paragraph = fragment.textElement?.elementRange else { return emptyPagePlacement }
        var line: CGRect?
        layout.enumerateTextSegments(
            in: NSTextRange(location: caret), type: .selection, options: .rangeNotRequired
        ) { _, frame, _, _ in
            line = frame
            return false
        }
        guard let line else { return nil }
        return CaretPlacement(
            line: line, paragraphMinY: fragment.layoutFragmentFrame.minY,
            paragraphMidY: fragment.layoutFragmentFrame.midY,
            paragraphStart: content.offset(from: layout.documentRange.location, to: paragraph.location)
        )
    }

    /// There is no paragraph to measure until something is typed.
    private var emptyPagePlacement: CaretPlacement {
        let line = caretRect(for: beginningOfDocument)
        return CaretPlacement(line: line, paragraphMinY: 0, paragraphMidY: line.midY, paragraphStart: 0)
    }

    // MARK: - Selecting past the edge of the display

    /// The end of the selection that stays put when the handle at `point` is
    /// dragged. Nil when neither handle is that close.
    func fixedEnd(whenGrabbedAt point: CGPoint, within reach: CGFloat) -> Int? {
        let range = selectedRange
        guard range.length > 0,
              let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length) else { return nil }
        // The knobs are above the start and below the end.
        let first = caretRect(for: start), last = caretRect(for: end)
        let toStart = hypot(first.midX - point.x, first.minY - point.y)
        let toEnd = hypot(last.midX - point.x, last.maxY - point.y)
        guard min(toStart, toEnd) <= reach else { return nil }
        return toEnd <= toStart ? range.location : NSMaxRange(range)
    }

    func offset(atHeight y: CGFloat) -> Int {
        closestPosition(to: CGPoint(x: 0, y: y)).map { offset(from: beginningOfDocument, to: $0) } ?? 0
    }

    func select(from anchor: Int, to point: CGPoint) {
        guard let position = closestPosition(to: point) else { return }
        let end = offset(from: beginningOfDocument, to: position)
        // Never empty: with no selection left there is nothing to go on dragging.
        guard end != anchor else { return }
        let range = NSRange(location: min(anchor, end), length: abs(end - anchor))
        if range != selectedRange { selectedRange = range }
    }

    /// At the end of the text, where the caret is while writing, there is no
    /// fragment: step back to the last one.
    private func fragment(atOrBefore location: any NSTextLocation, in layout: NSTextLayoutManager)
        -> NSTextLayoutFragment? {
        layout.textLayoutFragment(for: location)
            ?? layout.location(location, offsetBy: -1).flatMap { layout.textLayoutFragment(for: $0) }
    }

    /// Never less than a line, so an empty page still has a caret. Lays out the
    /// whole page: from its end alone, TextKit guesses the height of the rest.
    var textHeight: CGFloat {
        guard let layout = textLayoutManager else { return 0 }
        layout.ensureLayout(for: layout.documentRange)
        return max(
            layout.usageBoundsForTextContainer.maxY, caretRect(for: beginningOfDocument).maxY
        ).rounded(.up)
    }

    func layOutVisibleText() {
        textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    /// The highlight, like the text, only covers what was laid out when it was
    /// drawn. UITextView redraws it when it scrolls itself, and this one doesn't.
    func highlightVisibleSelection() {
        guard selectedRange.length > 0 else { return }
        for case let selection as UITextSelectionDisplayInteraction in interactions {
            selection.setNeedsSelectionUpdate()
        }
    }

    /// Only what is on the display, and half a display around it, is laid out
    /// and drawn. This view is as tall as its text, so without this every
    /// keystroke lays out the whole page: 0.4 s in 60,000 words.
    override func viewportBounds(for controller: NSTextViewportLayoutController) -> CGRect {
        let whole = super.viewportBounds(for: controller)
        guard let scrollView = superview as? PageScrollView else { return whole }
        let visible = convert(scrollView.bounds, from: scrollView).insetBy(dx: 0, dy: -scrollView.bounds.height / 2)
        let part = whole.intersection(visible)
        return part.isNull ? CGRect(x: whole.minX, y: whole.minY, width: whole.width, height: 1) : part
    }

    /// Text can change without the scroll view hearing of it.
    override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        super.textViewportLayoutControllerDidLayout(controller)
        if textHeight != bounds.height { superview?.setNeedsLayout() }
    }

    /// A touch on the blank paper around the text belongs to the page too.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let superview else { return super.point(inside: point, with: event) }
        return superview.bounds.contains(convert(point, to: superview))
    }

    // MARK: - Caret

    /// The line spacing sits above the glyphs, and the system's caret fills it
    /// too. Keep the caret the height of the letters.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard let font = typingAttributes[.font] as? UIFont, rect.height > font.lineHeight else { return rect }
        rect.origin.y = rect.maxY - font.lineHeight
        rect.size.height = font.lineHeight
        return rect
    }

    // MARK: - Keys

    /// The Mac's other delete keys are iOS's own too. Its ⌃K leaves the newline
    /// behind, and the Mac's takes it.
    override var keyCommands: [UIKeyCommand]? {
        // Unfinished input, such as Japanese, owns its keys until it is done.
        guard markedTextRange == nil else { return super.keyCommands }
        let kill = UIKeyCommand(input: "k", modifierFlags: .control, action: #selector(killLine))
        kill.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [kill]
    }

    /// Deletes the rest of the paragraph.
    @objc func killLine() {
        let caret = selectedRange.location
        let paragraph = textStorage.mutableString.lineRange(for: NSRange(location: caret, length: 0))
        let range = NSRange(location: caret, length: NSMaxRange(paragraph) - caret)
        // UIKit asks the delegate about its own edits, but not about this one.
        guard range.length > 0,
              delegate?.textView?(self, shouldChangeTextIn: range, replacementText: "") ?? true,
              let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let rest = textRange(from: start, to: end) else { return }
        replace(rest, withText: "")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
