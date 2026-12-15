// Stub UniformTypeIdentifiers for the type-check harness. NOT part of any shipped product.
// Only what the Setup tab's document picker uses.

@_exported import Foundation

public struct UTType: Hashable, Sendable {
    public let identifier: String
    public init?(filenameExtension: String) { identifier = "ext." + filenameExtension }
    private init(_ id: String) { identifier = id }
    public static let json = UTType("public.json")
    public static let xml = UTType("public.xml")
    public static let data = UTType("public.data")
    public static let folder = UTType("public.folder")
}
