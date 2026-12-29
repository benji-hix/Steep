import SteepPages
import UIKit

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private let lastPage = LastPage()
    private var drive: DriveConnection? { (UIApplication.shared.delegate as? AppDelegate)?.drive }
    private var pageViewController: PageViewController? { window?.rootViewController as? PageViewController }

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        // The launch screen's paper, for the moment it takes to read the page.
        window.backgroundColor = UIColor(named: "LaunchBackground")
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        self.window = window
        Task { await openLastPage() }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        pageViewController?.takeKeyboard()
        drive?.start()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        let page = pageViewController?.page
        drive?.finish { await page?.saveNow() }
    }

    private func openLastPage() async {
        do {
            let (page, unreadable) = try await lastPage.open()
            show(page)
            if let unreadable {
                pageViewController?.say("Steep can’t open “\(unreadable)”.",
                                        "The file is still there, unchanged. This is a new page.")
            }
        } catch {
            let alert = UIAlertController(
                title: "Steep can’t start a page.",
                message: "Your iPhone may be out of space. Make some room, then try again.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in
                Task { await self?.openLastPage() }
            })
            window?.rootViewController?.present(alert, animated: true)
        }
    }

    private func open(_ url: URL) async {
        let leaving = pageViewController
        leaving?.isLeaving = true
        defer { leaving?.isLeaving = false }
        let page = Page(fileURL: url)
        guard await page.openPage() else {
            pageViewController?.say("Steep can’t open that page.", "The file is still there, unchanged.")
            return
        }
        // Its last words are saved before it is let go. If they can't be, it
        // stays, and it has already said so.
        guard await leaving?.page.closePage() ?? true else {
            await page.closePage()
            pageViewController?.takeKeyboard()
            return
        }
        show(page)
    }

    private func show(_ page: Page) {
        guard let app = UIApplication.shared.delegate as? AppDelegate else { return }
        let controller = PageViewController(
            page: page, themeStore: app.themeStore, preferences: app.preferencesStore, drive: app.drive
        )
        controller.onOpen = { [weak self] url in Task { await self?.open(url) } }
        // Sync can rename the page while it is open.
        page.onMove = { [weak self] url in self?.lastPage.remember(url) }
        lastPage.remember(page.fileURL)
        window?.rootViewController?.presentedViewController?.dismiss(animated: false)
        window?.rootViewController = controller
    }
}
