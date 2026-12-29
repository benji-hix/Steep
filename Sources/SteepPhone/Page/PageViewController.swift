import SteepCore
import SwiftUI
import UIKit

/// One page on the theme's paper, ready to type on as soon as it is on screen.
final class PageViewController: UIViewController {
    let textView = PageTextView()
    private(set) lazy var scrollView = PageScrollView(textView: textView)

    private let themeStore: ThemeStore
    private let preferences: PreferencesStore

    private lazy var aboveFold = scrollView.bottomAnchor.constraint(lessThanOrEqualTo: view.topAnchor)

    /// Paper left between the words and the edge of a narrow display.
    private static let sideMargin: CGFloat = 32

    init(themeStore: ThemeStore, preferences: PreferencesStore) {
        self.themeStore = themeStore
        self.preferences = preferences
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        addPaper()
        addTextView()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        takeKeyboard()
    }

    /// Typing works without touching the screen, at launch and on every return.
    func takeKeyboard() {
        guard view.window != nil, presentedViewController == nil else { return }
        textView.becomeFirstResponder()
    }

    override var keyCommands: [UIKeyCommand]? {
        [
            // ⌘+ without Shift, as on the Mac.
            UIKeyCommand(input: "=", modifierFlags: .command, action: #selector(makeTextBigger)),
            UIKeyCommand(input: "+", modifierFlags: .command, action: #selector(makeTextBigger)),
            UIKeyCommand(input: "-", modifierFlags: .command, action: #selector(makeTextSmaller)),
        ]
    }

    @objc func makeTextBigger() { preferences.fontSize += 1 }
    @objc func makeTextSmaller() { preferences.fontSize -= 1 }

    /// UIKit tracks the stores read here and calls this again when they change.
    override func updateProperties() {
        super.updateProperties()
        style()
    }

    private func style() {
        let style = TextStyling.Current(
            size: CGFloat(preferences.fontSize),
            lineHeightMultiple: preferences.lineHeightMultiple,
            color: themeStore.displayedTextColor
        )
        textView.tintColor = themeStore.displayedCursorColor
        scrollView.speed = preferences.scrollSpeed
        scrollView.holdingCaret {
            style.restyleStale(in: textView.textStorage)
            textView.typingAttributes = style.restyled(textView.typingAttributes)
        }
    }

    private func addPaper() {
        let paper = UIHostingController(rootView: GrainBackground(themeStore: themeStore))
        addChild(paper)
        paper.view.frame = view.bounds
        paper.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        paper.view.isUserInteractionEnabled = false
        paper.view.isAccessibilityElement = false
        paper.view.accessibilityElementsHidden = true
        view.addSubview(paper.view)
        paper.didMove(toParent: self)
    }

    private func addTextView() {
        textView.delegate = self
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        // With a Bluetooth keyboard the page reaches the bottom of the display;
        // without one it ends at the on-screen keyboard.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        let safe = view.safeAreaLayoutGuide
        let bottom = scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scrollView.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
            bottom, aboveFold,
        ])
    }

    /// UIKit calls this again when the fold it reads changes.
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        scrollView.columnWidth = min(
            preferences.columnWidth.maxPoints, view.safeAreaLayoutGuide.layoutFrame.width - 2 * Self.sideMargin
        )
        aboveFold.constant = foldTop ?? view.bounds.height
    }

    /// Half folded like a laptop, the page is the upright half. Folded like a
    /// book, the column stays where it is, as Apple advises for scrolling text.
    private var foldTop: CGFloat? {
        view.reservedRegions(kind: .division).first { $0.isActive && $0.frame.width > $0.frame.height }?.frame.minY
    }
}

extension PageViewController: UITextViewDelegate {
    func textViewDidChangeSelection(_ textView: UITextView) {
        scrollView.caretMoved()
    }

    /// Undo brings text back in the size and colour it had when it was deleted.
    func textViewDidChange(_ textView: UITextView) {
        guard let undo = textView.undoManager, undo.isUndoing || undo.isRedoing else { return }
        setNeedsUpdateProperties()
    }
}
