//! Turns the bytes of a DWG file into the text of a DXF file, for `include/dwgbridge.h`.
//!
//! Nothing from a drawing may get into a log: no messages of the library are passed on, and the hook
//! that prints panics is off.

mod convert;
mod heap;
mod preview;
mod sink;

pub use convert::{last_heap, Converted, HeapUse};
pub use heap::abandoned_bytes;

use std::mem::ManuallyDrop;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::Once;

/// Why there is no drawing. The numbers are those of the header.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum Failure {
    WrongFormat = 1,
    UnsupportedVersion = 2,
    Encrypted = 3,
    Damaged = 4,
    TooLarge = 5,
}

const OK: i32 = 0;

#[derive(Debug, Clone, Copy)]
#[repr(C)]
pub struct DwgLimits {
    pub max_output_bytes: u64,
    pub max_decompressed_bytes: u64,
    pub max_section_bytes: u64,
    pub max_mesh_faces: u64,
    pub max_mesh_face_indices: u64,
    pub max_memory_bytes: u64,
    pub max_milliseconds: u32,
    pub failsafe: bool,
}

#[repr(C)]
pub struct DwgOutput {
    pub data: *mut u8,
    pub len: usize,
    pub capacity: usize,
    pub entities: u64,
    pub skipped_records: u64,
    pub dropped_objects: u64,
}

impl DwgOutput {
    pub const EMPTY: Self = Self {
        data: std::ptr::null_mut(),
        len: 0,
        capacity: 0,
        entities: 0,
        skipped_records: 0,
        dropped_objects: 0,
    };

    fn new(bytes: Vec<u8>) -> Self {
        let mut bytes = ManuallyDrop::new(bytes);
        Self {
            data: bytes.as_mut_ptr(),
            len: bytes.len(),
            capacity: bytes.capacity(),
            ..Self::EMPTY
        }
    }
}

/// What `dwg_to_dxf` does. A panic comes back as `Damaged`.
pub fn convert(data: &[u8], limits: &DwgLimits) -> Result<Converted, Failure> {
    guarded(|| convert::convert(data, limits))
}

/// What `dwg_preview` does. A panic comes back as `Damaged`.
pub fn preview(data: &[u8]) -> Result<Vec<u8>, Failure> {
    guarded(|| preview::preview(data))
}

/// Everything that C calls runs in here: a panic must not get out, nor its message.
fn guarded<T>(body: impl FnOnce() -> Result<T, Failure>) -> Result<T, Failure> {
    static SILENCE: Once = Once::new();
    catch_unwind(AssertUnwindSafe(|| {
        SILENCE.call_once(|| std::panic::set_hook(Box::new(|_| {})));
        body()
    }))
    .unwrap_or(Err(Failure::Damaged))
}

/// # Safety
/// `out` is null or can be written to.
unsafe fn fill(out: *mut DwgOutput, body: impl FnOnce() -> Result<DwgOutput, Failure>) -> i32 {
    if out.is_null() {
        return Failure::Damaged as i32;
    }
    out.write(DwgOutput::EMPTY);
    match guarded(body) {
        Ok(output) => {
            out.write(output);
            OK
        }
        Err(failure) => failure as i32,
    }
}

/// # Safety
/// `data` is null or has `len` readable bytes.
unsafe fn bytes<'a>(data: *const u8, len: usize) -> Result<&'a [u8], Failure> {
    match (data.is_null(), len) {
        (_, 0) => Ok(&[]),
        (true, _) => Err(Failure::Damaged),
        _ => Ok(std::slice::from_raw_parts(data, len)),
    }
}

/// # Safety
/// `data` has `len` readable bytes, `limits` and `out` point to their structures; each may be null.
#[no_mangle]
pub unsafe extern "C" fn dwg_to_dxf(
    data: *const u8,
    len: usize,
    limits: *const DwgLimits,
    out: *mut DwgOutput,
) -> i32 {
    fill(out, || {
        let limits = limits.as_ref().ok_or(Failure::Damaged)?;
        let converted = convert::convert(bytes(data, len)?, limits)?;
        Ok(DwgOutput {
            entities: converted.entities,
            skipped_records: converted.skipped_records,
            dropped_objects: converted.dropped_objects,
            ..DwgOutput::new(converted.dxf)
        })
    })
}

/// # Safety
/// `data` has `len` readable bytes, `out` points to its structure; each may be null.
#[no_mangle]
pub unsafe extern "C" fn dwg_preview(data: *const u8, len: usize, out: *mut DwgOutput) -> i32 {
    fill(out, || {
        preview::preview(bytes(data, len)?).map(DwgOutput::new)
    })
}

#[no_mangle]
pub extern "C" fn dwg_abandoned_bytes() -> u64 {
    abandoned_bytes()
}

/// # Safety
/// `out` is null, empty, or was filled by one of the functions above.
#[no_mangle]
pub unsafe extern "C" fn dwg_output_free(out: *mut DwgOutput) {
    let _ = guarded(|| {
        if !out.is_null() {
            let output = out.replace(DwgOutput::EMPTY);
            if !output.data.is_null() {
                drop(Vec::from_raw_parts(
                    output.data,
                    output.len,
                    output.capacity,
                ));
            }
        }
        Ok(())
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_panic_does_not_get_out() {
        let mut data = b"AC1027".to_vec();
        data.extend_from_slice(convert::tests::PANIC);
        let mut output = DwgOutput::EMPTY;
        // SAFETY: all of it is here.
        let status = unsafe {
            dwg_to_dxf(
                data.as_ptr(),
                data.len(),
                &convert::tests::LIMITS,
                &mut output,
            )
        };
        assert_eq!(status, Failure::Damaged as i32);
        assert!(output.data.is_null());
    }
}
