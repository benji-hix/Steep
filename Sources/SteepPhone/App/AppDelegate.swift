import SteepCore
import UIKit

/// Owns the app-wide stores and the launch order, as the Mac's delegate does.
@main
@MainActor
final class AppDelegate: UIResponder, UIApplicationDelegate {
    let themeStore = ThemeStore()
    let preferencesStore = PreferencesStore()
    let drive = DriveConnection()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Before any page is built: faces are recognised by font name.
        SteepFont.register()
        return true
    }
}
