import SwiftUI

@main
struct GhostedUpdaterApp: App {
    @StateObject private var model = UpdaterModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
