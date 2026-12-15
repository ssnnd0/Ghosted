// Search-as-you-type for the From and To fields: Apple's place completions plus saved pins
// matched with spelling tolerance. iOS-only.

#if os(iOS)
import GhostedCore
import MapKit
import UIKit

/// One row under the search fields.
struct PlaceSuggestion {
    enum Source {
        case current
        case saved(SavedLocation)
        case apple(MKLocalSearchCompletion)
    }

    let title: String
    let subtitle: String
    let symbol: String
    let source: Source
}

/// Turns what someone is typing into suggestions. Saved pins match locally, typos and all,
/// through `PlaceMatcher`; Apple's completer supplies addresses and businesses and is itself
/// forgiving of misspellings. Only the typed text and map area go to Apple, as with search.
@MainActor
final class PlaceSuggester: NSObject, MKLocalSearchCompleterDelegate {
    private let completer = MKLocalSearchCompleter()
    private var query = ""
    private var saved: [PlaceSuggestion] = []
    private var apple: [MKLocalSearchCompletion] = []

    /// Called with fresh rows whenever either source changes.
    var onUpdate: (@MainActor ([PlaceSuggestion]) -> Void)?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    /// Starts matching `text` near `region`. Empty text clears the list.
    func update(_ text: String, near region: MKCoordinateRegion, places: [SavedLocation], offerCurrent: Bool) {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        saved = []
        if offerCurrent, query.isEmpty || PlaceMatcher.score(query: query, candidate: "Current location") != nil {
            saved.append(PlaceSuggestion(title: "Current location", subtitle: "Where the phone is now",
                                         symbol: "location.fill", source: .current))
        }
        if !query.isEmpty {
            let ranked = PlaceMatcher.rank(query: query, candidates: places.map(\.name))
            saved += ranked.prefix(3).map { match in
                let place = places[match.index]
                return PlaceSuggestion(title: place.name, subtitle: "Saved · " + Format.coordinate(place.coordinate),
                                       symbol: place.resolvedKind.symbol, source: .saved(place))
            }
        }
        if query.count >= 2 {
            completer.region = region
            completer.queryFragment = query
        } else {
            apple = []
            completer.cancel()
        }
        publish()
    }

    func clear() {
        query = ""
        saved = []
        apple = []
        completer.cancel()
        publish()
    }

    /// Where a chosen row is. Apple rows need one more lookup.
    func resolve(_ suggestion: PlaceSuggestion, current: Coordinate) async throws -> Coordinate? {
        switch suggestion.source {
        case .current: return current
        case .saved(let place): return place.coordinate
        case .apple(let completion):
            let response = try await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
            return response.mapItems.first?.placemark.coordinate.ghosted
        }
    }

    private func publish() {
        let names = Set(saved.map { $0.title.lowercased() })
        let rows = apple
            .filter { !names.contains($0.title.lowercased()) }
            .prefix(6)
            .map { PlaceSuggestion(title: $0.title, subtitle: $0.subtitle,
                                   symbol: $0.subtitle.isEmpty ? "magnifyingglass" : "mappin.circle.fill",
                                   source: .apple($0)) }
        onUpdate?(saved + rows)
    }

    // MARK: MKLocalSearchCompleterDelegate

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        // Read the results here, then hand only them to the main actor; the completer itself must not
        // cross the isolation boundary.
        nonisolated(unsafe) let results = completer.results
        MainActor.assumeIsolated {
            self.apple = results
            self.publish()
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) {
        MainActor.assumeIsolated {
            self.apple = []
            self.publish()
        }
    }
}

/// The list of suggestion rows shown in the sheet while a field is being edited.
final class SuggestionsView: UIStackView {
    var onChoose: ((PlaceSuggestion) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 0
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ suggestions: [PlaceSuggestion]) {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        isHidden = suggestions.isEmpty
        for (i, suggestion) in suggestions.enumerated() {
            if i > 0 { addArrangedSubview(separator()) }
            addArrangedSubview(row(suggestion))
        }
    }

    private func row(_ suggestion: PlaceSuggestion) -> UIView {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
        let button = PressableButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.onChoose?(suggestion)
        })
        let icon = UIImageView(image: UIImage(systemName: suggestion.symbol))
        icon.tintColor = Theme.route
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let title = Theme.label(suggestion.title, .footnote, .semibold, lines: 1)
        let subtitle = Theme.label(suggestion.subtitle, .caption1, color: .secondaryLabel, lines: 1)
        let text = UIStackView(arrangedSubviews: [title, subtitle])
        text.axis = .vertical
        text.spacing = 1
        subtitle.isHidden = suggestion.subtitle.isEmpty
        let row = UIStackView(arrangedSubviews: [icon, text])
        row.spacing = 10
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: button.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        button.accessibilityLabel = suggestion.subtitle.isEmpty
            ? suggestion.title : "\(suggestion.title), \(suggestion.subtitle)"
        return button
    }
}
#endif
