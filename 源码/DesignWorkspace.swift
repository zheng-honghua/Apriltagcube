import AppKit
import SwiftUI

// Use the property wrapper with standalone Swift Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>
let workspaceSurface = Color(red: 0.90, green: 0.936, blue: 0.931)

struct DesignWorkspace: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case cube = "单方块"
        case board = "标定板"
        case assembly = "多方块组合"

        var id: Self { self }
        var icon: String {
            switch self {
            case .cube: "cube"
            case .board: "square.grid.3x3"
            case .assembly: "shippingbox"
            }
        }
    }

    @ViewState(wrappedValue: Mode.cube) private var mode: Mode
    @StateObject private var cube = EditorModel()
    @StateObject private var board = BoardDesign()
    @StateObject private var assembly = AssemblyDesign()
    @StateObject private var cubeExport = DesignExport()
    @StateObject private var boardExport = DesignExport()
    @StateObject private var assemblyExport = DesignExport()

    var body: some View {
        VStack(spacing: 0) {
            workspaceBar
            Rectangle().fill(lineColor).frame(height: 1)
            switch mode {
            case .cube: Editor(model: cube, output: cubeExport)
            case .board: BoardEditor(design: board, output: boardExport)
            case .assembly: AssemblyEditor(design: assembly, output: assemblyExport)
            }
        }
    }

    private var workspaceBar: some View {
        ZStack(alignment: .leading) {
            Label("AprilTag", systemImage: "viewfinder")
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .padding(.leading, 22)
            HStack(spacing: 4) {
                ForEach(Mode.allCases) { item in
                    Button {
                        mode = item
                    } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .font(.system(size: 13, weight: mode == item ? .semibold : .medium))
                            .padding(.horizontal, 15)
                            .frame(height: 32)
                            .foregroundStyle(mode == item ? .white : muted)
                            .background(mode == item ? accent : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(mode == item ? [.isSelected] : [])
                }
            }
            .padding(4)
            .background(workspaceSurface.opacity(0.68), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(lineColor))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("工作模式")
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 11)
        .background(.white)
    }
}

struct WorkspaceHeading<Actions: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(workspaceSurface, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            Text(title).font(.system(size: 21, weight: .semibold))
            Spacer()
            actions
        }
    }
}

extension View {
    func workspaceCanvas() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(workspaceSurface)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(lineColor).allowsHitTesting(false))
    }
}

struct DesignerLayout<Preview: View, Inspector: View, Footer: View>: View {
    @ViewBuilder let preview: Preview
    @ViewBuilder let inspector: Inspector
    @ViewBuilder let footer: Footer

    var body: some View {
        HStack(spacing: 0) {
            preview
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(panel)
            Rectangle().fill(lineColor).frame(width: 1)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) { inspector }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 17)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Rectangle().fill(lineColor).frame(height: 1)
                footer.padding(16).background(panel)
            }
            .frame(width: 334)
            .background(.white)
        }
        .tint(accent)
        .foregroundStyle(ink)
        .controlSize(.regular)
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold))
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DecimalInput: View {
    let title: String
    @Binding var value: Double
    var unit = "mm"

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.grouping(.never).precision(.fractionLength(0...6)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 83)
            Text(unit).foregroundStyle(muted).frame(width: 28, alignment: .leading)
        }
    }
}

struct IntegerInput: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $value, format: .number.grouping(.never))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 83)
                .padding(.trailing, 32)
        }
    }
}

final class DesignExport: ObservableObject {
    @Published var busy = false
    @Published var saved: URL?
    @Published var error: String?

    func start<Payload: Encodable>(_ format: ExportFormat, name: String, settings: Payload) {
        guard !busy else { return }
        chooseExportDestination(format, name: name) { result in
            switch result {
            case .failure(let error):
                self.error = error.localizedDescription
            case .success(let url):
                self.busy = true
                self.saved = nil
                runModelExport(settings, to: url) { result in
                    self.busy = false
                    switch result {
                    case .success: self.saved = url
                    case .failure(let error): self.error = error.localizedDescription
                    }
                }
            }
        }
    }
}

struct DesignExportControls: View {
    @ObservedObject var output: DesignExport
    let validation: String?
    var printValidation: String?
    var hasSVG = false
    let export: (ExportFormat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = validation ?? printValidation {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(issue)
                    .fixedSize(horizontal: false, vertical: true)
            } else if output.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在导出…").font(.caption)
                }
            } else if let url = output.saved {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("已导出 · 在访达中显示", systemImage: "checkmark.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .help(url.path)
            }
            HStack {
                if hasSVG {
                    Button("导出 SVG") { export(.svg) }
                        .disabled(output.busy || validation != nil)
                        .help("按实际毫米尺寸输出，用于平面打印。")
                }
                Button("导出 STEP") { export(.step) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(output.busy || validation != nil || printValidation != nil)
                Button("导出 3MF") { export(.print3MF) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(output.busy || validation != nil || printValidation != nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert("导出失败", isPresented: Binding(
            get: { output.error != nil }, set: { if !$0 { output.error = nil } }
        )) {
            Button("好", role: .cancel) { output.error = nil }
        } message: {
            Text(output.error ?? "")
        }
    }
}

struct BoardMarker: Identifiable, Encodable {
    let id = UUID()
    var tagID: Int
    var x: Double
    var y: Double
    var size: Double

    enum CodingKeys: String, CodingKey {
        case tagID = "id"
        case x, y, size
    }
}

struct BoardSquare: Encodable {
    let x: Double
    let y: Double
    let size: Double
}

struct BoardSettings: Encodable {
    let mode = "board"
    let family: String
    let width: Double
    let height: Double
    let thickness: Double
    let depth: Double
    let markers: [BoardMarker]
    let squares: [BoardSquare]
}

final class BoardDesign: ObservableObject {
    static let families: [String: Family] = {
        guard let url = Bundle.main.url(forResource: "aruco", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let aruco = try? JSONDecoder().decode([String: Family].self, from: data) else {
            return Catalog.shared.families
        }
        return Catalog.shared.families.merging(aruco) { existing, _ in existing }
    }()

    @Published var familyName = "tag36h11"
    @Published var width = 160.0
    @Published var height = 160.0
    @Published var thickness = 3.0
    @Published var depth = 0.8
    @Published var columns = 6
    @Published var rows = 6
    @Published var markerSize = 19.0
    @Published var spacingX = 5.0
    @Published var spacingY = 5.0
    @Published var firstID = 0
    @Published var showSquares = true
    @Published var squareSize = 3.5
    @Published var markers: [BoardMarker] = []
    @Published var squareCenters: [CGPoint] = []
    @Published var hiddenSquares: Set<Int> = []
    @Published var selected: UUID?

    var family: Family { Self.families[familyName]! }
    var cells: Int { familyName == "tag36h11" ? family.border : family.width }
    var activeSquares: [BoardSquare] {
        guard showSquares else { return [] }
        return squareCenters.indices.filter { !hiddenSquares.contains($0) }.map { square(at: $0) }
    }
    var settings: BoardSettings {
        BoardSettings(family: familyName, width: width, height: height, thickness: thickness,
                      depth: depth, markers: markers, squares: activeSquares)
    }
    var gridValidation: String? {
        guard (1...20).contains(rows), (1...20).contains(columns) else { return "网格行数和列数为 1–20。" }
        guard (0.1...100_000).contains(markerSize),
              (0...100_000).contains(spacingX), (0...100_000).contains(spacingY) else {
            return "请填写有效的码边长和网格间隔。"
        }
        guard firstID >= 0, firstID <= family.patterns.count - rows * columns else {
            return "起始 ID 和网格数量超出字典范围。"
        }
        let gridWidth = markerSize * Double(columns) + spacingX * Double(columns - 1)
        let gridHeight = markerSize * Double(rows) + spacingY * Double(rows - 1)
        guard gridWidth <= width, gridHeight <= height else { return "规则网格放不进当前板面。" }
        if showSquares, !squareSize.isFinite || squareSize < 0.1 ||
            gridWidth + spacingX + squareSize > width || gridHeight + spacingY + squareSize > height {
            return "请缩小黑色方块或增大板面，给外圈黑块留出空间。"
        }
        return nil
    }
    var validation: String? {
        guard (0.1...100_000).contains(width), (0.1...100_000).contains(height) else {
            return "板宽和板高必须为 0.1–100,000 mm。"
        }
        guard !markers.isEmpty else { return "请至少添加一个码。" }
        guard markers.allSatisfy({ family.patterns.indices.contains($0.tagID) }) else {
            return "码 ID 必须为 0–\(family.patterns.count - 1)。"
        }
        let regions = markers.map { BoardSquare(x: $0.x, y: $0.y, size: $0.size) } + activeSquares
        for (index, region) in regions.enumerated() {
            guard region.size >= 0.1, (0...width).contains(region.x), (0...height).contains(region.y),
                  region.x <= width - region.size, region.y <= height - region.size else {
                return "码图和黑色方块必须完整放在板内，边长至少 0.1 mm。"
            }
            if regions.prefix(index).contains(where: {
                region.x < $0.x + $0.size + 0.001 && $0.x < region.x + region.size + 0.001 &&
                region.y < $0.y + $0.size + 0.001 && $0.y < region.y + region.size + 0.001
            }) {
                return "码图和黑色方块之间需要留出间隙。"
            }
        }
        return nil
    }
    var printValidation: String? {
        guard (0.1...100_000).contains(thickness), depth >= 0.001, depth <= thickness - 0.001 else {
            return "STEP 和 3MF 需要有效的板厚，嵌入深度至少为 0.001 mm 且小于板厚。"
        }
        return nil
    }

    init() { rebuildGrid() }

    func pattern(_ id: Int) -> [Int]? {
        guard family.patterns.indices.contains(id) else { return nil }
        let bits = family.patterns[id]
        if familyName == "tag36h11" {
            return bits.dropFirst().dropLast().map { ($0 >> 1) & ((1 << cells) - 1) }
        }
        return bits
    }

    func square(at index: Int) -> BoardSquare {
        let center = squareCenters[index]
        return BoardSquare(x: center.x - squareSize / 2, y: center.y - squareSize / 2, size: squareSize)
    }

    func rebuildGrid() {
        guard gridValidation == nil else { return }
        let pitchX = markerSize + spacingX
        let pitchY = markerSize + spacingY
        let left = (width - Double(columns) * pitchX + spacingX) / 2
        let top = (height - Double(rows) * pitchY + spacingY) / 2
        markers = (0..<rows).flatMap { row in
            (0..<columns).map { column in
                BoardMarker(tagID: firstID + row * columns + column, x: left + Double(column) * pitchX,
                            y: top + Double(row) * pitchY, size: markerSize)
            }
        }
        squareCenters = (0...rows).flatMap { row in
            (0...columns).map { column in
                CGPoint(x: left + Double(column) * pitchX - spacingX / 2,
                        y: top + Double(row) * pitchY - spacingY / 2)
            }
        }
        hiddenSquares = []
        selected = markers.first?.id
    }

    func addMarker() {
        let used = Set(markers.map(\.tagID))
        let id = family.patterns.indices.first(where: { !used.contains($0) }) ?? 0
        let size = max(0.1, min(markerSize, width, height))
        let marker = BoardMarker(tagID: id, x: (width - size) / 2, y: (height - size) / 2, size: size)
        markers.append(marker)
        selected = marker.id
    }

    func removeMarker() {
        guard let selected, let index = markers.firstIndex(where: { $0.id == selected }) else { return }
        markers.remove(at: index)
        self.selected = markers.isEmpty ? nil : markers[min(index, markers.count - 1)].id
    }
}

struct BoardEditor: View {
    @ObservedObject var design: BoardDesign
    @ObservedObject var output: DesignExport
    @ViewState(wrappedValue: nil) private var dragOrigin: BoardMarker?
    @ViewState(wrappedValue: false) private var dragging: Bool

    private var selectedIndex: Int? { design.markers.firstIndex { $0.id == design.selected } }

    var body: some View {
        DesignerLayout {
            VStack(alignment: .leading, spacing: 12) {
                WorkspaceHeading(title: "标定板", icon: "square.grid.3x3") {
                    Button("删除选中码", systemImage: "minus", action: design.removeMarker)
                        .disabled(selectedIndex == nil)
                    Button("添加码", systemImage: "plus", action: design.addMarker)
                        .buttonStyle(.borderedProminent)
                }
                boardPreview
                Label("\(design.markers.count) 个码 · \(design.activeSquares.count) 个黑色方块 · 原点在左上角",
                      systemImage: "square.grid.3x3")
                    .font(.caption).foregroundStyle(muted)
            }
        } inspector: {
            InspectorSection(title: "板面") {
                DecimalInput(title: "宽", value: $design.width)
                DecimalInput(title: "高", value: $design.height)
                DecimalInput(title: "板厚", value: $design.thickness)
                DecimalInput(title: "黑色嵌入深度", value: $design.depth)
                Picker("字典", selection: $design.familyName) {
                    ForEach(BoardDesign.families.keys.sorted(), id: \.self) { Text($0) }
                }
            }
            Divider()
            InspectorSection(title: "选中的码") {
                Picker("码位置", selection: $design.selected) {
                    Text("未选中").tag(UUID?.none)
                    ForEach(Array(design.markers.enumerated()), id: \.element.id) { index, marker in
                        Text("位置 \(index + 1) · ID \(marker.tagID)").tag(Optional(marker.id))
                    }
                }
                if let index = selectedIndex {
                    IntegerInput(title: "ID", value: $design.markers[index].tagID)
                    DecimalInput(title: "左边 X", value: $design.markers[index].x)
                    DecimalInput(title: "上边 Y", value: $design.markers[index].y)
                    DecimalInput(title: "码边长", value: $design.markers[index].size)
                    let edge = design.markers[index].size * Double(design.family.border) / Double(design.cells)
                    Text("检测边长 \(edge.formatted(.number.precision(.fractionLength(0...4)))) mm")
                        .font(.caption).foregroundStyle(muted)
                }
            }
            Divider()
            InspectorSection(title: "规则网格") {
                IntegerInput(title: "列数", value: $design.columns)
                IntegerInput(title: "行数", value: $design.rows)
                IntegerInput(title: "起始 ID", value: $design.firstID)
                DecimalInput(title: "统一码边长", value: $design.markerSize)
                DecimalInput(title: "横向间隔", value: $design.spacingX)
                DecimalInput(title: "纵向间隔", value: $design.spacingY)
                Toggle("显示网格交点黑色方块", isOn: $design.showSquares)
                if design.showSquares {
                    DecimalInput(title: "黑色方块边长", value: $design.squareSize)
                }
                Button("重建网格", systemImage: "square.grid.3x3", action: design.rebuildGrid)
                    .disabled(design.gridValidation != nil)
                    .help("用当前网格参数替换逐个编辑的码和黑色方块。")
                Text(design.gridValidation ?? "重建会替换当前摆放。点击预览中的黑色方块可单独开关。")
                    .font(.caption).foregroundStyle(design.gridValidation == nil ? muted : issue)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            DesignExportControls(output: output, validation: design.validation,
                                 printValidation: design.printValidation, hasSVG: true) { format in
                output.start(format, name: "AprilTag_标定板", settings: design.settings)
            }
        }
    }

    private var boardPreview: some View {
        GeometryReader { geometry in
            let width = design.width.isFinite ? min(max(design.width, 0.1), 100_000) : 0.1
            let height = design.height.isFinite ? min(max(design.height, 0.1), 100_000) : 0.1
            let size = geometry.size
            let scale = max(0.001, min((size.width - 44) / width, (size.height - 44) / height))
            let origin = CGPoint(x: (size.width - width * scale) / 2, y: (size.height - height * scale) / 2)
            Canvas { context, _ in
                let paper = CGRect(origin: origin, size: CGSize(width: width * scale, height: height * scale))
                context.fill(Path(paper), with: .color(.white))
                context.stroke(Path(paper), with: .color(lineColor), lineWidth: 1)
                if design.showSquares {
                    for index in design.squareCenters.indices {
                        let item = design.square(at: index)
                        guard item.size.isFinite, item.size > 0 else { continue }
                        let outline = Path(rect(item.x, item.y, item.size, origin, scale))
                        if design.hiddenSquares.contains(index) {
                            context.stroke(outline, with: .color(muted.opacity(0.52)),
                                           style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        } else {
                            context.fill(outline, with: .color(.black))
                        }
                    }
                }
                for marker in design.markers {
                    guard marker.x.isFinite, marker.y.isFinite, marker.size.isFinite, marker.size > 0 else { continue }
                    drawMarker(marker, origin: origin, scale: scale, context: context)
                }
            }
            .workspaceCanvas()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                if !dragging {
                    dragging = true
                    dragOrigin = design.markers.reversed().first {
                        $0.size > 0 && rect($0.x, $0.y, $0.size, origin, scale).contains(event.startLocation)
                    }
                    if let dragOrigin { design.selected = dragOrigin.id }
                }
                guard let initial = dragOrigin, let index = design.markers.firstIndex(where: { $0.id == initial.id }),
                      abs(event.translation.width) + abs(event.translation.height) > 1 else { return }
                design.markers[index].x = min(max(0, width - initial.size), max(0, initial.x + event.translation.width / scale))
                design.markers[index].y = min(max(0, height - initial.size), max(0, initial.y + event.translation.height / scale))
            }.onEnded { event in
                if dragOrigin == nil, design.showSquares,
                   abs(event.translation.width) + abs(event.translation.height) < 3,
                   let index = design.squareCenters.indices.first(where: {
                       let square = design.square(at: $0)
                       return square.size > 0 && rect(square.x, square.y, square.size, origin, scale).contains(event.location)
                   }) {
                    if design.hiddenSquares.remove(index) == nil { design.hiddenSquares.insert(index) }
                }
                dragOrigin = nil
                dragging = false
            })
            .accessibilityLabel("标定板预览")
        }
    }

    private func rect(_ x: Double, _ y: Double, _ size: Double, _ origin: CGPoint, _ scale: Double) -> CGRect {
        CGRect(x: origin.x + x * scale, y: origin.y + y * scale, width: size * scale, height: size * scale)
    }

    private func drawMarker(_ marker: BoardMarker, origin: CGPoint, scale: Double, context: GraphicsContext) {
        let bounds = rect(marker.x, marker.y, marker.size, origin, scale)
        if let rows = design.pattern(marker.tagID) {
            let pitch = bounds.width / Double(design.cells)
            var path = Path()
            for (y, bits) in rows.enumerated() {
                for x in 0..<design.cells where bits & (1 << x) != 0 {
                    path.addRect(CGRect(x: bounds.minX + Double(x) * pitch, y: bounds.minY + Double(y) * pitch,
                                        width: pitch, height: pitch))
                }
            }
            context.fill(path, with: .color(.black))
        } else {
            context.fill(Path(bounds), with: .color(issue.opacity(0.25)))
        }
        if design.selected == marker.id {
            context.stroke(Path(bounds.insetBy(dx: -2, dy: -2)), with: .color(accent), lineWidth: 2)
        }
    }
}
