// Ghosted — iOS-only entry point.
//
// On Windows/Linux this target won't compile (it needs UIKit, AVFoundation, etc.).
// Build and test GhostedCore there instead:  swift build --target GhostedCore && swift test

#if os(iOS)
import Foundation
import UIKit
import GhostedCore

/// Two tabs, Map and Setup (docs/UI-DESIGN.md, "Structure"). Drive mode is a full-screen
/// cover presented from Map, so it has no tab bar.
@MainActor
final class RootTabBarController: UITabBarController {
    private lazy var model = AppModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let map = MapViewController(model: model)
        let setup = SetupViewController(model: model)
        let setupNav = UINavigationController(rootViewController: setup)
        setupNav.tabBarItem = setup.tabBarItem
        map.openSetup = { [weak self, weak setup] privacy in
            self?.selectedIndex = 1
            if privacy { setup?.scrollToPrivacy() } else { setup?.scrollToTop() }
        }
        viewControllers = [map, setupNav]
        tabBar.tintColor = Theme.route
    }
}

/// `@main` on the app delegate is the modern replacement for `@UIApplicationMain`
/// (SE-0383) — it synthesises the `UIApplicationMain` call. The hand-rolled version
/// needed `CommandLine.unsafeArgv`, which is internal to the stdlib overlay and is
/// therefore not accessible from app code.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let root = RootTabBarController()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
#else
// Stub entry point for non-iOS platforms so `swift build` can link the executable.
@main
struct GhostedApp {
    static func main() {
        print("Ghosted — iOS navigation & location-simulation app")
        print("This executable is a stub on non-iOS platforms.")
        print("Build and test the core library with: swift test")
    }
}
#endif
