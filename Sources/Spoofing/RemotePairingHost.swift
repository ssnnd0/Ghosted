// Makes an iOS 27 remote-pairing file on the iPhone itself, with no computer.
//
// iOS 27 can pair with a "computer" that advertises `_remotepairing-pairable-host._tcp` on the local
// network: the user picks it in Settings > Privacy & Security > Developer Mode, the host shows a
// six-digit code, and the user types it into Settings. The library does the pairing protocol
// (`pairable_host_prepare` + `pairable_host_accept_fd`); this file wraps those two calls. The
// Bonjour advertisement and the listening socket are in `OnDevicePairing.swift`, because the
// library's own advertiser needs the multicast entitlement that a free Apple ID cannot sign.
//
// EXPERIMENTAL: never run on a phone. Modelled on PhonePair (github.com/GhouI/PhonePair), which
// reports one successful iOS 27 test.
//
// The wrapper is gated on the library like `IdeviceNativeBackend` is.
#if os(iOS) && canImport(IDevice)
import Foundation
import IDevice

final class RemotePairingHost: @unchecked Sendable {
    /// The name Settings shows, and the name the tunnel presents later. They must be equal, so
    /// `IdeviceNativeBackend` uses this constant for both Ghosted Setup's files and these.
    static let hostName = "Ghosted Setup"
    static let serviceType = "_remotepairing-pairable-host._tcp."

    /// Bonjour instance name to publish.
    let serviceName: String
    /// TXT records to publish with it.
    let txtRecords: [String: Data]

    private var handle: OpaquePointer?

    init() throws {
        var newHandle: OpaquePointer?
        var service: UnsafeMutablePointer<CChar>?
        var txt: UnsafeMutablePointer<UInt8>?
        var txtLength: UInt = 0
        try Self.check(
            pairable_host_prepare(Self.hostName, nil, false, &newHandle, &service, &txt, &txtLength, nil),
            "Prepare pairing host")
        defer {
            if let service { idevice_string_free(service) }
            if let txt { idevice_data_free(txt, txtLength) }
        }
        handle = newHandle
        serviceName = service.map { String(cString: $0) } ?? Self.hostName

        var records: [String: Data] = [:]
        if let txt {
            let plist = try? PropertyListSerialization.propertyList(
                from: Data(bytes: txt, count: Int(txtLength)), format: nil)
            for (key, value) in (plist as? [String: Any]) ?? [:] {
                if let data = value as? Data { records[key] = data }
                else if let text = value as? String { records[key] = Data(text.utf8) }
                else { records[key] = Data("\(value)".utf8) }
            }
        }
        txtRecords = records
    }

    deinit { pairable_host_free(handle) }

    private final class PinBox {
        let handler: @Sendable (String) -> Void
        init(_ handler: @escaping @Sendable (String) -> Void) { self.handler = handler }
    }

    /// Runs the pairing over a connection that the iPhone's Settings opened. Blocks until it
    /// succeeds or fails. `onPIN` gets the six-digit code to show. Returns the file's bytes.
    func pair(connection fd: Int32, onPIN: @escaping @Sendable (String) -> Void) throws -> Data {
        let box = Unmanaged.passRetained(PinBox(onPIN))
        defer { box.release() }
        var peer: UnsafeMutablePointer<RpPairingPeerDeviceC>?
        var file: OpaquePointer?
        try Self.check(
            pairable_host_accept_fd(handle, fd, { pin, context in
                guard let pin, let context else { return }
                Unmanaged<PinBox>.fromOpaque(context).takeUnretainedValue().handler(String(cString: pin))
            }, box.toOpaque(), &peer, &file),
            "Pair with this iPhone's Settings")
        defer {
            if let peer { rppairing_peer_device_free(peer) }
            rp_pairing_file_free(file)
        }

        var bytes: UnsafeMutablePointer<UInt8>?
        var length: UInt = 0
        try Self.check(rp_pairing_file_to_bytes(file, &bytes, &length), "Save pairing file")
        defer { if let bytes { idevice_data_free(bytes, length) } }
        guard let bytes else {
            throw NativeCallError(operation: "Save pairing file", code: -1, message: "empty file")
        }
        return Data(bytes: bytes, count: Int(length))
    }

    private static func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ operation: String) throws {
        guard let error else { return }
        let code = error.pointee.code
        let message = error.pointee.message.map { String(cString: $0) } ?? "no message"
        idevice_error_free(error)
        throw NativeCallError(operation: operation, code: code, message: message)
    }
}
#endif
