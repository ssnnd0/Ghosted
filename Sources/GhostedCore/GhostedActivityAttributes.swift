#if os(iOS) && canImport(ActivityKit)
import ActivityKit

/// The Live Activity (Lock Screen banner and Dynamic Island). The app starts it when a session
/// begins and ends it when the session stops; the state is the same `GhostedStatus` the widget shows.
///
/// Lives in GhostedCore so the app and the widget extension share one type: ActivityKit matches the
/// app's request to the extension's UI by this type.
public struct GhostedActivityAttributes: ActivityAttributes {
    public typealias ContentState = GhostedStatus

    public init() {}
}
#endif
