//! Drawings that take much more memory or time than their files, through the C functions.
//!
//! What an abandoned conversion leaves behind stays until its process ends. So each case runs in a process
//! of its own: this same program, which then runs only the test `child`.

use dwgbridge::{
    dwg_abandoned_bytes, dwg_output_free, dwg_to_dxf, last_heap, DwgLimits, DwgOutput,
};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus, Stdio};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

const OK: i32 = 0;
const TOO_LARGE: i32 = 5;

const MB: u64 = 1_000_000;

const THUMBNAIL: DwgLimits = DwgLimits {
    max_output_bytes: 56 * MB,
    max_decompressed_bytes: 28 * MB,
    max_section_bytes: 28 * MB,
    max_mesh_faces: 1_000_000,
    max_mesh_face_indices: 4_000_000,
    max_memory_bytes: 215 * MB,
    max_milliseconds: 5_000,
    failsafe: false,
};
const PREVIEW: DwgLimits = DwgLimits {
    max_output_bytes: 200 * MB,
    max_decompressed_bytes: 64 * MB,
    max_section_bytes: 64 * MB,
    max_memory_bytes: 500 * MB,
    max_milliseconds: 10_000,
    ..THUMBNAIL
};

// MARK: - Processes

/// One at a time: some take half a gigabyte.
static TURN: Mutex<()> = Mutex::new(());

/// Each case on the same drawing.
fn run(cases: &[&str], kind: &str, count: usize) {
    let _turn = TURN.lock().unwrap_or_else(PoisonError::into_inner);
    let file = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("{}-{kind}-{count}.dwg", cases.join("-")));
    let made = Command::new(env!("CARGO_BIN_EXE_dwgfixtures"))
        .args(["--many", kind, &count.to_string()])
        .arg(&file)
        .status()
        .unwrap();
    assert!(made.success(), "{kind}");
    let results: Vec<_> = cases
        .iter()
        .map(|case| (case, run_child(case, &file)))
        .collect();
    std::fs::remove_file(file).unwrap();
    for (case, status) in results {
        assert!(status.success(), "{case} {kind} {count}: {status}");
    }
}

fn run_child(case: &str, file: &Path) -> ExitStatus {
    let mut child = Command::new(std::env::current_exe().unwrap())
        .args(["child", "--exact", "--ignored", "--nocapture"])
        .env("DWG_CASE", case)
        .env("DWG_FILE", file)
        .stdout(Stdio::null())
        .spawn()
        .unwrap();
    let start = Instant::now();
    loop {
        if let Some(status) = child.try_wait().unwrap() {
            break status;
        }
        if start.elapsed() > Duration::from_secs(60) {
            child.kill().unwrap();
            break child.wait().unwrap();
        }
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
#[ignore = "run by the others"]
fn child() {
    let (Ok(case), Ok(file)) = (std::env::var("DWG_CASE"), std::env::var("DWG_FILE")) else {
        return;
    };
    let data = std::fs::read(&file).unwrap();
    // The bridge hides the messages of panics, so they are printed here.
    let result = std::panic::catch_unwind(|| match case.as_str() {
        "thumbnail" => _ = too_large(&data, &THUMBNAIL, 400 * MB),
        "preview" => _ = too_large(&data, &PREVIEW, 1000 * MB),
        "thumbnail abandoned" => assert!(too_large(&data, &THUMBNAIL, 400 * MB) > 0),
        "preview abandoned" => assert!(too_large(&data, &PREVIEW, 1000 * MB) > 0),
        "later" => later_calls(&data),
        "time" => time_is_over(&data),
        "moments" => many_moments(&data),
        "quiet" => threads_stop(&data),
        "harmless" => harmless(&data),
        _ => panic!("unknown case"),
    });
    if let Err(message) = result {
        eprintln!("{case} {file}: {:?}", message.downcast_ref::<String>());
        std::process::exit(1);
    }
}

fn to_dxf(data: &[u8], limits: &DwgLimits) -> (i32, u64) {
    let mut output = DwgOutput::EMPTY;
    // SAFETY: a slice and references.
    let status = unsafe { dwg_to_dxf(data.as_ptr(), data.len(), limits, &mut output) };
    assert_eq!(status == OK, !output.data.is_null());
    let entities = output.entities;
    // SAFETY: the bridge filled it.
    unsafe { dwg_output_free(&mut output) };
    (status, entities)
}

fn to_text(data: &[u8], limits: &DwgLimits) -> Vec<u8> {
    let mut output = DwgOutput::EMPTY;
    // SAFETY: a slice and references, and what the bridge filled.
    unsafe {
        assert_eq!(
            dwg_to_dxf(data.as_ptr(), data.len(), limits, &mut output),
            OK
        );
        let text = std::slice::from_raw_parts(output.data, output.len).to_vec();
        dwg_output_free(&mut output);
        text
    }
}

/// The most memory this process had, and the time all its threads have used.
fn usage() -> (u64, Duration) {
    // SAFETY: the structure is plain numbers, and the call fills it.
    let usage = unsafe {
        let mut usage: libc::rusage = std::mem::zeroed();
        libc::getrusage(libc::RUSAGE_SELF, &mut usage);
        usage
    };
    let time = |t: libc::timeval| Duration::new(t.tv_sec as u64, t.tv_usec as u32 * 1000);
    (
        usage.ru_maxrss as u64,
        time(usage.ru_utime) + time(usage.ru_stime),
    )
}

fn honest() -> Vec<u8> {
    let folder = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    std::fs::read(folder.join("../../Core/Tests/DwgFormatTests/Fixtures/drawing-AC1027.dwg"))
        .unwrap()
}

// MARK: - Memory

/// Returns what is left behind.
fn too_large(data: &[u8], limits: &DwgLimits, process: u64) -> u64 {
    let start = Instant::now();
    assert_eq!(to_dxf(data, limits).0, TOO_LARGE);
    let time = start.elapsed();
    let (heap, left, all) = (last_heap(), dwg_abandoned_bytes(), usage().0);
    let numbers = format!("{heap:?} left {left} process {all} time {time:?}");
    eprintln!("{} MB: {numbers}", limits.max_memory_bytes / MB);
    assert!(heap.peak_bytes <= limits.max_memory_bytes, "{numbers}");
    assert!(
        left <= limits.max_memory_bytes + limits.max_output_bytes,
        "{numbers}"
    );
    assert!(all < process, "{numbers}");
    assert!(time < Duration::from_secs(2), "{numbers}");
    left
}

/// The drawings are no larger than it takes: making one takes several times the memory of its file.
#[test]
fn memory_has_a_limit() {
    let both = ["thumbnail", "preview"];
    run(&both, "vertices", 4_000_000);
    run(&["thumbnail abandoned", "preview abandoned"], "cells", 200_000);
    run(&both, "blocks", 230_000);
    // The preview has room for these.
    run(&both[..1], "points", 450_000);
    run(&both[..1], "segments", 4_000_000);
}

#[test]
#[ignore = "making the drawings takes up to 3 GB"]
fn memory_has_a_limit_for_larger_drawings() {
    let both = ["thumbnail", "preview"];
    run(&both, "vertices", 40_000_000);
    // These just fit into the preview.
    run(&both[..1], "segments", 7_500_000);
    run(&both, "blocks", 540_000);
    run(&both, "points", 2_000_000);
}

fn later_calls(data: &[u8]) {
    let honest = honest();
    let before = to_dxf(&honest, &THUMBNAIL);
    assert_eq!((before.0, dwg_abandoned_bytes()), (OK, 0));

    assert_eq!(to_dxf(data, &THUMBNAIL).0, TOO_LARGE);
    let left = dwg_abandoned_bytes();
    assert!(left > THUMBNAIL.max_memory_bytes / 2, "{left}");

    // The limit is for what was left behind too.
    let with_memory = |max_memory_bytes| DwgLimits {
        max_memory_bytes,
        ..THUMBNAIL
    };
    assert_eq!(to_dxf(&honest, &with_memory(left + 20 * MB)), before);
    assert_eq!(to_dxf(&honest, &with_memory(left + MB)).0, TOO_LARGE);
    assert_eq!(to_dxf(&honest, &with_memory(left)).0, TOO_LARGE);
    assert_eq!(dwg_abandoned_bytes(), left);

    // Several more hostile drawings do not add up to more than one limit.
    for _ in 0..20 {
        assert_eq!(to_dxf(data, &with_memory(left + 100 * MB)).0, TOO_LARGE);
    }
    let left = dwg_abandoned_bytes();
    assert!(left <= THUMBNAIL.max_memory_bytes + 100 * MB, "{left}");
}

#[test]
fn what_is_left_behind_counts_for_later_calls() {
    run(&["later"], "cells", 200_000);
}

/// These need no limit: the first is not followed, the second has records with the wrong handle, of which
/// only one is decoded.
fn harmless(data: &[u8]) {
    assert_ne!(to_dxf(data, &THUMBNAIL).0, TOO_LARGE);
    let peak = last_heap().peak_bytes;
    assert!(peak < 120 * MB, "{peak}");
    assert_eq!(dwg_abandoned_bytes(), 0);
}

#[test]
fn circles_and_repeated_records_take_little_memory() {
    run(&["harmless"], "fields", 3);
    run(&["harmless"], "aliases", 1_000);
}

// MARK: - Time

fn time_is_over(data: &[u8]) {
    let limits = DwgLimits {
        max_decompressed_bytes: 1 << 30,
        max_section_bytes: 1 << 30,
        max_memory_bytes: 1 << 30,
        max_milliseconds: 1,
        ..PREVIEW
    };
    assert_eq!(to_dxf(data, &limits).0, TOO_LARGE);
    // Not refused for its size, and at least this much for the threads.
    assert!(dwg_abandoned_bytes() >= 8 * MB);
    let limits = DwgLimits {
        max_milliseconds: 0,
        ..limits
    };
    assert_eq!(to_dxf(data, &limits).0, OK);
}

#[test]
fn time_has_a_limit() {
    run(&["time"], "points", 200_000);
}

/// Wherever the threads of a conversion stop, they hold nothing that a later one needs.
fn many_moments(data: &[u8]) {
    let honest = honest();
    let limits = DwgLimits {
        max_memory_bytes: 1 << 40,
        max_milliseconds: 20_000,
        ..PREVIEW
    };
    let whole = to_text(&honest, &limits);
    assert!(!whole.is_empty());
    let mut abandoned = 0;
    for max_milliseconds in 1..=20 {
        let before = dwg_abandoned_bytes();
        let limits_now = DwgLimits {
            max_milliseconds,
            ..limits
        };
        let status = to_dxf(data, &limits_now).0;
        let is_abandoned = dwg_abandoned_bytes() > before;
        assert_eq!(status, if is_abandoned { TOO_LARGE } else { OK });
        abandoned += u32::from(is_abandoned);
        assert!(to_text(&honest, &limits) == whole, "{max_milliseconds}");
    }
    eprintln!("abandoned at {abandoned} of 20 moments");
    assert!(abandoned > 0);
}

#[test]
fn conversions_work_after_others_were_abandoned() {
    run(&["moments"], "points", 20_000);
}

fn threads_stop(data: &[u8]) {
    let limits = DwgLimits {
        max_milliseconds: 100,
        ..THUMBNAIL
    };
    assert_eq!(to_dxf(data, &limits).0, TOO_LARGE);
    assert!(dwg_abandoned_bytes() > 0);
    // What they are at may take a moment.
    let mut used = Vec::new();
    let mut last = usage().1;
    for _ in 0..5 {
        std::thread::sleep(Duration::from_millis(100));
        let now = usage().1;
        used.push(now - last);
        last = now;
    }
    eprintln!("used after the end, in each 100 ms: {used:?}");
    // Even one thread that goes on would take all of it.
    assert!(used[4] < Duration::from_millis(50), "{used:?}");
}

/// A long loop with many small steps: each step allocates, and there the threads stop.
#[test]
fn abandoned_threads_do_not_go_on() {
    run(&["quiet"], "aliases", 1_000_000);
}
