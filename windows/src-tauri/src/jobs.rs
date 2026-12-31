//! Limits how much work runs at once and lets a running Auto-Tag be stopped.

use std::future::Future;
use std::sync::{Arc, Mutex};

use tokio::sync::{watch, Semaphore};

/// Files read or written at the same time. More only makes the disk seek and memory grow, because
/// every running job holds a decoded cover.
pub const FILE_JOBS: usize = 6;

/// Runs blocking `work` on every item, at most `limit` at once. The results keep the order of the
/// items, and a panic becomes an error of its own item.
pub async fn run_bounded<T, R, F>(items: Vec<T>, limit: usize, work: F) -> Vec<Result<R, String>>
where
    T: Send + 'static,
    R: Send + 'static,
    F: Fn(T) -> R + Send + Sync + 'static,
{
    let slots = Arc::new(Semaphore::new(limit.max(1)));
    let work = Arc::new(work);
    let mut handles = Vec::with_capacity(items.len());
    for item in items {
        let slot = slots.clone().acquire_owned().await;
        let work = work.clone();
        handles.push(tokio::task::spawn_blocking(move || {
            let _slot = slot;
            work(item)
        }));
    }
    let mut results = Vec::with_capacity(handles.len());
    for handle in handles {
        results.push(handle.await.map_err(|_| "Internal error while processing this file".to_string()));
    }
    results
}

/// Tells one Auto-Tag run that it was stopped or replaced by a newer one
#[derive(Clone)]
pub struct CancelToken(watch::Receiver<bool>);

impl CancelToken {
    pub fn is_cancelled(&self) -> bool {
        *self.0.borrow()
    }

    /// Result of `future`, or `None` as soon as the run is cancelled. The future is dropped then,
    /// which also ends requests and the `fpcalc` process it was waiting for.
    pub async fn guard<F: Future>(&self, future: F) -> Option<F::Output> {
        let mut signal = self.0.clone();
        tokio::select! {
            biased;
            _ = signal.wait_for(|cancelled| *cancelled) => None,
            output = future => Some(output),
        }
    }
}

/// The Auto-Tag run that is active now. Every run has its own ID and its own cancel signal.
#[derive(Default)]
pub struct LookupRuns(Mutex<Option<(String, watch::Sender<bool>)>>);

impl LookupRuns {
    /// Starts a run and stops the previous one
    pub fn begin(&self, run_id: &str) -> CancelToken {
        let (sender, receiver) = watch::channel(false);
        let previous = self.0.lock().unwrap().replace((run_id.to_string(), sender));
        if let Some((_, previous)) = previous {
            let _ = previous.send(true);
        }
        CancelToken(receiver)
    }

    /// Stops the run with this ID; a newer run is not affected
    pub fn cancel(&self, run_id: &str) {
        if let Some((active, sender)) = self.0.lock().unwrap().as_ref() {
            if active == run_id {
                let _ = sender.send(true);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    #[tokio::test]
    async fn bounded_jobs_respect_the_limit_keep_order_and_report_panics() {
        static RUNNING: AtomicUsize = AtomicUsize::new(0);
        static PEAK: AtomicUsize = AtomicUsize::new(0);
        let results = run_bounded((0..40).collect(), 4, |i: usize| {
            PEAK.fetch_max(RUNNING.fetch_add(1, Ordering::SeqCst) + 1, Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(5));
            RUNNING.fetch_sub(1, Ordering::SeqCst);
            assert_ne!(i, 7, "expected panic of this test");
            i * 2
        })
        .await;
        assert_eq!(results.len(), 40, "a panic must not make an item disappear");
        for (i, result) in results.iter().enumerate() {
            if i == 7 {
                assert!(result.is_err());
            } else {
                assert_eq!(result, &Ok(i * 2));
            }
        }
        assert!(PEAK.load(Ordering::SeqCst) <= 4);
    }

    #[tokio::test]
    async fn a_new_run_stops_the_old_one_and_late_stop_does_not_touch_the_new_one() {
        let runs = LookupRuns::default();
        let first = runs.begin("a");
        assert_eq!(first.guard(async { 1 }).await, Some(1));
        let second = runs.begin("b");
        assert!(first.is_cancelled());
        assert_eq!(first.guard(std::future::pending::<()>()).await, None);

        runs.cancel("a");
        assert!(!second.is_cancelled());
        runs.cancel("b");
        assert!(second.is_cancelled());
    }
}
