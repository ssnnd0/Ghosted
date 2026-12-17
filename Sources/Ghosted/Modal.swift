// Ghosted's own modals: a compact card sheet that replaces UIAlertController everywhere.
//
// One layout does three jobs. A confirmation (icon tile, title, one line of context, stacked
// buttons), a prompt (the same plus a name field), and a menu (a grouped list of rows with
// icon tiles). The sheet is only as tall as its content, uses the same type scale and colours
// as the rest of the app, and runs its action after it has dismissed so a follow-up modal can
// present cleanly. iOS-only.

#if os(iOS)
import UIKit

@MainActor
enum Modal {

    struct Action {
        enum Style { case primary, normal, destructive, cancel }
        let title: String
        var symbol: String?
        var style: Style = .normal
        let handler: @MainActor () -> Void
    }

    /// A tappable row in a menu card.
    struct Row {
        let title: String
        let symbol: String
        var tint: UIColor? = nil
        var destructive = false
        let handler: @MainActor () -> Void
    }

    // MARK: Presenters

    /// A card with a message and stacked buttons.
    static func confirm(from host: UIViewController, symbol: String, tint: UIColor? = nil,
                        title: String, message: String?, actions: [Action]) {
        host.present(ModalViewController(symbol: symbol, tint: tint ?? Theme.route, title: title, message: message,
                                         field: nil, actions: actions, rows: []), animated: true)
    }

    /// A card with one text field. `onSubmit` gets the trimmed text, empty when left blank.
    static func prompt(from host: UIViewController, symbol: String, tint: UIColor? = nil,
                       title: String, message: String?, placeholder: String, text: String = "",
                       sentences: Bool = false,
                       confirmTitle: String = "Save", onSubmit: @escaping @MainActor (String) -> Void) {
        let field = ModalViewController.Field(placeholder: placeholder, text: text, sentences: sentences)
        let controller = ModalViewController(symbol: symbol, tint: tint ?? Theme.route, title: title, message: message,
                                             field: field, actions: [], rows: [])
        controller.submitTitle = confirmTitle
        controller.onSubmit = onSubmit
        host.present(controller, animated: true)
    }

    /// A card listing choices as rows, with a Cancel button.
    static func menu(from host: UIViewController, symbol: String, tint: UIColor? = nil,
                     title: String, message: String?, rows: [Row], onCancel: @escaping @MainActor () -> Void = {}) {
        let cancel = Action(title: "Cancel", style: .cancel, handler: onCancel)
        host.present(ModalViewController(symbol: symbol, tint: tint ?? Theme.route, title: title, message: message,
                                         field: nil, actions: [cancel], rows: rows), animated: true)
    }

    /// A failure with a single OK.
    static func error(from host: UIViewController, title: String, message: String?) {
        confirm(from: host, symbol: "exclamationmark.triangle.fill", tint: .systemOrange, title: title, message: message,
                actions: [Action(title: "OK", style: .primary, handler: {})])
    }
}

@MainActor
final class ModalViewController: UIViewController, UITextFieldDelegate, UIAdaptivePresentationControllerDelegate {

    struct Field {
        let placeholder: String
        let text: String
        let sentences: Bool
    }

    var submitTitle = "Save"
    var onSubmit: (@MainActor (String) -> Void)?

    private let symbol: String
    private let tint: UIColor
    private let headline: String
    private let message: String?
    private let field: Field?
    private let actions: [Modal.Action]
    private let rows: [Modal.Row]

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private var textField: UITextField?

    init(symbol: String, tint: UIColor, title: String, message: String?, field: Field?,
         actions: [Modal.Action], rows: [Modal.Row]) {
        self.symbol = symbol
        self.tint = tint
        self.headline = title
        self.message = message
        self.field = field
        self.actions = actions
        self.rows = rows
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityViewIsModal = true
        presentationController?.delegate = self

        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 28),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
        ])

        stack.addArrangedSubview(makeHeader())
        if let field { stack.addArrangedSubview(makeField(field)) }
        if !rows.isEmpty { stack.addArrangedSubview(makeRows()) }

        if field != nil {
            stack.addArrangedSubview(Theme.button(submitTitle, kind: .primary) { [weak self] in self?.submit() })
            stack.addArrangedSubview(Theme.button("Cancel", kind: .plain) { [weak self] in self?.close {} })
        }
        for action in actions {
            stack.addArrangedSubview(Theme.button(action.title, symbol: action.symbol, kind: Self.kind(action.style)) { [weak self] in
                self?.close(then: action.handler)
            })
        }

        if let sheet = sheetPresentationController {
            sheet.detents = [.custom { [weak self] context in
                guard let self else { return nil }
                return min(self.contentHeight(), context.maximumDetentValue * 0.85)
            }]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textField?.becomeFirstResponder()
        textField?.selectAll(nil)
    }

    private func contentHeight() -> CGFloat {
        let width = max(view.bounds.width, 320) - 40
        let fitted = stack.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                   withHorizontalFittingPriority: .required,
                                                   verticalFittingPriority: .fittingSizeLevel).height
        return fitted + 28 + 8 + view.safeAreaInsets.bottom + 16
    }

    private static func kind(_ style: Modal.Action.Style) -> Theme.ButtonKind {
        switch style {
        case .primary: return .primary
        case .destructive: return .destructive
        case .normal: return .tinted
        case .cancel: return .plain
        }
    }

    private func makeHeader() -> UIView {
        let tile = UIImageView(image: Tile.image(symbol, tint, size: 44))
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 44),
            tile.heightAnchor.constraint(equalToConstant: 44),
        ])
        let title = Theme.label(headline, .body, .semibold)
        title.accessibilityTraits = .header
        let texts = UIStackView(arrangedSubviews: [title])
        texts.axis = .vertical
        texts.spacing = 3
        if let message, !message.isEmpty {
            texts.addArrangedSubview(Theme.label(message, .footnote, color: .secondaryLabel))
        }
        let header = UIStackView(arrangedSubviews: [tile, texts])
        header.alignment = .center
        header.spacing = 14
        return header
    }

    private func makeField(_ spec: Field) -> UIView {
        let input = UITextField()
        input.placeholder = spec.placeholder
        input.text = spec.text
        input.font = Theme.font(.body)
        input.autocapitalizationType = spec.sentences ? .sentences : .words
        input.returnKeyType = .done
        input.clearButtonMode = .whileEditing
        input.delegate = self
        input.accessibilityLabel = spec.placeholder
        input.translatesAutoresizingMaskIntoConstraints = false
        textField = input

        let box = UIView()
        box.backgroundColor = .secondarySystemBackground
        box.layer.cornerRadius = 12
        box.layer.cornerCurve = .continuous
        box.addSubview(input)
        NSLayoutConstraint.activate([
            input.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            input.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            input.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            input.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
        ])
        return box
    }

    private func makeRows() -> UIView {
        let list = UIStackView()
        list.axis = .vertical
        list.backgroundColor = .secondarySystemBackground
        list.layer.cornerRadius = 14
        list.layer.cornerCurve = .continuous
        list.clipsToBounds = true
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = UIView()
                line.backgroundColor = .separator
                line.translatesAutoresizingMaskIntoConstraints = false
                line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                list.addArrangedSubview(line)
            }
            var config = UIButton.Configuration.plain()
            config.title = row.title
            config.image = Tile.image(row.symbol, row.destructive ? Theme.danger : (row.tint ?? Theme.route), size: 28)
            config.imagePadding = 12
            config.baseForegroundColor = row.destructive ? Theme.danger : .label
            config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = Theme.font(.subheadline)
                return attributes
            }
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.close(then: row.handler)
            })
            button.contentHorizontalAlignment = .leading
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
            list.addArrangedSubview(button)
        }
        return list
    }

    // MARK: Actions

    private func submit() {
        let text = (textField?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let handler = onSubmit
        close { handler?(text) }
    }

    /// Dismiss first, then run the action, so an action that presents something else isn't
    /// competing with this sheet's dismissal.
    private func close(then action: @escaping @MainActor () -> Void) {
        view.endEditing(true)
        dismiss(animated: true) { action() }
    }

    /// Swiping the card down counts as Cancel.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        actions.first { $0.style == .cancel }?.handler()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        return true
    }
}
#endif
