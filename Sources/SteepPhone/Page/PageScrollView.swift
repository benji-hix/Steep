import SteepCore
import UIKit

/// Moves the page so the line being written stays near the middle, as on the
/// Mac. The text view sits inside and never scrolls itself: half a display of
/// blank space inside a UITextView makes the page jump while text is selected.
///
/// Only `recentre` decides where the page goes. The other movers are the
/// writer's finger and, while text is selected, UIKit following its far end and
/// `scrollAtEdge` when that end is dragged to the edge.
final class PageScrollView: UIScrollView {
    let textView: PageTextView

    /// The Scroll Speed setting.
    var speed = 1.0

    /// Where the page is or is going. Tests read this, not the animation.
    private(set) var target: CGFloat = 0

    private var centredParagraph: (start: Int, minY: CGFloat)?
    private var laidOutSize = CGSize.zero
    /// The top of the display in the text's own coordinates. Kept from the last
    /// layout, because UIKit moves the page itself when the display grows.
    private var readingPlace: CGFloat = 0
    private let touches = TouchWatcher()
    private var recentresAfterTouch = false
    private var lastTouchEnd: CFTimeInterval = 0

    /// After a tap the page waits this long, so that the second tap of a double
    /// tap still lands on the same word.
    private static let secondTapTime: CFTimeInterval = 0.3

    private struct Glide {
        let start: CGFloat
        let startTime: CFTimeInterval
        var caret: NSRange
        /// Where the caret's line should end up, below the top of the display.
        var caretOffset: CGFloat
        let correctionsLeft: Int
    }
    private var glide: Glide?
    private var displayLink: CADisplayLink?
    private var edgeLink: CADisplayLink?
    /// The end of the selection that stays put while the other is dragged.
    private var edgeAnchor = 0
    /// The same, when this touch came down on one of the selection's handles.
    private var handleAnchor: Int?
    private var selectedByTouch = false

    init(textView: PageTextView) {
        self.textView = textView
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = true
        scrollsToTop = false
        addSubview(textView)
        touches.onBegin = { [weak self] in self?.touchBegan() }
        touches.onMove = { [weak self] in self?.touchMoved() }
        touches.onEnd = { [weak self] in self?.touchEnded() }
        addGestureRecognizer(touches)
        panGestureRecognizer.addTarget(self, action: #selector(dragged))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// How wide the text may be; the rest of the width is margin.
    var columnWidth: CGFloat = 0 {
        didSet { if columnWidth != oldValue { setNeedsLayout() } }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let resized = laidOutSize != CGSize(width: columnWidth, height: bounds.height)
        let rewrapped = laidOutSize.width != columnWidth
        laidOutSize = CGSize(width: columnWidth, height: bounds.height)
        // The visible part of the text is what gets drawn, and it moves with the page.
        textView.layOutVisibleText()
        textView.highlightVisibleSelection()
        fitText()
        if resized, !rewrapped, textView.selectedRange.length > 0 {
            // The on-screen keyboard came or went. There is no caret to centre,
            // so the words stay where they are.
            stop()
            contentOffset.y = withinPage(readingPlace + textView.frame.minY)
            target = contentOffset.y
        } else if resized {
            centredParagraph = nil
            recentre(animated: false)
        }
        readingPlace = contentOffset.y - textView.frame.minY
    }

    /// Half a display of paper above and below the text, so that its first and
    /// last lines can reach the middle.
    private func fitText() {
        // Set here, because a text view passes its width on late: half a second
        // late while the phone turns, after the page has settled by the old lines.
        let rewraps = textView.textContainer.size.width != columnWidth
        if rewraps { textView.textContainer.size.width = columnWidth }
        let blank = (bounds.height / 2).rounded()
        let frame = CGRect(
            x: ((bounds.width - columnWidth) / 2).rounded(), y: blank,
            width: columnWidth, height: textView.textHeight
        )
        if textView.frame != frame { textView.frame = frame }
        if rewraps {
            // Or the old lines stay on the display.
            textView.setNeedsLayout()
            textView.layoutIfNeeded()
        }
        let size = CGSize(width: bounds.width, height: frame.height + 2 * blank)
        if contentSize != size { contentSize = size }
    }

    // MARK: - Centring

    /// UIKit asks for this after every edit and caret move. It would scroll just
    /// far enough to show the caret, which is not where the page should go.
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
        let selected = textView.selectedRange.length
        // Nor should selecting everything lose the reader's place.
        guard selected > 0, selected < textView.textStorage.length else { return }
        super.scrollRectToVisible(rect, animated: animated)
    }

    /// Call when the caret has moved.
    func caretMoved() {
        // From here UIKit follows the far end of the selection.
        if textView.selectedRange.length > 0 { stop() }
        let justTouched = CACurrentMediaTime() - lastTouchEnd < Self.secondTapTime
        guard touches.isTouching || justTouched else { return recentre(animated: true) }
        // Under a finger the page keeps still, or a caret or selection being
        // dragged would run away from it.
        stop()
        recentresAfterTouch = true
        if touches.isTouching, textView.selectedRange.length > 0 { selectedByTouch = true }
    }

    private func touchBegan() {
        if glide != nil { recentresAfterTouch = true }
        selectedByTouch = false
        handleAnchor = textView.fixedEnd(whenGrabbedAt: touches.location(in: textView), within: 40)
        // UIKit stops a coasting page under a finger, and finishes a bounce after.
        stopGlide()
    }

    private func touchMoved() {
        guard edgeLink == nil, edgeSpeed != 0 else { return }
        edgeAnchor = handleAnchor
            ?? textView.fixedEnd(whenGrabbedAt: touches.location(in: textView), within: .infinity) ?? 0
        let link = CADisplayLink(target: self, selector: #selector(scrollAtEdge))
        link.add(to: .main, forMode: .common)
        edgeLink = link
    }

    /// Zero unless a finger is dragging a selection at the edge of the display.
    private var edgeSpeed: CGFloat {
        let panning = panGestureRecognizer.state == .began || panGestureRecognizer.state == .changed
        guard touches.isDragging, !panning, handleAnchor != nil || selectedByTouch, textView.selectedRange.length > 0 else { return 0 }
        return EdgeScroll.speed(
            fingerY: touches.location(in: self).y - bounds.minY, viewportHeight: bounds.height
        )
    }

    /// UIKit only does this for a text view that scrolls itself, and it moves the
    /// selection only when the finger moves, not when the page moves under it.
    @objc private func scrollAtEdge(_ link: CADisplayLink) {
        let speed = edgeSpeed
        guard speed != 0 else { return stopEdgeScroll() }
        let y = contentOffset.y
        let first = min(y, textView.frame.minY - EdgeScroll.zone)
        let last = max(y, textView.frame.maxY + EdgeScroll.zone - bounds.height)
        contentOffset.y = min(max(first, y + speed * (link.targetTimestamp - link.timestamp)), last)
        target = contentOffset.y
        textView.layOutVisibleText()
        var finger = touches.location(in: textView)
        let margin = EdgeScroll.zone / 2
        let top = contentOffset.y - textView.frame.minY
        finger.y = min(max(top + margin, finger.y), top + bounds.height - margin)
        textView.select(from: edgeAnchor, to: finger)
    }

    private func stopEdgeScroll() {
        edgeLink?.invalidate()
        edgeLink = nil
    }

    private func touchEnded() {
        stopEdgeScroll()
        lastTouchEnd = CACurrentMediaTime()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settleAfterTouch), object: nil)
        perform(#selector(settleAfterTouch), with: nil, afterDelay: Self.secondTapTime)
    }

    @objc private func settleAfterTouch() {
        guard recentresAfterTouch, !touches.isTouching else { return }
        recentresAfterTouch = false
        recentre(animated: true)
    }

    /// Puts the caret's paragraph in its place by the Mac's rule. Selecting text
    /// doesn't move the page, but a display of another width always settles it.
    private func recentre(animated: Bool) {
        if animated, textView.selectedRange.length > 0 {
            // Selecting may have stopped it while it bounced back from its edge.
            let place = withinPage(contentOffset.y)
            if place != contentOffset.y {
                target = place
                setContentOffset(CGPoint(x: 0, y: place), animated: true)
            }
            return
        }
        guard bounds.height > 0 else { return }
        // Writing wins over a page that is still coasting.
        if animated, isDecelerating { stop() }
        // Both before and after: measuring the text changes the estimates the
        // caret's place rests on, and finding the caret changes the text's height.
        fitText()
        guard let caret = textView.caretPlacement() else { return }
        fitText()
        let blank = textView.frame.minY
        if let centredParagraph, centredParagraph.start == caret.paragraphStart {
            followEstimates(by: caret.paragraphMinY - centredParagraph.minY)
        }
        let wanted = TypewriterScroll.target(for: TypewriterScroll.Input(
            caretMinY: caret.line.minY + blank,
            caretMaxY: caret.line.maxY + blank,
            paragraphMidY: caret.paragraphMidY + blank,
            paragraphOffset: caret.paragraphStart,
            anchoredParagraphOffset: centredParagraph?.start,
            viewportY: glide == nil ? contentOffset.y : target,
            viewportHeight: bounds.height
        ))
        centredParagraph = (caret.paragraphStart, caret.paragraphMinY)
        // A glide that carries on now ends at this caret.
        glide?.caret = textView.selectedRange
        glide?.caretOffset = caret.line.midY + blank - target
        // A page stopped while bouncing back from its edge still has to go back.
        let overscrolled = withinPage(contentOffset.y) != contentOffset.y
        guard let wanted = wanted ?? (glide == nil && overscrolled ? contentOffset.y : nil) else { return }
        scroll(to: wanted, caretY: caret.line.midY + blank, animated: animated, correctionsLeft: 3)
    }

    /// Writing in a paragraph never moves its top. If it moved, TextKit has
    /// revised its guess at the height of the text above, by thousands of points
    /// in a very long page, and the page has to go with it unseen.
    private func followEstimates(by shift: CGFloat) {
        guard abs(shift) > 1 else { return }
        stop()
        contentOffset.y += shift
        target = contentOffset.y
    }

    /// The page is being placed by the heights as they are now.
    private func rememberParagraph() {
        guard let centredParagraph, let caret = textView.caretPlacement(),
              caret.paragraphStart == centredParagraph.start else { return }
        self.centredParagraph?.minY = caret.paragraphMinY
    }

    /// Call when all the text has been replaced: nothing known about the old
    /// text's place holds, so the page goes straight to the caret.
    func settleOnNewText() {
        stop()
        centredParagraph = nil
        recentre(animated: false)
    }

    /// Changes how the text looks while the line being written stays where the
    /// eye left it, or the line being read when the caret is off the display.
    func holdingPlace(_ change: () -> Void) {
        let before = glide == nil ? contentOffset.y : target
        let display = before...(before + bounds.height)
        let caret = textView.selectedRange.location
        let holdsCaret = midY(of: caret).map(display.contains) ?? false
        let held = holdsCaret ? caret : textView.offset(atHeight: before + bounds.height / 2 - textView.frame.minY)
        let offset = midY(of: held).map { $0 - before }
        change()
        fitText()
        rememberParagraph()
        guard let offset, let heldY = midY(of: held) else { return }
        fitText()
        if holdsCaret {
            scroll(to: heldY - offset, caretY: heldY, animated: false, correctionsLeft: 3)
        } else {
            stop()
            contentOffset.y = withinPage((heldY - offset).rounded())
            target = contentOffset.y
        }
    }

    private func withinPage(_ y: CGFloat) -> CGFloat {
        min(max(0, y), max(0, contentSize.height - bounds.height))
    }

    private func midY(of offset: Int) -> CGFloat? {
        guard laidOutSize != .zero else { return nil }
        return textView.caretPlacement(at: offset).map { $0.line.midY + textView.frame.minY }
    }

    private func scroll(to wanted: CGFloat, caretY: CGFloat, animated: Bool, correctionsLeft: Int) {
        let place = withinPage(wanted.rounded())
        let inFlight = glide == nil ? nil : target
        guard TypewriterScroll.needsScroll(to: place, viewportY: contentOffset.y, inFlightTarget: inFlight) else {
            return
        }
        stop()
        target = place
        glide = Glide(
            start: contentOffset.y, startTime: CACurrentMediaTime(), caret: textView.selectedRange,
            caretOffset: caretY - wanted, correctionsLeft: correctionsLeft
        )
        guard animated, window != nil else { return arrive() }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// The page is moved frame by frame, not by a UIView animation, which would
    /// jump the text view to the end at once and leave the way there undrawn.
    @objc private func step(_ link: CADisplayLink) {
        guard let glide else { return stop() }
        let progress = ScrollPace.progress(
            elapsed: link.targetTimestamp - glide.startTime, distance: abs(target - glide.start), speed: speed
        )
        guard progress < 1 else { return arrive() }
        contentOffset.y = glide.start + (target - glide.start) * progress
    }

    /// TextKit only estimates the height of text it has not laid out, so a jump
    /// deep into a long page aims at a guess. Look again on arrival. Small
    /// differences are left alone, so ordinary typing never scrolls twice.
    private func arrive() {
        guard let glide else { return }
        let place = target
        let animated = displayLink != nil
        stop()
        contentOffset.y = place
        target = place
        textView.layOutVisibleText()
        fitText()
        rememberParagraph()
        guard glide.correctionsLeft > 0, glide.caret == textView.selectedRange,
              let caretY = midY(of: glide.caret.location),
              abs(caretY - place - glide.caretOffset) > bounds.height * 0.1 else { return }
        scroll(to: caretY - glide.caretOffset, caretY: caretY, animated: animated, correctionsLeft: glide.correctionsLeft - 1)
    }

    /// Leaves the page where it is, coasting included.
    private func stop() {
        if isDecelerating { setContentOffset(contentOffset, animated: false) }
        stopGlide()
    }

    private func stopGlide() {
        displayLink?.invalidate()
        displayLink = nil
        glide = nil
        target = contentOffset.y
    }

    /// The writer's hand wins over a page that is still settling.
    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .began else { return }
        stopGlide()
        recentresAfterTouch = false
    }
}

/// Knows whether a finger is on the page, whatever else the finger is doing.
private final class TouchWatcher: UIGestureRecognizer {
    private(set) var isTouching = false
    /// Whether the finger has moved since it came down, further than a tap does.
    private(set) var isDragging = false
    var onMove: (() -> Void)?
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    private var fingers = 0
    private var start = CGPoint.zero

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers += touches.count
        guard !isTouching else { return }
        isTouching = true
        start = location(in: nil)
        onBegin?()
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        let place = location(in: nil)
        if hypot(place.x - start.x, place.y - start.y) > 10 { isDragging = true }
        onMove?()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    private func lift(_ touches: Set<UITouch>) {
        fingers -= touches.count
        if fingers <= 0 { state = .failed }
    }

    /// Also called when the system takes the touches away.
    override func reset() {
        super.reset()
        fingers = 0
        isDragging = false
        guard isTouching else { return }
        isTouching = false
        onEnd?()
    }
}
