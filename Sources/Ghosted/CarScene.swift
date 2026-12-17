// The 3D car drawn on the Drive map and in Settings. iOS-only.
//
// Built-in cars are assembled from the side profiles in `CarModels` (original shapes, no brand
// art): the profile is extruded across the car's width, with wheels, glass, a painted roof panel
// and lamps added. Imported files (.usdz, .scn, .dae, .obj) are loaded as they are, scaled to a
// car's size, and given a coloured ring so red (simulated) and blue (real) still tell apart.
//
// Units are metres. The car faces -Z; the camera looks from +Z, so "up the screen" is forward.

#if os(iOS)
import GhostedCore
import SceneKit
import UIKit

@MainActor
enum CarSceneBuilder {
    /// Length an imported model is scaled to, so any file reads as a car on the map.
    static let importedLength: Double = 4.6

    static func node(for choice: CarChoice, paint: UIColor, store: CarModelStore, quarterTurns: Int) -> SCNNode {
        let root = SCNNode()
        root.addChildNode(shadow(length: 5.2, width: 2.6))
        if case .custom(let name) = choice, let url = store.url(for: name),
           let model = importedNode(url: url, quarterTurns: quarterTurns) {
            root.addChildNode(model)
            root.addChildNode(ring(paint))
            return root
        }
        // A missing or unreadable import falls back to the default so the marker never vanishes.
        var style = CarModel.sedan
        if case .builtIn(let m) = choice { style = m }
        root.addChildNode(car(style.spec, paint: paint))
        return root
    }

    // MARK: Built-in cars

    private static func car(_ s: CarSpec, paint color: UIColor) -> SCNNode {
        let car = SCNNode()
        let paint = material(color, shininess: 0.55)
        let glass = material(UIColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1), shininess: 0.9)
        let trim = material(UIColor(white: 0.08, alpha: 1), shininess: 0.2)

        car.addChildNode(extruded(s.body, spec: s, depth: s.width * 0.97, material: paint))
        car.addChildNode(extruded(s.cabin, spec: s, depth: s.width * 0.88, material: glass))

        // Painted roof panel on the flat top of the glasshouse.
        let span = s.roofSpan
        let roof = SCNNode(geometry: SCNBox(width: s.width * 0.86, height: 0.06,
                                            length: span.upperBound - span.lowerBound + 0.1, chamferRadius: 0.03))
        roof.geometry?.materials = [paint]
        roof.position = SCNVector3(0, Float(s.roofHeight - 0.01), Float(s.length / 2 - (span.lowerBound + span.upperBound) / 2))
        car.addChildNode(roof)

        if let bed = s.bed {
            let liner = SCNNode(geometry: SCNBox(width: s.width * 0.84, height: 0.05,
                                                 length: bed.upperBound - bed.lowerBound, chamferRadius: 0.01))
            liner.geometry?.materials = [trim]
            liner.position = SCNVector3(0, Float(s.beltHeight + 0.02), Float(s.length / 2 - (bed.lowerBound + bed.upperBound) / 2))
            car.addChildNode(liner)
        }

        for axle in [s.rearAxle, s.frontAxle] {
            for side in [-1.0, 1.0] { car.addChildNode(wheel(s, axle: axle, side: side)) }
        }

        // Head and tail lamps on the front and rear faces.
        let frontY = faceHeight(s.body, at: s.length)
        let rearY = faceHeight(s.body, at: 0)
        for side in [-1.0, 1.0] {
            car.addChildNode(lamp(x: side * (s.width / 2 - 0.34), y: frontY, z: -s.length / 2 + 0.02,
                                  color: UIColor(white: 1, alpha: 1)))
            car.addChildNode(lamp(x: side * (s.width / 2 - 0.34), y: rearY, z: s.length / 2 - 0.02,
                                  color: UIColor(red: 0.9, green: 0.02, blue: 0.05, alpha: 1)))
        }
        return car
    }

    /// Extrudes a side profile across the car. The profile's x (rear→front) becomes -Z.
    private static func extruded(_ profile: [CarPoint], spec: CarSpec, depth: Double, material: SCNMaterial) -> SCNNode {
        let shape = SCNShape(path: roundedPath(profile, radius: 0.22), extrusionDepth: CGFloat(depth))
        shape.chamferRadius = 0.05
        shape.materials = [material]
        let node = SCNNode(geometry: shape)
        // Which side of z = 0 the extrusion grows to isn't something to assume: centre on its bounds.
        let bounds = node.boundingBox
        let centreZ = (bounds.min.z + bounds.max.z) / 2
        node.pivot = SCNMatrix4MakeTranslation(Float(spec.length / 2), 0, centreZ)
        node.eulerAngles = SCNVector3(0, Float.pi / 2, 0)
        return node
    }

    /// The profile with each corner rounded by up to `radius`, using quadratic curves.
    private static func roundedPath(_ pts: [CarPoint], radius: Double) -> UIBezierPath {
        let n = pts.count
        func point(_ p: CarPoint) -> CGPoint { CGPoint(x: p.x, y: p.y) }
        /// The point `distance` along the edge from `a` towards `b`, never past its middle.
        func along(_ a: CarPoint, _ b: CarPoint) -> CGPoint {
            let dx = b.x - a.x, dy = b.y - a.y
            let len = max((dx * dx + dy * dy).squareRoot(), 0.0001)
            let t = min(0.5, radius / len)
            return CGPoint(x: a.x + dx * t, y: a.y + dy * t)
        }
        let path = UIBezierPath()
        path.move(to: along(pts[0], pts[1]))
        for i in 1...n {
            let prev = pts[(i - 1) % n], v = pts[i % n], next = pts[(i + 1) % n]
            path.addLine(to: along(v, prev))
            path.addQuadCurve(to: along(v, next), controlPoint: point(v))
        }
        path.close()
        return path
    }

    private static func faceHeight(_ body: [CarPoint], at x: Double) -> Double {
        let ys = body.filter { abs($0.x - x) < 0.001 }.map(\.y)
        guard let lo = ys.min(), let hi = ys.max() else { return 0.6 }
        return (lo + hi) / 2
    }

    private static func wheel(_ s: CarSpec, axle: Double, side: Double) -> SCNNode {
        let node = SCNNode()
        let tire = SCNCylinder(radius: CGFloat(s.wheelRadius), height: 0.27)
        tire.materials = [material(UIColor(white: 0.05, alpha: 1), shininess: 0.1)]
        let rim = SCNCylinder(radius: CGFloat(s.wheelRadius * 0.6), height: 0.28)
        rim.materials = [material(UIColor(white: 0.72, alpha: 1), shininess: 0.8)]
        for g in [tire, rim] {
            let part = SCNNode(geometry: g)
            part.eulerAngles = SCNVector3(0, 0, Float.pi / 2)   // axle along X
            node.addChildNode(part)
        }
        node.position = SCNVector3(Float(side * (s.width / 2 - 0.1)), Float(s.wheelRadius), Float(s.length / 2 - axle))
        return node
    }

    private static func lamp(x: Double, y: Double, z: Double, color: UIColor) -> SCNNode {
        let box = SCNBox(width: 0.34, height: 0.1, length: 0.06, chamferRadius: 0.02)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        box.materials = [m]
        let node = SCNNode(geometry: box)
        node.position = SCNVector3(Float(x), Float(y), Float(z))
        return node
    }

    private static func material(_ color: UIColor, shininess: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .blinn
        m.diffuse.contents = color
        m.specular.contents = UIColor(white: 1, alpha: 1)
        m.shininess = shininess
        return m
    }

    // MARK: Imported files

    /// Whether SceneKit can open the file and it has something to show.
    static func canLoad(_ url: URL) -> Bool { importedNode(url: url, quarterTurns: 0) != nil }

    private static func importedNode(url: URL, quarterTurns: Int) -> SCNNode? {
        guard let scene = try? SCNScene(url: url, options: [.convertToYUp: true]) else { return nil }
        let content = SCNNode()
        for child in scene.rootNode.childNodes { content.addChildNode(child) }
        let box = content.boundingBox
        let sx = Double(box.max.x - box.min.x), sy = Double(box.max.y - box.min.y), sz = Double(box.max.z - box.min.z)
        guard sx > 0, sz > 0, sy > 0, sx.isFinite, sy.isFinite, sz.isFinite else { return nil }

        // Centre on the ground and scale the longer side to a car's length.
        let scale = importedLength / max(sx, sz)
        content.pivot = SCNMatrix4MakeTranslation((box.min.x + box.max.x) / 2, box.min.y, (box.min.z + box.max.z) / 2)
        content.scale = SCNVector3(Float(scale), Float(scale), Float(scale))

        // A model lying along X gets turned to run along Z; the person's own turns go on top.
        let alongX = sx > sz ? 1.0 : 0.0
        let holder = SCNNode()
        holder.eulerAngles = SCNVector3(0, Float((alongX + Double(quarterTurns)) * Double.pi / 2), 0)
        holder.addChildNode(content)
        return holder
    }

    private static func ring(_ color: UIColor) -> SCNNode {
        let torus = SCNTorus(ringRadius: 2.5, pipeRadius: 0.09)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        torus.materials = [m]
        let node = SCNNode(geometry: torus)
        node.position = SCNVector3(0, 0.05, 0)
        return node
    }

    // MARK: Shadow

    private static let shadowImage: UIImage = {
        let size = CGSize(width: 128, height: 128)
        return UIGraphicsImageRenderer(size: size).image { _ in
            // Soft edge: stacked ovals, darkest in the middle.
            for i in 0..<6 {
                let inset = CGFloat(i) * 9
                UIColor(white: 0, alpha: 0.09).setFill()
                UIBezierPath(ovalIn: CGRect(x: inset, y: inset, width: size.width - 2 * inset, height: size.height - 2 * inset)).fill()
            }
        }
    }()

    private static func shadow(length: Double, width: Double) -> SCNNode {
        let plane = SCNPlane(width: CGFloat(width), height: CGFloat(length))
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = shadowImage
        m.writesToDepthBuffer = false
        plane.materials = [m]
        let node = SCNNode(geometry: plane)
        node.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)   // lie flat on the road
        node.position = SCNVector3(0, 0.02, 0)
        return node
    }
}

/// A small orthographic scene holding one car, turned to a heading and viewed from above at a tilt.
@MainActor
final class CarStage {
    let scene = SCNScene()
    private let yaw = SCNNode()
    private let cameraNode = SCNNode()
    private var shown: (choice: CarChoice, paint: UIColor, turns: Int)?
    private var yawDegrees = 0.0
    private var elevation = 0.0

    init(orthographicScale: Double = 3.6) {
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = orthographicScale
        camera.zNear = 0.1
        camera.zFar = 100
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(yaw)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 900
        sun.eulerAngles = SCNVector3(-Float.pi / 3, -Float.pi / 5, 0)
        scene.rootNode.addChildNode(sun)

        setElevation(mapPitch: 0)
    }

    func show(_ choice: CarChoice, paint: UIColor, store: CarModelStore, quarterTurns: Int) {
        if let s = shown, s.choice == choice, s.paint == paint, s.turns == quarterTurns { return }
        shown = (choice, paint, quarterTurns)
        yaw.childNodes.forEach { $0.removeFromParentNode() }
        yaw.addChildNode(CarSceneBuilder.node(for: choice, paint: paint, store: store, quarterTurns: quarterTurns))
    }

    /// Turns the car to `degrees` clockwise from the top of the view, by the shortest way round.
    func setHeading(_ degrees: Double, animated: Bool) {
        var delta = (degrees - yawDegrees).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
        guard abs(delta) > 0.01 else { return }
        yawDegrees += delta
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.25 : 0
        yaw.eulerAngles = SCNVector3(0, Float(-yawDegrees * .pi / 180), 0)
        SCNTransaction.commit()
    }

    /// Looks down at the road the way the map does: the flatter the map's tilt, the more from
    /// above. Never fully overhead, so the car keeps its sides.
    func setElevation(mapPitch: Double) {
        let degrees = min(max(90 - mapPitch, 36), 64)
        guard abs(degrees - elevation) > 0.01 else { return }
        elevation = degrees
        let e = degrees * .pi / 180
        let distance = 30.0, targetY = 0.6
        cameraNode.position = SCNVector3(0, Float(targetY + distance * sin(e)), Float(distance * cos(e)))
        cameraNode.eulerAngles = SCNVector3(Float(-e), 0, 0)
    }

    /// Slow turntable for the Settings preview.
    func spin() {
        yaw.removeAllActions()
        yaw.runAction(SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 14)))
    }

    /// Stops the turntable with the car facing up the screen.
    func holdFront() {
        yaw.removeAllActions()
        yawDegrees = 0
        yaw.eulerAngles = SCNVector3(0, 0, 0)
    }

    /// A transparent SceneKit view showing this stage.
    func makeView(frame: CGRect) -> SCNView {
        let view = SCNView(frame: frame, options: nil)
        view.scene = scene
        view.pointOfView = cameraNode
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.isUserInteractionEnabled = false
        return view
    }
}
#endif
