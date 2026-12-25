//! The bridge through its C functions, on the files that `dwgfixtures` made. No conversion here may be
//! abandoned, as that would take memory from the other tests: those that may are in `abandon.rs`.

use acadrust::document::{Preview, PreviewFormat};
use acadrust::entities::{EntityType, Line};
use acadrust::types::DxfVersion;
use acadrust::{CadDocument, DwgReadOptions, DwgReader, DwgWriter};
use dwgbridge::{
    dwg_abandoned_bytes, dwg_output_free, dwg_preview, dwg_to_dxf, last_heap, DwgLimits, DwgOutput,
};
use std::io::Cursor;
use std::path::PathBuf;
use std::ptr::{null, null_mut};

const OK: i32 = 0;
const WRONG_FORMAT: i32 = 1;
const UNSUPPORTED_VERSION: i32 = 2;
const DAMAGED: i32 = 4;
const TOO_LARGE: i32 = 5;

const LIMITS: DwgLimits = DwgLimits {
    max_output_bytes: 1 << 24,
    max_decompressed_bytes: 1 << 24,
    max_section_bytes: 1 << 24,
    max_mesh_faces: 1000,
    max_mesh_face_indices: 4000,
    max_memory_bytes: 1 << 28,
    max_milliseconds: 0,
    failsafe: false,
};
const FAILSAFE: DwgLimits = DwgLimits {
    failsafe: true,
    ..LIMITS
};

struct Answer {
    status: i32,
    bytes: Vec<u8>,
    entities: u64,
    skipped: u64,
    dropped: u64,
}

fn answer(call: impl FnOnce(*mut DwgOutput) -> i32) -> Answer {
    let mut output = DwgOutput::EMPTY;
    let status = call(&mut output);
    let bytes = if output.data.is_null() {
        assert_eq!((output.len, output.capacity), (0, 0));
        Vec::new()
    } else {
        // SAFETY: the bridge filled it.
        unsafe { std::slice::from_raw_parts(output.data, output.len) }.to_vec()
    };
    assert_eq!(
        status == OK,
        !bytes.is_empty(),
        "bytes come with success only"
    );
    let answer = Answer {
        status,
        bytes,
        entities: output.entities,
        skipped: output.skipped_records,
        dropped: output.dropped_objects,
    };
    // SAFETY: the second call finds it empty.
    unsafe {
        dwg_output_free(&mut output);
        dwg_output_free(&mut output);
    }
    assert!(output.data.is_null());
    answer
}

fn to_dxf(data: &[u8], limits: &DwgLimits) -> Answer {
    // SAFETY: a slice and references.
    answer(|output| unsafe { dwg_to_dxf(data.as_ptr(), data.len(), limits, output) })
}

fn preview(data: &[u8]) -> Answer {
    // SAFETY: a slice and a reference.
    answer(|output| unsafe { dwg_preview(data.as_ptr(), data.len(), output) })
}

fn fixtures() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../Core/Tests/DwgFormatTests/Fixtures")
}

fn fixture(name: &str) -> Vec<u8> {
    std::fs::read(fixtures().join(name)).unwrap()
}

fn all_fixtures() -> Vec<(String, Vec<u8>)> {
    let mut files: Vec<_> = std::fs::read_dir(fixtures())
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .filter(|name| name.ends_with(".dwg"))
        .map(|name| (name.clone(), fixture(&name)))
        .collect();
    files.sort();
    assert_eq!(files.len(), 18);
    files
}

// MARK: - What is no DWG

#[test]
fn other_files_have_the_wrong_format() {
    let dxf = fixture("drawing.dxf");
    for data in [
        &b""[..],
        b"AC1027",
        b"abcdef",
        b"Some text, longer than a header.",
        &dxf,
    ] {
        for limits in [LIMITS, FAILSAFE] {
            assert_eq!(to_dxf(data, &limits).status, WRONG_FORMAT);
        }
        assert_eq!(preview(data).status, WRONG_FORMAT);
    }
}

#[test]
fn unknown_versions_are_not_supported() {
    for version in ["AC1003", "AC1035", "AC2.10"] {
        let mut data = fixture("drawing-AC1027.dwg");
        data[..6].copy_from_slice(version.as_bytes());
        for limits in [LIMITS, FAILSAFE] {
            assert_eq!(
                to_dxf(&data, &limits).status,
                UNSUPPORTED_VERSION,
                "{version}"
            );
        }
    }
}

#[test]
fn null_is_damage() {
    let data = fixture("drawing-AC1027.dwg");
    let (bytes, len) = (data.as_ptr(), data.len());
    // SAFETY: null is allowed everywhere.
    unsafe {
        assert_eq!(
            answer(|out| dwg_to_dxf(bytes, len, null(), out)).status,
            DAMAGED
        );
        assert_eq!(
            answer(|out| dwg_to_dxf(null(), len, &LIMITS, out)).status,
            DAMAGED
        );
        assert_eq!(
            answer(|out| dwg_to_dxf(null(), 0, &LIMITS, out)).status,
            WRONG_FORMAT
        );
        assert_eq!(answer(|out| dwg_preview(null(), len, out)).status, DAMAGED);
        assert_eq!(dwg_to_dxf(bytes, len, &LIMITS, null_mut()), DAMAGED);
        assert_eq!(dwg_preview(bytes, len, null_mut()), DAMAGED);
        dwg_output_free(null_mut());
        let mut empty = DwgOutput::EMPTY;
        dwg_output_free(&mut empty);
    }
}

// MARK: - Drawings

#[test]
fn every_version_is_read_whole() {
    for (name, data) in all_fixtures() {
        // The writer makes a face of each side of the mesh for R12.
        let entities = match name.as_str() {
            "mesh-AC1009.dwg" => 5,
            name if name.starts_with("mesh") => 2,
            _ => 15,
        };
        for limits in [LIMITS, FAILSAFE] {
            let answer = to_dxf(&data, &limits);
            assert_eq!(answer.status, OK, "{name}");
            assert_eq!(answer.entities, entities, "{name}");
            assert_eq!((answer.skipped, answer.dropped), (0, 0), "{name}");
            let start = String::from_utf8_lossy(&answer.bytes[..32]).replace('\r', "");
            assert!(start.trim_start().starts_with("0\nSECTION\n"), "{name}");
        }
    }
}

// MARK: - Units

const VERSIONS: [DxfVersion; 8] = [
    DxfVersion::AC1012,
    DxfVersion::AC1014,
    DxfVersion::AC1015,
    DxfVersion::AC1018,
    DxfVersion::AC1021,
    DxfVersion::AC1024,
    DxfVersion::AC1027,
    DxfVersion::AC1032,
];

/// A line in a drawing without units.
fn without_units(version: DxfVersion, measurement: i16) -> Vec<u8> {
    let mut document = CadDocument::with_version(version);
    let line = Line::from_coords(0.0, 0.0, 0.0, 1.0, 1.0, 0.0);
    document.add_entity(EntityType::Line(line)).unwrap();
    document.header.insertion_units = 0;
    document.header.measurement = measurement;
    DwgWriter::write_to_vec(&document).unwrap()
}

/// The value of an integer variable in the DXF.
fn variable(name: &str, dxf: &[u8]) -> Option<i32> {
    let text = String::from_utf8_lossy(dxf);
    let mut lines = text.lines().map(str::trim);
    lines.find(|line| *line == name)?;
    lines.nth(1)?.parse().ok()
}

/// Whether the drawing without units is metric.
fn is_metric(data: &[u8], limits: &DwgLimits) -> bool {
    let answer = to_dxf(data, limits);
    assert_eq!(answer.status, OK);
    assert_eq!(variable("$INSUNITS", &answer.bytes), Some(0));
    variable("$MEASUREMENT", &answer.bytes) == Some(1)
}

#[test]
fn a_file_that_says_its_measurement_is_believed() {
    for version in VERSIONS {
        for limits in [LIMITS, FAILSAFE] {
            assert!(!is_metric(&without_units(version, 0), &limits), "{version:?}");
            assert!(is_metric(&without_units(version, 1), &limits), "{version:?}");
        }
    }
}

#[test]
fn a_file_that_does_not_say_is_metric() {
    // There is no place for it in R12.
    let old = without_units(DxfVersion::AC1009, 0);
    assert!(is_metric(&old, &LIMITS) && is_metric(&old, &FAILSAFE));

    // R13 to 2000: six records with the number, the address and the size of a section.
    for version in &VERSIONS[..3] {
        let mut data = without_units(*version, 0);
        let record = (0..6)
            .map(|i| 0x19 + 9 * i)
            .find(|at| data[*at] == 4)
            .unwrap();
        data[record + 5..record + 9].fill(0);
        assert!(is_metric(&data, &LIMITS), "{version:?}");
        assert!(is_metric(&data, &FAILSAFE), "{version:?}");
        // Cut off in the middle of the number.
        data[record + 5] = 3;
        assert_eq!(to_dxf(&data, &LIMITS).status, DAMAGED, "{version:?}");
        assert!(is_metric(&data, &FAILSAFE), "{version:?}");
    }
}

/// The bridge counts on an error if there is no such section, in the files with pages too. How it knows a
/// section of zeros is in `a_file_that_says_its_measurement_is_believed`.
#[test]
fn a_missing_section_is_an_error() {
    for version in &VERSIONS[3..] {
        let data = without_units(*version, 1);
        let mut reader = DwgReader::from_stream(Cursor::new(&data));
        let mut header = reader.read_file_header().unwrap();
        assert!(reader.get_section_buffer("AcDb:Template", &header).is_ok());
        header
            .section_descriptors
            .retain(|section| section.name != "AcDb:Template");
        assert!(reader.get_section_buffer("AcDb:Template", &header).is_err());
    }
}

// MARK: - Limits

#[test]
fn a_long_text_is_too_large() {
    for (name, data) in all_fixtures() {
        let limits = DwgLimits {
            max_output_bytes: 100,
            ..LIMITS
        };
        assert_eq!(to_dxf(&data, &limits).status, TOO_LARGE, "{name}");
    }
}

/// Also shows that acadrust still has the text in its messages by which the bridge knows a limit.
#[test]
fn many_decompressed_bytes_are_too_large() {
    for (name, data) in all_fixtures() {
        for limits in [LIMITS, FAILSAFE] {
            // The second fits the maps of the sections, but not all sections.
            for max_decompressed_bytes in [1, 1500] {
                let limits = DwgLimits {
                    max_decompressed_bytes,
                    ..limits
                };
                assert_eq!(to_dxf(&data, &limits).status, TOO_LARGE, "{name}");
            }
        }
    }
}

#[test]
fn a_large_section_is_too_large() {
    for (name, data) in all_fixtures() {
        let is_compressed = !["1009", "1012", "1014", "1015"]
            .iter()
            .any(|v| name.contains(v));
        for limits in [LIMITS, FAILSAFE] {
            let limits = DwgLimits {
                max_section_bytes: 100,
                ..limits
            };
            let expected = if is_compressed { TOO_LARGE } else { OK };
            assert_eq!(to_dxf(&data, &limits).status, expected, "{name}");
        }
    }
}

#[test]
fn a_large_mesh_is_too_large() {
    let data = fixture("mesh-AC1027.dwg");
    let limits = DwgLimits {
        max_mesh_faces: 3,
        ..LIMITS
    };
    assert_eq!(to_dxf(&data, &limits).status, TOO_LARGE);
    let limits = DwgLimits {
        max_mesh_face_indices: 11,
        ..LIMITS
    };
    assert_eq!(to_dxf(&data, &limits).status, TOO_LARGE);
}

// MARK: - Memory

const MB: u64 = 1_000_000;

fn with_memory(max_memory_bytes: u64) -> DwgLimits {
    DwgLimits {
        max_memory_bytes,
        ..LIMITS
    }
}

#[test]
fn no_memory_is_too_large() {
    for (name, data) in all_fixtures() {
        for limits in [LIMITS, FAILSAFE] {
            for max_memory_bytes in [0, 1, 8 * MB] {
                let limits = DwgLimits {
                    max_memory_bytes,
                    ..limits
                };
                assert_eq!(to_dxf(&data, &limits).status, TOO_LARGE, "{name}");
            }
        }
    }
}

#[test]
fn enough_memory_changes_nothing() {
    for (name, data) in all_fixtures() {
        let whole = to_dxf(&data, &with_memory(u64::MAX));
        let heap = last_heap();
        assert!(heap.peak_bytes > 0 && heap.left_bytes < 10 * MB, "{name}");
        // What is held at one moment depends a little on the threads.
        let answer = to_dxf(&data, &with_memory(heap.peak_bytes + 10 * MB));
        assert_eq!((answer.status, whole.status), (OK, OK), "{name}");
        assert!(answer.bytes == whole.bytes, "{name}");
    }
}

/// Each conversion counts only its own memory.
#[test]
fn conversions_at_the_same_time_do_not_add_up() {
    let mut document = CadDocument::with_version(DxfVersion::AC1027);
    for _ in 0..20_000 {
        let line = Line::from_coords(0.0, 0.0, 0.0, 1.0, 1.0, 0.0);
        document.add_entity(EntityType::Line(line)).unwrap();
    }
    let data = DwgWriter::write_to_vec(&document).unwrap();
    let limits = DwgLimits {
        max_output_bytes: 1 << 30,
        ..with_memory(1 << 30)
    };
    assert_eq!(to_dxf(&data, &limits).status, OK);
    let alone = last_heap().peak_bytes;
    let limits = DwgLimits {
        max_memory_bytes: alone * 3 / 2,
        ..limits
    };
    std::thread::scope(|scope| {
        for _ in 0..4 {
            scope.spawn(|| {
                assert_eq!(to_dxf(&data, &limits).status, OK);
                assert!(last_heap().peak_bytes < alone * 3 / 2);
            });
        }
    });
    assert_eq!(dwg_abandoned_bytes(), 0);
}

// MARK: - Damage

#[test]
fn half_a_file_is_not_a_whole_drawing() {
    for (name, data) in all_fixtures() {
        let half = &data[..data.len() / 2];
        let strict = to_dxf(half, &LIMITS);
        assert!(
            strict.status == DAMAGED || strict.skipped > 0,
            "{name}: {}",
            strict.status
        );
        let soft = to_dxf(half, &FAILSAFE);
        assert!(
            soft.status == DAMAGED || soft.skipped > 0,
            "{name}: {}",
            soft.status
        );
    }
}

/// The library reads what is left of the map of objects, and its counts start from that.
#[test]
fn a_damaged_object_map_is_noticed() {
    let data = fixture("drawing-AC1015.dwg");
    let header = DwgReader::from_stream(Cursor::new(&data))
        .read_file_header()
        .unwrap();
    let (start, size) = header.section_locators["AcDb:Handles"];
    let whole = to_dxf(&data, &LIMITS).bytes;
    let mut partial = 0;
    for at in start..start + size {
        let mut data = data.clone();
        data[at as usize] ^= 0x55;
        let strict = to_dxf(&data, &LIMITS);
        let soft = to_dxf(&data, &FAILSAFE);
        if strict.status == OK {
            // Its checksums are not looked at.
            assert!(strict.bytes == whole && soft.skipped == 0, "{}", at - start);
            continue;
        }
        assert_eq!(strict.status, DAMAGED, "{}", at - start);
        assert!(soft.status == DAMAGED || soft.skipped > 0, "{}", at - start);
        partial += i32::from(soft.status == OK);
    }
    assert!(partial > size as i32 / 2, "{partial} of {size}");
}

/// The message by which the bridge knows it.
#[test]
fn an_encrypted_section_is_named_so() {
    let data = fixture("drawing-AC1027.dwg");
    let mut reader =
        DwgReader::from_stream_with_options(Cursor::new(&data), DwgReadOptions::default());
    let mut header = reader.read_file_header().unwrap();
    for section in &mut header.section_descriptors {
        section.encrypted = 1;
    }
    let error = reader
        .get_section_buffer("AcDb:Handles", &header)
        .unwrap_err();
    assert!(error.to_string().contains("no decryption key is available"));
}

// MARK: - Libraries

/// The bridge sets up what the pools of rayon share, and with another version it would set up something else.
#[test]
fn rayon_has_the_same_crossbeam_epoch() {
    let lock = include_str!("../Cargo.lock");
    let count = lock.matches("name = \"crossbeam-epoch\"\n").count();
    assert_eq!(count, 1);
}

// MARK: - Picture

fn with_picture(version: DxfVersion, format: PreviewFormat, data: Vec<u8>) -> Vec<u8> {
    let mut document = CadDocument::with_version(version);
    let line = Line::from_coords(0.0, 0.0, 0.0, 1.0, 1.0, 0.0);
    document.add_entity(EntityType::Line(line)).unwrap();
    document.preview = Some(Preview { format, data });
    DwgWriter::write_to_vec(&document).unwrap()
}

/// 2 by 1 pixels, 24 bits.
fn bitmap() -> Vec<u8> {
    let mut bytes = Vec::new();
    bytes.extend_from_slice(&40u32.to_le_bytes());
    bytes.extend_from_slice(&2u32.to_le_bytes());
    bytes.extend_from_slice(&1u32.to_le_bytes());
    bytes.extend_from_slice(&1u16.to_le_bytes());
    bytes.extend_from_slice(&24u16.to_le_bytes());
    bytes.extend_from_slice(&[0; 24]);
    bytes.extend_from_slice(&[1, 2, 3, 4, 5, 6, 0, 0]);
    bytes
}

const PNG: &[u8] = b"\x89PNG\r\n\x1a\nnot more of it";

#[test]
fn the_saved_picture_comes_as_a_file() {
    for version in [
        DxfVersion::AC1015,
        DxfVersion::AC1018,
        DxfVersion::AC1021,
        DxfVersion::AC1027,
    ] {
        let picture = preview(&with_picture(version, PreviewFormat::Bmp, bitmap()));
        assert_eq!(picture.status, OK, "{version:?}");
        assert_eq!(picture.bytes[..2], *b"BM");
        assert_eq!(picture.bytes[2..6], 62u32.to_le_bytes());
        assert_eq!(picture.bytes[10..14], 54u32.to_le_bytes());
        assert_eq!(picture.bytes[14..], bitmap());

        let picture = preview(&with_picture(version, PreviewFormat::Png, PNG.to_vec()));
        assert_eq!(
            (picture.status, &picture.bytes[..]),
            (OK, PNG),
            "{version:?}"
        );
    }
}

#[test]
fn a_damaged_drawing_still_has_its_picture() {
    let data = with_picture(DxfVersion::AC1027, PreviewFormat::Png, PNG.to_vec());
    let picture = data.windows(PNG.len()).position(|bytes| bytes == PNG);
    let cut = &data[..picture.unwrap() + PNG.len()];
    assert_eq!(to_dxf(cut, &LIMITS).status, DAMAGED);
    assert_eq!(preview(cut).bytes, PNG);
}

#[test]
fn an_unsupported_version_still_has_its_picture() {
    let mut data = with_picture(DxfVersion::AC1027, PreviewFormat::Png, PNG.to_vec());
    data[..6].copy_from_slice(b"AC1035");
    assert_eq!(to_dxf(&data, &LIMITS).status, UNSUPPORTED_VERSION);
    assert_eq!(preview(&data).bytes, PNG);
    let mut data = fixture("drawing-AC1027.dwg");
    data[..6].copy_from_slice(b"AC1035");
    assert_eq!(preview(&data).status, DAMAGED);
}

#[test]
fn no_picture_is_damage() {
    for (name, data) in all_fixtures() {
        assert_eq!(preview(&data).status, DAMAGED, "{name}");
    }
    let wmf = with_picture(DxfVersion::AC1027, PreviewFormat::Wmf, vec![1; 100]);
    assert_eq!(preview(&wmf).status, DAMAGED);
    let mut data = with_picture(DxfVersion::AC1027, PreviewFormat::Png, PNG.to_vec());
    for address in [data.len() as u32 - 1, data.len() as u32, u32::MAX, 1, 0] {
        data[13..17].copy_from_slice(&address.to_le_bytes());
        assert_eq!(preview(&data).status, DAMAGED, "{address}");
    }
    assert_eq!(preview(&data[..15]).status, DAMAGED);
    // Before R13 there is something else at the place of the address.
    let mut data = with_picture(DxfVersion::AC1015, PreviewFormat::Png, PNG.to_vec());
    assert_eq!(preview(&data).status, OK);
    for version in [b"AC1009", b"AD1009", b"AC1006"] {
        data[..6].copy_from_slice(version);
        assert_eq!(preview(&data).status, DAMAGED);
    }
}

#[test]
fn a_huge_picture_is_too_large() {
    let png = vec![1; 16 * 1024 * 1024];
    let data = with_picture(DxfVersion::AC1027, PreviewFormat::Png, png);
    assert_eq!(preview(&data).status, TOO_LARGE);
}
