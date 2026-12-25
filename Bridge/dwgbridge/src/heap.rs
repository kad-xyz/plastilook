//! Keeps the memory of a conversion under a limit, whatever the library does.
//!
//! Each conversion has threads of its own, and everything it allocates is allocated and freed on them.
//! So the threads carry the count, and conversions at the same time do not see each other.
//!
//! There are two levels. Over the soft one the conversion ends by itself where it can. An allocation that
//! would go over the hard one is never made: its thread stops forever, and the conversion is abandoned with
//! all it holds. An error or a panic from the allocator would end the process or break the library.
//!
//! So no thread may stop while it has something that others need: here is no lock, and the thread stops
//! before it calls the allocator of the system, which has some.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::ptr::null;
use std::sync::atomic::{
    AtomicBool, AtomicI64, AtomicU32, AtomicU64, Ordering::Relaxed, Ordering::SeqCst,
};
use std::sync::Arc;
use std::thread::Thread;

pub struct Heap {
    soft_limit: i64,
    hard_limit: i64,
    state: AtomicU32,
    /// Taken by the threads. Never less than what they hold.
    taken: AtomicI64,
    peak: AtomicI64,
    /// The DXF text, for which there is another limit.
    output: AtomicI64,
    /// Whether the caller has let the conversion begin.
    is_open: AtomicBool,
    /// Waits for the end of the conversion.
    caller: Thread,
}

const RUNNING: u32 = 0;
const FINISHED: u32 = 1;
const ABANDONED: u32 = 2;

/// A thread takes this much more than it needs, not to come back for each allocation.
const PART: i64 = 64 * 1024;

/// More than any limit, and far from an overflow.
const FAR: i64 = i64::MAX / 4;

/// Of all abandoned conversions. They hold it until the process ends.
static ABANDONED_BYTES: AtomicU64 = AtomicU64::new(0);

pub fn abandoned_bytes() -> u64 {
    ABANDONED_BYTES.load(SeqCst)
}

thread_local! {
    // Without destructors: the allocator may be called at any moment of the life of a thread.
    static HEAP: Cell<*const Heap> = const { Cell::new(null()) };
    /// Taken by this thread and not used yet.
    static SPARE: Cell<i64> = const { Cell::new(0) };
}

impl Heap {
    /// For a conversion that this thread will wait for, and that has `used` bytes to begin with.
    pub fn new(limit: u64, used: u64) -> Arc<Self> {
        let hard_limit = i64::try_from(limit).unwrap_or(FAR).min(FAR);
        let used = used as i64;
        Arc::new(Self {
            soft_limit: hard_limit / 5 * 4,
            hard_limit,
            state: AtomicU32::new(RUNNING),
            taken: AtomicI64::new(used),
            peak: AtomicI64::new(used),
            output: AtomicI64::new(0),
            is_open: AtomicBool::new(false),
            caller: std::thread::current(),
        })
    }

    /// Counts for this thread from here on. A thread that ends must call `leave`.
    pub fn enter(self: Arc<Self>) {
        HEAP.set(Arc::into_raw(self));
    }

    pub fn leave() {
        let heap = HEAP.replace(null());
        if !heap.is_null() {
            // SAFETY: from `enter`, and nothing else gives it back.
            let heap = unsafe { Arc::from_raw(heap) };
            heap.taken.fetch_sub(SPARE.replace(0), Relaxed);
        }
    }

    /// Time to end the conversion in good order.
    pub fn is_over(&self) -> bool {
        self.taken.load(Relaxed) > self.soft_limit
    }

    pub fn peak_bytes(&self) -> u64 {
        self.peak.load(Relaxed) as u64
    }

    /// Without what is spare on this thread. That of the others is in it.
    pub fn taken_bytes(&self) -> u64 {
        (self.taken.load(Relaxed) - SPARE.get()).max(0) as u64
    }

    // MARK: The beginning

    /// Called by the caller when it needs nothing more from the pool.
    pub fn open(&self) {
        self.is_open.store(true, SeqCst);
    }

    /// Called by the conversion before anything else.
    ///
    /// To hand over the job, the caller takes the mutex of each sleeping worker. A worker that falls asleep
    /// for the first time allocates its condition variable while it holds that mutex. If the conversion
    /// could already be abandoned then, the worker would stop there, and the caller would wait for the mutex
    /// forever, before it looks at the time. So nothing can be abandoned until the caller is out of the pool.
    pub fn wait_until_open(&self) {
        while !self.is_open.load(SeqCst) {
            // Does not allocate.
            std::thread::yield_now();
        }
    }

    // MARK: The end

    /// Called by the conversion, with its result where the caller will look for it. The caller is there
    /// if this returns.
    pub fn finish(&self) {
        if self.end(FINISHED) {
            self.caller.unpark();
        } else {
            stop_forever();
        }
    }

    /// Called by the caller when it does not want to wait. False if the conversion has finished.
    pub fn abandon(&self) -> bool {
        self.end(ABANDONED) || self.is_abandoned()
    }

    pub fn is_finished(&self) -> bool {
        self.state.load(SeqCst) == FINISHED
    }

    pub fn is_abandoned(&self) -> bool {
        self.state.load(SeqCst) == ABANDONED
    }

    fn end(&self, state: u32) -> bool {
        self.state
            .compare_exchange(RUNNING, state, SeqCst, SeqCst)
            .is_ok()
    }

    /// Called by the caller, once, for an abandoned conversion. Nothing can be taken after this.
    ///
    /// It counts as `least` bytes or more: the threads stay too, and there must be an end to them.
    pub fn write_off(&self, least: u64) {
        let left = self.taken.swap(FAR * 2, SeqCst) + self.output.load(SeqCst);
        ABANDONED_BYTES.fetch_add(least.max(left.max(0) as u64), SeqCst);
    }

    // MARK: Memory

    /// `resize` changes the size of the DXF text, which is not counted with the rest.
    pub fn resize_output<T>(&self, from: usize, to: usize, resize: impl FnOnce() -> T) -> T {
        // Both may be there for a moment.
        self.output.store((from + to) as i64, SeqCst);
        // After the line above: either `write_off` sees that, or this sees that it is too late.
        if self.is_abandoned() {
            stop_forever();
        }
        let heap = HEAP.replace(null());
        let result = resize();
        HEAP.set(heap);
        self.output.store(to as i64, SeqCst);
        result
    }

    /// Returns when this thread has `need` bytes more, and leaves some to spare.
    #[cold]
    fn take(&self, need: i64) {
        for spare in [PART, 0] {
            let more = need.saturating_add(spare);
            let taken = self.taken.try_update(SeqCst, Relaxed, |taken| {
                Some(taken.saturating_add(more)).filter(|sum| *sum <= self.hard_limit)
            });
            if let Ok(taken) = taken {
                self.peak.fetch_max(taken + more, Relaxed);
                SPARE.set(spare);
                return;
            }
        }
        if self.end(ABANDONED) {
            // Only a signal, without memory or locks.
            self.caller.unpark();
        }
        if self.is_abandoned() {
            stop_forever();
        }
        // It has finished. This is the pool on its way out.
        self.taken.fetch_add(need, Relaxed);
        SPARE.set(0);
    }
}

/// Not `thread::park`, which may allocate.
fn stop_forever() -> ! {
    // For the handlers of signals.
    HEAP.set(null());
    loop {
        // SAFETY: only waits for a signal.
        unsafe { libc::pause() };
    }
}

#[inline]
fn before_allocation(size: usize) {
    let heap = HEAP.get();
    if heap.is_null() {
        return;
    }
    // SAFETY: `enter` keeps it until `leave`.
    let heap = unsafe { &*heap };
    if heap.state.load(Relaxed) == ABANDONED {
        stop_forever();
    }
    // A size is never more than `isize::MAX`.
    let spare = SPARE.get() - size as i64;
    if spare >= 0 {
        SPARE.set(spare);
    } else {
        heap.take(-spare);
    }
}

#[inline]
fn after_free(size: usize) {
    let heap = HEAP.get();
    if heap.is_null() {
        return;
    }
    let spare = SPARE.get() + size as i64;
    if spare <= 2 * PART {
        SPARE.set(spare);
    } else {
        SPARE.set(PART);
        // SAFETY: `enter` keeps it until `leave`.
        unsafe { &*heap }.taken.fetch_sub(spare - PART, Relaxed);
    }
}

struct Limited;

#[global_allocator]
static ALLOCATOR: Limited = Limited;

// SAFETY: all of it is done by the allocator of the system.
unsafe impl GlobalAlloc for Limited {
    #[inline]
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        before_allocation(layout.size());
        let pointer = System.alloc(layout);
        if pointer.is_null() {
            after_free(layout.size());
        }
        pointer
    }

    #[inline]
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        before_allocation(layout.size());
        let pointer = System.alloc_zeroed(layout);
        if pointer.is_null() {
            after_free(layout.size());
        }
        pointer
    }

    #[inline]
    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        System.dealloc(pointer, layout);
        after_free(layout.size());
    }

    /// The old and the new memory may be there together for a moment.
    #[inline]
    unsafe fn realloc(&self, pointer: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        before_allocation(size);
        let moved = System.realloc(pointer, layout, size);
        after_free(if moved.is_null() { size } else { layout.size() });
        moved
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn the_conversion_waits_for_the_caller() {
        let heap = Heap::new(1 << 20, 0);
        let conversion = {
            let heap = Arc::clone(&heap);
            std::thread::spawn(move || {
                heap.wait_until_open();
                heap.finish();
            })
        };
        std::thread::sleep(Duration::from_millis(50));
        assert!(!heap.is_finished());
        heap.open();
        conversion.join().unwrap();
        assert!(heap.is_finished());
    }
}
