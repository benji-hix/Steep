import SteepCore
import UIKit

/// The page. Nothing typed on it is corrected, suggested or marked, as on the
/// Mac.
final class PageTextView: UITextView {
    /// `container` is the page's own, so typing edits the page directly.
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
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        alwaysBounceVertical = true
        textContainer.lineFragmentPadding = 0
        textContainerInset = UIEdgeInsets(top: 48, left: 0, bottom: 48, right: 0)
    }

    /// The line spacing sits above the glyphs, and the system's caret fills it
    /// too. Keep the caret the height of the letters.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard let font = typingAttributes[.font] as? UIFont, rect.height > font.lineHeight else { return rect }
        rect.origin.y = rect.maxY - font.lineHeight
        rect.size.height = font.lineHeight
        return rect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
