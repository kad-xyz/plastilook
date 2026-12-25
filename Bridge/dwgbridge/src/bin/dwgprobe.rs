//! `dwgprobe <file.dwg> [--failsafe] [--one-thread] [--memory bytes] [--decompressed bytes] [--ms time] [--out file.dxf]`: converts a drawing and prints
//! counts, times and the peak memory as JSON. Never prints anything from the drawing.

use dwgbridge::{abandoned_bytes, convert, last_heap, DwgLimits};
use std::ffi::OsString;
use std::process::exit;
use std::str::FromStr;
use std::time::Instant;

/// For measuring: large enough for any drawing that is worth it, small enough for the machine.
const LIMITS: DwgLimits = DwgLimits {
    max_output_bytes: 2 << 30,
    max_decompressed_bytes: 1 << 30,
    max_section_bytes: 1 << 30,
    max_mesh_faces: 1_000_000,
    max_mesh_face_indices: 4_000_000,
    max_memory_bytes: 8 << 30,
    max_milliseconds: 0,
    failsafe: false,
};

fn main() {
    let mut limits = LIMITS;
    let (mut input, mut output) = (None, None);
    let mut arguments = std::env::args_os().skip(1);
    while let Some(argument) = arguments.next() {
        match argument.to_str() {
            Some("--failsafe") => limits.failsafe = true,
            // Read by the thread pool when it starts.
            Some("--one-thread") => std::env::set_var("RAYON_NUM_THREADS", "1"),
            Some("--memory") => limits.max_memory_bytes = number(arguments.next()),
            Some("--decompressed") => limits.max_decompressed_bytes = number(arguments.next()),
            Some("--ms") => limits.max_milliseconds = number(arguments.next()),
            Some("--out") => output = Some(arguments.next().unwrap_or_else(|| usage())),
            Some(option) if option.starts_with("--") => usage(),
            _ if input.is_none() => input = Some(argument),
            _ => usage(),
        }
    }
    let data = std::fs::read(input.unwrap_or_else(|| usage())).unwrap_or_else(|error| {
        eprintln!("cannot read the file: {}", error.kind());
        exit(66)
    });

    let start = Instant::now();
    let result = convert(&data, &limits);
    let time = start.elapsed().as_secs_f64() * 1000.0;
    let peak = format!(
        "\"ms\": {time:.1}, \"heap_bytes\": {}, \"abandoned_bytes\": {}, \"peak_bytes\": {}",
        last_heap().peak_bytes,
        abandoned_bytes(),
        peak_bytes(),
    );
    match result {
        Ok(c) => {
            println!(
                "{{\"status\": 0, \"entities\": {}, \"skipped_records\": {}, \"dropped_objects\": {}, \
                 \"dxf_bytes\": {}, \"read_ms\": {:.1}, \"write_ms\": {:.1}, {peak}}}",
                c.entities,
                c.skipped_records,
                c.dropped_objects,
                c.dxf.len(),
                c.read_time.as_secs_f64() * 1000.0,
                c.write_time.as_secs_f64() * 1000.0,
            );
            if let Some(path) = output {
                if let Err(error) = std::fs::write(path, &c.dxf) {
                    eprintln!("cannot write the file: {}", error.kind());
                    exit(73)
                }
            }
        }
        Err(failure) => {
            println!("{{\"status\": {}, {peak}}}", failure as i32);
            exit(1)
        }
    }
}

fn number<T: FromStr>(argument: Option<OsString>) -> T {
    argument
        .and_then(|text| text.to_str()?.parse().ok())
        .unwrap_or_else(|| usage())
}

fn usage() -> ! {
    eprintln!(
        "usage: dwgprobe <file.dwg> [--failsafe] [--one-thread] [--memory bytes] [--decompressed bytes] [--ms time] [--out file.dxf]"
    );
    exit(64)
}

fn peak_bytes() -> i64 {
    // SAFETY: the structure is plain numbers, and the call fills it.
    unsafe {
        let mut usage: libc::rusage = std::mem::zeroed();
        libc::getrusage(libc::RUSAGE_SELF, &mut usage);
        usage.ru_maxrss
    }
}
