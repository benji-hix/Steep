import SteepCore
import SteepPages
import SwiftUI
import UIKit

/// One page on the theme's paper, ready to type on as soon as it is on screen.
final class PageViewController: UIViewController {
    let page: Page
    let textView: PageTextView

    /// Another page is about to take this one's place, so nothing more is
    /// asked or typed here.
    var isLeaving = false

    /// Opens another page in place of this one.
    var onOpen: ((URL) -> Void)?

    private let themeStore: ThemeStore
    private let preferences: PreferencesStore
    private let drive: DriveConnection

    /// Paper left between the words and the edge of a narrow display.
    private static let sideMargin: CGFloat = 32

    /// `page` is already open, so nothing typed can be replaced by its contents.
    init(page: Page, themeStore: ThemeStore, preferences: PreferencesStore, drive: DriveConnection) {
        self.page = page
        textView = PageTextView(container: page.makeTextContainer())
        self.themeStore = themeStore
        self.preferences = preferences
        self.drive = drive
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
        page.textView = textView
        page.onReload = { [weak self] in self?.setNeedsUpdateProperties() }
        page.onProtectedEdit = { [weak self] in self?.askToEditProtected() }
        textView.delegate = self
        textView.selectedRange = NSRange(location: textView.textStorage.length, length: 0)
        watchForFailedSaves()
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

    // MARK: - Settings

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(title: "Settings", action: #selector(showSettings), input: ",", modifierFlags: .command)]
    }

    @objc private func showSettings() {
        guard presentedViewController == nil else { return }
        let settings = UIHostingController(rootView: SettingsView(drive: drive) { [weak self] in
            self?.dismiss(animated: true) { self?.takeKeyboard() }
        })
        settings.presentationController?.delegate = self
        present(settings, animated: true)
    }

    // MARK: - When a save fails

    private var hasWarned = false

    private func watchForFailedSaves() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(pageStateChanged), name: UIDocument.stateChangedNotification, object: page
        )
    }

    /// Once per run of failures: UIDocument keeps trying, and says so each time.
    @objc private func pageStateChanged() {
        guard page.documentState.contains(.savingError) else {
            hasWarned = false
            return
        }
        guard !hasWarned, presentedViewController == nil else { return }
        hasWarned = true
        say("This page isn’t saved yet.",
            "Your iPhone may be out of space. Steep keeps trying, so leave it open until there is room.")
    }

    /// Something the writer needs to know, then back to the page.
    func say(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.takeKeyboardSoon() })
        present(alert, animated: true)
    }

    /// The alert is still on screen when its button's action runs.
    private func takeKeyboardSoon() {
        Task { takeKeyboard() }
    }
}

// MARK: - Files Steep can't save back exactly

extension PageViewController: UITextViewDelegate {
    /// The edit is dropped while the writer decides; Edit Anyway lets the next
    /// one through.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !isLeaving else { return false }
        guard page.isProtected else { return true }
        askToEditProtected()
        return false
    }

    private func askToEditProtected() {
        guard presentedViewController == nil, !isLeaving else { return }
        let alert = UIAlertController(
            title: "Steep can’t save this file back exactly as it is.",
            message: """
                Editing it here rewrites the file in Steep’s own format, which can change what Steep doesn’t \
                support, such as links, code or line endings. Duplicate leaves the original untouched.
                """,
            preferredStyle: .alert
        )
        let duplicate = UIAlertAction(title: "Duplicate", style: .default) { [weak self] _ in
            Task { self?.duplicate() }
        }
        alert.addAction(duplicate)
        alert.addAction(UIAlertAction(title: "Edit Anyway", style: .default) { [weak self] _ in
            self?.page.editAnyway()
            self?.takeKeyboardSoon()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.page.discardEdits()
            self?.takeKeyboardSoon()
        })
        alert.preferredAction = duplicate
        present(alert, animated: true)
    }

    func duplicate() {
        do {
            let copy = try page.duplicate()
            // The copy has them, and the original stays as its file is.
            page.discardEdits()
            onOpen?(copy)
        } catch {
            say("Steep can’t make a copy.", "Your iPhone may be out of space. The original is unchanged.")
        }
    }
}

extension PageViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { takeKeyboard() }
}
