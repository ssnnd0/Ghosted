// Ghosted — iOS-only entry point.
//
// On Windows/Linux this target won't compile (it needs UIKit, AVFoundation, etc.).
// Build and test GhostedCore there instead:  swift build --target GhostedCore && swift test

#if os(iOS)
import Foundation
import UIKit
import GhostedCore

/// `@main` on the app delegate is the modern replacement for `@UIApplicationMain`
/// (SE-0383) — it synthesises the `UIApplicationMain` call. The hand-rolled version
/// needed `CommandLine.unsafeArgv`, which is internal to the stdlib overlay and is
/// therefore not accessible from app code.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    /// Shared by the map, Drive mode and Settings.
    private var model: AppModel?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // The map is the whole app, as in Vanish and Apple Maps: Settings opens as a sheet from
        // the gear in the top bar, and Drive mode is a full-screen cover.
        let model = AppModel()
        self.model = model
        let root = MapViewController(model: model)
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
