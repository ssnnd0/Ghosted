// Scheduled trips: the reminder notification and the "pick a time" screen. iOS-only.

#if os(iOS)
import UIKit
import UserNotifications
import GhostedCore

/// Posts one local reminder per scheduled trip. iOS will not launch Ghosted by itself, so the
/// reminder is what brings the user back; the trip then starts as soon as the app is open.
enum TripNotifier {
    static func schedule(_ trip: ScheduledTrip) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Time to start \(trip.name)"
            content.body = "Open Ghosted to begin the \(trip.mode.title.lowercased())."
            content.sound = .default
            let wait = max(1, trip.startAt.timeIntervalSinceNow)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
            center.add(UNNotificationRequest(identifier: trip.id.uuidString, content: content, trigger: trigger))
        }
    }

    static func cancel(_ id: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id.uuidString])
    }
}

/// Choose how to move and when, for a destination already picked.
@MainActor
final class ScheduleViewController: UIViewController {
    private let model: AppModel
    private let name: String
    private let destination: Coordinate
    private let onSaved: () -> Void
    private let modes = LocationMode.allCases
    private let picker = UIDatePicker()
    private let segments: UISegmentedControl

    init(model: AppModel, name: String, destination: Coordinate, onSaved: @escaping () -> Void) {
        self.model = model
        self.name = name
        self.destination = destination
        self.onSaved = onSaved
        self.segments = UISegmentedControl(items: LocationMode.allCases.map(\.title))
        super.init(nibName: nil, bundle: nil)
        title = "Schedule"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })

        let heading = Theme.label(name, .headline, .semibold)
        let place = Theme.label(Format.coordinate(destination), .caption1, color: .secondaryLabel)
        segments.selectedSegmentIndex = modes.firstIndex(of: model.mode == .teleport ? .teleport : model.mode) ?? 0
        segments.accessibilityLabel = "How to move"
        picker.datePickerMode = .dateAndTime
        picker.preferredDatePickerStyle = .inline
        picker.minimumDate = Date().addingTimeInterval(60)
        picker.date = Date().addingTimeInterval(15 * 60)
        picker.accessibilityLabel = "Start time"
        let note = Theme.label(
            "iOS can't open Ghosted by itself. You'll get a reminder at the time, and the trip starts as soon as the app is open (up to 15 minutes late).",
            .caption1, color: .secondaryLabel)
        let save = Theme.button("Schedule", symbol: "clock.badge.checkmark", kind: .primary) { [weak self] in
            self?.save()
        }

        let stack = UIStackView(arrangedSubviews: [heading, place, segments, picker, note, save])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
    }

    private func save() {
        guard segments.selectedSegmentIndex >= 0 else { return }
        do {
            try model.scheduleTrip(name: name, mode: modes[segments.selectedSegmentIndex],
                                   destination: destination, at: picker.date)
            dismiss(animated: true) { [onSaved] in onSaved() }
        } catch {
            let alert = UIAlertController(title: "Couldn't schedule",
                                          message: (error as? LocalizedError)?.errorDescription ?? "\(error)",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }
}
#endif
