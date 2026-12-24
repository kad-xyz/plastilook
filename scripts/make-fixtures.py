"""Generate the STEP fixtures used by the StepCore tests.

Usage:
    cd ~/Personal/gridfinity/generator
    uv run --no-sync python -I ~/Personal/tools/steplook/scripts/make-fixtures.py <Fixtures dir>

Needs only OCP (shipped with CadQuery). The write time is replaced with a constant,
so regenerating changes nothing except, at times, the order of the two colour records
in assembly.step (OpenCascade writes them in hash order).
"""

import re
import sys
from pathlib import Path

from OCP.BRepBuilderAPI import BRepBuilderAPI_MakeFace
from OCP.BRepPrimAPI import BRepPrimAPI_MakeBox, BRepPrimAPI_MakeCylinder
from OCP.gp import gp_Dir, gp_Pln, gp_Pnt, gp_Trsf, gp_Vec
from OCP.IFSelect import IFSelect_RetDone
from OCP.Interface import Interface_Static
from OCP.Quantity import Quantity_Color, Quantity_TOC_RGB
from OCP.STEPCAFControl import STEPCAFControl_Writer
from OCP.STEPControl import STEPControl_AsIs, STEPControl_Writer
from OCP.TCollection import TCollection_ExtendedString
from OCP.TDataStd import TDataStd_Name
from OCP.TDocStd import TDocStd_Document
from OCP.TopLoc import TopLoc_Location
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

    box = (out / "box.step").read_bytes()
    (out / "truncated.step").write_bytes(box[: len(box) // 2])
    (out / "notstep.step").write_text("hello", encoding="utf-8")
    (out / "empty.step").write_bytes(b"")


if __name__ == "__main__":
    main()
