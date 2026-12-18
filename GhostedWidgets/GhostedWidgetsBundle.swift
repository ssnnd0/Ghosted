import SwiftUI
import WidgetKit

@main
struct GhostedWidgetsBundle: WidgetBundle {
    var body: some Widget {
        GhostedStatusWidget()
        GhostedLiveActivity()
    }
}
