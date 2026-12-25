use crate::heap::Heap;
use std::io::{self, Write};

/// The writer writes a few bytes at a time. The heap is looked at once in this many.
const STEP: usize = 64 * 1024;

/// Keeps what is written up to a number of bytes, then fails. Also fails when it is time to end the
/// conversion.
pub struct LimitedSink<'a> {
    bytes: Vec<u8>,
    limit: usize,
    heap: &'a Heap,
    next_look: usize,
    /// Something did not fit, into a limit or into memory.
    pub is_full: bool,
}

impl<'a> LimitedSink<'a> {
    pub fn new(limit: usize, heap: &'a Heap) -> Self {
        Self {
            bytes: Vec::new(),
            limit,
            heap,
            next_look: 0,
            is_full: false,
        }
    }

    pub fn take(&mut self) -> Vec<u8> {
        std::mem::take(&mut self.bytes)
    }

    /// Makes room for more bytes, which fit into the limit. An error instead of the end of the process when
    /// there is no memory.
    fn has_memory(&mut self, more: usize) -> bool {
        let len = self.bytes.len();
        if len >= self.next_look {
            if self.heap.is_over() {
                return false;
            }
            self.next_look = len + STEP;
        }
        let capacity = self.bytes.capacity();
        if capacity - len >= more {
            return true;
        }
        let new = (2 * capacity).max(STEP).min(self.limit).max(len + more);
        let bytes = &mut self.bytes;
        self.heap
            .resize_output(capacity, new, || bytes.try_reserve_exact(new - len))
            .is_ok()
    }
}

impl Drop for LimitedSink<'_> {
    fn drop(&mut self) {
        let bytes = self.take();
        if bytes.capacity() > 0 {
            self.heap.resize_output(bytes.capacity(), 0, || drop(bytes));
        }
    }
}

impl Write for LimitedSink<'_> {
    fn write(&mut self, chunk: &[u8]) -> io::Result<usize> {
        if chunk.len() > self.limit - self.bytes.len() || !self.has_memory(chunk.len()) {
            self.is_full = true;
            return Err(io::ErrorKind::OutOfMemory.into());
        }
        self.bytes.extend_from_slice(chunk);
        Ok(chunk.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
