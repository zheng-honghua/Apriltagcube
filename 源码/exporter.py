"""Export flush-inlaid AprilTag models for CAD or two-material slicing."""

import json
import math
import os
import sys
import tempfile
from contextlib import contextmanager
from itertools import product
from pathlib import Path
from xml.etree import ElementTree as XML
from zipfile import ZIP_DEFLATED, ZipFile

from OCP.BRep import BRep_Builder, BRep_Tool
from OCP.BRepAlgoAPI import BRepAlgoAPI_Cut, BRepAlgoAPI_Fuse
from OCP.BRepBuilderAPI import BRepBuilderAPI_MakeFace, BRepBuilderAPI_MakePolygon, BRepBuilderAPI_Transform
from OCP.BRepCheck import BRepCheck_Analyzer
from OCP.BRepMesh import BRepMesh_IncrementalMesh
from OCP.BRepPrimAPI import BRepPrimAPI_MakeBox, BRepPrimAPI_MakePrism
from OCP.gp import gp_Pnt, gp_Trsf, gp_Vec
from OCP.IFSelect import IFSelect_ReturnStatus
from OCP.Interface import Interface_Static
from OCP.TopLoc import TopLoc_Location
from OCP.Quantity import Quantity_Color, Quantity_TypeOfColor
from OCP.STEPCAFControl import STEPCAFControl_Writer
from OCP.TCollection import TCollection_ExtendedString
from OCP.TDataStd import TDataStd_Name
from OCP.TDocStd import TDocStd_Document
from OCP.TopAbs import TopAbs_FACE, TopAbs_REVERSED, TopAbs_SOLID
from OCP.TopExp import TopExp_Explorer
from OCP.TopoDS import TopoDS, TopoDS_Compound
from OCP.XCAFDoc import XCAFDoc_ColorType, XCAFDoc_DocumentTool
from OCP.collections import List_TopoDS_Shape

DATA = json.loads(Path(__file__).with_name("families.json").read_text(encoding="utf-8"))


@contextmanager
def export_destination(path):
    # A temporary file on the same volume lets the final replace be atomic.
    fd, temporary = tempfile.mkstemp(prefix=".apriltag-", suffix=path.suffix, dir=path.parent)
    os.close(fd)
    try:
        yield temporary
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def solids(shape):
    explorer = TopExp_Explorer(shape, TopAbs_SOLID)
    while explorer.More():
        yield explorer.Current()
        explorer.Next()


def shape_list(shapes):
    result = List_TopoDS_Shape()
    for shape in shapes:
        result.Append(shape)
    return result


def boolean(operation, base, tools):
    operation.SetArguments(shape_list([base]))
    operation.SetTools(shape_list(tools))
    operation.Build()
    if not operation.IsDone() or operation.Shape().IsNull():
        raise RuntimeError("CAD 布尔运算失败。")
    operation.SimplifyResult()
    return operation.Shape()


def inlay(face, rows, width, size, depth, center):
    pitch = size / width
    chamfer = pitch / 100
    normal, right, up = (face[key] for key in ("normal", "right", "up"))

    def black(x, y):
        return 0 <= x < width and 0 <= y < width and bool(rows[y] & (1 << x))

    def point(x, y):
        u, v = x * pitch - size / 2, size / 2 - y * pitch
        return gp_Pnt(*(c + r * u + t * v for c, r, t in zip(center, right, up)))

    direction = gp_Vec(*(-depth * axis for axis in normal))
    cells = []
    for y in range(width):
        for x in range(width):
            if not black(x, y):
                continue
            polygon = BRepBuilderAPI_MakePolygon()
            # Clip only point contacts between diagonal black cells so the white
            # body and black inserts have manifold edges.
            corners = (
                (0, 0, -1, -1, (0, 1), (1, 0)),
                (1, 0, 1, -1, (-1, 0), (0, 1)),
                (1, 1, 1, 1, (0, -1), (-1, 0)),
                (0, 1, -1, 1, (1, 0), (0, -1)),
            )
            for cx, cy, dx, dy, incoming, outgoing in corners:
                clipped = black(x + dx, y + dy) and not (black(x + dx, y) or black(x, y + dy))
                offsets = (incoming, outgoing) if clipped else ((0, 0),)
                for ox, oy in offsets:
                    polygon.Add(point(x + cx + ox * chamfer / pitch, y + cy + oy * chamfer / pitch))
            polygon.Close()
            surface = BRepBuilderAPI_MakeFace(polygon.Wire()).Face()
            cells.append(BRepPrimAPI_MakePrism(surface, direction).Shape())

    shape = boolean(BRepAlgoAPI_Fuse(), cells[0], cells[1:]) if len(cells) > 1 else cells[0]
    return list(solids(shape))


def compound(shapes):
    result = TopoDS_Compound()
    builder = BRep_Builder()
    builder.MakeCompound(result)
    for shape in shapes:
        builder.Add(result, shape)
    return result


def checked(shapes):
    if not all(BRepCheck_Analyzer(shape).IsValid() for shape in shapes):
        raise RuntimeError("模型的实体检查失败。")


def cube_geometry(settings):
    family = DATA["families"][settings["family"]]
    cube, size, depth = (float(settings[key]) for key in ("cube", "size", "depth"))
    ids = settings["ids"]
    if (
        not all(math.isfinite(value) for value in (cube, size, depth))
        or not 0.1 <= cube <= 100_000
        or not 0.1 <= size <= cube
        or depth < 0.001
        or len(ids) != len(DATA["faces"])
        or all(tag_id is None for tag_id in ids)
        or any(tag_id is not None and (type(tag_id) is not int or not 0 <= tag_id < len(family["patterns"])) for tag_id in ids)
    ):
        raise ValueError("模型尺寸或码 ID 无效。")

    width = family["width"]
    white_margin = size / width if settings["family"] == "tag36h11" else 0
    if depth + 0.001 > (cube - size) / 2 + white_margin:
        raise ValueError("嵌入深度过大，请减小码图或嵌入深度。")

    markings = []
    for face, tag_id in zip(DATA["faces"], ids):
        if tag_id is None:
            continue
        rows = family["patterns"][tag_id]
        prefix = f'{face["key"]}_{settings["family"]}_{tag_id}'
        center = [axis * cube / 2 for axis in face["normal"]]
        markings.append((face, prefix, inlay(face, rows, width, size, depth, center)))

    blank = BRepPrimAPI_MakeBox(gp_Pnt(*([-cube / 2] * 3)), cube, cube, cube).Shape()
    return blank, markings


def named_inserts(markings):
    return [(f"{prefix}_{index:02}", shape) for _, prefix, shapes in markings
            for index, shape in enumerate(shapes, start=1)]


def build(settings):
    blank, markings = cube_geometry(settings)
    inserts = named_inserts(markings)
    base_solids = list(solids(boolean(BRepAlgoAPI_Cut(), blank, [shape for _, shape in inserts])))
    if len(base_solids) != 1:
        raise RuntimeError("模型的实体检查失败。")
    checked([*base_solids, *(shape for _, shape in inserts)])
    return base_solids[0], inserts


def save(path, base, inserts, title="AprilTag Cube", base_name="Cube"):
    white = list(solids(base))
    parts = [
        (f"{base_name}_White" + (f"_{index}" if len(white) > 1 else ""), shape, 0.98)
        for index, shape in enumerate(white, start=1)
    ]
    parts.extend((name, shape, 0.025) for name, shape in inserts)
    assembly = compound(shape for _, shape, _ in parts)

    doc = TDocStd_Document(TCollection_ExtendedString("BinXCAF"))
    shape_tool = XCAFDoc_DocumentTool.ShapeTool_s(doc.Main())
    color_tool = XCAFDoc_DocumentTool.ColorTool_s(doc.Main())
    XCAFDoc_DocumentTool.SetLengthUnit_s(doc, 0.001)
    root = shape_tool.AddShape(assembly, True)
    TDataStd_Name.Set_s(root, TCollection_ExtendedString(title))
    for name, shape, shade in parts:
        label = shape_tool.FindShape(shape)
        if label.IsNull():
            raise RuntimeError("无法为 STEP 零件设置颜色。")
        TDataStd_Name.Set_s(label, TCollection_ExtendedString(name))
        color = Quantity_Color(shade, shade, shade, Quantity_TypeOfColor.Quantity_TOC_sRGB)
        color_tool.SetColor(label, color, XCAFDoc_ColorType.XCAFDoc_ColorGen)

    writer = STEPCAFControl_Writer()
    Interface_Static.SetCVal_s("write.step.schema", "AP242DIS")
    Interface_Static.SetCVal_s("write.step.unit", "MM")
    if not writer.Transfer(doc):
        raise RuntimeError("无法转换为 STEP。")

    with export_destination(path) as temporary:
        if writer.Write(temporary) != IFSelect_ReturnStatus.IFSelect_RetDone:
            raise RuntimeError("无法写入 STEP 文件。")


def triangulate(shapes):
    vertices, triangles = [], []
    for shape in shapes:
        mesher = BRepMesh_IncrementalMesh(shape, 0.001)
        if not mesher.IsDone():
            raise RuntimeError("无法为打印生成网格。")
        # Weld face seams within each solid. The separate solids stay independent.
        indices = {}
        faces = TopExp_Explorer(shape, TopAbs_FACE)
        while faces.More():
            face = TopoDS.Face(faces.Current())
            location = TopLoc_Location()
            mesh = BRep_Tool.Triangulation_s(face, location)
            if mesh is None or mesh.NbTriangles() == 0:
                raise RuntimeError("打印网格存在缺失的面。")
            transform = location.Transformation()
            node_ids = [None]
            for i in range(1, mesh.NbNodes() + 1):
                point = mesh.Node(i).Transformed(transform)
                xyz = tuple(round(value, 8) for value in (point.X(), point.Y(), point.Z()))
                if xyz not in indices:
                    indices[xyz] = len(vertices)
                    vertices.append(xyz)
                node_ids.append(indices[xyz])
            for i in range(1, mesh.NbTriangles() + 1):
                a, b, c = mesh.Triangle(i).Get()
                if face.Orientation() == TopAbs_REVERSED:
                    b, c = c, b
                triangle = (node_ids[a], node_ids[b], node_ids[c])
                if len(set(triangle)) != 3:
                    raise RuntimeError("打印网格存在退化的三角形。")
                triangles.append(triangle)
            faces.Next()
    return vertices, triangles


def save_3mf(path, base, inserts, lift, title="AprilTag 方块", white_name="白色方块"):
    core = "http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
    materials = "http://schemas.microsoft.com/3dmanufacturing/material/2015/02"
    model = XML.Element("model", {
        "xmlns": core, "xmlns:m": materials, "unit": "millimeter", "requiredextensions": "m",
    })
    XML.SubElement(model, "metadata", name="Application").text = "AprilTag Cube"
    resources = XML.SubElement(model, "resources")
    colors = XML.SubElement(resources, "m:colorgroup", id="4")
    XML.SubElement(colors, "m:color", color="#FFFFFF")
    XML.SubElement(colors, "m:color", color="#111111")

    config = XML.Element("config")
    object_config = XML.SubElement(config, "object", id="3")
    XML.SubElement(object_config, "metadata", key="name", value=title)
    XML.SubElement(object_config, "metadata", key="extruder", value="1")
    parts = [
        (white_name, list(solids(base))),
        ("黑色 AprilTag", [shape for _, shape in inserts]),
    ]
    root = XML.Element("object", id="3", type="model", name=title)
    components = XML.SubElement(root, "components")
    for filament, (name, shapes) in enumerate(parts, start=1):
        if not shapes:
            continue
        part_id = str(filament)
        part = XML.SubElement(resources, "object", id=part_id, name=name, type="model",
                              pid="4", pindex=str(filament - 1))
        mesh = XML.SubElement(part, "mesh")
        vertex_list = XML.SubElement(mesh, "vertices")
        triangle_list = XML.SubElement(mesh, "triangles")
        vertices, triangles = triangulate(shapes)
        for x, y, z in vertices:
            XML.SubElement(vertex_list, "vertex", x=str(x), y=str(y), z=str(z))
        for a, b, c in triangles:
            XML.SubElement(triangle_list, "triangle", v1=str(a), v2=str(b), v3=str(c))
        part_config = XML.SubElement(object_config, "part", id=part_id, subtype="normal_part")
        XML.SubElement(part_config, "metadata", key="name", value=name)
        XML.SubElement(part_config, "metadata", key="extruder", value=part_id)
        XML.SubElement(components, "component", objectid=part_id)

    resources.append(root)
    placement = XML.SubElement(model, "build")
    XML.SubElement(placement, "item", objectid="3", transform=f"1 0 0 0 1 0 0 0 1 0 0 {lift}")

    content_types = XML.Element("Types", xmlns="http://schemas.openxmlformats.org/package/2006/content-types")
    XML.SubElement(content_types, "Default", Extension="rels",
                   ContentType="application/vnd.openxmlformats-package.relationships+xml")
    XML.SubElement(content_types, "Default", Extension="model",
                   ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml")
    XML.SubElement(content_types, "Default", Extension="config", ContentType="application/xml")
    relationships = XML.Element("Relationships", xmlns="http://schemas.openxmlformats.org/package/2006/relationships")
    XML.SubElement(relationships, "Relationship", Target="/3D/3dmodel.model", Id="rel-1",
                   Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel")
    with export_destination(path) as temporary:
        with ZipFile(temporary, "w", ZIP_DEFLATED) as archive:
            for filename, xml in (
                ("[Content_Types].xml", content_types),
                ("_rels/.rels", relationships),
                ("3D/3dmodel.model", model),
                ("Metadata/model_settings.config", config),
            ):
                archive.writestr(filename, XML.tostring(xml, encoding="utf-8", xml_declaration=True))


def board_pattern(family_name, family, tag_id):
    width = family["width"]
    rows = family["patterns"][tag_id]
    if family_name == "tag36h11":
        # The single-cube catalog includes a one-cell white border.
        width = family["border"]
        rows = [(row >> 1) & ((1 << width) - 1) for row in rows[1:-1]]
    return width, rows


def board_layout(settings):
    width, height = (float(settings[key]) for key in ("width", "height"))
    if not all(0.1 <= value <= 100_000 for value in (width, height)):
        raise ValueError("标定板宽和高必须在 0.1–100,000 mm 之间。")
    family_name = settings["family"]
    families = DATA["families"]
    if family_name.startswith("DICT_"):
        families = json.loads(Path(__file__).with_name("aruco.json").read_text(encoding="utf-8"))
    family = families[family_name]
    layout = []
    for kind, items in (("Tag", settings["markers"]), ("Square", settings["squares"])):
        for index, item in enumerate(items, start=1):
            x, y, size = (float(item[key]) for key in ("x", "y", "size"))
            if not (0.1 <= size and 0 <= x <= width - size and 0 <= y <= height - size):
                raise ValueError("码图和黑色方块必须完整放在标定板内。")
            if any(x < px + ps + 0.001 and px < x + size + 0.001 and
                   y < py + ps + 0.001 and py < y + size + 0.001 for _, px, py, ps, _, _ in layout):
                raise ValueError("请让码图与黑色方块彼此留出间隙。")
            if kind == "Tag":
                tag_id = item["id"]
                if type(tag_id) is not int or not 0 <= tag_id < len(family["patterns"]):
                    raise ValueError("码 ID 超出字典范围。")
                cells, rows = board_pattern(family_name, family, tag_id)
            else:
                cells, rows = 1, [1]
            layout.append((f"{kind}_{index:03}", x, y, size, cells, rows))
    if not settings["markers"]:
        raise ValueError("请至少添加一个码。")
    return width, height, layout


def save_board_svg(path, width, height, layout):
    root = XML.Element("svg", xmlns="http://www.w3.org/2000/svg", width=f"{width:.12g}mm",
                       height=f"{height:.12g}mm", viewBox=f"0 0 {width:.12g} {height:.12g}")
    XML.SubElement(root, "rect", width="100%", height="100%", fill="white")
    for _, x, y, size, cells, rows in layout:
        pitch = size / cells
        commands = []
        for row, bits in enumerate(rows):
            for column in range(cells):
                if bits & (1 << column):
                    left, top = x + column * pitch, y + row * pitch
                    right, bottom = x + (column + 1) * pitch, y + (row + 1) * pitch
                    commands.append(f"M{left:.12g} {top:.12g}H{right:.12g}V{bottom:.12g}H{left:.12g}Z")
        XML.SubElement(root, "path", d=" ".join(commands), fill="black", attrib={"shape-rendering": "crispEdges"})
    with export_destination(path) as temporary:
        XML.ElementTree(root).write(temporary, encoding="utf-8", xml_declaration=True)


def build_board(settings, width, height, layout):
    thickness, depth = (float(settings[key]) for key in ("thickness", "depth"))
    if not (0.1 <= thickness <= 100_000 and 0.001 <= depth <= thickness - 0.001):
        raise ValueError("嵌入深度必须至少为 0.001 mm，并小于板厚。")
    top = {"normal": (0, 0, 1), "right": (1, 0, 0), "up": (0, 1, 0)}
    inserts = []
    for name, x, y, size, cells, rows in layout:
        center = (x + size / 2, height - y - size / 2, thickness)
        for index, shape in enumerate(inlay(top, rows, cells, size, depth, center), start=1):
            inserts.append((f"{name}_{index:02}", shape))
    blank = BRepPrimAPI_MakeBox(width, height, thickness).Shape()
    base = boolean(BRepAlgoAPI_Cut(), blank, [shape for _, shape in inserts])
    base_solids = list(solids(base))
    if len(base_solids) != 1:
        raise RuntimeError("标定板的白色底板不是一个连续实体。")
    checked([base_solids[0], *(shape for _, shape in inserts)])
    return base_solids[0], inserts


def rotation_matrix(angles):
    x, y, z = (math.radians(math.fmod(angle, 360)) for angle in angles)
    cx, cy, cz = math.cos(x), math.cos(y), math.cos(z)
    sx, sy, sz = math.sin(x), math.sin(y), math.sin(z)
    # Apply local coordinates about X, then Y, then Z.
    return (
        (cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx),
        (sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx),
        (-sy, cy * sx, cy * cx),
    )


def inlay_cover(corners, plane, normal, right, up, depth, earlier):
    # Material on the outer side covers this face, including the joint of two
    # cubes that touch. Earlier cubes own coincident outward faces.
    epsilon = 1e-5
    levels = [math.sumprod(point, normal) - plane for point in corners]
    furthest = max(levels)
    if min(levels) > epsilon or (furthest <= epsilon and not (earlier and furthest >= -epsilon)):
        return None
    points = [tuple(x + (epsilon - level) * n for x, n in zip(point, normal))
              for point, level in zip(corners, levels) if abs(level) <= epsilon]
    for index, first in enumerate(corners):
        for bit in (1, 2, 4):
            if index & bit:
                continue
            second = corners[index | bit]
            a, b = levels[index], levels[index | bit]
            if min(a, b) >= -epsilon or max(a, b) <= epsilon:
                continue
            t = a / (a - b)
            points.append(tuple(x + (y - x) * t + n * epsilon for x, y, n in zip(first, second, normal)))
    if len(points) < 3:
        return None
    center = tuple(sum(axis) / len(points) for axis in zip(*points))

    def angle(point):
        vector = tuple(p - c for p, c in zip(point, center))
        return math.atan2(math.sumprod(vector, up), math.sumprod(vector, right))

    polygon = BRepBuilderAPI_MakePolygon()
    for point in sorted(points, key=angle):
        polygon.Add(gp_Pnt(*point))
    polygon.Close()
    face = BRepBuilderAPI_MakeFace(polygon.Wire()).Face()
    return BRepPrimAPI_MakePrism(face, gp_Vec(*(-(depth + 2 * epsilon) * n for n in normal))).Shape()


def build_assembly(settings):
    blanks, markings, corners, floors = [], [], [], []
    fuse = settings["fuse"]
    for index, cube in enumerate(settings["cubes"], start=1):
        center = tuple(map(float, cube["position"]))
        angles = tuple(map(float, cube["rotation"]))
        if len(center) != 3 or len(angles) != 3 or not all(map(math.isfinite, center + angles)):
            raise ValueError("方块的位置或旋转角度无效。")
        matrix = rotation_matrix(angles)
        transform = gp_Trsf()
        transform.SetValues(*(value for row, offset in zip(matrix, center) for value in (*row, offset)))
        model = cube["settings"]
        half = float(model["cube"]) / 2
        depth = float(model["depth"])
        if fuse:
            blank, tags = cube_geometry(model)
        else:
            blank, inserts = build(model)
            tags = [(None, name, [shape]) for name, shape in inserts]
        blanks.append(BRepBuilderAPI_Transform(blank, transform).Shape())
        corners.append([
            tuple(offset + math.sumprod(row, point) for row, offset in zip(matrix, center))
            for point in product((-half, half), repeat=3)
        ])
        for face, name, shapes in tags:
            frame = None
            if face:
                frame = tuple(tuple(math.sumprod(row, face[axis]) for row in matrix) for axis in ("normal", "right", "up"))
            markings.append((index - 1, f"Cube_{index:02}_{name}", frame, depth,
                             [BRepBuilderAPI_Transform(shape, transform).Shape() for shape in shapes]))
        floors.append(min(point[2] for point in corners[-1]))
    if not blanks:
        raise ValueError("组合至少需要一个方块。")

    inserts = []
    for index, name, frame, depth, shapes in markings:
        if frame:
            normal, right, up = frame
            plane = max(math.sumprod(point, normal) for point in corners[index])
            covers = []
            for other, points in enumerate(corners):
                if other != index:
                    cover = inlay_cover(points, plane, normal, right, up, depth, earlier=other < index)
                    if cover is not None:
                        covers.append(cover)
            if covers:
                shapes = list(solids(boolean(BRepAlgoAPI_Cut(), compound(shapes), covers)))
        inserts.extend((f"{name}_{part:02}", shape) for part, shape in enumerate(shapes, start=1))
    if not fuse:
        return compound(blanks), inserts, -min(floors)

    base = boolean(BRepAlgoAPI_Fuse(), blanks[0], blanks[1:]) if len(blanks) > 1 else blanks[0]
    if inserts:
        black = [shape for _, shape in inserts]
        if len(blanks) > 1 and len(black) > 1:
            black = list(solids(boolean(BRepAlgoAPI_Fuse(), black[0], black[1:])))
            inserts = [(f"Assembly_Tag_{index:03}", shape) for index, shape in enumerate(black, start=1)]
        base = boolean(BRepAlgoAPI_Cut(), base, black)
    checked([*solids(base), *(shape for _, shape in inserts)])
    return base, inserts, -min(floors)


def export_model(settings, path):
    mode = settings.get("mode", "cube")
    extension = path.suffix.lower()
    if mode == "board":
        width, height, layout = board_layout(settings)
        if extension == ".svg":
            save_board_svg(path, width, height, layout)
            return
        base, inserts = build_board(settings, width, height, layout)
        if extension == ".3mf":
            save_3mf(path, base, inserts, 0, "AprilTag 标定板", "白色底板")
        else:
            save(path, base, inserts, "AprilTag Calibration Board", "Board")
        return
    if mode == "assembly":
        base, inserts, lift = build_assembly(settings)
        if extension == ".3mf":
            save_3mf(path, base, inserts, lift, "AprilTag 方块组合", "白色组合")
        else:
            save(path, base, inserts, "AprilTag Cube Assembly", "Assembly")
        return
    if mode != "cube":
        raise ValueError("未知的建模模式。")
    base, inserts = build(settings)
    if extension == ".3mf":
        save_3mf(path, base, inserts, float(settings["cube"]) / 2)
    else:
        save(path, base, inserts)


if __name__ == "__main__":
    try:
        export_model(json.load(sys.stdin), Path(sys.argv[1]))
    except (ValueError, RuntimeError, OSError, KeyError, TypeError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
