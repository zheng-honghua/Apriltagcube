import AppKit
import SceneKit
import simd
import SwiftUI

enum AssemblyAxis: Int, CaseIterable {
    case x, y, z

    var vector: Point3 {
        var point = Point3.zero
        point[rawValue] = 1
        return point
    }

    var letter: String { ["X", "Y", "Z"][rawValue] }
    var angleName: String { ["Roll", "Pitch", "Yaw"][rawValue] }
    var color: NSColor {
        switch self {
        case .x: NSColor(srgbRed: 0.79, green: 0.23, blue: 0.28, alpha: 1)
        case .y: NSColor(srgbRed: 0.05, green: 0.47, blue: 0.30, alpha: 1)
        case .z: NSColor(srgbRed: 0.14, green: 0.38, blue: 0.78, alpha: 1)
        }
    }

    // Rz · Ry · Rx. The ring frame includes only the rotations that follow its own.
    func ringFrame(_ rotation: Point3) -> (normal: Point3, u: Point3, v: Point3) {
        let following: Point3
        switch self {
        case .x: following = Point3(0, rotation.y, rotation.z)
        case .y: following = Point3(0, 0, rotation.z)
        case .z: following = .zero
        }
        let frame = CubeRotation(following)
        let axes = AssemblyAxis.allCases
        return (frame.apply(vector), frame.apply(axes[(rawValue + 1) % 3].vector),
                frame.apply(axes[(rawValue + 2) % 3].vector))
    }
}

struct AssemblyRay {
    let origin: Point3
    let direction: Point3
}

struct AssemblyCameraFrame {
    static let fieldOfView = 38.0
    static let verticalTangent = tan(fieldOfView * .pi / 360)

    let size: CGSize
    let right: Point3
    let up: Point3
    let toward: Point3
    let center: Point3
    let distance: Double
    let eyeDistance: Double
    let perspective: Bool

    init(size: CGSize, viewpoint: AssemblyViewpoint, center: Point3, distance: Double, yaw: Double, pitch: Double,
         orthographicDepth: Double? = nil) {
        self.size = size
        (right, up, toward) = viewpoint.basis(yaw: yaw, pitch: pitch)
        self.center = center
        self.distance = distance
        self.perspective = viewpoint == .perspective
        self.eyeDistance = viewpoint == .perspective ? distance : max(distance, orthographicDepth ?? distance)
    }

    var eye: Point3 { center + toward * eyeDistance }
    var halfHeight: Double { distance * Self.verticalTangent }

    func scale(at point: Point3) -> Double {
        let depth = perspective ? simd_dot(eye - point, toward) : distance
        return max(size.height, 1) / (2 * Self.verticalTangent * max(depth, distance * 0.001))
    }

    func project(_ point: Point3) -> CGPoint {
        let offset = point - center
        let scale = scale(at: point)
        return CGPoint(x: size.width / 2 + simd_dot(offset, right) * scale,
                       y: size.height / 2 + simd_dot(offset, up) * scale)
    }

    func ray(at point: CGPoint) -> AssemblyRay {
        let offset = right * (point.x - size.width / 2) + up * (point.y - size.height / 2)
        let screen = offset / scale(at: center)
        if perspective {
            return AssemblyRay(origin: eye, direction: simd_normalize(screen - toward * distance))
        }
        return AssemblyRay(origin: eye + screen, direction: -toward)
    }

    func axisPosition(at point: CGPoint, origin: Point3, axis: Point3) -> Double? {
        let ray = ray(at: point)
        let parallel = simd_dot(ray.direction, axis)
        let denominator = 1 - parallel * parallel
        guard denominator > 0.002 else { return nil }
        let offset = ray.origin - origin
        return (simd_dot(offset, axis) - parallel * simd_dot(offset, ray.direction)) / denominator
    }
}

extension PlacedCube {
    func hitDistance(for ray: AssemblyRay) -> Double? {
        var entry = 0.0
        var exit = Double.infinity
        let half = side / 2
        for axis in worldAxes {
            let start = simd_dot(ray.origin - position, axis)
            let step = simd_dot(ray.direction, axis)
            if abs(step) < 1e-10 {
                if abs(start) > half { return nil }
                continue
            }
            let first = (-half - start) / step
            let last = (half - start) / step
            entry = max(entry, min(first, last))
            exit = min(exit, max(first, last))
            if entry > exit { return nil }
        }
        return entry
    }
}

struct RotationHandle {
    struct Sample {
        let location: CGPoint
        let back: Bool
    }

    static let steps = 96
    let axis: AssemblyAxis
    let samples: [Sample]

    init(axis: AssemblyAxis, cube: PlacedCube, camera: AssemblyCameraFrame) {
        self.axis = axis
        let frame = axis.ringFrame(cube.rotation)
        let radius = max(cube.side * 0.88, 43 / camera.scale(at: cube.position))
        samples = (0...Self.steps).map { index in
            let angle = Double(index) * 2 * .pi / Double(Self.steps)
            let direction = frame.u * cos(angle) + frame.v * sin(angle)
            let point = cube.position + direction * radius
            return Sample(location: camera.project(point), back: simd_dot(direction, camera.eye - cube.position) < 0)
        }
    }

    static func phaseDelta(_ angle: Double, from oldAngle: Double) -> Double {
        (angle - oldAngle).remainder(dividingBy: 2 * .pi)
    }

    func nearest(to point: CGPoint, previous: Double? = nil) -> (angle: Double, distance: Double) {
        var best = (angle: 0.0, distance: Double.infinity)
        var bestScore = Double.infinity
        for index in 0..<Self.steps {
            let first = samples[index].location
            let last = samples[index + 1].location
            let dx = last.x - first.x
            let dy = last.y - first.y
            let length = dx * dx + dy * dy
            guard length > 1e-8 else { continue }
            let progress = max(0, min(1, ((point.x - first.x) * dx + (point.y - first.y) * dy) / length))
            let angle = (Double(index) + progress) * 2 * .pi / Double(Self.steps)
            let distance = hypot(point.x - first.x - progress * dx, point.y - first.y - progress * dy)
            // Favors the current arc if the front and back project onto nearly the same pixels.
            let penalty = previous.map { abs(Self.phaseDelta(angle, from: $0)) * 23 } ?? (samples[index].back ? 0.35 : 0)
            let score = distance + penalty
            if score < bestScore {
                best = (angle, distance)
                bestScore = score
            }
        }
        return best
    }

    var labelPoint: CGPoint {
        let directions: [CGPoint] = [CGPoint(x: 0.82, y: -0.57), CGPoint(x: -0.92, y: -0.18), CGPoint(x: 0.23, y: 0.96)]
        let direction = directions[axis.rawValue]
        let extremum = samples.max {
            $0.location.x * direction.x + $0.location.y * direction.y <
            $1.location.x * direction.x + $1.location.y * direction.y
        }!.location
        return CGPoint(x: extremum.x + direction.x * 18, y: extremum.y + direction.y * 15)
    }
}

private struct MoveHandle {
    let axis: AssemblyAxis
    let start: CGPoint
    let end: CGPoint
    let labelPoint: CGPoint
    let direction: CGPoint
    let length: Double

    init(axis: AssemblyAxis, cube: PlacedCube, camera: AssemblyCameraFrame) {
        self.axis = axis
        let projectedCenter = camera.project(cube.position)
        let scale = camera.scale(at: cube.position)
        let reach = max(cube.extent[axis.rawValue] + cube.side * 0.42, 60 / scale)
        let projectedEnd = camera.project(cube.position + axis.vector * reach)
        let dx = projectedEnd.x - projectedCenter.x
        let dy = projectedEnd.y - projectedCenter.y
        let lineLength = hypot(dx, dy)
        let unit = CGPoint(x: dx / max(lineLength, 1), y: dy / max(lineLength, 1))
        start = projectedCenter
        end = projectedEnd
        direction = unit
        length = lineLength
        labelPoint = CGPoint(x: projectedEnd.x + unit.x * 13, y: projectedEnd.y + unit.y * 13)
    }

    func distance(to point: CGPoint) -> Double {
        guard length >= 15 else { return .infinity }
        let labelDistance = hypot(point.x - labelPoint.x, point.y - labelPoint.y)
        let dx = point.x - start.x
        let dy = point.y - start.y
        let along = dx * direction.x + dy * direction.y
        guard along >= 11, along < length + 8 else { return labelDistance }
        return min(labelDistance, abs(dx * direction.y - dy * direction.x))
    }
}

struct AssemblySceneView: NSViewRepresentable {
    @ObservedObject var design: AssemblyDesign
    let viewpoint: AssemblyViewpoint
    @Binding var tool: AssemblyTool
    let fitRequest: Int

    func makeNSView(context: Context) -> AssemblyViewport { AssemblyViewport() }

    func updateNSView(_ view: AssemblyViewport, context: Context) {
        view.configure(design: design, viewpoint: viewpoint, tool: tool, fitRequest: fitRequest) {
            self.tool = $0
        }
    }
}

final class AssemblyViewport: NSView {
    private let render = SCNView()
    private let stage = AssemblyStage()
    private let overlay = AssemblyOverlay()

    private weak var design: AssemblyDesign?
    private var tool = AssemblyTool.rotate
    private var notifyTool: ((AssemblyTool) -> Void)?
    private var viewpoint = AssemblyViewpoint.perspective
    private var fitRequest = 0
    private var objectIDs: [UUID] = []
    private var focus = Point3(0, 0, 30)
    private var yaw = -0.70
    private var pitch = 0.53
    private var distance = 300.0
    private var fitDistance = 300.0
    private var hoveredAxis: AssemblyAxis?
    private var activeAxis: AssemblyAxis?
    private var tracking: NSTrackingArea?
    private var backgroundStart: CGPoint?
    private var backgroundDragged = false
    private var drag: GizmoDrag?

    private enum GizmoDrag {
        case rotate(UUID, Point3, RotationHandle, phase: Double, total: Double)
        case move(UUID, Point3, AssemblyAxis, AssemblyCameraFrame, start: Double, screenStart: CGPoint, direction: CGPoint)
    }

    private var camera: AssemblyCameraFrame {
        AssemblyCameraFrame(size: bounds.size, viewpoint: viewpoint, center: focus, distance: distance,
                            yaw: yaw, pitch: pitch, orthographicDepth: fitDistance)
    }

    private var selectedCube: PlacedCube? {
        guard let design, let index = design.selectedIndex, design.cubes[index].canDraw else { return nil }
        return design.cubes[index]
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        render.scene = stage.scene
        render.pointOfView = stage.camera
        render.backgroundColor = AssemblyStage.background
        render.antialiasingMode = .multisampling4X
        render.rendersContinuously = false
        render.preferredFramesPerSecond = 60
        addSubview(render)
        addSubview(overlay)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("方块组合三维预览")
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func layout() {
        super.layout()
        render.frame = bounds
        overlay.frame = bounds
        refreshCamera()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    func configure(design: AssemblyDesign, viewpoint: AssemblyViewpoint, tool: AssemblyTool,
                   fitRequest: Int, notifyTool: @escaping (AssemblyTool) -> Void) {
        self.design = design
        self.notifyTool = notifyTool
        self.tool = tool
        let fitChanged = self.fitRequest != fitRequest || self.viewpoint != viewpoint
        let ids = design.cubes.map(\.id)
        let objectAdded = ids.contains { !objectIDs.contains($0) }
        self.viewpoint = viewpoint
        self.fitRequest = fitRequest
        self.objectIDs = ids
        if fitChanged || objectAdded {
            drag = nil
            activeAxis = nil
            if fitChanged && viewpoint == .perspective {
                yaw = -0.70
                pitch = 0.53
            }
            fit()
        }
        refreshModel()
    }

    private func refreshModel() {
        guard let design else { return }
        stage.updateCubes(design.cubes.filter(\.canDraw), selection: design.selected)
        refreshCamera()
    }

    private func refreshCamera() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        stage.updateCamera(camera, referenceDistance: fitDistance)
        drawHandles()
    }

    private func drawHandles() {
        let frame = camera
        if case .rotate = drag {
            // Keep all handles fixed while the pointer follows its starting ring.
        } else {
            overlay.rings = tool == .rotate ? selectedCube.map { cube in
                AssemblyAxis.allCases.map { RotationHandle(axis: $0, cube: cube, camera: frame) }
            } ?? [] : []
        }
        overlay.arrows = tool == .move ? selectedCube.map { cube in
            AssemblyAxis.allCases.map { MoveHandle(axis: $0, cube: cube, camera: frame) }
        } ?? [] : []
        overlay.emphasized = activeAxis ?? hoveredAxis
        overlay.needsDisplay = true
    }

    private func fit() {
        let cubes = design?.cubes.filter(\.canDraw) ?? []
        if let first = cubes.first {
            let lower = cubes.reduce(first.position - first.extent) { simd_min($0, $1.position - $1.extent) }
            let upper = cubes.reduce(first.position + first.extent) { simd_max($0, $1.position + $1.extent) }
            focus = (lower + upper) / 2
            let radius = max(simd_length(upper - lower) / 2, 0.1)
            fitDistance = radius * 1.65 / AssemblyCameraFrame.verticalTangent
        } else {
            focus = Point3(0, 0, 30)
            fitDistance = 250
        }
        distance = fitDistance
        stage.updateGround(center: focus, range: fitDistance)
    }

    private func selectCube(at point: CGPoint) -> UUID? {
        let ray = camera.ray(at: point)
        return design?.cubes.filter(\.canDraw).compactMap { cube in
            cube.hitDistance(for: ray).map { (cube.id, $0) }
        }.min { $0.1 < $1.1 }?.0
    }

    private func chooseTool(_ tool: AssemblyTool) {
        guard self.tool != tool else { return }
        self.tool = tool
        notifyTool?(tool)
    }

    private func handleAt(_ point: CGPoint) -> (axis: AssemblyAxis, phase: Double)? {
        if tool == .rotate {
            return overlay.rings.compactMap { ring -> (AssemblyAxis, Double, Double)? in
                let closest = ring.nearest(to: point)
                let label = hypot(point.x - ring.labelPoint.x, point.y - ring.labelPoint.y)
                let distance = min(closest.distance, label)
                return distance < 10 ? (ring.axis, closest.angle, distance) : nil
            }.min { $0.2 < $1.2 }.map { ($0.0, $0.1) }
        }
        return overlay.arrows.map { ($0.axis, $0.distance(to: point)) }
            .filter { $0.1 < 10 }.min { $0.1 < $1.1 }.map { ($0.0, 0) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        let object = selectCube(at: location)
        if event.clickCount >= 2, let object {
            design?.selected = object
            chooseTool(.move)
            refreshModel()
            return
        }
        if let cube = selectedCube, let hit = handleAt(location) {
            activeAxis = hit.axis
            if tool == .rotate, let ring = overlay.rings.first(where: { $0.axis == hit.axis }) {
                drag = .rotate(cube.id, cube.rotation, ring, phase: hit.phase, total: 0)
            } else if let arrow = overlay.arrows.first(where: { $0.axis == hit.axis }) {
                let frame = camera
                let start = frame.axisPosition(at: location, origin: cube.position, axis: hit.axis.vector) ?? 0
                drag = .move(cube.id, cube.position, hit.axis, frame, start: start, screenStart: location, direction: arrow.direction)
            }
            NSCursor.closedHand.set()
            drawHandles()
            return
        }
        if let object {
            design?.selected = object
            chooseTool(.rotate)
            refreshModel()
        } else {
            backgroundStart = location
            backgroundDragged = false
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case let .rotate(id, original, ring, phase, total):
            guard let design, let index = design.cubes.firstIndex(where: { $0.id == id }) else { return }
            let next = ring.nearest(to: point, previous: phase).angle
            let updated = total + RotationHandle.phaseDelta(next, from: phase)
            var rotation = original
            rotation[ring.axis.rawValue] += updated * 180 / .pi
            design.cubes[index].rotation = rotation
            drag = .rotate(id, original, ring, phase: next, total: updated)
            refreshModel()
        case let .move(id, original, axis, frame, start, screenStart, direction):
            guard let design, let index = design.cubes.firstIndex(where: { $0.id == id }) else { return }
            let projectedDelta = (point.x - screenStart.x) * direction.x + (point.y - screenStart.y) * direction.y
            let estimate = projectedDelta / frame.scale(at: original)
            let precise = frame.axisPosition(at: point, origin: original, axis: axis.vector).map { $0 - start }
            // Keep the screen-space fallback when the ray approaches the axis vanishing point.
            let travel = precise.flatMap { abs($0) < max(abs(estimate) * 6, design.cubes[index].side * 2) ? $0 : nil } ?? estimate
            let position = original + axis.vector * travel
            let indexOfAxis = axis.rawValue
            let tolerance = min(9 / frame.scale(at: original), design.cubes[index].side * 0.15)
            var destination = event.modifierFlags.contains(.option) ? position :
                design.snapped(position, for: index, axes: [indexOfAxis], tolerance: tolerance)
            destination[indexOfAxis] = min(1_000_000, max(-1_000_000, destination[indexOfAxis]))
            design.cubes[index].position = destination
            refreshModel()
        case nil:
            if let start = backgroundStart, backgroundDragged || hypot(point.x - start.x, point.y - start.y) > 3 {
                backgroundDragged = true
                adjustView(dx: event.deltaX, dy: -event.deltaY, pan: event.modifierFlags.contains(.shift))
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if backgroundStart != nil, !backgroundDragged {
            design?.selected = nil
            refreshModel()
        }
        backgroundStart = nil
        backgroundDragged = false
        drag = nil
        activeAxis = nil
        drawHandles()
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDragged(with event: NSEvent) {
        adjustView(dx: event.deltaX, dy: -event.deltaY, pan: event.modifierFlags.contains(.shift))
    }

    private func adjustView(dx: Double, dy: Double, pan: Bool) {
        if viewpoint == .perspective, !pan {
            yaw += dx * 0.009
            pitch = max(-1.43, min(1.43, pitch - dy * 0.009))
        } else {
            let camera = self.camera
            focus -= (camera.right * dx + camera.up * dy) / camera.scale(at: focus)
        }
        refreshCamera()
    }

    override func scrollWheel(with event: NSEvent) {
        guard drag == nil else { return }
        zoom(by: -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.009 : 0.055))
    }

    override func magnify(with event: NSEvent) {
        guard drag == nil else { return }
        zoom(by: -event.magnification)
    }

    private func zoom(by value: Double) {
        let minimum = viewpoint == .perspective ? 0.23 : 0.11
        distance = max(fitDistance * minimum, min(fitDistance * 8, distance * exp(value)))
        refreshCamera()
    }

    override func mouseMoved(with event: NSEvent) { updateHover(at: convert(event.locationInWindow, from: nil)) }

    override func mouseExited(with event: NSEvent) {
        hoveredAxis = nil
        if activeAxis == nil { NSCursor.arrow.set() }
        drawHandles()
    }

    private func updateHover(at point: CGPoint) {
        let axis = handleAt(point)?.axis
        if axis != hoveredAxis {
            hoveredAxis = axis
            drawHandles()
        }
        (axis == nil ? NSCursor.arrow : NSCursor.openHand).set()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            design?.selected = nil
            refreshModel()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class AssemblyOverlay: NSView {
    var rings: [RotationHandle] = []
    var arrows: [MoveHandle] = []
    var emphasized: AssemblyAxis?

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for ring in rings {
            let front = NSBezierPath()
            let back = NSBezierPath()
            let active = ring.axis == emphasized
            for (a, b) in zip(ring.samples, ring.samples.dropFirst()) {
                let path = a.back && b.back ? back : front
                path.move(to: a.location)
                path.line(to: b.location)
            }
            back.setLineDash([3, 3], count: 2, phase: 0)
            stroke(back, color: ring.axis.color.withAlphaComponent(active ? 0.65 : 0.38), width: active ? 2.7 : 1.55)
            stroke(front, color: ring.axis.color, width: active ? 3.6 : 2.15)
        }
        for arrow in arrows where arrow.length >= 15 {
            let color = arrow.axis.color
            let line = NSBezierPath()
            line.move(to: arrow.start)
            line.line(to: arrow.end)
            stroke(line, color: color, width: arrow.axis == emphasized ? 4 : 2.7)
            let u = arrow.direction
            let base = CGPoint(x: arrow.end.x - u.x * 11, y: arrow.end.y - u.y * 11)
            let tip = NSBezierPath()
            tip.move(to: arrow.end)
            tip.line(to: CGPoint(x: base.x - u.y * 4.5, y: base.y + u.x * 4.5))
            tip.line(to: CGPoint(x: base.x + u.y * 4.5, y: base.y - u.x * 4.5))
            tip.close()
            color.setFill()
            tip.fill()
        }
        if let center = arrows.first?.start {
            let hub = NSBezierPath(ovalIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
            NSColor.white.setFill()
            hub.fill()
            NSColor(white: 0.28, alpha: 1).setStroke()
            hub.lineWidth = 1.2
            hub.stroke()
        }
        for ring in rings {
            drawLabel(ring.axis.angleName, point: ring.labelPoint, axis: ring.axis)
        }
        for arrow in arrows where arrow.length >= 15 {
            drawLabel(arrow.axis.letter, point: arrow.labelPoint, axis: arrow.axis)
        }
    }

    private func stroke(_ path: NSBezierPath, color: NSColor, width: Double) {
        guard !path.isEmpty else { return }
        path.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.78).setStroke()
        path.lineWidth = width + 1.7
        path.stroke()
        color.setStroke()
        path.lineWidth = width
        path.stroke()
    }

    private func drawLabel(_ value: String, point: CGPoint, axis: AssemblyAxis) {
        let color = axis.color
        let active = emphasized == axis
        let text = NSAttributedString(string: value, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: active ? NSColor.white : color
        ])
        let size = text.size()
        let location = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        let label = NSBezierPath(roundedRect: CGRect(origin: location, size: size).insetBy(dx: -5, dy: -2),
                                xRadius: 4, yRadius: 4)
        (active ? color : NSColor.white.withAlphaComponent(0.95)).setFill()
        label.fill()
        if !active {
            color.withAlphaComponent(0.35).setStroke()
            label.stroke()
        }
        text.draw(at: location)
    }
}

final class AssemblyStage {
    static let background = NSColor(srgbRed: 0.90, green: 0.936, blue: 0.931, alpha: 1)
    let scene = SCNScene()
    let camera = SCNNode()
    private let ground = SCNNode()
    private let key = SCNNode()
    private var rendered: [UUID: RenderedCube] = [:]

    private struct Appearance: Equatable {
        let family: String
        let ids: [Int?]
        let side: Double
        let tagSize: Double

        init(_ cube: PlacedCube) {
            family = cube.familyName
            ids = cube.parameters.ids
            side = cube.side
            tagSize = cube.tagSize
        }
    }

    private struct RenderedCube {
        let node: SCNNode
        let appearance: Appearance
        let shadow: SCNNode

        func remove() {
            node.removeFromParentNode()
            shadow.removeFromParentNode()
        }
    }

    init() {
        scene.background.contents = Self.background
        let lens = SCNCamera()
        lens.fieldOfView = AssemblyCameraFrame.fieldOfView
        lens.projectionDirection = .vertical
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(ground)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 300
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)

        let directional = SCNLight()
        directional.type = .directional
        directional.color = NSColor(srgbRed: 1, green: 0.97, blue: 0.91, alpha: 1)
        directional.intensity = 710
        directional.castsShadow = true
        directional.shadowMapSize = CGSize(width: 2048, height: 2048)
        directional.shadowColor = NSColor(srgbRed: 0.09, green: 0.20, blue: 0.19, alpha: 0.32)
        directional.shadowSampleCount = 12
        directional.shadowRadius = 4
        directional.shadowBias = 1.2
        key.light = directional
        scene.rootNode.addChildNode(key)

        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 230
        fill.color = NSColor(srgbRed: 0.83, green: 0.93, blue: 1, alpha: 1)
        let fillNode = SCNNode()
        fillNode.light = fill
        fillNode.position = SCNVector3(3, 7, 4)
        fillNode.look(at: SCNVector3Zero, up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(fillNode)
    }

    func updateCamera(_ frame: AssemblyCameraFrame, referenceDistance: Double) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        camera.simdPosition = SIMD3<Float>(frame.eye)
        let basis = simd_float3x3(columns: (SIMD3<Float>(frame.right), SIMD3<Float>(frame.up), SIMD3<Float>(frame.toward)))
        camera.simdOrientation = simd_quatf(basis)
        camera.camera?.usesOrthographicProjection = !frame.perspective
        camera.camera?.orthographicScale = frame.halfHeight
        camera.camera?.zNear = min(frame.distance, referenceDistance) * 0.006
        camera.camera?.zFar = max(frame.distance, referenceDistance) * 20
        scene.fogColor = Self.background
        scene.fogStartDistance = frame.eyeDistance + referenceDistance * 0.17
        scene.fogEndDistance = frame.eyeDistance + referenceDistance * 1.5
        SCNTransaction.commit()
    }

    func updateGround(center: Point3, range: Double) {
        ground.childNodes.forEach { $0.removeFromParentNode() }
        let span = range * 4
        let plane = SCNPlane(width: span, height: span)
        let material = SCNMaterial()
        material.diffuse.contents = NSColor(srgbRed: 0.87, green: 0.91, blue: 0.903, alpha: 1)
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        plane.materials = [material]
        let surface = SCNNode(geometry: plane)
        let z = -max(0.0001, range * 0.00004)
        surface.simdPosition = SIMD3<Float>(Float(center.x), Float(center.y), Float(z))
        surface.renderingOrder = -100
        surface.castsShadow = false
        ground.addChildNode(surface)

        let suggested = range / 17
        let magnitude = pow(10, floor(log10(suggested)))
        let base = suggested / magnitude
        let step = (base < 2 ? 1 : base < 5 ? 2 : 5) * magnitude
        let xStart = floor((center.x - span / 2) / step)
        let yStart = floor((center.y - span / 2) / step)
        let count = Int(ceil(span / step))
        var minor: [SCNVector3] = []
        var major: [SCNVector3] = []
        for offset in 0...count {
            let x = xStart + Double(offset)
            let y = yStart + Double(offset)
            let vertical = [SCNVector3(x * step, center.y - span / 2, z), SCNVector3(x * step, center.y + span / 2, z)]
            let horizontal = [SCNVector3(center.x - span / 2, y * step, z), SCNVector3(center.x + span / 2, y * step, z)]
            if x.truncatingRemainder(dividingBy: 5) == 0 { major += vertical } else { minor += vertical }
            if y.truncatingRemainder(dividingBy: 5) == 0 { major += horizontal } else { minor += horizontal }
        }
        let minorColor = NSColor(srgbRed: 0.80, green: 0.86, blue: 0.85, alpha: 1)
        let majorColor = NSColor(srgbRed: 0.73, green: 0.81, blue: 0.79, alpha: 1)
        for (vertices, color) in [(minor, minorColor), (major, majorColor)] where !vertices.isEmpty {
            let grid = Self.lineNode(vertices, color: color)
            grid.renderingOrder = -90
            grid.geometry?.firstMaterial?.readsFromDepthBuffer = false
            ground.addChildNode(grid)
        }
        key.simdPosition = SIMD3<Float>(center + Point3(-0.9, 0.85, 1.9) * range)
        key.look(at: SCNVector3(center.x, center.y, center.z), up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 0, -1))
        key.light?.orthographicScale = range * 0.9
        key.light?.zNear = range * 0.01
        key.light?.zFar = range * 5
    }

    func updateCubes(_ cubes: [PlacedCube], selection: UUID?) {
        let ids = Set(cubes.map(\.id))
        for id in rendered.keys.filter({ !ids.contains($0) }) {
            rendered.removeValue(forKey: id)?.remove()
        }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        for cube in cubes {
            let appearance = Appearance(cube)
            if rendered[cube.id]?.appearance != appearance {
                rendered[cube.id]?.remove()
                let node = Self.makeCube(cube)
                let shadow = Self.makeContactShadow()
                scene.rootNode.addChildNode(node)
                scene.rootNode.addChildNode(shadow)
                rendered[cube.id] = RenderedCube(node: node, appearance: appearance, shadow: shadow)
            }
            guard let entry = rendered[cube.id] else { continue }
            let node = entry.node
            node.simdPosition = SIMD3<Float>(cube.position)
            let axes = cube.worldAxes
            let basis = simd_float3x3(columns: (SIMD3<Float>(axes[0]), SIMD3<Float>(axes[1]), SIMD3<Float>(axes[2])))
            node.simdOrientation = simd_quatf(basis)
            node.childNode(withName: "selection", recursively: false)?.isHidden = cube.id != selection
            let extent = cube.extent
            let clearance = max(0, cube.position.z - extent.z)
            let spread = 1.35 + min(0.7, clearance / cube.side)
            entry.shadow.simdPosition = SIMD3<Float>(Float(cube.position.x + clearance * 0.15),
                                                     Float(cube.position.y - clearance * 0.10), -0.00005)
            entry.shadow.simdScale = SIMD3<Float>(Float(extent.x * 2 * spread), Float(extent.y * 2 * spread), 1)
            entry.shadow.opacity = 0.66 * exp(-clearance / (cube.side * 0.38))
            entry.shadow.isHidden = cube.position.z + extent.z <= 0
        }
        SCNTransaction.commit()
    }

    private static func makeCube(_ cube: PlacedCube) -> SCNNode {
        let node = SCNNode()
        let family = cube.family
        for (index, face) in Catalog.shared.faces.enumerated() {
            let n = Point3(face.normal[0], face.normal[1], face.normal[2])
            let u = Point3(face.right[0], face.right[1], face.right[2])
            let v = Point3(face.up[0], face.up[1], face.up[2])
            let corners = [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)]
            let vertices = corners.map { x, y -> SCNVector3 in
                let point = (n * 0.5 + u * x + v * y) * cube.side
                return SCNVector3(point.x, point.y, point.z)
            }
            let normal = SCNVector3(n.x, n.y, n.z)
            let sources = [
                SCNGeometrySource(vertices: vertices),
                SCNGeometrySource(normals: Array(repeating: normal, count: 4)),
                SCNGeometrySource(textureCoordinates: [CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1),
                                                        CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 0)])
            ]
            let geometry = SCNGeometry(sources: sources, elements: [
                SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3], primitiveType: .triangles)
            ])
            let material = SCNMaterial()
            material.lightingModel = .blinn
            material.shininess = 0.25
            material.specular.contents = NSColor(white: 0.19, alpha: 1)
            material.diffuse.minificationFilter = .linear
            material.diffuse.magnificationFilter = .nearest
            material.diffuse.mipFilter = .linear
            if cube.enabled[index], family.patterns.indices.contains(cube.tagIDs[index]),
               cube.tagSize.isFinite, cube.tagSize > 0 {
                material.diffuse.contents = tagTexture(rows: family.patterns[cube.tagIDs[index]], cells: family.width,
                                                       ratio: min(1, cube.tagSize / cube.side))
            } else {
                material.diffuse.contents = NSColor(white: 0.98, alpha: 1)
            }
            geometry.materials = [material]
            node.addChildNode(SCNNode(geometry: geometry))
        }
        let half = cube.side * 0.5007
        let points: [SCNVector3] = (0..<8).map { index in
            SCNVector3(index & 1 == 0 ? -half : half, index & 2 == 0 ? -half : half, index & 4 == 0 ? -half : half)
        }
        var edges: [SCNVector3] = []
        for index in points.indices {
            for bit in [1, 2, 4] where index & bit == 0 {
                edges += [points[index], points[index | bit]]
            }
        }
        let outline = lineNode(edges, color: NSColor(srgbRed: 0.03, green: 0.48, blue: 0.43, alpha: 1))
        outline.name = "selection"
        outline.renderingOrder = 2
        node.addChildNode(outline)
        return node
    }

    private static func tagTexture(rows: [Int], cells: Int, ratio: Double) -> CGImage? {
        let size = 512
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setAllowsAntialiasing(false)
        context.setFillColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(red: 0.023, green: 0.029, blue: 0.030, alpha: 1)
        let start = Double(size) * (1 - ratio) / 2
        let pitch = Double(size) * ratio / Double(cells)
        for (row, bits) in rows.enumerated() {
            for column in 0..<cells where bits & (1 << column) != 0 {
                context.fill(CGRect(x: start + Double(column) * pitch,
                                    y: start + Double(cells - 1 - row) * pitch, width: pitch, height: pitch))
            }
        }
        return context.makeImage()
    }

    private static let contactTexture: CGImage? = {
        let size = 128
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: context.colorSpace, colors: [
                CGColor(red: 0.16, green: 0.25, blue: 0.25, alpha: 0.45),
                CGColor(red: 0.16, green: 0.25, blue: 0.25, alpha: 0.23),
                CGColor(red: 0.16, green: 0.25, blue: 0.25, alpha: 0)
              ] as CFArray, locations: [0, 0.56, 1]) else { return nil }
        let center = CGPoint(x: size / 2, y: size / 2)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: Double(size) / 2, options: [])
        return context.makeImage()
    }()

    private static func makeContactShadow() -> SCNNode {
        let plane = SCNPlane(width: 1, height: 1)
        let material = SCNMaterial()
        material.diffuse.contents = contactTexture
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.castsShadow = false
        node.renderingOrder = -80
        return node
    }

    private static func lineNode(_ vertices: [SCNVector3], color: NSColor) -> SCNNode {
        let source = SCNGeometrySource(vertices: vertices)
        let indices = vertices.indices.map(UInt32.init)
        let geometry = SCNGeometry(sources: [source], elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color
        material.writesToDepthBuffer = false
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.castsShadow = false
        return node
    }
}
