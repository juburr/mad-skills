---
name: rust-performance
description: Guides Rust performance optimization and review, covering profiling, benchmarking, release build tuning (LTO, PGO, target-cpu), allocation reduction, data structure and hasher selection, hot-loop vectorization, I/O buffering, and Rayon/Tokio scaling. Use when optimizing Rust code for speed or memory, diagnosing a slow or regressed Rust program, profiling or benchmarking with samply, perf, or Criterion, configuring release builds, or reviewing Rust code for performance problems.
---

# Rust Performance

Evidence-driven workflow for making Rust code faster or leaner, plus the Rust-specific facts that are easy to get wrong.

Verified against Rust 1.100 and the crate releases current at that time. Advice marked "Rust 1.NN+" needs that toolchain: check `rustc --version` and the project's `rust-version` (MSRV) in `Cargo.toml` before using it. Add crates with `cargo add <crate>` rather than copying version numbers.

## Workflow

1. **Set the target.** Name the metric (wall time, throughput, p99 latency, peak RSS, allocations) and a representative workload. If the user gave neither, choose a reasonable one and state the assumption.
2. **Check the environment.** Run `bash scripts/check-env.sh [project-dir]`: it reports the toolchain, installed profilers, profiling permissions, and the project's Cargo profile and rustflags.
3. **Rule out configuration problems** before touching code:
   - Is the slow binary a `--release` build? Debug builds are 10-100x slower.
   - Does the root `Cargo.toml` override `[profile.release]` with something slow (`opt-level` below 3, `debug-assertions`, `overflow-checks`, `incremental`)?
   - Run Clippy; its `perf` group is on by default. Add the opt-in lints for a deeper pass:
     ```bash
     cargo clippy --release -- -W clippy::assigning_clones -W clippy::redundant_clone \
       -W clippy::needless_collect -W clippy::inefficient_to_string \
       -W clippy::format_push_string -W clippy::large_futures -W clippy::or_fun_call
     ```
4. **Record a baseline.** `hyperfine` for whole programs, Criterion (`--save-baseline before`) for functions. Commands: `references/profiling-and-benchmarking.md`.
5. **Profile an optimized build with debug info**, then classify the bottleneck with the table below. Do not guess from reading the code when the program can be run.
6. **Change one thing**, preferring in this order: algorithm and data structure → I/O and allocation behavior → data layout → contention and parallelism → loop-level tuning → build flags.
7. **Re-measure against the baseline.** Keep the change only if the improvement exceeds run-to-run noise; otherwise revert it.
8. **Report** using the template at the end.

When the code cannot be built or run, do a static review with the red-flag table and label every finding a **hypothesis**.

## Bottleneck routing

| The profile or symptom shows | Read |
|---|---|
| No profile yet; need profiler, benchmark, or assembly commands | `references/profiling-and-benchmarking.md` |
| Time in `malloc`/`free`/`realloc`/`memcpy`, `RawVec` growth, hashing (`sip`, `Hasher`), high RSS | `references/allocation-and-data-structures.md` |
| Time in `read`/`write` syscalls, `fmt`, `serde`, parsing | `references/io-and-serialization.md` |
| One hot CPU-bound loop or small function; `panic_bounds_check`; scalar code where SIMD is expected | `references/hot-loops-and-simd.md` |
| Poor scaling with threads, lock or atomic contention, async latency with idle CPUs | `references/concurrency-and-async.md` |
| Flat profile with no dominant hot spot, or slow only across crate boundaries | `references/build-configuration.md` |

## Rules that override instincts

- Do not claim a speedup without a before/after measurement on the same machine. Unmeasured advice is a hypothesis; say so.
- Do not reach for `unsafe` (`get_unchecked`, `unwrap_unchecked`, raw pointers) until the safe alternatives are exhausted and the assembly shows the check inside the hot loop.
- Treat an allocator swap, a hasher swap, `#[inline(always)]`, and `target-cpu` as experiments to benchmark, not as defaults to apply.
- Tell the user before a change that alters behavior: float reassociation (results change in the last bits), a non-SipHash hasher (HashDoS exposure), `panic = "abort"` (no unwinding), `target-cpu` (binary no longer portable).
- Keep the project's existing runtime and concurrency model unless a measurement justifies another.
- Respect the MSRV. Do not introduce an API newer than `rust-version` allows.

## Red flags in code review

Ordered roughly by how often each one is the actual problem.

| Pattern | Why it is slow | Fix |
|---|---|---|
| `println!`/`print!` in a loop; `File`/`TcpStream` read or written without `BufReader`/`BufWriter`; `serde_json::from_reader(file)` | One syscall per call (measured 20-80x) | Lock stdout and wrap in `BufWriter`; buffer files; `fs::read` + `from_slice` |
| Accidental O(n²): `Vec::contains`/`remove(0)`/`insert(0, ..)` in a loop, repeated sorting, nested scans | Algorithmic | `HashSet`/`VecDeque`/sort once/index |
| `Vec::new()`, `String::new()`, `format!`, `to_string()`, `collect()` per iteration of a hot loop | Allocation per iteration | Hoist and `.clear()`; `write!` into a reused buffer; keep the iterator chain |
| `.clone()` of `String`/`Vec`/large structs to satisfy the borrow checker | Deep copy | Borrow, `Arc<str>`/`Arc<[T]>`, `Cow`, or `mem::take` |
| `Regex::new` (or other expensive construction) inside a function called repeatedly | Recompiled every call | `static` + `LazyLock` |
| `xs.iter().sum::<f32>()` or a float dot product in a kernel | Cannot vectorize: float addition is not associative (measured 8x) | Chunked accumulators or `algebraic_add` (Rust 1.98+) |
| `a[i]` with several slices or computed indices in a hot loop | Bounds check per access | `zip`, `as_chunks`, re-slice to a common length first |
| `HashMap<u32, _>`/short-string keys with the default hasher in a hot path | SipHash dominates | `foldhash` or `rustc-hash` when keys are not attacker-controlled |
| `Box<dyn Trait>` call or small cross-crate function call per element | Blocks inlining and vectorization | Generics or enum dispatch; `#[inline]` on small public library functions; LTO |
| Blocking calls or long CPU loops inside `async fn`; `par_iter` inside a Tokio task | Stalls the executor | `spawn_blocking` for blocking I/O; Rayon + `oneshot` for CPU work |
| `Mutex`/atomic/`Arc::clone` touched per item inside a parallel loop | Serializes the loop | Per-thread accumulation with `fold` + `reduce`; pass `&T` |
| Unbounded channel or queue in a long-running service | Unbounded memory under load | Bounded channel, handle backpressure |
| Static musl binary (Alpine, `*-musl` targets) with multi-threaded allocation | musl's allocator contends on one lock | `mimalloc` or `tikv-jemallocator` as global allocator |
| Enum with one huge variant; structs over ~128 bytes moved through channels or stored in big `Vec`s | `memcpy` per move, poor cache density | `Box` the large variant; shrink or split the type |

## Facts that are commonly out of date

Details and tested examples are in the reference files; these are the ones most likely to cause a wrong edit.

- **Criterion**: import `black_box` from `std::hint` (`criterion::black_box` is deprecated). `cargo bench -- --save-baseline x` fails with `Unrecognized option` unless `--bench <name>` is given.
- **`iai-callgrind` is end-of-life**; the project continues as `gungraun` (with a version-matched `gungraun-runner`).
- **`dhat`** output is useless (`???:0:0` frames) without debug info; run it under a profile with `debug = "line-tables-only"`.
- **Default linker** on `x86_64-unknown-linux-gnu` is LLD (Rust 1.90+). `perf`-based stack traces may need `-C link-arg=-Wl,--no-rosegment`.
- **Symbol mangling** is v0 by default (Rust 1.97+). No flag is needed.
- **`panic = "abort"`** no longer drops unwind tables on Linux (Rust 1.92+), and a profile without `debug` already strips debug info.
- **jemalloc options** go in `_RJEM_MALLOC_CONF`; plain `MALLOC_CONF` is silently ignored by a default `tikv-jemallocator` build.
- **serde borrowing**: `#[serde(borrow)]` on `Vec<Cow<str>>` or `Option<Cow<str>>` compiles but always allocates. Only a field typed exactly `Cow<'a, str>` borrows; nested positions need `serde_with::BorrowCow`.
- **`std::arch` intrinsics** are mostly safe to call inside a `#[target_feature]` function (Rust 1.87+). `std::simd` is still nightly-only.
- **`std::sync::mpsc`** is the crossbeam-channel implementation (Rust 1.67+); it is not slower. `num_cpus` is superseded by `std::thread::available_parallelism()`.
- **`clone_from`** reliably reuses memory for `Vec`/`String`, not for `HashMap` or differently-sized `Box<[T]>`.
- **`HashMap` iteration** is O(capacity), and `Vec`/`HashMap` never shrink on their own.
- **`bumpalo`** does not run `Drop` on arena values. **`bincode`** is discontinued. **`serde_json`** formats floats with `zmij`, the successor to `ryu`.
- **`spawn_blocking`** allows 512 threads by default and its tasks cannot be cancelled once running. **Rayon's `build_global()`** fails if the global pool already exists.

## Report template

```text
Goal / metric:
Workload and assumptions:
Toolchain and build profile:
Baseline:
Bottleneck (evidence):
Change(s):
Result (before → after, with spread):
Behavior changes / risks:
Next step:
```

Label anything not measured as a hypothesis.

## Reference files

Load only the file that matches the current bottleneck.

| File | Contents | Load when |
|---|---|---|
| `references/profiling-and-benchmarking.md` | Profiling build profile, samply, perf, flamegraph, Callgrind, dhat heap profiling, Criterion, Gungraun, hyperfine, noise control, `cargo asm`, tokio-console | Setting up a measurement, running a profiler, or reading assembly |
| `references/build-configuration.md` | Release profile, LTO tiers, `codegen-units`, `panic`, `target-cpu`, rustflags placement, PGO and BOLT with `cargo-pgo` | Tuning the build, or the profile is flat |
| `references/allocation-and-data-structures.md` | Allocation patterns, `SmallVec`/`CompactString`, arenas, interning, global allocators (mimalloc, jemalloc, musl), hashers, map alternatives, type sizes, SoA and hot/cold layout | Allocation churn, hashing cost, memory footprint, or collection choice |
| `references/hot-loops-and-simd.md` | Bounds-check elimination, auto-vectorization blockers, float reductions, `std::arch`, inlining across crates, `#[cold]`, dispatch, branches, iterator pitfalls | A CPU-bound kernel is the bottleneck |
| `references/io-and-serialization.md` | Buffered I/O, stdout locking, formatting, parsing, serde tips, zero-copy borrowing, rkyv, `bytes`, mmap | Time in syscalls, formatting, or (de)serialization |
| `references/concurrency-and-async.md` | Rayon granularity and pools, locks, contention, false sharing, Tokio blocking rules, CPU work from async, channels and backpressure | Scaling, contention, or async latency problems |

## Script

| Script | What it does | Run when |
|---|---|---|
| `scripts/check-env.sh [project-dir]` | Read-only report: rustc/cargo versions, installed profiling tools, `perf_event_paranoid`, and the workspace's `[profile.*]` sections and rustflags | **Execute** with `bash` at the start of a performance task (workflow step 2) |
