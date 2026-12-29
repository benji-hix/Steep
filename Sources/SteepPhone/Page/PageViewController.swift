import SteepCore
import SwiftUI
import UIKit

/// One page on the theme's paper, ready to type on as soon as it is on screen.
final class PageViewController: UIViewController {
    let textView = PageTextView()

    private let themeStore: ThemeStore
    private let preferences: PreferencesStore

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
        style.restyleStale(in: textView.textStorage)
        textView.typingAttributes = style.restyled(textView.typingAttributes)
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
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        // With a Bluetooth keyboard the page reaches the bottom of the display;
        // without one it ends at the on-screen keyboard.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        let safe = view.safeAreaLayoutGuide
        let fill = textView.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -2 * Self.sideMargin)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            textView.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            textView.widthAnchor.constraint(lessThanOrEqualToConstant: preferences.columnWidth.maxPoints),
            textView.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -2 * Self.sideMargin),
            fill,
        ])
    }
}
