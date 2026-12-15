// Alternate home-screen icons and the picker for them. iOS-only.
//
// The alternate icons are original artwork in a generic "maps app" style. They are not the
// Google Maps or Apple Maps logos, which are those companies' trademarks, and they are not
// copied from them (see Tools/make-alternate-icons.py).
//
// Alternates are declared in Info.plist (CFBundleAlternateIcons) as loose PNG files in the app
// bundle. iOS shows its own confirmation when the icon changes, and the label under the icon
// stays "Ghosted": iOS has no API to change an app's name.

#if os(iOS)
import UIKit
import GhostedCore

@MainActor
struct AppIconChoice {
    /// `nil` is the primary icon.
    let name: String?
    let title: String
    let detail: String
    /// File prefix of the loose PNG for the preview (also the Info.plist icon file name).
    let preview: String?

    static let all: [AppIconChoice] = [
        AppIconChoice(name: nil, title: "Ghosted", detail: "The default icon.", preview: nil),
        AppIconChoice(name: "Atlas", title: "Atlas", detail: "A folded paper map with a pin.", preview: "AtlasIcon"),
        AppIconChoice(name: "Grid", title: "Grid", detail: "A navy street grid with a pin.", preview: "GridIcon"),
        AppIconChoice(name: "Route", title: "Route", detail: "A winding route between two stops.", preview: "RouteIcon"),
        AppIconChoice(name: "Prism", title: "Prism", detail: "A colour-sweep pin.", preview: "PrismIcon"),
        AppIconChoice(name: "Roads", title: "Roads", detail: "Pastel map blocks and a blue arrow.", preview: "RoadsIcon"),
        AppIconChoice(name: "Folded", title: "Folded", detail: "A folded map with a red pin.", preview: "FoldedIcon"),
        AppIconChoice(name: "Sky", title: "Sky", detail: "A white pin on cyan.", preview: "SkyIcon"),
    ]

    /// The primary icon's file name from Info.plist, for the picker preview.
    static var primaryPreviewName: String? {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        return (primary?["CFBundleIconFiles"] as? [String])?.last
    }

    var image: UIImage {
        let file = preview ?? Self.primaryPreviewName
        if let file, let image = UIImage(named: file) { return Self.rounded(image) }
        return Tile.image("eye.slash.fill", Theme.route, size: 60)
    }

    /// Home-screen corner radius, so a square PNG reads as an icon in the list.
    private static func rounded(_ image: UIImage, size: CGFloat = 60) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        return UIGraphicsImageRenderer(size: rect.size).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: size * 0.225).addClip()
            image.draw(in: rect)
        }
    }
}

@MainActor
final class AppIconViewController: UITableViewController {

    init() {
        super.init(style: .insetGrouped)
        title = "App icon"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    /// Display name of the icon in use.
    static var currentTitle: String {
        let name = UIApplication.shared.alternateIconName
        return AppIconChoice.all.first { $0.name == name }?.title ?? "Ghosted"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        AppIconChoice.all.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        UIApplication.shared.supportsAlternateIcons
            ? "These look like ordinary map apps but are Ghosted's own artwork, not the Google Maps or Apple Maps logos. " +
              "iOS keeps the name \"Ghosted\" under the icon and shows a notice when the icon changes."
            : "This build can't change its icon."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let choice = AppIconChoice.all[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = choice.title
        content.secondaryText = choice.detail
        content.textProperties.font = Theme.font(.footnote, .medium)
        content.secondaryTextProperties.font = Theme.font(.caption1)
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = choice.image
        content.imageToTextPadding = 14
        cell.contentConfiguration = content
        cell.accessoryType = choice.name == UIApplication.shared.alternateIconName ? .checkmark : .none
        cell.accessibilityTraits = .button
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let choice = AppIconChoice.all[indexPath.row]
        guard UIApplication.shared.supportsAlternateIcons else { return }
        guard choice.name != UIApplication.shared.alternateIconName else { return }
        Task { [weak self] in
            do {
                try await UIApplication.shared.setAlternateIconName(choice.name)
            } catch {
                let alert = UIAlertController(title: "Couldn't change the icon",
                                              message: "\(error.localizedDescription)\n\nIcons added by a build other than the Xcode project aren't included.",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .cancel))
                self?.present(alert, animated: true)
            }
            self?.tableView.reloadData()
        }
    }
}
#endif
