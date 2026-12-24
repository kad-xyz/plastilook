"""Generate the STEP fixtures used by the StepCore tests.

Usage:
    cd ~/Personal/gridfinity/generator
    uv run --no-sync python -I ~/Personal/tools/steplook/scripts/make-fixtures.py <Fixtures dir>

Needs only OCP (shipped with CadQuery). The write time is replaced with a constant,
so regenerating changes nothing except, at times, the order of the colour records
in assembly.step and bodies.step (OpenCascade writes them in hash order).
"""

import math
import re
import sys
from pathlib import Path

from OCP.BRep import BRep_Builder
from OCP.BRepBuilderAPI import BRepBuilderAPI_MakeFace
from OCP.BRepPrimAPI import BRepPrimAPI_MakeBox, BRepPrimAPI_MakeCylinder
from OCP.gp import gp_Ax1, gp_Dir, gp_Pln, gp_Pnt, gp_Trsf, gp_Vec
from OCP.IFSelect import IFSelect_RetDone
from OCP.Interface import Interface_Static
from OCP.Quantity import Quantity_Color, Quantity_TOC_RGB, Quantity_TOC_sRGB
from OCP.STEPCAFControl import STEPCAFControl_Writer
from OCP.STEPControl import STEPControl_AsIs, STEPControl_Writer
from OCP.TCollection import TCollection_ExtendedString
from OCP.TDataStd import TDataStd_Name
from OCP.TDocStd import TDocStd_Document
from OCP.TopLoc import TopLoc_Location
from OCP.TopoDS import TopoDS_Compound
from OCP.XCAFDoc import XCAFDoc_ColorSurf, XCAFDoc_DocumentTool

TIMESTAMP = "2026-01-01T00:00:00"


def normalize(path: Path) -> None:
    """Replace the write time in FILE_NAME so that regenerating gives no diff noise."""
    text = path.read_text(encoding="utf-8")
    text, count = re.subn(
        r"'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d'", f"'{TIMESTAMP}'", text, count=1
    )
    assert count == 1, f"no timestamp in {path}"
    path.write_text(text, encoding="utf-8")


def write_shape(shape, path: Path, unit: str = "MM") -> None:
    """Write one shape. Coordinates are given in mm; `unit` is the unit of the file."""
    writer = STEPControl_Writer()  # also registers the write.step.* parameters
    assert Interface_Static.SetCVal_s("write.step.unit", unit)
    assert Interface_Static.SetCVal_s("write.step.product.name", path.stem)
    assert writer.Transfer(shape, STEPControl_AsIs) == IFSelect_RetDone
    assert writer.Write(str(path)) == IFSelect_RetDone
    Interface_Static.SetCVal_s("write.step.unit", "MM")
    normalize(path)


def shifted(x: float, y: float, z: float) -> TopLoc_Location:
    trsf = gp_Trsf()
    trsf.SetTranslation(gp_Vec(x, y, z))
    return TopLoc_Location(trsf)


def write_assembly(path: Path) -> None:
    doc = TDocStd_Document(TCollection_ExtendedString("XmlXCAF"))
    shapes = XCAFDoc_DocumentTool.ShapeTool_s(doc.Main())
    colors = XCAFDoc_DocumentTool.ColorTool_s(doc.Main())

    def name(label, text):
        TDataStd_Name.Set_s(label, TCollection_ExtendedString(text))

    def part(shape, text, rgb):
        label = shapes.AddShape(shape, False)
        name(label, text)
        colors.SetColor(label, Quantity_Color(*rgb, Quantity_TOC_RGB), XCAFDoc_ColorSurf)
        return label

    plate = part(BRepPrimAPI_MakeBox(40.0, 30.0, 5.0).Shape(), "plate", (1.0, 0.0, 0.0))
    pin = part(BRepPrimAPI_MakeCylinder(3.0, 20.0).Shape(), "pin", (0.0, 0.0, 1.0))

    pins = shapes.NewShape()
    name(pins, "pins")
    for x in (10.0, 20.0, 30.0):
        name(shapes.AddComponent(pins, pin, shifted(x, 10.0, 0.0)), "pin")

    root = shapes.NewShape()
    name(root, "assembly")
    name(shapes.AddComponent(root, plate, TopLoc_Location()), "plate")
    name(shapes.AddComponent(root, pins, shifted(0.0, 0.0, 5.0)), "pins")
    shapes.UpdateAssemblies()

    writer = STEPCAFControl_Writer()
    writer.SetColorMode(True)
    writer.SetNameMode(True)
    assert writer.Transfer(doc, STEPControl_AsIs)
    assert writer.Write(str(path)) == IFSelect_RetDone
    normalize(path)


def write_bodies(path: Path) -> None:
    """Colours of bodies, a loose face, an inherited colour and a rotated occurrence.

    multi (x2): two orange boxes, a grey box and an uncoloured loose face.
    The second occurrence is turned 90 degrees about Z.
    plain: an uncoloured box in the sub-assembly "group", whose occurrence is green.
    """
    doc = TDocStd_Document(TCollection_ExtendedString("XmlXCAF"))
    shapes = XCAFDoc_DocumentTool.ShapeTool_s(doc.Main())
    colors = XCAFDoc_DocumentTool.ColorTool_s(doc.Main())

    def name(label, text):
        TDataStd_Name.Set_s(label, TCollection_ExtendedString(text))

    def srgb(r, g, b):
        return Quantity_Color(r, g, b, Quantity_TOC_sRGB)

    def box(x):
        return BRepPrimAPI_MakeBox(gp_Pnt(x, 0.0, 0.0), 10.0, 10.0, 10.0).Shape()

    bodies = [
        (box(0.0), srgb(1.0, 0.5, 0.0)),
        (box(20.0), srgb(1.0, 0.5, 0.0)),
        (box(40.0), srgb(0.5, 0.5, 0.5)),
    ]
    plane = gp_Pln(gp_Pnt(0.0, 0.0, 0.0), gp_Dir(0.0, 0.0, 1.0))
    face = BRepBuilderAPI_MakeFace(plane, 60.0, 70.0, 0.0, 10.0).Shape()
    compound = TopoDS_Compound()
    builder = BRep_Builder()
    builder.MakeCompound(compound)
    for body, _ in bodies:
        builder.Add(compound, body)
    builder.Add(compound, face)

    multi = shapes.AddShape(compound, False)
    name(multi, "multi")
    for body, color in bodies:
        colors.SetColor(shapes.AddSubShape(multi, body), color, XCAFDoc_ColorSurf)
    plain = shapes.AddShape(box(0.0), False)
    name(plain, "plain")

    group = shapes.NewShape()
    name(group, "group")
    name(shapes.AddComponent(group, plain, shifted(0.0, 0.0, 20.0)), "plain")

    turned = gp_Trsf()
    turned.SetRotation(gp_Ax1(gp_Pnt(0.0, 0.0, 0.0), gp_Dir(0.0, 0.0, 1.0)), math.pi / 2)
    turned.SetTranslationPart(gp_Vec(100.0, 0.0, 0.0))

    root = shapes.NewShape()
    name(root, "bodies")
    name(shapes.AddComponent(root, multi, TopLoc_Location()), "multi")
    name(shapes.AddComponent(root, multi, TopLoc_Location(turned)), "multi")
    green = shapes.AddComponent(root, group, shifted(0.0, 100.0, 0.0))
    name(green, "group")
    colors.SetColor(green, srgb(0.0, 1.0, 0.0), XCAFDoc_ColorSurf)
    shapes.UpdateAssemblies()

    writer = STEPCAFControl_Writer()
    writer.SetColorMode(True)
    writer.SetNameMode(True)
    assert writer.Transfer(doc, STEPControl_AsIs)
    assert writer.Write(str(path)) == IFSelect_RetDone
    normalize(path)


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = Path(sys.argv[1]).expanduser()
    out.mkdir(parents=True, exist_ok=True)

    write_shape(BRepPrimAPI_MakeBox(10.0, 20.0, 30.0).Shape(), out / "box.step")
    write_assembly(out / "assembly.step")
    write_shape(
        BRepPrimAPI_MakeBox(25.4, 25.4, 25.4).Shape(), out / "inch.step", unit="INCH"
    )
    plane = gp_Pln(gp_Pnt(0.0, 0.0, 0.0), gp_Dir(0.0, 0.0, 1.0))
    write_shape(
        BRepBuilderAPI_MakeFace(plane, 0.0, 10.0, 0.0, 10.0).Shape(), out / "surface.step"
    )

    write_bodies(out / "bodies.step")

    box = (out / "box.step").read_bytes()
    (out / "truncated.step").write_bytes(box[: len(box) // 2])
    (out / "notstep.step").write_text("hello", encoding="utf-8")
    (out / "empty.step").write_bytes(b"")


if __name__ == "__main__":
    main()
