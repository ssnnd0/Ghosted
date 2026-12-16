// Mode tiles for the bottom sheet and Google-Maps-style "Explore nearby" suggestions.
// iOS-only.

#if os(iOS)
import GhostedCore
import MapKit
import UIKit

// MARK: - Mode tiles

/// Teleport, Walk, Fly and Drive as four equal tiles, icon above label. Unlike a segmented
/// control the labels never wrap or truncate, whatever the screen width.
@MainActor
enum ModeTiles {
    static func make(selected: LocationMode?, onSelect: @escaping @MainActor (LocationMode) -> Void) -> UIView {
        let tiles = LocationMode.allCases.map { mode in
            tile(mode, isSelected: mode == selected) { onSelect(mode) }
        }
        let row = UIStackView(arrangedSubviews: tiles)
        row.spacing = 8
        row.distribution = .fillEqually
        row.accessibilityLabel = "How to move"
        return row
    }

    private static func tile(_ mode: LocationMode, isSelected: Bool,
                             action: @escaping @MainActor () -> Void) -> UIView {
        let tile = UIView()
        tile.backgroundColor = isSelected ? Theme.route : .tertiarySystemFill
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        let foreground: UIColor = isSelected ? .white : .label

        let icon = UIImageView(image: UIImage(systemName: mode.symbol))
        icon.tintColor = isSelected ? .white : Theme.route
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
        let title = Theme.label(mode.title, .caption1, .medium, color: foreground, lines: 1)
        title.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [icon, title])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: tile.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: tile.trailingAnchor, constant: -4),
        ])
        tile.isAccessibilityElement = true
        tile.accessibilityLabel = mode.title
        tile.accessibilityTraits = isSelected ? [.button, .selected] : .button
        tile.addGestureRecognizer(ClosureTap(action))
        return tile
    }
}

// MARK: - Suggested places

/// What to suggest, as Google Maps does under its search bar.
enum PlaceCategory: CaseIterable {
    case food, coffee, gas, groceries, parks, hotels, attractions

    var title: String {
        switch self {
        case .food: return "Restaurants"
        case .coffee: return "Coffee"
        case .gas: return "Gas"
        case .groceries: return "Groceries"
        case .parks: return "Parks"
        case .hotels: return "Hotels"
        case .attractions: return "Things to do"
        }
    }

    var symbol: String {
        switch self {
        case .food: return "fork.knife"
        case .coffee: return "cup.and.saucer.fill"
        case .gas: return "fuelpump.fill"
        case .groceries: return "cart.fill"
        case .parks: return "tree.fill"
        case .hotels: return "bed.double.fill"
        case .attractions: return "star.fill"
        }
    }

    /// What is typed into Apple's local search.
    var query: String {
        switch self {
        case .food: return "restaurants"
        case .coffee: return "coffee"
        case .gas: return "gas stations"
        case .groceries: return "grocery stores"
        case .parks: return "parks"
        case .hotels: return "hotels"
        case .attractions: return "tourist attractions"
        }
    }
}

struct NearbyPlace {
    let name: String
    let subtitle: String
    let coordinate: Coordinate
    let distance: Double
}

/// Looks places up with Apple's local search around a point. Only the category word and the
/// map area go to Apple, as with search. Results are cached per category and ~1 km cell so
/// redrawing the sheet does not search again.
@MainActor
final class NearbyPlacesProvider {
    private var cache: [String: [NearbyPlace]] = [:]

    func places(_ category: PlaceCategory, near centre: Coordinate) async -> [NearbyPlace] {
        let key = "\(category.query)|\((centre.latitude * 100).rounded())|\((centre.longitude * 100).rounded())"
        if let hit = cache[key] { return hit }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = category.query
        request.region = MKCoordinateRegion(center: centre.cl, latitudinalMeters: 4000, longitudinalMeters: 4000)
        guard let response = try? await MKLocalSearch(request: request).start() else { return [] }
        let found = response.mapItems.compactMap { item -> NearbyPlace? in
            guard let name = item.name, !name.isEmpty else { return nil }
            let coordinate = item.placemark.coordinate.ghosted
            return NearbyPlace(name: name, subtitle: item.placemark.title ?? "", coordinate: coordinate,
                               distance: Geo.haversine(centre, coordinate))
        }
        .sorted { $0.distance < $1.distance }
        let top = Array(found.prefix(5))
        cache[key] = top
        return top
    }
}

/// The "Explore nearby" block: a row of category chips and the closest matches under it.
@MainActor
final class NearbyPlacesView: UIStackView {
    private let provider: NearbyPlacesProvider
    private let centre: () -> Coordinate
    private let onDirections: (NearbyPlace) -> Void
    private let onTeleport: (NearbyPlace) -> Void
    private let results = UIStackView()
    private var selected: PlaceCategory
    private var loadTask: Task<Void, Never>?
    private let chipRow = UIStackView()

    init(provider: NearbyPlacesProvider, selected: PlaceCategory, centre: @escaping () -> Coordinate,
         onSelect: @escaping (PlaceCategory) -> Void,
         onDirections: @escaping (NearbyPlace) -> Void, onTeleport: @escaping (NearbyPlace) -> Void) {
        self.provider = provider
        self.selected = selected
        self.centre = centre
        self.onDirections = onDirections
        self.onTeleport = onTeleport
        super.init(frame: .zero)
        axis = .vertical
        spacing = 8
        addArrangedSubview(sectionHeader("Explore nearby"))

        chipRow.spacing = 8
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(chipRow)
        NSLayoutConstraint.activate([
            chipRow.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            chipRow.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            chipRow.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            chipRow.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            chipRow.heightAnchor.constraint(equalTo: scroll.heightAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 36),
        ])
        addArrangedSubview(scroll)

        results.axis = .vertical
        results.spacing = 2
        addArrangedSubview(results)
        buildChips(onSelect: onSelect)
        load()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildChips(onSelect: @escaping (PlaceCategory) -> Void) {
        for category in PlaceCategory.allCases {
            var config = category == selected ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
            config.title = category.title
            config.image = UIImage(systemName: category.symbol)
            config.imagePadding = 6
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1)
            config.cornerStyle = .capsule
            config.baseForegroundColor = category == selected ? .white : .label
            if category == selected { config.baseBackgroundColor = Theme.route }
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = Theme.font(.caption1, .medium)
                return outgoing
            }
            let chip = PressableButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self, category != self.selected else { return }
                self.selected = category
                onSelect(category)
                self.rebuildChips(onSelect: onSelect)
                self.load()
            })
            chip.translatesAutoresizingMaskIntoConstraints = false
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
            chip.accessibilityLabel = category.title
            chip.accessibilityTraits = category == selected ? [.button, .selected] : .button
            chipRow.addArrangedSubview(chip)
        }
    }

    private func rebuildChips(onSelect: @escaping (PlaceCategory) -> Void) {
        for view in chipRow.arrangedSubviews {
            view.removeFromSuperview()
        }
        buildChips(onSelect: onSelect)
    }

    private func load() {
        loadTask?.cancel()
        setResults([infoRow(symbol: "magnifyingglass", tint: .secondaryLabel,
                            title: "Looking for \(selected.title.lowercased())…", detail: nil)])
        let category = selected
        let origin = centre()
        loadTask = Task { [weak self] in
            guard let self else { return }
            let places = await self.provider.places(category, near: origin)
            guard !Task.isCancelled else { return }
            if places.isEmpty {
                self.setResults([infoRow(symbol: "mappin.slash", tint: .secondaryLabel,
                                         title: "Nothing found nearby",
                                         detail: "Search needs the network. Try another category.")])
            } else {
                self.setResults(places.map { self.row($0) })
            }
        }
    }

    private func setResults(_ rows: [UIView]) {
        for view in results.arrangedSubviews {
            view.removeFromSuperview()
        }
        rows.forEach { results.addArrangedSubview($0) }
    }

    private func row(_ place: NearbyPlace) -> UIView {
        let info = infoRow(symbol: selected.symbol, tint: Theme.route, title: place.name,
                           detail: [Format.distance(place.distance), place.subtitle]
                               .filter { !$0.isEmpty }.joined(separator: " · "))
        info.accessibilityTraits = .button
        info.addGestureRecognizer(ClosureTap { [onDirections] in onDirections(place) })
        let jump = Theme.roundButton(symbol: "scope", label: "Teleport to \(place.name)") { [onTeleport] in
            onTeleport(place)
        }
        jump.tintColor = Theme.simulated
        let row = UIStackView(arrangedSubviews: [info, jump])
        row.spacing = 4
        row.alignment = .center
        return row
    }
}
#endif
