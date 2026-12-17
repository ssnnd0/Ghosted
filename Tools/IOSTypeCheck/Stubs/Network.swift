// Stub Network framework for the type-check harness. NOT part of any shipped product.
// Covers the NWConnection reachability probe and NWPathMonitor in LocalSpoofingManager.swift.
//
// `NWEndpoint.Port(rawValue:)` is failable in the real SDK, and LocalSpoofingManager.swift
// force-unwraps it. Declaring it non-failable here would turn that correct code into a false
// "cannot force unwrap non-optional" error, so it must stay `init?`.

@_exported import Foundation

public struct NWEndpoint: Sendable {
    public init() {}
    public struct Host: Hashable, Sendable {
        public let rawValue: String
        public init(_ s: String) { rawValue = s }
        public static func ipv4(_ address: IPv4Address) -> Host { Host(address.description) }
    }
    public static func hostPort(host: Host, port: Port) -> NWEndpoint { NWEndpoint() }
    public struct Port: Hashable, Sendable {
        public let rawValue: UInt16
        public init?(rawValue: UInt16) { self.rawValue = rawValue }
    }
}

public struct IPv4Address: Hashable, Sendable {
    public static let loopback = IPv4Address()
    public var description: String { "127.0.0.1" }
}

// A class in the real SDK: `NWParameters.udp.requiredLocalEndpoint = ...` mutates it.
public final class NWParameters: @unchecked Sendable {
    public static let tcp = NWParameters()
    public static let udp = NWParameters()
    public var requiredLocalEndpoint: NWEndpoint?
    public init() {}
}

public struct NWPath: Sendable {
    public var status: NWPath.Status { .satisfied }
    public func usesInterfaceType(_ type: NWInterface.InterfaceType) -> Bool { false }
}
public enum NWInterface { public enum InterfaceType: Sendable { case wifi, cellular, wiredEthernet, loopback, other } }
extension NWPath {
    public enum Status: Int, Sendable { case unsatisfied, satisfied, requiresConnection }
}

public final class NWConnection {
    public enum State: Sendable {
        case setup, waiting, preparing, ready, failed(NWError), cancelled
        public static func == (l: State, r: State) -> Bool { true }
    }
    public init(host: NWEndpoint.Host, port: NWEndpoint.Port, using params: NWParameters) {}
    public var stateUpdateHandler: (@Sendable (State) -> Void)?
    public func start(queue: DispatchQueue) {}
    public func cancel() {}

    public final class ContentContext: @unchecked Sendable { public init() {} }
    public enum SendCompletion: Sendable {
        case contentProcessed(@Sendable (NWError?) -> Void)
        case idempotent
    }
    public func receive(minimumIncompleteLength: Int, maximumLength: Int,
                        completion: @escaping @Sendable (Data?, ContentContext?, Bool, NWError?) -> Void) {}
    public func receiveMessage(completion: @escaping @Sendable (Data?, ContentContext?, Bool, NWError?) -> Void) {}
    public func send(content: Data?, contentContext: ContentContext = ContentContext(),
                     isComplete: Bool = true, completion: SendCompletion) {}
}

public final class NWListener: @unchecked Sendable {
    public enum State: Sendable { case setup, waiting(NWError), ready, failed(NWError), cancelled }
    public init(using: NWParameters) throws {}
    public init(using: NWParameters, on port: NWEndpoint.Port) throws {}
    public var stateUpdateHandler: (@Sendable (State) -> Void)?
    public var newConnectionHandler: (@Sendable (NWConnection) -> Void)?
    public func start(queue: DispatchQueue) {}
    public func cancel() {}
}
public struct NWError: Sendable { public var errorDescription: String? { nil } }

public final class NWPathMonitor {
    public init() {}
    public var pathUpdateHandler: (@Sendable (NWPath) -> Void)?
    public var currentPath: NWPath { NWPath() }
    public func start(queue: DispatchQueue) {}
    public func cancel() {}
}
