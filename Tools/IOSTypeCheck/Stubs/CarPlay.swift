// Stub CarPlay for the type-check harness. NOT part of any shipped product.
// Only the surface Sources/Ghosted/CarPlay.swift uses.
//
// Fidelity notes:
//   * The CarPlay classes and delegate protocols are main-actor isolated in the SDK, so they are
//     here too; a conforming type that forgot @MainActor would pass on an unisolated stub and fail
//     the real build.
//   * Delegate methods that Apple declares optional carry default implementations.

@_exported import MapKit

@MainActor open class CPWindow: UIWindow {}

@MainActor open class CPTemplateApplicationScene: UIScene {}

@MainActor open class CPTemplate: NSObject {
    open var userInfo: Any?
}

@MainActor open class CPBarButton: NSObject {
    public init(title: String, handler: ((CPBarButton) -> Void)? = nil) {}
}

@MainActor open class CPListItem: NSObject {
    public init(text: String?, detailText: String?) {}
    open var userInfo: Any?
    open var handler: ((any CPSelectableListItem, @escaping () -> Void) -> Void)?
}

@MainActor public protocol CPSelectableListItem: NSObjectProtocol {}
extension CPListItem: CPSelectableListItem {}

@MainActor open class CPListSection: NSObject {
    public init(items: [CPListItem]) {}
}

@MainActor open class CPListTemplate: CPTemplate {
    public init(title: String?, sections: [CPListSection]) {}
}

@MainActor public protocol CPSearchTemplateDelegate: NSObjectProtocol {
    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
                        completionHandler: @escaping ([CPListItem]) -> Void)
    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void)
}

@MainActor open class CPSearchTemplate: CPTemplate {
    public override init() {}
    open weak var delegate: (any CPSearchTemplateDelegate)?
}

@MainActor open class CPInterfaceController: NSObject {
    open func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool, completion: ((Bool, Error?) -> Void)?) {}
    open func pushTemplate(_ templateToPush: CPTemplate, animated: Bool, completion: ((Bool, Error?) -> Void)?) {}
    open func popToRootTemplate(animated: Bool, completion: ((Bool, Error?) -> Void)?) {}
}

@MainActor public protocol CPTemplateApplicationSceneDelegate: UISceneDelegate {
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController,
                                  to window: CPWindow)
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController,
                                  from window: CPWindow)
}

public struct CPTripPreviewTextConfiguration {}

@MainActor open class CPRouteChoice: NSObject {
    public init(summaryVariants: [String], additionalInformationVariants: [String], selectionSummaryVariants: [String]) {}
    open var userInfo: Any?
}

@MainActor open class CPTrip: NSObject {
    public init(origin: MKMapItem, destination: MKMapItem, routeChoices: [CPRouteChoice]) {}
}

@MainActor open class CPTravelEstimates: NSObject {
    public init(distanceRemaining: Measurement<UnitLength>, timeRemaining: TimeInterval) {}
}

@MainActor open class CPManeuver: NSObject {
    public override init() {}
    open var instructionVariants: [String] = []
    open var symbolImage: UIImage?
}

@MainActor open class CPNavigationSession: NSObject {
    open var upcomingManeuvers: [CPManeuver] = []
    open func updateEstimates(_ estimates: CPTravelEstimates, for maneuver: CPManeuver) {}
    open func finishTrip() {}
    open func cancelTrip() {}
}

@MainActor public protocol CPMapTemplateDelegate: NSObjectProtocol {
    func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice)
    func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice)
    func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate)
}
extension CPMapTemplateDelegate {
    public func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice) {}
    public func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {}
    public func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {}
}

@MainActor open class CPMapTemplate: CPTemplate {
    public override init() {}
    open weak var mapDelegate: (any CPMapTemplateDelegate)?
    open var leadingNavigationBarButtons: [CPBarButton] = []
    open var trailingNavigationBarButtons: [CPBarButton] = []
    open func showTripPreviews(_ tripPreviews: [CPTrip], textConfiguration: CPTripPreviewTextConfiguration?) {}
    open func hideTripPreviews() {}
    open func startNavigationSession(for trip: CPTrip) -> CPNavigationSession { CPNavigationSession() }
    open func updateTravelEstimates(_ estimates: CPTravelEstimates, forTrip trip: CPTrip) {}
}
