use crate::heap::{abandoned_bytes, Heap};
use crate::sink::LimitedSink;
use crate::{guarded, DwgLimits, Failure};
use acadrust::entities::EntityType;
use acadrust::error::DxfError;
use acadrust::io::dwg::DwgVersion;
use acadrust::io::read::{ReadDiagnostic, ReadOutcome, ReadStats};
use acadrust::objects::{associative_canonical_name, ObjectType};
use acadrust::{CadDocument, DwgReadOptions, DwgReader, DxfWriter};
use std::cell::{Cell, UnsafeCell};
use std::io::Cursor;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub struct Converted {
    pub dxf: Vec<u8>,
    pub entities: u64,
    pub skipped_records: u64,
    pub dropped_objects: u64,
    pub read_time: Duration,
    pub write_time: Duration,
}

/// Of each thread. Only what is used of it takes memory. The threads that call the bridge may have
/// 512 KB, and an overflow of the stack ends the process.
const STACK_BYTES: usize = 16 * 1024 * 1024;

/// A conversion does not start with less memory than this for itself, and one that is abandoned counts as
/// this much or more. What is left after others were
/// abandoned may be too little for anything, and each more would leave its threads behind for nothing.
const LEAST_MEMORY: u64 = 8_000_000;

/// Threads of a conversion at most. Each takes about 70 KB before the conversion starts and counts, which has
/// to be little next to `LEAST_MEMORY`.
const MOST_THREADS: usize = 8;

/// What a conversion took from the heap, without the DXF text. For measurements and tests.
#[derive(Debug, Clone, Copy, Default)]
pub struct HeapUse {
    /// Never less than what it held.
    pub peak_bytes: u64,
    /// When it was over, with up to 128 KB for each thread. 0 if it was abandoned.
    pub left_bytes: u64,
}

thread_local! {
    static LAST_HEAP: Cell<HeapUse> = const { Cell::new(HeapUse { peak_bytes: 0, left_bytes: 0 }) };
}

/// Of the last conversion that this thread asked for.
pub fn last_heap() -> HeapUse {
    LAST_HEAP.get()
}

/// Where the conversion leaves its result. Only it writes, before `Heap::finish`, and only the caller reads,
/// after that.
struct Slot(UnsafeCell<Option<(Result<Converted, Failure>, u64)>>);

// SAFETY: see above.
unsafe impl Sync for Slot {}

/// What `dwg_to_dxf` does, on threads of its own.
///
/// They may be left behind at any moment: when the allocator stops one, or when the time is over. So they
/// share nothing with the caller but `Heap` and `Slot`, which have no locks, and they have their own copy
/// of the file.
pub(crate) fn convert(data: &[u8], limits: &DwgLimits) -> Result<Converted, Failure> {
    let start = Instant::now();
    LAST_HEAP.set(HeapUse::default());
    check_version(data)?;
    let memory = limits.max_memory_bytes.saturating_sub(abandoned_bytes());
    if memory < LEAST_MEMORY.saturating_add(data.len() as u64) {
        return Err(Failure::TooLarge);
    }
    let mut copy = Vec::new();
    copy.try_reserve_exact(data.len())
        .map_err(|_| Failure::TooLarge)?;
    copy.extend_from_slice(data);

    // The only thing that all pools share and that is made when first needed. A thread that stops while
    // making it would block every later conversion.
    crossbeam_epoch::default_collector();

    let heap = Heap::new(memory, copy.capacity() as u64);
    let counted = Arc::clone(&heap);
    let threads = rayon::ThreadPoolBuilder::new()
        // Without a number rayon takes any from RAYON_NUM_THREADS, hundreds too.
        .num_threads(thread_count(std::env::var("RAYON_NUM_THREADS").ok().as_deref()))
        .stack_size(STACK_BYTES)
        .start_handler(move |_| Arc::clone(&counted).enter())
        .exit_handler(|_| Heap::leave())
        .build()
        .map_err(|_| Failure::TooLarge)?;
    let slot = Arc::new(Slot(UnsafeCell::new(None)));
    threads.spawn({
        let (heap, slot, limits) = (Arc::clone(&heap), Arc::clone(&slot), *limits);
        move || {
            heap.wait_until_open();
            let result = guarded(|| read_and_write(copy, &limits, &heap));
            // SAFETY: the caller does not look before `finish`.
            unsafe { *slot.0.get() = Some((result, heap.taken_bytes())) };
            heap.finish();
        }
    });
    // From here on the caller takes no lock that a thread of the pool may hold, until the end is known.
    heap.open();

    let time = Duration::from_millis(limits.max_milliseconds.into());
    let has_finished = wait(&heap, (!time.is_zero()).then(|| start + time));
    let peak_bytes = heap.peak_bytes();
    if !has_finished {
        heap.write_off(LEAST_MEMORY);
        // To end the threads it would take their locks.
        std::mem::forget(threads);
        LAST_HEAP.set(HeapUse {
            peak_bytes,
            left_bytes: 0,
        });
        return Err(Failure::TooLarge);
    }
    // SAFETY: the conversion has finished and does not touch it any more.
    let (result, left_bytes) = unsafe { (*slot.0.get()).take() }.ok_or(Failure::Damaged)?;
    LAST_HEAP.set(HeapUse {
        peak_bytes,
        left_bytes,
    });
    result
}

/// One for each core, or fewer if `wanted` says so.
fn thread_count(wanted: Option<&str>) -> usize {
    let cores = std::thread::available_parallelism().map_or(1, |count| count.get());
    let most = cores.min(MOST_THREADS);
    match wanted.and_then(|text| text.parse().ok()) {
        None | Some(0) => most,
        Some(count) => most.min(count),
    }
}

/// False if the conversion was abandoned, by its allocator or because the time is over.
fn wait(heap: &Heap, end: Option<Instant>) -> bool {
    loop {
        if heap.is_finished() {
            return true;
        }
        if heap.is_abandoned() {
            return false;
        }
        // May also return for no reason.
        match end.map(|end| end.saturating_duration_since(Instant::now())) {
            None => std::thread::park(),
            Some(Duration::ZERO) => return !heap.abandon(),
            Some(left) => std::thread::park_timeout(left),
        }
    }
}

pub(crate) fn check_version(data: &[u8]) -> Result<(), Failure> {
    // "AC" and a number, or "AD" and a number in some old files. Nothing has only that.
    let is_drawing = data.len() > 6
        && (data.starts_with(b"AC") || data.starts_with(b"AD"))
        && data[2].is_ascii_digit();
    if !is_drawing {
        return Err(Failure::WrongFormat);
    }
    let version = std::str::from_utf8(&data[..6]).unwrap_or_default();
    if is_before_r13(data) || DwgVersion::from_version_string(version).is_some() {
        Ok(())
    } else {
        Err(Failure::UnsupportedVersion)
    }
}

/// The library reads these with another reader, which has no limits.
pub(crate) fn is_before_r13(data: &[u8]) -> bool {
    [b"AC1009", b"AD1009", b"AC1006"]
        .iter()
        .any(|version| data.starts_with(*version))
}

fn read_and_write(
    data: Vec<u8>,
    limits: &DwgLimits,
    heap: &Arc<Heap>,
) -> Result<Converted, Failure> {
    #[cfg(test)]
    assert!(!data.ends_with(tests::PANIC), "text of the drawing");

    let size = |bytes: u64| usize::try_from(bytes).unwrap_or(usize::MAX);
    if is_before_r13(&data) && data.len() > size(limits.max_decompressed_bytes) {
        return Err(Failure::TooLarge);
    }
    let mut options = DwgReadOptions::default()
        .with_max_decompressed_bytes(size(limits.max_decompressed_bytes))
        .with_max_section_bytes(size(limits.max_section_bytes))
        .with_mesh_limits(
            size(limits.max_mesh_faces),
            size(limits.max_mesh_face_indices),
        )
        // Only a DWG written back from the document needs it.
        .without_roundtrip_data();
    options.failsafe = limits.failsafe;

    let start = Instant::now();
    let mut reader = DwgReader::from_stream_with_options(Cursor::new(data), options);
    let is_over = Arc::new(AtomicBool::new(false));
    reader.set_progress_callback(stop_over(heap, &is_over));
    let mut outcome = reader.read_with_stats();
    if let Ok(outcome) = &mut outcome {
        if !says_imperial(&mut reader, outcome) {
            outcome.document.header.measurement = METRIC;
        }
    }
    drop(reader);
    if is_over.load(Relaxed) || heap.is_over() {
        return Err(Failure::TooLarge);
    }
    let outcome = outcome.map_err(|error| failure(&error, limits))?;
    let mut skipped = skipped_records(&outcome.stats, limits)?;
    let read_time = start.elapsed();

    let start = Instant::now();
    let mut document = outcome.document;
    let dropped = make_writable(&mut document);
    skipped += entities_in_no_block(&document);
    let sink = || LimitedSink::new(size(limits.max_output_bytes), heap);
    let dxf = match write(&document, sink()) {
        Err(WriteError::Refused) => {
            skipped += remove_unknown_entities(&mut document);
            write(&document, sink())
        }
        result => result,
    };
    let dxf = dxf.map_err(|error| match error {
        WriteError::TooLarge => Failure::TooLarge,
        WriteError::Refused => Failure::Damaged,
    })?;
    let write_time = start.elapsed();
    let entities = entities_in_blocks(&document);

    Ok(Converted {
        dxf,
        entities,
        skipped_records: skipped,
        dropped_objects: dropped,
        read_time,
        write_time,
    })
}

/// The library calls this between the steps of reading and between groups of records. It has no way to
/// say "stop", so a panic does it: on the thread that reads, while the others have no work. The library
/// catches it and returns an error, for which `is_over` is the reason.
fn stop_over(heap: &Arc<Heap>, is_over: &Arc<AtomicBool>) -> Arc<dyn Fn(u16) + Send + Sync> {
    let (heap, is_over) = (Arc::clone(heap), Arc::clone(is_over));
    Arc::new(move |_| {
        if heap.is_over() {
            is_over.store(true, Relaxed);
            std::panic::resume_unwind(Box::new("too much memory"));
        }
    })
}

// MARK: - What was read

/// Of the variable MEASUREMENT.
const IMPERIAL: i16 = 0;
const METRIC: i16 = 1;

/// Whether the file itself has it. A drawing that does not say is metric, as in a DXF without the variable,
/// but the library takes it for an imperial one, and writes that. It is in a section that may be missing;
/// before R13 there is none.
fn says_imperial(reader: &mut DwgReader<Cursor<Vec<u8>>>, outcome: &ReadOutcome) -> bool {
    const TEMPLATE: &str = "AcDb:Template";
    let is_damaged = |diagnostic: &ReadDiagnostic| diagnostic.section.as_deref() == Some(TEMPLATE);
    if outcome.document.header.measurement != IMPERIAL
        // Lost pages are read as zeros.
        || outcome.stats.diagnostics.iter().any(is_damaged)
    {
        return false;
    }
    // The library does not tell whether it found the section.
    let Ok(header) = reader.read_file_header() else {
        return false;
    };
    // Since 2004 pages of zeros are not stored: a section without pages is an empty text and a zero.
    let section = header
        .section_descriptors
        .iter()
        .find(|section| section.name == TEMPLATE);
    if section.is_some_and(|s| s.compressed_size >= 4 && s.page_count == 0 && s.pages.is_empty()) {
        return true;
    }
    let width = 1 + usize::from(header.version.uses_unicode_text());
    reader
        .get_section_buffer(TEMPLATE, &header)
        .is_ok_and(|template| measurement(&template, width) == Some(IMPERIAL))
}

/// After a text, which starts with the number of its characters.
fn measurement(template: &[u8], character_width: usize) -> Option<i16> {
    let i16_at = |at: usize| Some(i16::from_le_bytes(template.get(at..at + 2)?.try_into().ok()?));
    let characters = usize::try_from(i16_at(0)?).ok()?;
    i16_at(2 + characters * character_width)
}

fn failure(error: &DxfError, limits: &DwgLimits) -> Failure {
    match error {
        DxfError::UnsupportedVersion(_) => Failure::UnsupportedVersion,
        DxfError::Decryption(_) => Failure::Encrypted,
        error => failure_from_message(&error.to_string(), limits).unwrap_or(Failure::Damaged),
    }
}

/// The library has no errors of its own for these, and passes them on in messages of others: about the
/// option for the limit, the range of sizes it accepts for a section, memory, and a missing key.
fn failure_from_message(message: &str, limits: &DwgLimits) -> Option<Failure> {
    let section = format!("accepted range 0..={} bytes", limits.max_section_bytes);
    if message.contains("no decryption key is available") {
        Some(Failure::Encrypted)
    } else if message.contains("max_decompressed_bytes")
        || message.contains(&section)
        || message.contains("failed to allocate")
    {
        Some(Failure::TooLarge)
    } else {
        None
    }
}

/// Lost records of the file, or why there is no drawing.
///
/// The library reports a success if it could not read whole sections, in the strict mode too, and then
/// its counts say nothing about them: they start from the records that are left in the object map.
fn skipped_records(stats: &ReadStats, limits: &DwgLimits) -> Result<u64, Failure> {
    let mut is_incomplete = !stats.record_stream_read;
    let mut reason = None;
    for diagnostic in &stats.diagnostics {
        let found = match diagnostic.code.as_str() {
            "decryption-failed" => Some(Failure::Encrypted),
            "mesh-face-budget" => Some(Failure::TooLarge),
            _ if is_loss(diagnostic) => {
                is_incomplete = true;
                failure_from_message(&diagnostic.message, limits)
            }
            _ => None,
        };
        reason = reason.or(found);
    }
    if let Some(reason) = reason {
        return Err(reason);
    }
    if is_incomplete && (!limits.failsafe || !stats.record_stream_read) {
        return Err(Failure::Damaged);
    }

    // With the records that are in none of the counts.
    let accounted =
        stats.decoded_source_records + stats.consumed_source_records + stats.ignored_source_records;
    let skipped = stats
        .source_records
        .saturating_sub(accounted)
        .max(stats.skipped_source_records);
    Ok(skipped.max(usize::from(is_incomplete)) as u64)
}

/// A part of the file that the drawing is made from is missing, or may be: the library leaves out what is
/// over a limit of its list. Not for single records, which are counted.
fn is_loss(diagnostic: &ReadDiagnostic) -> bool {
    match diagnostic.code.as_str() {
        "file-header-read-failed"
        | "legacy-read-failed"
        | "classes-extract-failed"
        | "classes-decode-failed"
        | "header-extract-failed"
        | "header-decode-failed"
        | "handles-extract-failed"
        | "handles-decode-failed"
        | "handles-damaged"
        | "objects-extract-failed"
        | "objects-init-failed"
        | "diagnostic-limit-reached" => true,
        "section-page-skipped" | "section-read-truncated" => matches!(
            diagnostic.section.as_deref(),
            Some("AcDb:Classes" | "AcDb:Header" | "AcDb:Handles" | "AcDb:AcDbObjects")
        ),
        _ => false,
    }
}

// MARK: - Writing

enum WriteError {
    TooLarge,
    /// The writer does not know how to write something in the document.
    Refused,
}

fn write(document: &CadDocument, mut sink: LimitedSink) -> Result<Vec<u8>, WriteError> {
    let written = DxfWriter::new(document).write_to_writer(&mut sink);
    if sink.is_full {
        return Err(WriteError::TooLarge);
    }
    written.map_err(|_| WriteError::Refused)?;
    Ok(sink.take())
}

/// The writer goes from block to block, so these are the entities in the DXF. The model space and the
/// sheets are blocks too.
fn entities_in_blocks(document: &CadDocument) -> u64 {
    document
        .block_records
        .iter()
        .flat_map(|block| &block.entity_handles)
        .filter(|handle| document.get_entity(**handle).is_some_and(is_drawn))
        .count() as u64
}

/// Those of a lost block. They do not get into the DXF.
fn entities_in_no_block(document: &CadDocument) -> u64 {
    let all = document
        .entities()
        .filter(|entity| is_drawn(entity))
        .count() as u64;
    all.saturating_sub(entities_in_blocks(document))
}

fn is_drawn(entity: &EntityType) -> bool {
    !matches!(
        entity,
        EntityType::Block(_) | EntityType::BlockEnd(_) | EntityType::Seqend(_)
    )
}

/// Removes the objects that the writer refuses, and returns how many there were.
fn make_writable(document: &mut CadDocument) -> u64 {
    let before = document.objects.len();
    document.objects.retain(|_, object| {
        // The writer copies the fields of tables with all fields in them. It stops after 32 levels, but
        // in a circle with two ways that is billions of copies. Nothing of a field is drawn.
        if let ObjectType::Field(field) = object {
            field.child_fields = Vec::new();
        }
        !matches!(
            object,
            ObjectType::Unknown { type_name, raw_dxf_codes: None, .. }
                if associative_canonical_name(type_name) == "ASSOC2DCONSTRAINTGROUP"
        )
    });
    (before - document.objects.len()) as u64
}

/// The writer passes on entities of other programs, but refuses the whole drawing if it cannot make sense
/// of the record of one. Returns how many were removed.
fn remove_unknown_entities(document: &mut CadDocument) -> u64 {
    let handles: Vec<_> = document
        .entities()
        .filter(|entity| matches!(entity, EntityType::Unknown(e) if e.raw_dxf_codes.is_none()))
        .map(|entity| entity.common().handle)
        .collect();
    document.remove_entities(handles).len() as u64
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use acadrust::entities::table::{CellContent, Table, TableCell, TableRow};
    use acadrust::entities::{Line, UnknownEntity};
    use acadrust::io::read::ReadStage;
    use acadrust::objects::Field;
    use acadrust::types::Handle;

    /// At the end of a file, makes the conversion panic.
    pub const PANIC: &[u8] = b"panic here";

    pub const LIMITS: DwgLimits = DwgLimits {
        max_output_bytes: 1 << 20,
        max_decompressed_bytes: 1 << 20,
        max_section_bytes: 1 << 20,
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

    fn write_all(document: &CadDocument) -> Result<Vec<u8>, WriteError> {
        write(document, LimitedSink::new(1 << 20, &Heap::new(u64::MAX, 0)))
    }

    fn stats(code: &str, section: Option<&str>, message: &str) -> ReadStats {
        let mut diagnostic = ReadDiagnostic::new(code, ReadStage::Section, message);
        diagnostic.section = section.map(str::to_owned);
        ReadStats {
            record_stream_read: true,
            source_records: 10,
            decoded_source_records: 7,
            consumed_source_records: 2,
            ignored_source_records: 1,
            diagnostics: vec![diagnostic],
            ..ReadStats::default()
        }
    }

    #[test]
    fn the_environment_cannot_raise_the_number_of_threads() {
        let most = thread_count(None);
        assert!((1..=MOST_THREADS).contains(&most));
        for wanted in ["500", "0", "-1", "text", ""] {
            assert_eq!(thread_count(Some(wanted)), most, "{wanted}");
        }
        assert_eq!(thread_count(Some("1")), 1);
    }

    #[test]
    fn lost_sections_are_damage_or_at_least_one_record() {
        for code in [
            "handles-damaged",
            "classes-extract-failed",
            "classes-decode-failed",
            "header-extract-failed",
            "header-decode-failed",
            "diagnostic-limit-reached",
        ] {
            let stats = stats(code, None, "text");
            assert_eq!(skipped_records(&stats, &LIMITS), Err(Failure::Damaged));
            assert_eq!(skipped_records(&stats, &FAILSAFE), Ok(1));
        }
        let pages = |section| stats("section-page-skipped", Some(section), "text");
        assert_eq!(skipped_records(&pages("AcDb:Handles"), &FAILSAFE), Ok(1));
        assert_eq!(
            skipped_records(&pages("AcDb:SummaryInfo"), &FAILSAFE),
            Ok(0)
        );
    }

    #[test]
    fn records_in_no_count_are_skipped() {
        let mut stats = stats("space-block-renamed", None, "text");
        assert_eq!(skipped_records(&stats, &LIMITS), Ok(0));
        stats.source_records = 15;
        assert_eq!(skipped_records(&stats, &LIMITS), Ok(5));
        stats.skipped_source_records = 6;
        assert_eq!(skipped_records(&stats, &LIMITS), Ok(6));
    }

    #[test]
    fn the_measurement_is_after_a_text() {
        assert_eq!(measurement(&[0, 0, 1, 0], 1), Some(METRIC));
        assert_eq!(measurement(&[2, 0, 9, 9, 0, 0], 1), Some(IMPERIAL));
        assert_eq!(measurement(&[1, 0, 9, 9, 0, 0], 2), Some(IMPERIAL));
        for template in [&[][..], &[0], &[0, 0, 0], &[2, 0, 0, 0], &[0xFF; 9]] {
            assert_eq!(measurement(template, 1), None);
        }
    }

    #[test]
    fn no_records_at_all_are_damage() {
        let mut stats = stats("space-block-renamed", None, "text");
        stats.record_stream_read = false;
        assert_eq!(skipped_records(&stats, &FAILSAFE), Err(Failure::Damaged));
    }

    #[test]
    fn a_limit_or_a_missing_key_wins_over_damage() {
        let cases = [
            (
                "classes-extract-failed",
                "raise max_decompressed_bytes",
                Failure::TooLarge,
            ),
            (
                "handles-extract-failed",
                "9 is outside the accepted range 0..=1048576 bytes",
                Failure::TooLarge,
            ),
            (
                "objects-extract-failed",
                "failed to allocate 9 bytes",
                Failure::TooLarge,
            ),
            ("mesh-face-budget", "text", Failure::TooLarge),
            ("decryption-failed", "text", Failure::Encrypted),
            (
                "handles-extract-failed",
                "no decryption key is available",
                Failure::Encrypted,
            ),
        ];
        for (code, message, failure) in cases {
            let stats = stats(code, None, message);
            assert_eq!(skipped_records(&stats, &LIMITS), Err(failure), "{code}");
            assert_eq!(skipped_records(&stats, &FAILSAFE), Err(failure), "{code}");
        }
    }

    #[test]
    fn errors_have_their_failures() {
        let of = |error| failure(&error, &LIMITS);
        assert_eq!(of(DxfError::Decryption("text".into())), Failure::Encrypted);
        assert_eq!(
            of(DxfError::Custom("failed to allocate 9 bytes for x".into())),
            Failure::TooLarge
        );
        assert_eq!(
            of(DxfError::UnsupportedVersion("text".into())),
            Failure::UnsupportedVersion
        );
        assert_eq!(of(DxfError::Parse("text".into())), Failure::Damaged);
    }

    #[test]
    fn entities_of_a_lost_block_are_counted() {
        let mut document = CadDocument::new();
        for _ in 0..3 {
            let line = Line::from_coords(0.0, 0.0, 0.0, 1.0, 1.0, 0.0);
            document.add_entity(EntityType::Line(line)).unwrap();
        }
        assert_eq!(entities_in_blocks(&document), 3);
        assert_eq!(entities_in_no_block(&document), 0);
        for block in document.block_records.iter_mut() {
            block.entity_handles.truncate(1);
        }
        assert_eq!(entities_in_blocks(&document), 1);
        assert_eq!(entities_in_no_block(&document), 2);
    }

    fn constraint_group(name: &str, handle: u64) -> (Handle, ObjectType) {
        let handle = Handle::new(handle);
        let object = ObjectType::Unknown {
            type_name: name.to_owned(),
            handle,
            owner: Handle::NULL,
            raw_dxf_codes: None,
            raw_dwg_data: Some(vec![0; 8]),
            raw_dwg_handle_bits: 0,
            raw_dwg_version: None,
        };
        (handle, object)
    }

    #[test]
    fn objects_that_cannot_be_written_are_removed() {
        let mut document = CadDocument::new();
        let line = Line::from_coords(0.0, 0.0, 0.0, 1.0, 1.0, 0.0);
        document.add_entity(EntityType::Line(line)).unwrap();
        document.objects.extend([
            constraint_group("ASSOC2DCONSTRAINTGROUP", 0xF000),
            constraint_group("AcDbAssoc2dConstraintGroup", 0xF001),
        ]);
        assert!(matches!(write_all(&document), Err(WriteError::Refused)));
        assert_eq!(make_writable(&mut document), 2);
        assert!(write_all(&document).is_ok());
    }

    #[test]
    fn unknown_entities_that_cannot_be_written_are_removed() {
        let mut document = CadDocument::new();
        let line = Line::from_coords(0.0, 0.0, 0.0, 1.0, 1.0, 0.0);
        document.add_entity(EntityType::Line(line)).unwrap();
        let unknown = UnknownEntity::new("SOMETHING");
        document.add_entity(EntityType::Unknown(unknown)).unwrap();
        assert!(matches!(write_all(&document), Err(WriteError::Refused)));
        assert_eq!(remove_unknown_entities(&mut document), 1);
        assert!(write_all(&document).is_ok());
    }

    /// Without the care in `make_writable` it does not end.
    #[test]
    fn fields_in_a_circle_are_written_once() {
        let mut document = CadDocument::new();
        let field = Handle::new(0xF000);
        let object = Field {
            handle: field,
            child_fields: vec![field; 4],
            ..Field::default()
        };
        document
            .objects
            .insert(field, ObjectType::Field(Box::new(object)));
        let mut content = CellContent::default();
        content.field_handle = Some(field);
        let mut cell = TableCell::default();
        cell.contents = vec![content];
        let mut row = TableRow::default();
        row.cells = vec![cell];
        let mut table = Table::default();
        table.rows = vec![row];
        document
            .add_entity(EntityType::Table(Box::new(table)))
            .unwrap();
        make_writable(&mut document);
        assert!(write_all(&document).is_ok());
    }
}
