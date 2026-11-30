import simd
import SwiftUI

typealias Point3 = SIMD3<Double>

struct CubeRotation {
    let x: Point3
    let y: Point3
    let z: Point3

    init(_ degrees: Point3) {
        let a = degrees.x.truncatingRemainder(dividingBy: 360) * .pi / 180
        let b = degrees.y.truncatingRemainder(dividingBy: 360) * .pi / 180
        let c = degrees.z.truncatingRemainder(dividingBy: 360) * .pi / 180
        let (sx, cx, sy, cy, sz, cz) = (sin(a), cos(a), sin(b), cos(b), sin(c), cos(c))
        x = Point3(cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx)
        y = Point3(sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx)
        z = Point3(-sy, cy * sx, cy * cx)
    }

    func apply(_ point: Point3) -> Point3 {
        Point3(simd_dot(x, point), simd_dot(y, point), simd_dot(z, point))
    }

    var span: Point3 {
        Point3(x.indices.reduce(0) { $0 + abs(x[$1]) },
               y.indices.reduce(0) { $0 + abs(y[$1]) },
               z.indices.reduce(0) { $0 + abs(z[$1]) })
    }
}

private extension Family {
    var idRange: String { "0–\(patterns.count - 1)" }
}

struct PlacedCube: Identifiable {
    let id = UUID()
    let number: Int
    var familyName = "tag36h11"
    var side = 60.0
    var tagSize = 50.0
    var depth = 0.8
    var tagIDs: [Int]
    var enabled = Array(repeating: true, count: Catalog.shared.faces.count)
    var position = SIMD3<Double>(0, 0, 30)
    var rotation = SIMD3<Double>.zero

    var name: String { "方块 \(number)" }
    var family: Family { Catalog.shared.families[familyName]! }
    var transform: CubeRotation { CubeRotation(rotation) }
    var extent: Point3 { transform.span * (side / 2) }
    var parameters: Settings {
        Settings(family: familyName, cube: side, size: tagSize, depth: depth,
                 ids: zip(enabled, tagIDs).map { $0 ? $1 : nil })
    }

    var validation: String? {
        guard (0.1...100_000).contains(side), (0.1...side).contains(tagSize) else {
            return "请检查方块和码的边长。"
        }
        let margin = familyName == "tag36h11" ? tagSize / Double(family.width) : 0
        guard depth >= 0.001, depth + 0.001 <= (side - tagSize) / 2 + margin else {
            return "嵌入深度超出允许范围。"
        }
        guard enabled.contains(true) else { return "请至少启用一个面。" }
        guard zip(enabled, tagIDs).allSatisfy({ active, id in !active || family.patterns.indices.contains(id) }) else {
            return "已启用面的 ID 必须为 \(family.idRange)。"
        }
        guard position.indices.allSatisfy({ (-1_000_000...1_000_000).contains(position[$0]) }),
              rotation.indices.allSatisfy({ rotation[$0].isFinite }) else {
            return "请输入有效的中心坐标与旋转角度，坐标范围为 ±1,000,000 mm。"
        }
        return nil
    }

    var canDraw: Bool {
        (0.1...100_000).contains(side) &&
        position.indices.allSatisfy({ (-1_000_000...1_000_000).contains(position[$0]) }) &&
        rotation.indices.allSatisfy({ rotation[$0].isFinite })
    }

    func export() -> AssemblySettings.Cube {
        AssemblySettings.Cube(settings: parameters,
                              position: position.indices.map { position[$0] },
                              rotation: rotation.indices.map { rotation[$0] })
    }
}

struct AssemblySettings: Encodable {
    struct Cube: Encodable {
        let settings: Settings
        let position: [Double]
        let rotation: [Double]
    }

    let mode = "assembly"
    let cubes: [Cube]
    let fuse: Bool
}

final class AssemblyDesign: ObservableObject {
    @Published var cubes: [PlacedCube] = []
    @Published var selected: UUID?
    @Published var snapCenters = true
    @Published var snapEdges = true
    @Published var fuse = true

    private var nextNumber = 1
    var selectedIndex: Int? { cubes.firstIndex { $0.id == selected } }

    var validation: String? {
        if cubes.isEmpty { return "请至少添加一个方块。" }
        for cube in cubes {
            if let message = cube.validation { return "\(cube.name) · \(message)" }
        }
        return nil
    }

    var settings: AssemblySettings { AssemblySettings(cubes: cubes.map { $0.export() }, fuse: fuse) }

    init() {
        addCube()
        selected = nil
    }

    func addCube() {
        let family = Catalog.shared.families["tag36h11"]!
        var previous = Set(cubes.filter { $0.familyName == "tag36h11" }.flatMap { $0.parameters.ids.compactMap { $0 } })
        let tagIDs = Catalog.shared.faces.indices.map { offset in
            let next = family.patterns.indices.first(where: { !previous.contains($0) }) ?? offset
            previous.insert(next)
            return next
        }
        var cube = PlacedCube(number: nextNumber, tagIDs: tagIDs)
        nextNumber += 1
        let visible = cubes.filter(\.canDraw)
        let reference = visible.first { $0.id == selected } ?? visible.first
        if let reference, let right = visible.map({ $0.position.x + $0.extent.x }).max() {
            cube.position = Point3(right + cube.side * 0.75, reference.position.y, reference.position.z)
        }
        cubes.append(cube)
        selected = cube.id
    }

    func removeCube() {
        guard let index = selectedIndex else { return }
        cubes.remove(at: index)
        selected = cubes.isEmpty ? nil : cubes[min(index, cubes.count - 1)].id
    }

    func stack(on target: PlacedCube) {
        guard let index = selectedIndex, cubes[index].canDraw, target.canDraw else { return }
        let height = cubes[index].extent.z + target.extent.z
        cubes[index].position = target.position + Point3(0, 0, height)
    }

    func snapped(_ candidate: Point3, for index: Int, axes: [Int], tolerance: Double) -> Point3 {
        guard snapCenters || snapEdges else { return candidate }
        let cube = cubes[index]
        let extent = cube.extent
        var result = candidate
        for axis in axes {
            var nearest = tolerance
            for other in cubes where other.id != cube.id && other.canDraw {
                let center = other.position[axis]
                var targets = snapCenters ? [center] : []
                if snapEdges {
                    let span = other.extent[axis]
                    targets += [center - span - extent[axis], center + span + extent[axis],
                                center - span + extent[axis], center + span - extent[axis]]
                }
                for target in targets {
                    let distance = abs(target - candidate[axis])
                    if distance < nearest {
                        result[axis] = target
                        nearest = distance
                    }
                }
            }
        }
        return result
    }
}

enum AssemblyTool: String, CaseIterable, Identifiable {
    case rotate = "旋转"
    case move = "移动"

    var id: Self { self }
    var icon: String { self == .rotate ? "rotate.3d" : "arrow.up.and.down.and.arrow.left.and.right" }
    var instruction: String {
        switch self {
        case .rotate: "拖动 Roll、Pitch 或 Yaw 环 · 双击方块切换到移动"
        case .move: "拖动 X、Y 或 Z 轴 · 单击方块切换到旋转"
        }
    }
}

enum AssemblyViewpoint: String, CaseIterable, Identifiable {
    case perspective = "透视"
    case top = "俯视"
    case front = "正视"
    case side = "侧视"

    var id: Self { self }

    func basis(yaw: Double, pitch: Double) -> (right: Point3, up: Point3, toward: Point3) {
        switch self {
        case .perspective:
            let (cy, sy, cp, sp) = (cos(yaw), sin(yaw), cos(pitch), sin(pitch))
            return (Point3(-cy, sy, 0), Point3(-sy * sp, -cy * sp, cp), Point3(sy * cp, cy * cp, sp))
        case .top: return (Point3(1, 0, 0), Point3(0, 1, 0), Point3(0, 0, 1))
        case .front: return (Point3(1, 0, 0), Point3(0, 0, 1), Point3(0, -1, 0))
        case .side: return (Point3(0, 1, 0), Point3(0, 0, 1), Point3(1, 0, 0))
        }
    }
}

extension PlacedCube {
    var worldAxes: [Point3] {
        let matrix = transform
        return (0..<3).map { Point3(matrix.x[$0], matrix.y[$0], matrix.z[$0]) }
    }

    func overlaps(_ other: PlacedCube) -> Bool {
        let a = worldAxes
        let b = other.worldAxes
        let directions = a + b + a.flatMap { left in b.map { simd_cross(left, $0) } }
        let offset = other.position - position
        let epsilon = min(side, other.side) * 1e-7
        for direction in directions where simd_length_squared(direction) > 1e-12 {
            let axis = simd_normalize(direction)
            let reachA = a.reduce(0.0) { $0 + abs(simd_dot($1, axis)) } * side / 2
            let reachB = b.reduce(0.0) { $0 + abs(simd_dot($1, axis)) } * other.side / 2
            if abs(simd_dot(offset, axis)) >= reachA + reachB - epsilon { return false }
        }
        return true
    }
}

struct AssemblyEditor: View {
    @ObservedObject var design: AssemblyDesign
    @ObservedObject var output: DesignExport
    @ViewState(wrappedValue: AssemblyViewpoint.perspective) private var viewpoint: AssemblyViewpoint
    @ViewState(wrappedValue: AssemblyTool.rotate) private var tool: AssemblyTool
    @ViewState(wrappedValue: 0) private var fitRequest: Int

    private var intersection: String? {
        guard let index = design.selectedIndex, design.cubes[index].canDraw else { return nil }
        let selected = design.cubes[index]
        let intersecting = design.cubes.filter { $0.id != selected.id && $0.canDraw && selected.overlaps($0) }
        guard let first = intersecting.first else { return nil }
        let target = intersecting.count == 1 ? first.name : "\(intersecting.count) 个方块"
        return design.fuse ? "与\(target)相交 · 导出时融合" : "与\(target)相交"
    }

    var body: some View {
        DesignerLayout {
            VStack(alignment: .leading, spacing: 12) {
                WorkspaceHeading(title: "多方块组合", icon: "shippingbox") {
                    Button("新建方块", systemImage: "plus", action: design.addCube)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("n", modifiers: .command)
                }
                HStack(spacing: 10) {
                    Picker("视图", selection: $viewpoint) {
                        ForEach(AssemblyViewpoint.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 255)
                    Spacer()
                    Picker("操控工具", selection: $tool) {
                        ForEach(AssemblyTool.allCases) { item in
                            Label(item.rawValue, systemImage: item.icon).tag(item)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 122)
                    .disabled(design.selectedIndex == nil)
                    Button {
                        fitRequest += 1
                    } label: {
                        Image(systemName: "viewfinder")
                    }
                    .accessibilityLabel("适合窗口")
                    .help("重置视角和缩放，使所有方块适合窗口")
                }
                AssemblySceneView(design: design, viewpoint: viewpoint, tool: $tool, fitRequest: fitRequest)
                    .workspaceCanvas()
                HStack(spacing: 8) {
                    Image(systemName: tool.icon)
                    Text(design.selectedIndex == nil ? "单击方块显示旋转环 · 双击显示移动轴" : tool.instruction)
                    Spacer(minLength: 8)
                    if let intersection {
                        Label(intersection, systemImage: "square.on.square")
                            .foregroundStyle(accent)
                            .lineLimit(1)
                    } else {
                        Text(viewpoint == .perspective ? "拖动空白旋转视角 · 滚动缩放" : "拖动空白平移 · 滚动缩放")
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(muted)
            }
        } inspector: {
            InspectorSection(title: "方块") {
                Picker("当前方块", selection: $design.selected) {
                    Text("未选中").tag(UUID?.none)
                    ForEach(design.cubes) { Text($0.name).tag(Optional($0.id)) }
                }
                HStack {
                    Menu("叠放到…") {
                        ForEach(design.cubes.filter { $0.id != design.selected && $0.canDraw }) { target in
                            Button(target.name) { design.stack(on: target) }
                        }
                    }
                    .disabled(design.selectedIndex == nil || design.cubes.count < 2)
                    Spacer()
                    Button("移除", systemImage: "minus", action: design.removeCube)
                        .disabled(design.selectedIndex == nil)
                }
            }
            if let index = design.selectedIndex {
                Divider()
                InspectorSection(title: "位置与旋转") {
                    let cube = $design.cubes[index]
                    DecimalInput(title: "中心 X", value: cube.position.x)
                    DecimalInput(title: "中心 Y", value: cube.position.y)
                    DecimalInput(title: "中心 Z", value: cube.position.z)
                    DecimalInput(title: "Roll · X", value: cube.rotation.x, unit: "°")
                    DecimalInput(title: "Pitch · Y", value: cube.rotation.y, unit: "°")
                    DecimalInput(title: "Yaw · Z", value: cube.rotation.z, unit: "°")
                }
            }
            Divider()
            InspectorSection(title: "对齐与融合") {
                snapButton("中心吸附", enabled: $design.snapCenters, key: "c", shortcut: "⇧⌘C")
                snapButton("边缘吸附", enabled: $design.snapEdges, key: "e", shortcut: "⇧⌘E")
                Toggle("导出时融合方块", isOn: $design.fuse)
                    .help("融合有公共平面接触区域或体积重叠的方块。")
            }
            if let index = design.selectedIndex {
                Divider()
                InspectorSection(title: "尺寸与码图") {
                    cubeParameters($design.cubes[index])
                }
            }
        } footer: {
            DesignExportControls(output: output, validation: design.validation) { format in
                output.start(format, name: "AprilTag_方块组合", settings: design.settings)
            }
        }
    }

    private func snapButton(_ title: String, enabled: Binding<Bool>, key: KeyEquivalent, shortcut: String) -> some View {
        Button {
            enabled.wrappedValue.toggle()
        } label: {
            HStack {
                Label(title, systemImage: enabled.wrappedValue ? "checkmark.square.fill" : "square")
                Spacer()
                Text(shortcut).font(.caption.monospaced()).foregroundStyle(muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: [.command, .shift])
        .accessibilityValue(enabled.wrappedValue ? "开启" : "关闭")
        .help("拖动时按住 ⌥ 可临时跳过吸附")
    }

    @ViewBuilder
    private func cubeParameters(_ cube: Binding<PlacedCube>) -> some View {
        DecimalInput(title: "方块边长", value: cube.side)
        DecimalInput(title: "码图边长", value: cube.tagSize)
        DecimalInput(title: "嵌入深度", value: cube.depth)
        Picker("码族", selection: cube.familyName) {
            ForEach(Catalog.shared.families.keys.sorted(), id: \.self) { Text($0) }
        }
        ForEach(Catalog.shared.faces.indices, id: \.self) { index in
            HStack {
                Toggle(Catalog.shared.faces[index].label, isOn: cube.enabled[index])
                Spacer()
                IntegerInput(title: "ID", value: cube.tagIDs[index])
                    .disabled(!cube.wrappedValue.enabled[index])
            }
        }
    }
}
