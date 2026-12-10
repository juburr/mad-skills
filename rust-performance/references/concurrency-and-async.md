# Concurrency, Parallelism, and Async

Use when code scales poorly with threads, when a service has high latency at low CPU usage, or when parallelizing CPU-bound work.

## Contents

- Choosing a model
- Rayon
- Shared state and contention
- False sharing
- Tokio: keeping the executor responsive
- Tokio: CPU-bound work
- Tokio: diagnosing latency
- Channels and backpressure

## Choosing a model

| Workload | Use |
|---|---|
| CPU-bound, data-parallel | Rayon |
| Many concurrent I/O operations | Async (Tokio) |
| A few long-lived blocking jobs | Dedicated `std::thread`s |
| I/O service with CPU-heavy steps | Tokio for I/O, Rayon (or a bounded blocking pool) for the CPU steps, joined by channels |

Keep the model the project already uses unless there is a measured reason to add another runtime.

## Rayon

`.iter()` → `.par_iter()` pays off only when each task does enough work to cover scheduling overhead. Rayon publishes no threshold: benchmark 1 thread against N and report the scaling curve, not just the best number.

- **Coarsen fine-grained work**: `par_iter().with_min_len(1024)` or `par_chunks(4096)` so each task handles a batch rather than one cheap element.
- **No shared mutable state in the loop**: use `map`/`sum`/`reduce`, or `fold(|| local, ...)` + `reduce` for per-thread accumulators. A `Mutex` or atomic touched per element serializes the loop.
- **Collect directly**: `par_iter().map(..).collect::<Vec<_>>()` preallocates and writes in place for indexed iterators.
- **Thread count** defaults to `RAYON_NUM_THREADS`, else `std::thread::available_parallelism()`, which honors CPU affinity and cgroup quotas (containers). Memory-bandwidth-bound loops often peak below the core count.
- **Do not block inside the pool**: I/O or lock waits in a Rayon job stall a worker thread. Rayon is for CPU work.
- **Panics**: a panic inside `par_iter`/`join`/`scope` propagates to the caller, but one that escapes a detached `rayon::spawn` job aborts the process.
- **`build_global()` succeeds at most once**, and fails if the global pool was already started implicitly by any earlier Rayon call. Libraries and tests must not call it; use a local pool:

```rust
let pool = rayon::ThreadPoolBuilder::new().num_threads(n).build()?;
let total: u64 = pool.install(|| data.par_iter().map(score).sum());
```

Poor scaling checklist: is the serial fraction large (Amdahl)? Is there a shared lock, atomic, or allocator hot spot? Is the work memory-bound? Is there false sharing?

## Shared state and contention

- **`std::sync::Mutex` is the default.** It is futex-based on Linux and Windows and competitive with `parking_lot`; switch only with a benchmark, or for `parking_lot` features (fair unlocking, upgradable `RwLock`, no poisoning).
- **`RwLock` is not automatically faster for reads.** Every read lock still writes to shared state, so short read sections on many cores contend on the lock itself. Use it when read sections are long; otherwise use a `Mutex`, or `arc-swap` for read-mostly configuration.
- **Merge locks that are taken together**: `Mutex<(A, B)>` instead of two `Arc<Mutex<_>>` acquired back to back.
- **Shorten critical sections**: compute outside the lock, swap or `mem::take` inside it. Never hold a guard across I/O.
- **Shard**: N independent locks/maps indexed by key hash or thread, instead of one global lock.
- **Accumulate locally, merge once**: per-thread counters or buffers combined at the end beat a shared atomic updated per item.
- **`Arc::clone` in a hot loop** is an atomic increment on a shared cache line. Pass `&T` or `&Arc<T>` down the call tree and clone only when ownership is needed (spawning).
- **Atomics**: `Ordering::Relaxed` is sufficient for statistics counters; stronger orderings are needed only when other memory accesses depend on the value.

Concurrent maps:

| Type | Fits |
|---|---|
| `Mutex<HashMap>` / `RwLock<HashMap>` | Low contention; simplest and often enough |
| `dashmap::DashMap` | Sharded locking, general use. Holding a reference from the map while calling another method on it can deadlock |
| `papaya::HashMap` | Lock-free, read-heavy workloads |
| `moka` | Concurrent cache with eviction, not a general map |

## False sharing

Threads writing to different variables in the same cache line invalidate each other's cache. Symptom: per-thread counters or queue head/tail indices that scale negatively with thread count.

```rust
use crossbeam_utils::CachePadded;
use std::sync::atomic::AtomicU64;

struct Stats {
    produced: CachePadded<AtomicU64>,   // written by the producer thread
    consumed: CachePadded<AtomicU64>,   // written by the consumer thread
}
```

`CachePadded` aligns to 128 bytes on x86-64 and aarch64 (adjacent-line prefetching makes 64 insufficient) and picks the right value per architecture; prefer it to a hand-written `#[repr(align(64))]`. Pad only data written concurrently by different threads: padding inflates memory and hurts cache density everywhere else.

## Tokio: keeping the executor responsive

A task that runs too long between `.await` points stalls every other task on that worker. A common rule of thumb is 10 to 100 microseconds of CPU between awaits.

| In an async task | Do instead |
|---|---|
| `std::fs`, `std::net`, blocking DB/HTTP clients | Async equivalents, or `spawn_blocking` |
| `std::thread::sleep` | `tokio::time::sleep` |
| Long CPU loop | Move it off the runtime (next section); `yield_now().await` only as a stopgap |
| `std::sync::Mutex` guard held across `.await` | Drop the guard before awaiting, or use `tokio::sync::Mutex` |
| `tokio::sync::Mutex` around plain data, never held across `.await` | `std::sync::Mutex` (cheaper) |
| Awaiting N independent futures one after another | `join!`, `JoinSet`, or `futures::stream::buffer_unordered(limit)` |
| `tokio::spawn` per tiny unit of work | Batch; a spawn allocates and schedules |

`spawn_blocking` facts:

- The pool grows to `max_blocking_threads` (512 by default). It is sized for blocking I/O, not for CPU parallelism: 512 CPU-bound threads thrash.
- A running blocking task cannot be aborted. Dropping the runtime waits for all of them; use `Runtime::shutdown_timeout` (or `shutdown_background`) to bound shutdown.
- For work that runs for the life of the process, spawn a dedicated thread instead.

## Tokio: CPU-bound work

Send CPU-heavy work to Rayon and await the result through a channel:

```rust
use std::panic::{self, AssertUnwindSafe};

async fn score_all(items: Vec<Item>) -> Vec<u64> {
    let (tx, rx) = tokio::sync::oneshot::channel();
    rayon::spawn(move || {
        use rayon::prelude::*;
        // A panic that escapes a `rayon::spawn` job aborts the whole process, so catch it here.
        let result = panic::catch_unwind(AssertUnwindSafe(|| {
            items.par_iter().map(score).collect::<Vec<u64>>()
        }));
        let _ = tx.send(result);              // receiver may have been dropped (cancelled)
    });
    match rx.await.expect("rayon job dropped the sender") {
        Ok(out) => out,
        Err(payload) => panic::resume_unwind(payload),   // re-raise in this task only
    }
}
```

- `rayon::spawn` jobs are detached: with no caller to unwind into, an escaping panic hits Rayon's default panic handler, which aborts the process. A Tokio task that panics only fails its own `JoinHandle`, so moving work to Rayon without the `catch_unwind` above silently removes per-request panic isolation. (`par_iter`, `join`, `scope`, and `install` are different: they propagate a panic to the calling thread.)
- Return an error instead of calling `resume_unwind` when the caller should handle the failure as a value.
- `catch_unwind` cannot help when the binary is built with `panic = "abort"`.

Calling `par_iter()` directly inside an async function is wrong: it blocks the Tokio worker until the parallel job completes.

When `spawn_blocking` is used for CPU work instead, bound it with a semaphore sized to the core count:

```rust
use std::sync::Arc;
use tokio::sync::Semaphore;

let cores = std::thread::available_parallelism().map_or(1, |n| n.get());
let limit = Arc::new(Semaphore::new(cores));

let permit = limit.clone().acquire_owned().await?;
let handle = tokio::task::spawn_blocking(move || {
    let _permit = permit;                     // released when the closure returns
    expensive(&job)
});
let result = handle.await?;
```

`std::thread::available_parallelism()` replaces the `num_cpus` crate (still needed only for physical-core counts). It is not cached: call it once at startup, not in hot code.

## Tokio: diagnosing latency

Sampling profilers show where CPU goes, not why a Tokio service has high latency at low CPU. For that:

- `tokio-console` (`cargo install --locked tokio-console`): per-task busy/scheduled/idle time and poll-duration histograms. Requires building the app with `RUSTFLAGS="--cfg tokio_unstable"`, Tokio's `tracing` feature, and `console_subscriber::init()`. Long poll times identify tasks that block the executor.
- `tokio-metrics`: `TaskMonitor` exports slow-poll counts and scheduling delay for production metrics without the unstable cfg.

## Channels and backpressure

- **Bound every queue in a long-running service**: `tokio::sync::mpsc::channel(cap)`, `std::sync::mpsc::sync_channel(cap)`, `crossbeam_channel::bounded(cap)`. An unbounded queue turns a slow consumer into unbounded memory growth.
- `std::sync::mpsc` has used the crossbeam-channel implementation internally since Rust 1.67, so the two perform alike. Choose `crossbeam-channel` for what std lacks: multiple consumers (cloneable `Receiver`), `select!`, and timer channels (`after`, `tick`).
- Use `tokio::sync::mpsc` between async tasks; a blocking channel `recv()` inside a task blocks the worker. To cross the sync/async boundary use `blocking_send`/`blocking_recv` on the Tokio channel from the synchronous side.
- Send batches (`Vec<T>`) instead of single items when per-message overhead shows in a profile.
- Large messages are moved by `memcpy` through the channel; send `Box<T>` or `Arc<T>` for big payloads.
