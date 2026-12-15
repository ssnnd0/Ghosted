// Stub UserNotifications for the type-check harness. NOT part of any shipped product.
// Only what the trip scheduler uses: ask permission, post one timed reminder, cancel it.

@_exported import Foundation

public struct UNAuthorizationOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let badge = UNAuthorizationOptions(rawValue: 1)
    public static let sound = UNAuthorizationOptions(rawValue: 2)
    public static let alert = UNAuthorizationOptions(rawValue: 4)
}

open class UNNotificationSound: NSObject, @unchecked Sendable {
    public static let `default` = UNNotificationSound()
}

open class UNNotificationContent: NSObject, @unchecked Sendable {
    open var title: String { "" }
    open var body: String { "" }
}

open class UNMutableNotificationContent: UNNotificationContent, @unchecked Sendable {
    private var _title = ""
    private var _body = ""
    open override var title: String { get { _title } set { _title = newValue } }
    open override var body: String { get { _body } set { _body = newValue } }
    open var sound: UNNotificationSound?
}

open class UNNotificationTrigger: NSObject, @unchecked Sendable {}

open class UNTimeIntervalNotificationTrigger: UNNotificationTrigger, @unchecked Sendable {
    public init(timeInterval: TimeInterval, repeats: Bool) { super.init() }
}

open class UNNotificationRequest: NSObject, @unchecked Sendable {
    public convenience init(identifier: String, content: UNNotificationContent,
                            trigger: UNNotificationTrigger?) { self.init() }
}

public final class UNUserNotificationCenter: NSObject, @unchecked Sendable {
    public static func current() -> UNUserNotificationCenter { UNUserNotificationCenter() }
    public func requestAuthorization(options: UNAuthorizationOptions = [],
                                     completionHandler: @escaping @Sendable (Bool, Error?) -> Void) {}
    public func add(_ request: UNNotificationRequest,
                    withCompletionHandler completionHandler: (@Sendable (Error?) -> Void)? = nil) {}
    public func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {}
}
