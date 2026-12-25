//! Makes DWG files for tests and measurements, with the writer of acadrust.
//!
//! `dwgfixtures <in.dxf> <out-dir>`: the drawing in every version it can write, `<name>-<version>.dwg`.
//! `dwgfixtures --many <kind> <count> <out.dwg> [--table] [--version <AC1027>]`: drawings that take much
//! more memory than their files. With `--table` also a table, for which the writer of DXF makes a copy of
//! the whole drawing. The kinds:
//! - `points`: the smallest entities there are;
//! - `vertices`: one polyline of equal vertices, each of which takes half a byte;
//! - `segments`: one multiline of that many empty segments, 250 at each vertex;
//! - `cells`: a table of that many empty cells, 200 in a row;
//! - `faces`: one mesh of triangles on the same corners;
//! - `text`: one text of that many characters;
//! - `fields`: a table with a field in a circle of that many fields;
//! - `blocks`: blocks with nothing in them;
//! - `aliases`: that many entries in the map of objects for one polyline of a million vertices, which takes
//!   half a megabyte (AC1015 only).

use acadrust::entities::table::{CellContent, Table, TableCell, TableColumn, TableRow};
use acadrust::entities::{
    EntityType, LwPolyline, LwVertex, MLine, MLineSegment, MLineVertex, MText, Mesh, Point,
};
use acadrust::io::dwg::dwg_stream_readers::handle_reader::read_handles;
use acadrust::objects::{Field, ObjectType};
use acadrust::tables::BlockRecord;
use acadrust::types::{DxfVersion, Handle, Vector2, Vector3};
use acadrust::{CadDocument, DwgWriter, DxfReader};
use std::error::Error;
use std::path::Path;

const VERSIONS: [DxfVersion; 9] = [
    DxfVersion::AC1009,
    DxfVersion::AC1012,
    DxfVersion::AC1014,
    DxfVersion::AC1015,
    DxfVersion::AC1018,
    DxfVersion::AC1021,
    DxfVersion::AC1024,
    DxfVersion::AC1027,
    DxfVersion::AC1032,
];

fn main() -> Result<(), Box<dyn Error>> {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    match arguments[..] {
        ["--many", kind, count, output, ref options @ ..] => {
            many(kind, count.parse()?, output, options)
        }
        [input, folder] => every_version(Path::new(input), Path::new(folder)),
        _ => Err(
            "usage: dwgfixtures <in.dxf> <out-dir> | --many <kind> <count> <out.dwg> [options]"
                .into(),
        ),
    }
}

fn every_version(input: &Path, folder: &Path) -> Result<(), Box<dyn Error>> {
    let name = input.file_stem().ok_or("no name")?.to_string_lossy();
    for version in VERSIONS {
        let mut document = DxfReader::from_file(input)?.read()?;
        document.version = version;
        match DwgWriter::write_to_vec(&document) {
            Ok(bytes) => {
                let file = format!("{name}-{}.dwg", version.as_str());
                std::fs::write(folder.join(&file), &bytes)?;
                println!("{file}: {} bytes", bytes.len());
            }
            Err(error) => println!("{}: not written: {error}", version.as_str()),
        }
    }
    Ok(())
}

fn many(kind: &str, count: usize, output: &str, options: &[&str]) -> Result<(), Box<dyn Error>> {
    let mut version = if kind == "aliases" {
        DxfVersion::AC1015
    } else {
        DxfVersion::AC1027
    };
    let mut has_table = false;
    let mut options = options.iter();
    while let Some(option) = options.next() {
        match *option {
            "--table" => has_table = true,
            "--version" => {
                version = options
                    .next()
                    .and_then(|v| DxfVersion::parse(v))
                    .ok_or("no version")?
            }
            _ => return Err("unknown option".into()),
        }
    }

    let mut document = CadDocument::with_version(version);
    match kind {
        "points" => {
            for _ in 0..count {
                document.add_entity(EntityType::Point(Point::new()))?;
            }
        }
        "vertices" => add_polyline(&mut document, count)?,
        "segments" => {
            let mut vertex = MLineVertex::new(Vector3::ZERO);
            vertex.direction = Vector3::ZERO;
            vertex.miter = Vector3::ZERO;
            vertex.segments = vec![MLineSegment::new(); 250];
            let mut line = MLine::new();
            line.style_element_count = 250;
            line.vertices = vec![vertex; count / 250];
            document.add_entity(EntityType::MLine(line.into()))?;
        }
        "cells" => {
            let mut row = TableRow::default();
            row.cells = vec![TableCell::default(); 200];
            let mut table = Table::default();
            table.rows = vec![row; count / 200];
            table.columns = vec![TableColumn::default(); 200];
            document.add_entity(EntityType::Table(Box::new(table)))?;
        }
        "faces" => {
            let corners =
                [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0)].map(|(x, y)| Vector3::new(x, y, 0.0));
            let mesh = Mesh::from_triangles(corners.to_vec(), &vec![(0, 1, 2); count]);
            document.add_entity(EntityType::Mesh(mesh))?;
        }
        "text" => {
            let text = MText::with_value("a".repeat(count), Vector3::ZERO);
            document.add_entity(EntityType::MText(Box::new(text)))?;
        }
        "fields" => add_fields(&mut document, count)?,
        "blocks" => {
            for number in 0..count {
                let mut block = BlockRecord::new(format!("B{number}"));
                block.handle = document.allocate_handle();
                block.block_entity_handle = document.allocate_handle();
                block.block_end_handle = document.allocate_handle();
                document.block_records.add(block)?;
            }
        }
        "aliases" => add_polyline(&mut document, 1_000_000)?,
        _ => return Err("unknown kind".into()),
    }
    if has_table {
        add_table(&mut document, TableCell::default())?;
    }
    let mut bytes = DwgWriter::write_to_vec(&document)?;
    if kind == "aliases" {
        bytes = with_aliases(bytes, count)?;
    }
    std::fs::write(output, bytes)?;
    Ok(())
}

fn add_polyline(document: &mut CadDocument, vertices: usize) -> Result<(), Box<dyn Error>> {
    let mut polyline = LwPolyline::new();
    polyline.vertices = vec![LwVertex::new(Vector2::new(1.0, 1.0)); vertices];
    document.add_entity(EntityType::LwPolyline(polyline))?;
    Ok(())
}

fn add_table(document: &mut CadDocument, cell: TableCell) -> Result<(), Box<dyn Error>> {
    let mut row = TableRow::default();
    row.cells = vec![cell];
    let mut table = Table::default();
    table.rows = vec![row];
    document.add_entity(EntityType::Table(Box::new(table)))?;
    Ok(())
}

/// Each field has the next one in it four times.
fn add_fields(document: &mut CadDocument, count: usize) -> Result<(), Box<dyn Error>> {
    let handles: Vec<_> = (0..count as u64)
        .map(|n| Handle::new(0x10_0000 + n))
        .collect();
    for (index, &handle) in handles.iter().enumerate() {
        let field = Field {
            handle,
            child_fields: vec![handles[(index + 1) % count]; 4],
            ..Field::default()
        };
        document
            .objects
            .insert(handle, ObjectType::Field(Box::new(field)));
    }
    let mut content = CellContent::default();
    content.field_handle = handles.first().copied();
    let mut cell = TableCell::default();
    cell.contents = vec![content];
    add_table(document, cell)
}

/// Puts another map of objects at the end of the file, and its address into the header.
fn with_aliases(mut bytes: Vec<u8>, count: usize) -> Result<Vec<u8>, Box<dyn Error>> {
    const HANDLES: usize = 0x19 + 2 * 9;
    let number = |at: usize| u32::from_le_bytes(bytes[at..at + 4].try_into().unwrap()) as usize;
    if !bytes.starts_with(b"AC1015") || bytes[HANDLES] != 2 {
        return Err("aliases need AC1015".into());
    }
    let (start, size) = (number(HANDLES + 1), number(HANDLES + 5));
    let mut objects: Vec<_> = read_handles(&bytes[start..start + size])?
        .into_iter()
        .collect();
    objects.sort_unstable();
    // The longest record is the polyline.
    let length = |at: i64| {
        let at = at as usize;
        let low = usize::from(u16::from_le_bytes([bytes[at], bytes[at + 1]]));
        let high = usize::from(u16::from_le_bytes([bytes[at + 2], bytes[at + 3]]));
        if low & 0x8000 == 0 {
            low
        } else {
            low & 0x7FFF | high << 15
        }
    };
    let polyline = objects.iter().map(|o| o.1).max_by_key(|at| length(*at));
    let polyline = polyline.ok_or("no objects")?;
    let next = objects.last().map_or(1, |o| o.0 + 1);
    objects.extend((0..count as u64).map(|n| (next + n, polyline)));

    let map = bytes.len();
    // Two numbers take 20 bytes at most, and a part of the map 2048.
    for part in objects.chunks(100) {
        let mut data = Vec::new();
        let (mut last_handle, mut last_offset) = (0, 0);
        for &(handle, offset) in part {
            modular(&mut data, handle - last_handle, None);
            let change = offset - last_offset;
            modular(&mut data, change.unsigned_abs(), Some(change < 0));
            (last_handle, last_offset) = (handle, offset);
        }
        bytes.extend_from_slice(&(data.len() as u16 + 2).to_be_bytes());
        bytes.extend_from_slice(&data);
        bytes.extend_from_slice(&[0, 0]);
    }
    bytes.extend_from_slice(&[0, 2, 0, 0]);
    let size = bytes.len() - map;
    bytes[HANDLES + 1..HANDLES + 5].copy_from_slice(&(map as u32).to_le_bytes());
    bytes[HANDLES + 5..HANDLES + 9].copy_from_slice(&(size as u32).to_le_bytes());
    Ok(bytes)
}

/// Seven bits in a byte, the lowest first. The last byte of a number with a sign has six.
fn modular(data: &mut Vec<u8>, mut value: u64, is_negative: Option<bool>) {
    let last = if is_negative.is_some() { 0x40 } else { 0x80 };
    while value >= last {
        data.push(value as u8 | 0x80);
        value >>= 7;
    }
    let sign = if is_negative == Some(true) { 0x40 } else { 0 };
    data.push(value as u8 | sign);
}
