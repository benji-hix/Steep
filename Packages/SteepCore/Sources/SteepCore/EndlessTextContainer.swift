#if canImport(UIKit)
import UIKit

/// A text container with no bottom. The phone's page doesn't scroll itself, and
/// UITextView then makes its container as tall as the view, which would cut the
/// text off at the height the view happens to have.
public final class EndlessTextContainer: NSTextContainer {
    override public var size: CGSize {
        get { super.size }
        set { super.size = CGSize(width: newValue.width, height: .greatestFiniteMagnitude) }
    }

    /// One on its own TextKit 2 stack, whose text storage the caller can replace.
    public static func onNewStack() -> (container: EndlessTextContainer, content: NSTextContentStorage) {
        let container = EndlessTextContainer(size: .zero)
        container.widthTracksTextView = true
        let layout = NSTextLayoutManager()
        layout.textContainer = container
        let content = NSTextContentStorage()
        content.addTextLayoutManager(layout)
        return (container, content)
    }
}
#endif
