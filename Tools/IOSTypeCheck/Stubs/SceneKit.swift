// Stub SceneKit for the type-check harness. NOT part of any shipped product.
// Only the surface the 3D car uses (CarScene.swift). Signatures follow the iOS SDK: vectors are
// Float, sizes and radii CGFloat, camera scale Double.
//
// Fidelity notes:
//   * SceneKit objects are not Sendable; they are used from the main actor only.
//   * `SCNNode.boundingBox` is the SDK's `(min:max:)` tuple.

@_exported import UIKit

public struct SCNVector3: Sendable, Equatable {
    public var x: Float, y: Float, z: Float
    public init(_ x: Float, _ y: Float, _ z: Float) { self.x = x; self.y = y; self.z = z }
    public init(x: Float, y: Float, z: Float) { self.x = x; self.y = y; self.z = z }
}
public struct SCNMatrix4: Sendable, Equatable { public init() {} }
public func SCNMatrix4MakeTranslation(_ tx: Float, _ ty: Float, _ tz: Float) -> SCNMatrix4 { SCNMatrix4() }

open class SCNMaterialProperty: NSObject { open var contents: Any? }

open class SCNMaterial: NSObject {
    public enum LightingModel: Int, Sendable { case blinn, constant, lambert, phong, physicallyBased }
    public override init() { super.init() }
    open var lightingModel: LightingModel = .blinn
    open var diffuse = SCNMaterialProperty()
    open var specular = SCNMaterialProperty()
    open var shininess: CGFloat = 1
    open var writesToDepthBuffer: Bool = true
}

open class SCNGeometry: NSObject {
    open var materials: [SCNMaterial] = []
}
open class SCNBox: SCNGeometry {
    public init(width: CGFloat, height: CGFloat, length: CGFloat, chamferRadius: CGFloat) { super.init() }
}
open class SCNCylinder: SCNGeometry {
    public init(radius: CGFloat, height: CGFloat) { super.init() }
}
open class SCNPlane: SCNGeometry {
    public init(width: CGFloat, height: CGFloat) { super.init() }
}
open class SCNTorus: SCNGeometry {
    public init(ringRadius: CGFloat, pipeRadius: CGFloat) { super.init() }
}
open class SCNShape: SCNGeometry {
    open var chamferRadius: CGFloat = 0
    public init(path: UIBezierPath?, extrusionDepth: CGFloat) { super.init() }
}

open class SCNCamera: NSObject {
    public override init() { super.init() }
    open var usesOrthographicProjection: Bool = false
    open var orthographicScale: Double = 1
    open var zNear: Double = 1
    open var zFar: Double = 100
}

open class SCNLight: NSObject {
    public struct LightType: RawRepresentable, Equatable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let ambient = LightType(rawValue: "ambient")
        public static let directional = LightType(rawValue: "directional")
    }
    public override init() { super.init() }
    open var type: LightType = .ambient
    open var intensity: CGFloat = 1000
}

open class SCNAction: NSObject {
    public static func rotateBy(x: CGFloat, y: CGFloat, z: CGFloat, duration: TimeInterval) -> SCNAction { SCNAction() }
    public static func repeatForever(_ action: SCNAction) -> SCNAction { SCNAction() }
}

open class SCNNode: NSObject {
    public override init() { super.init() }
    public convenience init(geometry: SCNGeometry?) { self.init(); self.geometry = geometry }
    open var geometry: SCNGeometry?
    open var light: SCNLight?
    open var camera: SCNCamera?
    open var position = SCNVector3(0, 0, 0)
    open var eulerAngles = SCNVector3(0, 0, 0)
    open var scale = SCNVector3(1, 1, 1)
    open var pivot = SCNMatrix4()
    open var boundingBox: (min: SCNVector3, max: SCNVector3) { (SCNVector3(0, 0, 0), SCNVector3(0, 0, 0)) }
    open var childNodes: [SCNNode] { [] }
    open func addChildNode(_ child: SCNNode) {}
    open func removeFromParentNode() {}
    open func runAction(_ action: SCNAction) {}
    open func removeAllActions() {}
}

public enum SCNSceneSource {
    public struct LoadingOption: Hashable, RawRepresentable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let convertToYUp = LoadingOption(rawValue: "convertToYUp")
    }
}

open class SCNScene: NSObject {
    public override init() { super.init() }
    public convenience init(url: URL, options: [SCNSceneSource.LoadingOption: Any]? = nil) throws { self.init() }
    open var rootNode = SCNNode()
}

open class SCNTransaction: NSObject {
    open class var animationDuration: TimeInterval { get { 0 } set {} }
    open class func begin() {}
    open class func commit() {}
}

public enum SCNAntialiasingMode: UInt, Sendable { case none, multisampling2X, multisampling4X, multisampling8X, multisampling16X }

open class SCNView: UIView {
    public init(frame: CGRect, options: [String: Any]? = nil) { super.init(frame: frame) }
    open var scene: SCNScene?
    open var pointOfView: SCNNode?
    open var antialiasingMode: SCNAntialiasingMode = .multisampling4X
    open var isPlaying: Bool = false
}
