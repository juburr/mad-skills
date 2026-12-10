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
   - Run Clippy with the opt-in performance lints. It catches only a few of the red flags below, so a clean run proves little:
     ```bash
     cargo clippy --release -- -W clippy::assigning_clones -W clippy::redundant_clone \
       -W clippy::needless_collect -W clippy::inefficient_to_string \
       -W clippy::format_push_string -W clippy::large_futures -W clippy::or_fun_call
     ```
4. **Record a baseline.**
   ```bash
   time ./target/release/app <workload>                   # mostly `sys` time = syscall-bound: suspect unbuffered I/O first
   hyperfine --warmup 2 './target/release/app <workload>'  # discards stdout; add `--output pipe` if the program prints a lot
   ```
   For a single function use a Criterion benchmark instead (`references/benchmarking.md`).
5. **Profile an optimized build that has debug info.** Do not guess from reading the code when the program can be run.
   ```toml
   # workspace root Cargo.toml
   [profile.profiling]
   inherits = "release"
   debug = "line-tables-only"
   strip = "none"
   ```
   ```bash
   cargo build --profile profiling
   samply record ./target/profiling/app <workload>        # needs perf_event_paranoid <= 1
   # Fallback where sampling is blocked (containers, CI). 20-50x slower: use a small workload.
   valgrind --tool=callgrind --collect-systime=nsec ./target/profiling/app <small workload>
   ```
   More tools, heap profiling, and assembly inspection: `references/profiling.md`.
6. **Fix the largest measured cost first.** Match each hot spot against the red-flag table (fix directly) or the reference table (read the file). Among candidates of similar size, prefer: algorithm and data structure → I/O and allocation behavior → data layout → contention and parallelism → loop-level tuning → build flags. Change one thing at a time.
7. **Re-measure against the baseline.** Keep a change only when the improvement exceeds run-to-run noise. A sound fix whose effect is hidden by the noise of a much larger bottleneck is not disproven: set it aside and re-measure after the larger one is fixed.
8. **Report** using the template at the end.

When the code cannot be built or run, do a static review with the red-flag table and label every finding a **hypothesis**.

## Reference files

Load only the file that matches the current need.

| File | Covers | Load when |
|---|---|---|
| `references/profiling.md` | user/sys triage, profiling build flags, samply, perf, flamegraph, Callgrind, dhat heap profiling, `cargo asm` | A profiler setup fails or more than the step 5 commands is needed; heap profiling; reading assembly |
| `references/benchmarking.md` | hyperfine, Criterion, Gungraun for CI, noise control | Writing a benchmark, comparing before/after, or results are noisy |
| `references/io-and-serialization.md` | Buffered I/O, stdout locking, formatting, regex and parsing, serde, zero-copy borrowing, rkyv, `bytes`, mmap | High `sys` time; `read`/`write`, `fmt`, `serde`, or parsing in the profile |
| `references/allocation-and-data-structures.md` | Allocation patterns, `SmallVec`/`CompactString`, arenas, interning, global allocators (mimalloc, jemalloc, musl), hashers, map alternatives, type sizes, SoA and hot/cold layout | `malloc`/`free`/`realloc`/`memcpy`, `RawVec` growth, or hashing (`sip`, `Hasher`) in the profile; high RSS; choosing a collection |
| `references/hot-loops-and-simd.md` | Bounds-check elimination, auto-vectorization blockers, float reductions, `std::arch`, cross-crate inlining, `#[cold]`, dispatch, branches, iterator pitfalls | One CPU-bound loop or small function dominates; `panic_bounds_check` or scalar code where SIMD is expected |
| `references/concurrency-and-async.md` | Rayon granularity and pools, locks, contention, false sharing, Tokio blocking rules, CPU work from async, tokio-console, channels and backpressure | Poor scaling with threads, lock or atomic contention, async latency while CPUs are idle |
| `references/build-configuration.md` | Release profile, LTO tiers, `codegen-units`, `panic`, `target-cpu`, rustflags placement, PGO and BOLT with `cargo-pgo` | Code-level hot spots are exhausted, the profile is flat, or code is slow only across crate boundaries |

## Rules that override instincts

- Do not claim a speedup without a before/after measurement on the same machine. Unmeasured advice is a hypothesis; say so.
- Do not reach for `unsafe` (`get_unchecked`, `unwrap_unchecked`, raw pointers) until the safe alternatives are exhausted and the assembly shows the check inside the hot loop.
- Treat an allocator swap, a hasher swap, `#[inline(always)]`, and `target-cpu` as experiments to benchmark, not as defaults to apply.
- Never apply a behavior-changing optimization silently: float reassociation (results change: usually in the last digits, but arbitrarily with cancellation or overflow), a non-SipHash hasher (HashDoS exposure), `panic = "abort"` (no unwinding), `target-cpu` (binary no longer portable). Apply it only when the user's request already permits it; otherwise leave it out, measure it separately, and report it as an option with its trade-off.
- Watch the other metrics while optimizing one. Reading a whole file into memory or caching results trades RSS for speed; report the trade.
- Keep the project's existing runtime and concurrency model unless a measurement justifies another.
- Respect the MSRV. Do not introduce an API newer than `rust-version` allows; Clippy's `incompatible_msrv` lint and `cargo +<msrv> check` verify it.

## Red flags

Use this table for static review and for turning a profile's hot spots into fixes. Ordered roughly by how often each one is the actual problem.

| Pattern | Why it is slow | Fix |
|---|---|---|
| `println!`/`print!` in a loop; `File`/`TcpStream` read or written without `BufReader`/`BufWriter`; `serde_json::from_reader(file)` | One syscall per call (measured 20-80x) | Lock stdout and wrap in `BufWriter`; buffer files; `fs::read` + `from_slice` |
| Accidental O(n²): `Vec::contains`/`remove(0)`/`insert(0, ..)` in a loop, repeated sorting, nested scans (shows as `memcmp`/`memmove`/`eq` in a profile) | Algorithmic | `HashSet`/`VecDeque`/sort once/index |
| `Regex::new` or other expensive construction (parsers, HTTP clients, compiled templates) inside a function called repeatedly | Rebuilt on every call | `static` + `LazyLock`, or build once and pass by reference |
| `Vec::new()`, `String::new()`, `format!`, `to_string()`, `collect()` per iteration of a hot loop | Allocation per iteration | Hoist and `.clear()`; `write!` into a reused buffer; keep the iterator chain |
| `.clone()` of `String`/`Vec`/large structs to satisfy the borrow checker | Deep copy | Borrow, `Arc<str>`/`Arc<[T]>`, `Cow`, or `mem::take` |
| `map.entry(key.clone())` / `entry(format!(..))` with `String` keys | Allocates a key on every lookup, hit or miss | `get_mut(&str)` first, insert on miss |
| `xs.iter().sum::<f32>()` or a float dot product in a hot kernel | Cannot vectorize: float addition is not associative (8x within the kernel) | Chunked accumulators or `algebraic_add` (Rust 1.98+); changes numeric results, so validate against the input range and required accuracy first |
| `a[i]` with several slices or computed indices in a hot loop | Bounds check per access | `zip`, `as_chunks`, re-slice to a common length first |
| `HashMap<u32, _>`/short-string keys with the default hasher in a hot path | SipHash dominates | `foldhash` or `rustc-hash` when keys are not attacker-controlled |
| `Box<dyn Trait>` call or small cross-crate function call per element | Blocks inlining and vectorization | Generics or enum dispatch; `#[inline]` on small public library functions; LTO |
| Blocking calls or long CPU loops inside `async fn`; `par_iter` inside a Tokio task | Stalls the executor | `spawn_blocking` for blocking I/O; Rayon + `oneshot` for CPU work |
| `Mutex`/atomic/`Arc::clone` touched per item inside a parallel loop | Serializes the loop | Per-thread accumulation with `fold` + `reduce`; pass `&T` |
| Unbounded channel or queue in a long-running service | Unbounded memory under load | Bounded channel, handle backpressure |
| Static musl binary (Alpine, `*-musl` targets) with multi-threaded allocation | musl's allocator contends on one lock | `mimalloc` or `tikv-jemallocator` as global allocator |
| Enum with one huge variant; structs over ~128 bytes moved through channels or stored in big `Vec`s | `memcpy` per move, poor cache density | `Box` the large variant; shrink or split the type |

## Outdated recipes to avoid

Widely repeated advice that no longer holds. Open the matching reference file before writing benchmark, profiler, allocator, or serde-borrowing code; the tested, current forms are there.

- **Criterion**: import `black_box` from `std::hint` (`criterion::black_box` is deprecated). `cargo bench -- --save-baseline x` fails with `Unrecognized option` unless `--bench <name>` is given.
- **`iai-callgrind` is end-of-life**; the project continues as `gungraun`.
- **jemalloc options** go in `_RJEM_MALLOC_CONF`; plain `MALLOC_CONF` is silently ignored by a default `tikv-jemallocator` build.
- **serde borrowing**: `#[serde(borrow)]` on `Vec<Cow<str>>` or `Option<Cow<str>>` compiles but always allocates; nested positions need `serde_with::BorrowCow`.
- **`std::arch` intrinsics** are mostly safe to call inside a `#[target_feature]` function (Rust 1.87+). `std::simd` remains nightly-only.
- **`std::sync::mpsc`** is the crossbeam-channel implementation (Rust 1.67+) and is not slower. `std::thread::available_parallelism()` replaces `num_cpus`.
- **`bincode`** is discontinued, and **`ryu`** is superseded by `zmij` (std `NumBuffer`, Rust 1.98+, covers integers).
- **v0 symbol mangling and the LLD linker** are defaults now (Rust 1.97+ and 1.90+ on x86-64 Linux); drop flags that set them, and expect `perf` to need `--no-rosegment`.

## Report template

```text
Goal / metric:
Workload and assumptions:
Toolchain and build profile:
Baseline:
Bottleneck (evidence):
Change(s), each with its measured effect:
Result (before → after, with spread):
Behavior changes / trade-offs (output, memory, portability):
Not applied (options needing approval, or measured as no gain):
Next step:
```

Label anything not measured as a hypothesis.

## Script

| Script | What it does | Run when |
|---|---|---|
| `scripts/check-env.sh [project-dir]` | Read-only report: rustc/cargo versions, installed profiling tools, `perf_event_paranoid`, and the workspace's `[profile.*]` sections and rustflags | **Execute** with `bash` at the start of a performance task (workflow step 2) |
