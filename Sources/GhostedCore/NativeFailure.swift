// Maps the numeric error codes of the idevice FFI onto the three things the session manager
// actually decides on: ask the user to fix something, retry, or give up.
//
// The numbers come from `IdeviceError::code()` in jkcoxson/idevice (checked against commit
// 49e9584, Dec 2026). They are a wire contract of that library, not of this project, so
// re-check them when upgrading. Anything not listed here is `.other`, never silently retryable.

import Foundation

public enum NativeFailure: Equatable, Sendable {
    /// Stale or refused pairing record. Terminal: needs a fresh pairing file.
    case pairingRejected
    /// Developer Mode is off. Terminal: needs the user to flip it in Settings.
    case developerModeOff
    /// Device is locked. Retryable once it is unlocked.
    case deviceLocked
    /// Socket, timeout or tunnel failure: the loopback VPN dropped or the network moved.
    case unreachable
    case other

    public static func classify(code: Int32) -> NativeFailure {
        switch code {
        case 18, 31:            return .pairingRejected   // InvalidHostID, UserDeniedPairing
        case 24:                return .developerModeOff  // DeveloperModeNotEnabled
        case 23:                return .deviceLocked      // DeviceLocked
        case 1, 19, 101, 109:   return .unreachable       // Socket, NoEstablishedConnection, CdTunnel, Timeout
        default:                return .other
        }
    }
}
