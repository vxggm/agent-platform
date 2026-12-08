use std::collections::VecDeque;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};

use crate::AppLogger::{AppLogger, VERBOSE_LEVEL_6};

pub struct StreamLogger;

impl StreamLogger {
    /// Enables or disables stream diagnostics.
    pub fn set_enabled(enabled: bool) {
        ENABLED.store(enabled, Ordering::Relaxed);
    }

    /// Writes internal stream scheduling and state diagnostics at V5.
    pub fn d(component: &str, message: &str) {
        if ENABLED.load(Ordering::Relaxed) {
            AppLogger::trace("StreamFramework", &format!("[{component}] {message}"));
        }
    }

    /// Writes per-item stream details at V6 through the legacy info entry point.
    pub fn i(component: &str, message: &str) {
        if ENABLED.load(Ordering::Relaxed) {
            AppLogger::v_with_level(
                "StreamFramework",
                &format!("[{component}] {message}"),
                VERBOSE_LEVEL_6,
            );
        }
    }

    /// Writes per-item stream details at V6.
    pub fn v(component: &str, message: &str) {
        if ENABLED.load(Ordering::Relaxed) {
            AppLogger::v_with_level(
                "StreamFramework",
                &format!("[{component}] {message}"),
                VERBOSE_LEVEL_6,
            );
        }
    }

    /// Writes a warning-level stream diagnostic.
    pub fn w(component: &str, message: &str) {
        if ENABLED.load(Ordering::Relaxed) {
            AppLogger::w("StreamFramework", &format!("[{component}] {message}"));
        }
    }

    /// Writes an error-level stream diagnostic.
    pub fn e(component: &str, message: &str) {
        if ENABLED.load(Ordering::Relaxed) {
            AppLogger::e("StreamFramework", &format!("[{component}] {message}"));
        }
    }
}

static ENABLED: AtomicBool = AtomicBool::new(true);

/// Future returned by an asynchronous stream collection.
pub type CollectFuture<'a> = Pin<Box<dyn Future<Output = ()> + 'a>>;

/// Future returned by a cold stream producer on its owning executor.
pub type ProducerFuture<'a> = Pin<Box<dyn Future<Output = ()> + 'a>>;

/// Pull-style asynchronous runtime stream.
///
/// A `Stream` represents a producer of ordered items. Cancellation is normally
/// owned by the producer, while dropping a collection future only stops that
/// collector.
pub trait Stream {
    type Item: Send;

    /// Returns whether this stream is currently buffering emitted items.
    fn is_locked(&self) -> bool {
        false
    }

    /// Returns the number of items held in this stream's local buffer.
    fn buffered_count(&self) -> usize {
        0
    }

    /// Starts local buffering for stream implementations that support it.
    fn lock(&mut self) {}

    /// Stops local buffering and allows later collection to emit normally.
    fn unlock(&mut self) {}

    /// Drops locally buffered items without affecting the upstream producer.
    fn clear_buffer(&mut self) {}

    /// Collects items from this stream until the producer finishes or closes.
    ///
    /// Asynchronously collects items until the producer finishes or closes.
    fn collect<'a>(&'a mut self, collector: &'a mut dyn FnMut(Self::Item)) -> CollectFuture<'a>;
}

impl<S> Stream for Box<S>
where
    S: ?Sized + Stream,
{
    type Item = S::Item;

    fn is_locked(&self) -> bool {
        (**self).is_locked()
    }

    fn buffered_count(&self) -> usize {
        (**self).buffered_count()
    }

    fn lock(&mut self) {
        (**self).lock();
    }

    fn unlock(&mut self) {
        (**self).unlock();
    }

    fn clear_buffer(&mut self) {
        (**self).clear_buffer();
    }

    fn collect<'a>(&'a mut self, collector: &'a mut dyn FnMut(Self::Item)) -> CollectFuture<'a> {
        (**self).collect(collector)
    }
}

/// Minimal emitter interface used by stream builders and adapters.
pub trait StreamCollector<T> {
    /// Emits one item into the downstream collector.
    fn emit(&mut self, value: T);
}

impl<T, F> StreamCollector<T> for F
where
    F: FnMut(T),
{
    fn emit(&mut self, value: T) {
        self(value);
    }
}

/// Finite stream backed by an in-memory queue.
pub struct VecStream<T> {
    values: VecDeque<T>,
    locked: bool,
    buffer: VecDeque<T>,
    closed: bool,
}

impl<T> VecStream<T> {
    /// Creates a finite stream that emits `values` in iteration order.
    pub fn new(values: impl IntoIterator<Item = T>) -> Self {
        Self {
            values: values.into_iter().collect(),
            locked: false,
            buffer: VecDeque::new(),
            closed: false,
        }
    }

    fn try_buffer(&mut self, value: T) -> Result<(), T> {
        if self.locked && !self.closed {
            self.buffer.push_back(value);
            Ok(())
        } else {
            Err(value)
        }
    }
}

impl<T> Stream for VecStream<T>
where
    T: Send,
{
    type Item = T;

    fn is_locked(&self) -> bool {
        self.locked
    }

    fn buffered_count(&self) -> usize {
        self.buffer.len()
    }

    fn lock(&mut self) {
        if !self.closed {
            self.locked = true;
        }
    }

    fn unlock(&mut self) {
        self.locked = false;
    }

    fn clear_buffer(&mut self) {
        self.buffer.clear();
    }

    fn collect<'a>(&'a mut self, collector: &'a mut dyn FnMut(Self::Item)) -> CollectFuture<'a> {
        Box::pin(async move {
            while let Some(value) = self.buffer.pop_front() {
                collector(value);
            }
            while let Some(value) = self.values.pop_front() {
                match self.try_buffer(value) {
                    Ok(()) => {}
                    Err(value) => collector(value),
                }
            }
            self.closed = true;
        })
    }
}

/// Cold stream implemented by an asynchronous producer callback.
pub struct FnStream<T> {
    block: Option<Box<dyn for<'a> FnMut(&'a mut dyn FnMut(T)) -> ProducerFuture<'a>>>,
    locked: bool,
    buffer: VecDeque<T>,
    closed: bool,
}

impl<T> FnStream<T> {
    /// Creates a cold stream whose producer runs during asynchronous collection.
    pub fn new(
        block: impl for<'a> FnMut(&'a mut dyn FnMut(T)) -> ProducerFuture<'a> + 'static,
    ) -> Self {
        Self {
            block: Some(Box::new(block)),
            locked: false,
            buffer: VecDeque::new(),
            closed: false,
        }
    }
}

impl<T> Stream for FnStream<T>
where
    T: Send + 'static,
{
    type Item = T;

    fn is_locked(&self) -> bool {
        self.locked
    }

    fn buffered_count(&self) -> usize {
        self.buffer.len()
    }

    fn lock(&mut self) {
        if !self.closed {
            self.locked = true;
        }
    }

    fn unlock(&mut self) {
        self.locked = false;
    }

    fn clear_buffer(&mut self) {
        self.buffer.clear();
    }

    fn collect<'a>(&'a mut self, collector: &'a mut dyn FnMut(Self::Item)) -> CollectFuture<'a> {
        Box::pin(async move {
            while let Some(value) = self.buffer.pop_front() {
                collector(value);
            }
            let locked = self.locked;
            let buffer = &mut self.buffer;
            let mut block = self
                .block
                .take()
                .expect("FnStream producer must only be collected once");
            let mut emit = |value| {
                if locked {
                    buffer.push_back(value);
                } else {
                    collector(value);
                }
            };
            block(&mut emit).await;
            self.closed = true;
        })
    }
}

