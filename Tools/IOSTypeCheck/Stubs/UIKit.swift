// Stub UIKit for the Linux/macOS type-check harness. NOT part of any shipped product.
//
// It exists so `swiftc -typecheck` can check the app layer (Sources/Ghosted, Sources/Alerts) on a
// host with no iOS SDK. Only the surface those files actually touch is declared. Fidelity rules
// applied here, learned the hard way:
//
//   * The real SDK marks UIKit @MainActor. UIView, UIViewController, UIFont and friends are marked
//     accordingly, otherwise actor-isolation errors are silently missed.
//   * `UILabel.font` is `UIFont!` (IUO), not `UIFont?` — an Optional breaks the leading-dot lookup
//     that the screens use (`.preferredFont(forTextStyle: .body)`).
//   * `preferredFont(forTextStyle:)` and `monospacedSystemFont(ofSize:weight:)` are statics on
//     UIFont, not on UILabel.
//   * NSLayoutDimension needs the anchor-form overloads as well as the constant-form ones
//     (`constraint(lessThanOrEqualTo:constant:)` vs `constraint(lessThanOrEqualToConstant:)`).
//   * `UIButton(configuration:primaryAction:)` is a *convenience* init, so a subclass that adds
//     no initialisers (PressableButton) inherits it. Declaring it designated would hide that.
//   * UIColor, UIFont and UIImage are Sendable in the real SDK; the stubs say so, or captures of
//     them in `@Sendable` closures would report false errors.
//   * Animation and action closures are declared as plain `() -> Void`. The callers pass closure
//     literals, which take on whatever isolation the real SDK declares.
//
// `Selector` is declared locally because corelibs-Foundation has no Objective-C runtime on Linux.

@_exported import Foundation
import LinkPresentation
@_exported import UniformTypeIdentifiers

public struct Selector: Hashable, Sendable { public init() {} }

// MARK: - Geometry (CoreGraphics on Apple platforms)

public struct CGColor: Sendable {}
public struct CGAffineTransform: Sendable {
    public init() {}
    public init(scaleX: CGFloat, y: CGFloat) {}
    public init(translationX: CGFloat, y: CGFloat) {}
    public static let identity = CGAffineTransform()
}
public enum CGLineCap: Int32, Sendable { case butt, round, square }
public enum CGLineJoin: Int32, Sendable { case miter, round, bevel }

public struct UIEdgeInsets: Sendable {
    public var top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat
    public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
}
public struct NSDirectionalEdgeInsets: Sendable {
    public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {}
}

extension IndexPath {
    public init(row: Int, section: Int) { self.init(indexes: [section, row]) }
    public var row: Int { self[1] }
    public var section: Int { self[0] }
}

extension NSAttributedString.Key {
    public static let font = NSAttributedString.Key(rawValue: "NSFont")
}

// MARK: - Colour, traits

public enum UIUserInterfaceStyle: Int, Sendable { case unspecified, light, dark }

/// Immutable and Sendable on device, so dynamic colour providers can read it off the main actor.
public struct UIContentSizeCategory: Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let large = UIContentSizeCategory(rawValue: "UICTContentSizeCategoryL")
}

open class UITraitCollection: NSObject, @unchecked Sendable {
    public override init() { super.init() }
    public convenience init(preferredContentSizeCategory: UIContentSizeCategory) { self.init() }
    open var userInterfaceStyle: UIUserInterfaceStyle { .unspecified }
}

public struct UIColor: Sendable, Equatable {
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    public init(white: CGFloat, alpha: CGFloat) {}
    public init(dynamicProvider: @escaping @Sendable (UITraitCollection) -> UIColor) {}
    private init() {}
    public func withAlphaComponent(_ alpha: CGFloat) -> UIColor { self }
    public static let systemBackground = UIColor()
    public static let secondarySystemBackground = UIColor()
    public static let tertiarySystemFill = UIColor()
    public static let systemGray6 = UIColor()
    public static let separator = UIColor()
    public static let label = UIColor()
    public static let secondaryLabel = UIColor()
    public static let tertiaryLabel = UIColor()
    public static let systemOrange = UIColor()
    public static let systemRed = UIColor()
    public static let systemBlue = UIColor()
    public static let systemIndigo = UIColor()
    public static let systemGreen = UIColor()
    public static let systemGray = UIColor()
    public static let white = UIColor()
    public static let black = UIColor()
    public static let clear = UIColor()
    public static let systemPink = UIColor()
    public static let systemTeal = UIColor()
    public static let systemPurple = UIColor()
    public static let systemGroupedBackground = UIColor()
    public func setFill() {}
    public var cgColor: CGColor { CGColor() }
}

// MARK: - Layout

public class NSLayoutAnchor<T: AnyObject>: NSObject {
    public func constraint(equalTo anchor: NSLayoutAnchor<T>, constant: CGFloat = 0) -> NSLayoutConstraint { NSLayoutConstraint() }
    public func constraint(greaterThanOrEqualTo anchor: NSLayoutAnchor<T>, constant: CGFloat = 0) -> NSLayoutConstraint { NSLayoutConstraint() }
    public func constraint(lessThanOrEqualTo anchor: NSLayoutAnchor<T>, constant: CGFloat = 0) -> NSLayoutConstraint { NSLayoutConstraint() }
}
public final class NSLayoutXAxisAnchor: NSLayoutAnchor<NSLayoutXAxisAnchor> {}
public final class NSLayoutYAxisAnchor: NSLayoutAnchor<NSLayoutYAxisAnchor> {}
public final class NSLayoutDimension: NSLayoutAnchor<NSLayoutDimension> {
    public func constraint(equalToConstant c: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
    public func constraint(greaterThanOrEqualToConstant c: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
    public func constraint(lessThanOrEqualToConstant c: CGFloat) -> NSLayoutConstraint { NSLayoutConstraint() }
}
public final class NSLayoutConstraint: NSObject {
    public var constant: CGFloat = 0
    public var isActive: Bool = false
    public static func activate(_ constraints: [NSLayoutConstraint]) {}
}
public final class UILayoutGuide: NSObject {
    public let topAnchor = NSLayoutYAxisAnchor()
    public let bottomAnchor = NSLayoutYAxisAnchor()
    public let leadingAnchor = NSLayoutXAxisAnchor()
    public let trailingAnchor = NSLayoutXAxisAnchor()
}
public enum CALayerCornerCurve: Sendable { case circular, continuous }
public struct CATransform3D: Sendable {
    public var m34: CGFloat = 0
    public init() {}
}
public let CATransform3DIdentity = CATransform3D()
public func CATransform3DRotate(_ t: CATransform3D, _ angle: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CATransform3D { t }
public final class CALayer: NSObject {
    public var transform = CATransform3DIdentity
    public var cornerRadius: CGFloat = 0
    public var cornerCurve: CALayerCornerCurve = .circular
    public var borderWidth: CGFloat = 0
    public var borderColor: CGColor?
    public var shadowColor: CGColor?
    public var shadowOpacity: Float = 0
    public var shadowRadius: CGFloat = 0
    public var shadowOffset: CGSize = .zero
}

// MARK: - Accessibility

public struct UIAccessibilityTraits: OptionSet, Sendable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let none = UIAccessibilityTraits([])
    public static let button = UIAccessibilityTraits(rawValue: 1)
    public static let header = UIAccessibilityTraits(rawValue: 2)
    public static let selected = UIAccessibilityTraits(rawValue: 4)
    public static let updatesFrequently = UIAccessibilityTraits(rawValue: 8)
}

@MainActor public enum UIAccessibility {
    public struct Notification: Sendable {
        public static let announcement = Notification()
        public static let layoutChanged = Notification()
        public static let screenChanged = Notification()
    }
    public static var isReduceMotionEnabled: Bool { false }
    public static var isReduceTransparencyEnabled: Bool { false }
    public static func post(notification: Notification, argument: Any?) {}
}

// MARK: - Views

open class UIResponder: NSObject {
    @discardableResult open func becomeFirstResponder() -> Bool { true }
    open func selectAll(_ sender: Any?) {}
}

@MainActor open class UIGestureRecognizer: NSObject {
    public enum State: Int, Sendable { case possible, began, changed, ended, cancelled, failed }
    public init(target: Any?, action: Selector?) { super.init() }
    open func addTarget(_ target: Any, action: Selector) {}
    open var state: State { .possible }
    @MainActor open func location(in view: UIView?) -> CGPoint { .zero }
}
open class UITapGestureRecognizer: UIGestureRecognizer {}
open class UILongPressGestureRecognizer: UIGestureRecognizer {}
open class UIPanGestureRecognizer: UIGestureRecognizer {
    @MainActor open func translation(in view: UIView?) -> CGPoint { .zero }
    @MainActor open func velocity(in view: UIView?) -> CGPoint { .zero }
}

@MainActor
open class UIView: UIResponder {
    open var isUserInteractionEnabled: Bool = true
    open var window: UIWindow? { nil }
    public struct AnimationOptions: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let allowUserInteraction = AnimationOptions(rawValue: 2)
        public static let beginFromCurrentState = AnimationOptions(rawValue: 4)
        public static let curveLinear = AnimationOptions(rawValue: 3 << 16)
        public static let transitionCrossDissolve = AnimationOptions(rawValue: 5 << 20)
    }
    public enum ContentMode: Int, Sendable { case scaleToFill, scaleAspectFit, scaleAspectFill, redraw, center }

    public init(frame: CGRect) { super.init() }
    /// Inherited from NSObject on device. A subclass that adds its own designated initialiser
    /// loses it here, so `MyView()` for such a subclass is written `MyView(frame: .zero)`.
    public override init() { super.init() }

    open var backgroundColor: UIColor!
    open var tintColor: UIColor!
    open var alpha: CGFloat = 1
    open var isHidden: Bool = false
    open var transform: CGAffineTransform = .identity
    open var frame: CGRect = .zero
    open var bounds: CGRect = .zero
    open var clipsToBounds: Bool = false
    open var contentMode: ContentMode = .scaleToFill
    open var layoutMargins: UIEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    open var safeAreaInsets: UIEdgeInsets { UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    open var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified
    open var translatesAutoresizingMaskIntoConstraints: Bool = true
    public struct AutoresizingMask: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let flexibleWidth = AutoresizingMask(rawValue: 2)
        public static let flexibleHeight = AutoresizingMask(rawValue: 16)
    }
    open var autoresizingMask: AutoresizingMask = []
    open var layer: CALayer { CALayer() }
    open var superview: UIView? { nil }
    open var safeAreaLayoutGuide: UILayoutGuide { UILayoutGuide() }
    open var topAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }
    open var bottomAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }
    open var leadingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }
    open var trailingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }
    open var centerXAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor() }
    open var centerYAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor() }
    open var widthAnchor: NSLayoutDimension { NSLayoutDimension() }
    open var heightAnchor: NSLayoutDimension { NSLayoutDimension() }

    open var isAccessibilityElement: Bool = false
    open var accessibilityViewIsModal: Bool = false
    public struct LayoutPriority: RawRepresentable, Sendable {
        public let rawValue: Float
        public init(rawValue: Float) { self.rawValue = rawValue }
        public static let required = LayoutPriority(rawValue: 1000)
        public static let fittingSizeLevel = LayoutPriority(rawValue: 50)
    }
    open func systemLayoutSizeFitting(_ target: CGSize, withHorizontalFittingPriority h: LayoutPriority,
                                      verticalFittingPriority v: LayoutPriority) -> CGSize { .zero }
    open var accessibilityLabel: String?
    open var accessibilityHint: String?
    open var accessibilityValue: String?
    open var accessibilityTraits: UIAccessibilityTraits = .none

    open func addSubview(_ v: UIView) {}
    open func removeFromSuperview() {}
    open func addGestureRecognizer(_ g: UIGestureRecognizer) {}
    open func setNeedsLayout() {}
    open func layoutIfNeeded() {}
    open func layoutSubviews() {}
    @discardableResult open func endEditing(_ force: Bool) -> Bool { true }

    open class func animate(withDuration duration: TimeInterval, animations: @escaping () -> Void) {}
    open class func animate(withDuration duration: TimeInterval, animations: @escaping () -> Void,
                            completion: ((Bool) -> Void)? = nil) {}
    open class func animate(withDuration duration: TimeInterval, delay: TimeInterval,
                            options: AnimationOptions = [], animations: @escaping () -> Void,
                            completion: ((Bool) -> Void)? = nil) {}
    open class func transition(with view: UIView, duration: TimeInterval, options: AnimationOptions = [],
                               animations: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {}
    open class func animate(springDuration duration: TimeInterval = 0.5, bounce: CGFloat = 0,
                            initialSpringVelocity: CGFloat = 0, delay: TimeInterval = 0,
                            options: AnimationOptions = [], animations: () -> Void,
                            completion: ((Bool) -> Void)? = nil) {}
}

@MainActor open class UIBezierPath: NSObject {
    public init(roundedRect rect: CGRect, cornerRadius: CGFloat) { super.init() }
    public init(ovalIn rect: CGRect) { super.init() }
    public override init() { super.init() }
    open func move(to point: CGPoint) {}
    open func addLine(to point: CGPoint) {}
    open func addQuadCurve(to endPoint: CGPoint, controlPoint: CGPoint) {}
    open func close() {}
    open func fill() {}
    open func addClip() {}
}

open class UIGraphicsImageRendererContext: NSObject {}
open class UIGraphicsImageRenderer: NSObject {
    public init(size: CGSize) { super.init() }
    open func image(actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage { UIImage(systemName: "")! }
}

@MainActor open class UIDevice: NSObject {
    public static let current = UIDevice()
    open var systemVersion: String { "17.4" }
}

public enum NSTextAlignment: Int, Sendable { case left, center, right, justified, natural }

open class UILabel: UIView {
    open var numberOfLines: Int = 1
    open var text: String?
    open var textColor: UIColor!
    open var font: UIFont!
    open var textAlignment: NSTextAlignment = .natural
    open var adjustsFontForContentSizeCategory: Bool = false
    open func sizeToFit() {}
}

open class UIFont: NSObject, @unchecked Sendable {
    public static func preferredFont(forTextStyle style: TextStyle) -> UIFont { UIFont() }
    public static func preferredFont(forTextStyle style: TextStyle, compatibleWith traits: UITraitCollection?) -> UIFont { UIFont() }
    public static func systemFont(ofSize size: CGFloat, weight: Weight) -> UIFont { UIFont() }
    public static func monospacedSystemFont(ofSize size: CGFloat, weight: Weight) -> UIFont { UIFont() }
    /// Distinct from `monospacedSystemFont` on Apple platforms: this one uses lining figures
    /// with tabular widths, so digits do not jitter as a counter changes. Modelling them as one
    /// method would hide a caller assuming the wrong one.
    public static func monospacedDigitSystemFont(ofSize size: CGFloat, weight: Weight) -> UIFont { UIFont() }
    open var pointSize: CGFloat { 13 }

    public struct TextStyle: RawRepresentable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let largeTitle = TextStyle(rawValue: "largeTitle")
        public static let title1 = TextStyle(rawValue: "title1")
        public static let title2 = TextStyle(rawValue: "title2")
        public static let title3 = TextStyle(rawValue: "title3")
        public static let headline = TextStyle(rawValue: "headline")
        public static let subheadline = TextStyle(rawValue: "subheadline")
        public static let body = TextStyle(rawValue: "body")
        public static let callout = TextStyle(rawValue: "callout")
        public static let footnote = TextStyle(rawValue: "footnote")
        public static let caption1 = TextStyle(rawValue: "caption1")
        public static let caption2 = TextStyle(rawValue: "caption2")
    }
    public struct Weight: RawRepresentable, Sendable {
        public let rawValue: CGFloat
        public init(rawValue: CGFloat) { self.rawValue = rawValue }
        public static let regular = Weight(rawValue: 0)
        public static let medium = Weight(rawValue: 0.23)
        public static let semibold = Weight(rawValue: 0.3)
        public static let bold = Weight(rawValue: 0.4)
        public static let heavy = Weight(rawValue: 0.56)
    }
}

open class UIFontMetrics: NSObject, @unchecked Sendable {
    public init(forTextStyle style: UIFont.TextStyle) { super.init() }
    open func scaledFont(for font: UIFont) -> UIFont { font }
}

open class UIImage: NSObject, @unchecked Sendable {
    public init?(systemName: String) { super.init() }
    public init?(named name: String) { super.init() }
    public init?(systemName: String, withConfiguration configuration: SymbolConfiguration?) { super.init() }
    public enum RenderingMode: Int, Sendable { case automatic, alwaysOriginal, alwaysTemplate }
    open var size: CGSize { .zero }
    open func withTintColor(_ color: UIColor, renderingMode: RenderingMode) -> UIImage { self }
    open func draw(in rect: CGRect) {}
    public enum SymbolWeight: Int, Sendable { case regular, medium, semibold, bold, heavy }
    public final class SymbolConfiguration: NSObject, @unchecked Sendable {
        public init(textStyle: UIFont.TextStyle) { super.init() }
        public init(pointSize: CGFloat, weight: SymbolWeight) { super.init() }
    }
}

open class UIImageView: UIView {
    public init(image: UIImage?) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    public override init() { super.init() }
    open var image: UIImage?
    open var preferredSymbolConfiguration: UIImage.SymbolConfiguration?
}

// MARK: - Controls

@MainActor open class UIMenuElement: NSObject {
    public enum State: Int, Sendable { case off, on, mixed }
}

@MainActor open class UIAction: UIMenuElement {
    public init(title: String = "", image: UIImage? = nil, state: UIMenuElement.State = .off,
                handler: @escaping (UIAction) -> Void) { super.init() }
}

@MainActor open class UIMenu: UIMenuElement {
    public struct Options: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let displayInline = Options(rawValue: 1)
    }
    public init(title: String = "", options: Options = [], children: [UIMenuElement] = []) { super.init() }
}

open class UIControl: UIView {
    public struct Event: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let touchUpInside = Event(rawValue: 1)
        // UIControl.Event is a genuine bitmask upstream, so alternatives combine with `.union`
        // rather than `[]`. Modelling it as OptionSet keeps that expressible.
        public static let touchUpOutside = Event(rawValue: 2)
        public static let valueChanged = Event(rawValue: 4096)
        public static let editingChanged = Event(rawValue: 8192)
    }
    public struct State: RawRepresentable, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let normal = State(rawValue: 0)
    }
    public enum ContentHorizontalAlignment: Int, Sendable { case center, left, right, fill, leading, trailing }
    open var isEnabled: Bool = true
    open var isHighlighted: Bool = false
    open var contentHorizontalAlignment: ContentHorizontalAlignment = .center
    open func addTarget(_ target: Any?, action: Selector, for controlEvents: UIControl.Event) {}
    open func addAction(_ action: UIAction, for controlEvents: UIControl.Event) {}
}

public struct UIBackgroundConfiguration: Sendable {
    public var visualEffect: UIVisualEffect?
    public var backgroundColor: UIColor?
    public static func listGroupedCell() -> UIBackgroundConfiguration { UIBackgroundConfiguration() }
}

open class UIButton: UIControl {
    public enum ButtonType: Sendable { case system, custom }

    public struct Configuration: Sendable {
        public enum CornerStyle: Sendable { case fixed, dynamic, small, medium, large, capsule }
        public enum Size: Sendable { case mini, small, medium, large }
        public static func filled() -> Configuration { Configuration() }
        public static func tinted() -> Configuration { Configuration() }
        public static func gray() -> Configuration { Configuration() }
        public static func plain() -> Configuration { Configuration() }
        public var title: String?
        public var image: UIImage?
        public var imagePadding: CGFloat = 0
        public var titleTextAttributesTransformer: UIConfigurationTextAttributesTransformer?
        public var preferredSymbolConfigurationForImage: UIImage.SymbolConfiguration?
        public var baseForegroundColor: UIColor?
        public var baseBackgroundColor: UIColor?
        public var cornerStyle: CornerStyle = .dynamic
        public var buttonSize: Size = .medium
        public var contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        public var background = UIBackgroundConfiguration()
    }

    public init(type: ButtonType) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    public convenience init(configuration: Configuration, primaryAction: UIAction?) { self.init(type: .system) }
    open var configuration: Configuration?
    open var menu: UIMenu?
    open var showsMenuAsPrimaryAction: Bool = false
    open func setTitle(_ title: String?, for state: UIControl.State) {}
}

// MARK: - Text input

public enum UIReturnKeyType: Int, Sendable { case `default`, go, next, route, search, done }

@MainActor public protocol UITextFieldDelegate: AnyObject {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool
    func textFieldDidBeginEditing(_ textField: UITextField)
}
extension UITextFieldDelegate {
    public func textFieldShouldReturn(_ textField: UITextField) -> Bool { true }
    public func textFieldDidBeginEditing(_ textField: UITextField) {}
}

/// Modelled as its own subclass rather than folded into `UILabel`: on Apple platforms
/// `UITextField` is a `UIView` and does *not* have a `text`/`font` pair inherited from anywhere.
/// Code that sets `.text` on a text field must compile because the subclass declares it.
open class UITextField: UIControl {
    // These are `NS_REQUIRES_SUPER`-style NS_ENUM wrapper types on Apple platforms (subclasses of
    // NSInteger, initialised by raw value), not bare `Int` enums. Modelling them as Swift enums
    // keeps leading-dot syntax working, which is the part callers depend on.
    public struct BorderStyle: RawRepresentable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let none = BorderStyle(rawValue: 0)
        public static let line = BorderStyle(rawValue: 1)
        public static let bezel = BorderStyle(rawValue: 2)
        public static let roundedRect = BorderStyle(rawValue: 3)
    }
    public struct AutocorrectionType: RawRepresentable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let `default` = AutocorrectionType(rawValue: 0)
        public static let no = AutocorrectionType(rawValue: 1)
        public static let yes = AutocorrectionType(rawValue: 2)
    }
    public struct AutocapitalizationType: RawRepresentable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let none = AutocapitalizationType(rawValue: 0)
        public static let words = AutocapitalizationType(rawValue: 1)
        public static let sentences = AutocapitalizationType(rawValue: 2)
        public static let allCharacters = AutocapitalizationType(rawValue: 3)
    }
    public struct KeyboardType: RawRepresentable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let `default` = KeyboardType(rawValue: 0)
        public static let numbersAndPunctuation = KeyboardType(rawValue: 4)
        public static let numberPad = KeyboardType(rawValue: 5)
        public static let decimalPad = KeyboardType(rawValue: 6)
        public static let emailAddress = KeyboardType(rawValue: 7)
        public static let URL = KeyboardType(rawValue: 8)
    }
    public struct ClearButtonMode: RawRepresentable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let never = ClearButtonMode(rawValue: 0)
        public static let whileEditing = ClearButtonMode(rawValue: 1)
        public static let unlessEditing = ClearButtonMode(rawValue: 2)
        public static let always = ClearButtonMode(rawValue: 3)
    }

    open var text: String?
    open var placeholder: String?
    open var font: UIFont!
    open var textColor: UIColor!
    open var borderStyle: BorderStyle = .none
    open var autocorrectionType: AutocorrectionType = .default
    open var autocapitalizationType: AutocapitalizationType = .sentences
    open var keyboardType: KeyboardType = .default
    open var returnKeyType: UIReturnKeyType = .default
    open var clearButtonMode: ClearButtonMode = .never
    open var adjustsFontForContentSizeCategory: Bool = false
    weak open var delegate: (any UITextFieldDelegate)?
}

open class UISlider: UIControl {
    open var minimumValue: Float = 0
    open var maximumValue: Float = 1
    open var value: Float = 0.5
}

open class UISwitch: UIControl {
    open var isOn: Bool = false
}

open class UIDatePicker: UIControl {
    public enum Mode: Int, Sendable { case time, date, dateAndTime, countDownTimer }
    public enum Style: Int, Sendable { case automatic, compact, inline, wheels }
    open var datePickerMode: Mode = .dateAndTime
    open var preferredDatePickerStyle: Style = .automatic
    open var minimumDate: Date?
    open var maximumDate: Date?
    open var date: Date = Date()
    open var minuteInterval: Int = 1
}

open class UIStepper: UIControl {
    open var minimumValue: Double = 0
    open var maximumValue: Double = 100
    open var stepValue: Double = 1
    open var value: Double = 0
}

open class UISegmentedControl: UIControl {
    public init(items: [Any]?) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    open var selectedSegmentIndex: Int = -1
    open func setTitleTextAttributes(_ attributes: [NSAttributedString.Key: Any]?, for state: UIControl.State) {}
}

open class UIActivityIndicatorView: UIView {
    public enum Style: Int, Sendable { case medium, large }
    public init(style: Style) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    open func startAnimating() {}
    open func stopAnimating() {}
}

open class UIStackView: UIView {
    public enum Axis: Int, Sendable { case horizontal, vertical }
    public enum Alignment: Int, Sendable { case center, fill, leading, trailing, top, bottom, firstBaseline, lastBaseline }
    public enum Distribution: Int, Sendable { case fill, fillEqually, fillProportionally, equalSpacing }
    public init(arrangedSubviews views: [UIView]) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    public override init() { super.init() }
    open var axis: Axis = .horizontal
    open var spacing: CGFloat = 0
    open var alignment: Alignment = .fill
    open var distribution: Distribution = .fill
    open var arrangedSubviews: [UIView] { [] }
    open func addArrangedSubview(_ v: UIView) {}
}

open class UIProgressView: UIView {
    public enum Style: Int, Sendable { case `default`, bar }
    public init(progressViewStyle style: Style) { super.init(frame: .zero) }
    open var progress: Float = 0
    open var progressTintColor: UIColor?
    open func setProgress(_ progress: Float, animated: Bool) {}
}

open class UIScrollView: UIView {
    public enum KeyboardDismissMode: Int, Sendable { case none, onDrag, interactive }
    open var contentOffset: CGPoint = .zero
    open var alwaysBounceVertical: Bool = false
    open var showsVerticalScrollIndicator: Bool = true
    open var showsHorizontalScrollIndicator: Bool = true
    open var keyboardDismissMode: KeyboardDismissMode = .none
    open var contentLayoutGuide: UILayoutGuide { UILayoutGuide() }
    open var frameLayoutGuide: UILayoutGuide { UILayoutGuide() }
    open func setContentOffset(_ offset: CGPoint, animated: Bool) {}
}

open class UIVisualEffect: NSObject, @unchecked Sendable {}
open class UIBlurEffect: UIVisualEffect, @unchecked Sendable {
    public enum Style: Int, Sendable { case systemThinMaterial, systemMaterial, systemUltraThinMaterial }
    public init(style: Style) { super.init() }
}
open class UIVisualEffectView: UIView {
    public init(effect: UIVisualEffect?) { super.init(frame: .zero) }
    public override init(frame: CGRect) { super.init(frame: frame) }
    open var contentView: UIView { UIView() }
}

// MARK: - Tables

public protocol UIContentConfiguration {}

public struct UIListContentConfiguration: UIContentConfiguration {
    public struct TextProperties {
        public var font: UIFont = .preferredFont(forTextStyle: .body)
        public var color: UIColor = .label
    }
    public struct ImageProperties {
        public var tintColor: UIColor?
        public var preferredSymbolConfiguration: UIImage.SymbolConfiguration?
    }
    public static func subtitleCell() -> UIListContentConfiguration { UIListContentConfiguration() }
    public static func valueCell() -> UIListContentConfiguration { UIListContentConfiguration() }
    public var imageToTextPadding: CGFloat = 0
    public var text: String?
    public var secondaryText: String?
    public var image: UIImage?
    public var textProperties = TextProperties()
    public var secondaryTextProperties = TextProperties()
    public var imageProperties = ImageProperties()
}

open class UITableViewCell: UIView {
    public enum AccessoryType: Int, Sendable { case none, disclosureIndicator, checkmark }
    public enum SelectionStyle: Int, Sendable { case none, blue, gray, `default` }
    public enum EditingStyle: Int, Sendable { case none, delete, insert }
    open var accessoryView: UIView?
    open var accessoryType: AccessoryType = .none
    open var selectionStyle: SelectionStyle = .default
    open var contentConfiguration: (any UIContentConfiguration)?
    open var backgroundConfiguration: UIBackgroundConfiguration?
}

open class UITableView: UIScrollView {
    public enum Style: Int, Sendable { case plain, grouped, insetGrouped }
    public enum RowAnimation: Int, Sendable { case fade, none, automatic }
    public enum ScrollPosition: Int, Sendable { case none, top, middle, bottom }
    open func register(_ cellClass: AnyClass?, forCellReuseIdentifier identifier: String) {}
    open func dequeueReusableCell(withIdentifier identifier: String, for indexPath: IndexPath) -> UITableViewCell { UITableViewCell() }
    open var tableHeaderView: UIView?
    open func reloadData() {}
    open func reloadSections(_ sections: IndexSet, with animation: RowAnimation) {}
    open func scrollToRow(at indexPath: IndexPath, at position: ScrollPosition, animated: Bool) {}
    open func deselectRow(at indexPath: IndexPath, animated: Bool) {}
}

// MARK: - View controllers

public enum UIStatusBarStyle: Int, Sendable { case `default`, lightContent, darkContent }
public enum UIModalPresentationStyle: Int, Sendable { case fullScreen, pageSheet, formSheet, automatic }
public enum UIModalTransitionStyle: Int, Sendable { case coverVertical, flipHorizontal, crossDissolve }

@MainActor open class UIPopoverPresentationController: NSObject {
    open var sourceView: UIView?
    open var sourceRect: CGRect = .zero
}

@MainActor open class UISheetPresentationController: NSObject {
    @MainActor public final class Detent: NSObject {
        public static func medium() -> Detent { Detent() }
        public static func large() -> Detent { Detent() }
        public static func custom(identifier: Identifier? = nil,
                                  resolver: @escaping @MainActor (UISheetPresentationControllerDetentResolutionContext) -> CGFloat?) -> Detent { Detent() }
        public struct Identifier: RawRepresentable, Sendable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
        }
    }
    open var detents: [Detent] = []
    open var prefersGrabberVisible: Bool = false
    open var preferredCornerRadius: CGFloat?
}

@MainActor public protocol UIViewControllerTransitionCoordinatorContext {}
@MainActor public protocol UISheetPresentationControllerDetentResolutionContext {
    var maximumDetentValue: CGFloat { get }
}

@MainActor open class UIPresentationController: NSObject {
    open weak var delegate: UIAdaptivePresentationControllerDelegate?
}
@MainActor public protocol UIAdaptivePresentationControllerDelegate: NSObjectProtocol {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController)
}
public extension UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {}
}

public struct UIConfigurationTextAttributesTransformer {
    public init(_ transform: @escaping (AttributeContainer) -> AttributeContainer) {}
}
public struct AttributeContainer {
    public var font: UIFont?
}

@MainActor open class UIBarButtonItem: NSObject {
    public enum SystemItem: Int, Sendable { case done, cancel, close }
    public init(systemItem: SystemItem, primaryAction: UIAction?) { super.init() }
}

@MainActor open class UINavigationItem: NSObject {
    public enum LargeTitleDisplayMode: Int, Sendable { case automatic, always, never }
    open var rightBarButtonItem: UIBarButtonItem?
    open var leftBarButtonItem: UIBarButtonItem?
    open var largeTitleDisplayMode: LargeTitleDisplayMode = .automatic
}

@MainActor open class UITabBarItem: NSObject {
    public init(title: String?, image: UIImage?, selectedImage: UIImage?) { super.init() }
}
open class UITabBar: UIView {}
open class UINavigationBar: UIView {
    open var prefersLargeTitles: Bool = false
}

@MainActor
open class UIViewController: UIResponder {
    open var isModalInPresentation: Bool = false
    open var isBeingDismissed: Bool { false }
    open var presentedViewController: UIViewController? { nil }
    open var view: UIView = UIView()
    open var title: String?
    open var tabBarItem: UITabBarItem!
    open var navigationController: UINavigationController? { nil }
    open var navigationItem: UINavigationItem { UINavigationItem() }
    open var modalPresentationStyle: UIModalPresentationStyle = .automatic
    open var modalTransitionStyle: UIModalTransitionStyle = .coverVertical
    open var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified
    open var preferredStatusBarStyle: UIStatusBarStyle { .default }
    open var sheetPresentationController: UISheetPresentationController? { nil }
    open var presentationController: UIPresentationController? { nil }
    open var popoverPresentationController: UIPopoverPresentationController? { nil }
    public init(nibName: String?, bundle: Bundle?) { super.init() }
    public required init?(coder: NSCoder) { fatalError() }
    open func viewDidLoad() {}
    open func viewWillAppear(_ animated: Bool) {}
    open func viewDidAppear(_ animated: Bool) {}
    open func viewWillDisappear(_ animated: Bool) {}
    open func viewDidLayoutSubviews() {}
    open func loadViewIfNeeded() {}
    open func present(_ vc: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {}
    open func dismiss(animated: Bool, completion: (() -> Void)? = nil) {}
}

open class UITabBarController: UIViewController {
    public convenience init() { self.init(nibName: nil, bundle: nil) }
    open var viewControllers: [UIViewController]?
    open var selectedIndex: Int = 0
    open var tabBar: UITabBar { UITabBar() }
}

open class UINavigationController: UIViewController {
    public init(rootViewController: UIViewController) { super.init(nibName: nil, bundle: nil) }
    public required init?(coder: NSCoder) { fatalError() }
    open var navigationBar: UINavigationBar { UINavigationBar() }
    open func pushViewController(_ vc: UIViewController, animated: Bool) {}
}

open class UITableViewController: UIViewController {
    public init(style: UITableView.Style) { super.init(nibName: nil, bundle: nil) }
    public required init?(coder: NSCoder) { fatalError() }
    open var tableView: UITableView! = UITableView()
    open func numberOfSections(in tableView: UITableView) -> Int { 1 }
    open func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 0 }
    open func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell { UITableViewCell() }
    open func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { nil }
    open func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { nil }
    open func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {}
    open func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { true }
    open func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle,
                        forRowAt indexPath: IndexPath) {}
}

open class UIAlertAction: NSObject {
    public enum Style: Int, Sendable { case `default`, cancel, destructive }
    @MainActor public init(title: String?, style: Style, handler: ((UIAlertAction) -> Void)? = nil) { super.init() }
}

open class UIAlertController: UIViewController {
    public enum Style: Int, Sendable { case actionSheet, alert }
    public init(title: String?, message: String?, preferredStyle: Style) { super.init(nibName: nil, bundle: nil) }
    public required init?(coder: NSCoder) { fatalError() }
    open func addAction(_ action: UIAlertAction) {}
    open var textFields: [UITextField]? { nil }
    open func addTextField(configurationHandler: (@MainActor (UITextField) -> Void)? = nil) {}
}

open class UIActivity: NSObject {
    public struct ActivityType: Hashable, Sendable { public init(_ rawValue: String) {} }
}

@MainActor public protocol UIActivityItemSource: NSObjectProtocol {
    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any
    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any?
    func activityViewController(_ activityViewController: UIActivityViewController, dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String
    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata?
}

open class UIActivityViewController: UIViewController {
    public init(activityItems: [Any], applicationActivities: [Any]?) { super.init(nibName: nil, bundle: nil) }
    public required init?(coder: NSCoder) { fatalError() }
}

@MainActor public protocol UIDocumentPickerDelegate: AnyObject {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL])
}

open class UIDocumentPickerViewController: UIViewController {
    public init(forOpeningContentTypes contentTypes: [UTType]) { super.init(nibName: nil, bundle: nil) }
    public init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) { super.init(nibName: nil, bundle: nil) }
    public required init?(coder: NSCoder) { fatalError() }
    weak open var delegate: (any UIDocumentPickerDelegate)?
}

// MARK: - App

open class UIWindow: UIView {
    open var rootViewController: UIViewController!
    public override init(frame: CGRect) { super.init(frame: frame) }
    public init(windowScene: UIWindowScene) { super.init(frame: .zero) }
    open func makeKeyAndVisible() {}
}

open class UIScreen: NSObject {
    @MainActor public static let main = UIScreen()
    public var bounds: CGRect { .zero }
}

@MainActor open class UIPasteboard: NSObject {
    public static let general = UIPasteboard()
    open var string: String?
}

@MainActor open class UINotificationFeedbackGenerator: NSObject {
    public enum FeedbackType: Int, Sendable { case success, warning, error }
    public override init() {}
    open func notificationOccurred(_ type: FeedbackType) {}
}

@MainActor open class UISelectionFeedbackGenerator: NSObject {
    public override init() {}
    open func selectionChanged() {}
}

@MainActor open class UIImpactFeedbackGenerator: NSObject {
    public enum FeedbackStyle: Int, Sendable { case light, medium, heavy, soft, rigid }
    public init(style: FeedbackStyle) {}
    open func impactOccurred() {}
}

open class UIApplication: UIResponder {
    public struct LaunchOptionsKey: Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
    }
    public static let shared = UIApplication()
    @MainActor open var isIdleTimerDisabled: Bool = false
    @MainActor open func open(_ url: URL, options: [String: Any] = [:], completionHandler: (@Sendable (Bool) -> Void)? = nil) {}
    @MainActor open var supportsAlternateIcons: Bool { false }
    @MainActor open var alternateIconName: String? { nil }
    @MainActor open func setAlternateIconName(_ alternateIconName: String?) async throws {}
}

open class UISceneSession: NSObject {}

open class UIScene: UIResponder {
    open class ConnectionOptions: NSObject {}
}

open class UIWindowScene: UIScene {}

@MainActor public protocol UISceneDelegate: NSObjectProtocol {}

@MainActor public protocol UIWindowSceneDelegate: UISceneDelegate {
    var window: UIWindow? { get set }
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions)
}
extension UIWindowSceneDelegate {
    public func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {}
}

@MainActor public protocol UIApplicationDelegate: AnyObject {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool
}

// Apple Foundation only; corelibs-Foundation has no security-scoped URLs.
extension URL {
    public func startAccessingSecurityScopedResource() -> Bool { false }
    public func stopAccessingSecurityScopedResource() {}
    // Bookmarks, as used with the Files folder picker. Only the default-argument calls are stubbed.
    public func bookmarkData() throws -> Data { Data() }
    public init(resolvingBookmarkData data: Data, bookmarkDataIsStale: inout Bool) throws {
        self.init(fileURLWithPath: "/")
    }
}
