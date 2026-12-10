# Profiling and Benchmarking

Commands for finding the bottleneck and proving a change helped. Run `bash scripts/check-env.sh` first to see which of these tools are installed.

## Contents

- Profiling build
- CPU profilers
- Heap profiling with dhat
- Benchmarking: Criterion, Gungraun, hyperfine
- Inspecting machine code
- Async runtime diagnosis

## Profiling build

Profile an optimized build that keeps debug info. Add a dedicated profile to the **workspace root** `Cargo.toml` (profiles in member crates are ignored):

```toml
[profile.profiling]
inherits = "release"
debug = "line-tables-only"   # function names + line numbers; use `true` for inlined-frame detail
strip = "none"               # release strips debuginfo by default when `debug` is unset
```

```bash
cargo build --profile profiling        # binary lands in target/profiling/
```

Add flags only when the tool needs them:

| Symptom | Fix |
|---|---|
| `perf record --call-graph fp` shows truncated stacks | `RUSTFLAGS="-C force-frame-pointers=yes"` (the precompiled std has frame pointers since Rust 1.79; user code does not by default) |
| `perf record --call-graph dwarf` / flamegraph stacks are broken or inaccurate on Linux | Add `-C link-arg=-Wl,--no-rosegment`. LLD (rustc's default linker on `x86_64-unknown-linux-gnu` since Rust 1.90) and mold put read-only data in a separate segment, which some `perf` builds unwind incorrectly. `samply` is unaffected |
| Frames show as `???:0:0` | Debug info is missing: build with the profile above, not plain `--release` |

`RUSTFLAGS` replaces any `rustflags` from `.cargo/config.toml` and forces a full rebuild. For a persistent setup put the flags in `.cargo/config.toml` under `[target.<triple>] rustflags = [...]`.

Symbols use the v0 mangling scheme (`_R...`) by default since Rust 1.97. `samply`, Hotspot, and recent `perf` demangle it; pipe other output through `rustfilt`. Do not add `-C symbol-mangling-version` flags.

## CPU profilers

| Tool | Platforms | Use for |
|---|---|---|
| `samply` | Linux, macOS, Windows | Default choice. Sampling profiler; opens Firefox Profiler UI. Unwinds without frame pointers. Linux samples on-CPU time only |
| `perf` | Linux | Hardware counters (`perf stat`), cache/branch misses, `perf record` + Hotspot |
| `cargo flamegraph` | Linux (`perf`), macOS (`xctrace`), Windows (`blondie`/`dtrace`) | One-command flame graph SVG |
| Callgrind / Cachegrind | Linux, some Unixes | Instruction counts and simulated cache misses when hardware counters are unavailable (VMs, containers) |
| Coz (`coz` crate) | Linux, macOS | Causal profiling: which function would improve end-to-end time if sped up |

```bash
# samply (cargo install --locked samply)
samply record ./target/profiling/my-app --args
samply record --save-only -o profile.json.gz ./target/profiling/my-app   # headless: no browser

# perf
perf stat -d ./target/profiling/my-app
perf record --call-graph dwarf ./target/profiling/my-app && perf report

# flamegraph (cargo install flamegraph)
cargo flamegraph --profile profiling --bin my-app -- --args

# callgrind
valgrind --tool=callgrind ./target/profiling/my-app && callgrind_annotate callgrind.out.*
```

Linux sampling needs `kernel.perf_event_paranoid <= 1` for `samply` (`sudo sysctl kernel.perf_event_paranoid=1`). When that is not possible (CI, locked-down containers), fall back to Callgrind or to instrumented timing.

Read a profile for self time first (where instructions execute), then inclusive time (which call trees are expensive). Allocation-heavy code shows up as time in `malloc`/`free`/`realloc`, `alloc::raw_vec`, and `memcpy`/`memmove`; switch to a heap profiler when those dominate.

## Heap profiling with dhat

The `dhat` crate works on every platform and attributes allocations to call sites.

```toml
[dependencies]
dhat = { version = "0.3", optional = true }

[features]
dhat-heap = ["dep:dhat"]
```

```rust
#[cfg(feature = "dhat-heap")]
#[global_allocator]
static ALLOC: dhat::Alloc = dhat::Alloc;

fn main() {
    #[cfg(feature = "dhat-heap")]
    let _profiler = dhat::Profiler::new_heap();   // writes dhat-heap.json when dropped
    // ...
}
```

```bash
cargo run --profile profiling --features dhat-heap
# open dhat-heap.json in https://nnethercote.github.io/dh_view/dh_view.html
```

- Must run with debug info (the `profiling` profile). With plain `--release` every frame is `???:0:0`.
- No output is written if the program ends through `std::process::exit` or an abort; the profiler must be dropped.
- It replaces the global allocator, so disable any `mimalloc`/`jemalloc` `#[global_allocator]` under the same feature.
- Sort the viewer by "Total (blocks)" to find churn and by "At t-gmax (bytes)" to find peak-memory contributors.
- Lock in allocation counts with heap usage tests: `dhat::Profiler::builder().testing().build()`, then `dhat::HeapStats::get()` and `dhat::assert_eq!`. Put each such test in its own integration-test file (one profiler per process).
- The crate does not profile `memcpy`; Valgrind's `--tool=dhat` (Linux) does (`--copy-profile=yes`). `heaptrack` (Linux) is an alternative that needs no code changes.

## Benchmarking

Pick the benchmark by what must be proven:

| Question | Tool |
|---|---|
| Is the whole program faster on a real input? | `hyperfine` |
| Is this function/kernel faster? | Criterion |
| Did this PR regress performance, checked in CI? | Gungraun (instruction counts are deterministic; wall time on shared runners is not) |

### Criterion

Add with `cargo add --dev criterion --features html_reports`, then:

```toml
[[bench]]
name = "my_benchmark"
harness = false
```

```rust
// benches/my_benchmark.rs
use criterion::{criterion_group, criterion_main, BatchSize, Criterion};
use std::hint::black_box;

fn bench_hot_function(c: &mut Criterion) {
    let data = setup_test_data();
    c.bench_function("hot_function", |b| {
        b.iter(|| hot_function(black_box(&data)))
    });
    // When the routine consumes or mutates its input, keep setup out of the timing:
    c.bench_function("sort", |b| {
        b.iter_batched(|| data.clone(), |mut d| d.sort_unstable(), BatchSize::SmallInput)
    });
}

criterion_group!(benches, bench_hot_function);
criterion_main!(benches);
```

```bash
cargo bench --bench my_benchmark -- --save-baseline before
# ... make the change ...
cargo bench --bench my_benchmark -- --baseline before
```

- Always pass `--bench <name>`. A bare `cargo bench -- --save-baseline before` also runs the lib/bin test harnesses, which reject the flag with `Unrecognized option: 'save-baseline'`. (Alternative: set `bench = false` on every `[lib]` and `[[bin]]` target.)
- Import `black_box` from `std::hint`. `criterion::black_box` is deprecated (Criterion 0.6+).
- Wrap inputs in `black_box` so the optimizer cannot constant-fold them; `b.iter` already black-boxes the return value.
- Benchmark at realistic input sizes: a kernel that fits in L1 tells nothing about one that misses cache in production.
- Trust the reported `change:` interval and p-value rather than two point estimates. An interval that straddles zero is not a win.

### Gungraun (formerly iai-callgrind)

`iai-callgrind` is end-of-life; the same project continues as `gungraun`. Requires Valgrind, so Linux in practice; not available on Windows.

```bash
cargo add --dev gungraun
cargo install gungraun-runner --version <same version as the gungraun dependency>   # mismatch is a hard error
```

```toml
[[bench]]
name = "my_gungraun_bench"
harness = false

[profile.bench]
debug = true
```

```rust
// benches/my_gungraun_bench.rs
use gungraun::{library_benchmark, library_benchmark_group, main};
use std::hint::black_box;

#[library_benchmark]
#[bench::small(setup_data(1_000))]
fn bench_hot_function(data: Vec<u64>) -> u64 {
    black_box(hot_function(black_box(&data)))
}

library_benchmark_group!(name = my_group; benchmarks = bench_hot_function);
main!(library_benchmark_groups = my_group);
```

Run with `cargo bench --bench my_gungraun_bench`. Arguments to `#[bench::id(...)]` are evaluated outside the measured region. Instruction counts catch codegen and algorithmic regressions but not wall-clock effects such as cache misses on real hardware, lock contention, or I/O.

### hyperfine

```bash
hyperfine --warmup 3 './target/release/app-old input.dat' './target/release/app-new input.dat'
```

Build both binaries first and compare them in one invocation so they share machine state. hyperfine 2.x runs commands without a shell; pass `--shell=default` when the command needs pipes or redirection.

### Noise control

- Close other workloads; on Linux pin with `taskset -c <core>` and use the `performance` governor for small deltas.
- Compare before/after in the same session on the same machine. Never compare against numbers from another machine or an earlier day.
- Treat differences inside the run-to-run spread as "no change" and say so.

## Inspecting machine code

```bash
cargo install cargo-show-asm
cargo asm --lib my_crate::module::hot_function            # release profile by default
cargo asm --lib my_crate::module::hot_function --rust     # interleave source lines
```

- Functions that were inlined everywhere or never monomorphized do not appear. Add `#[inline(never)]` temporarily, or call the generic function from a concrete wrapper.
- Run `cargo asm --lib` with no function to list candidates; a trailing index selects among monomorphizations.
- For snippets use Compiler Explorer (godbolt.org) with `-C opt-level=3` and the same `-C target-cpu` as the real build.
- Look for: `panic_bounds_check` calls inside loops, scalar instructions (`addss`, `mulsd`) where packed ones (`addps`, `vmulpd`) are expected, calls to `memcpy`/`alloc` in inner loops, and non-inlined calls to tiny functions.

## Async runtime diagnosis

Sampling profilers show where CPU goes, not why a Tokio service has high latency at low CPU. For that:

- `tokio-console` (`cargo install --locked tokio-console`): per-task busy/scheduled/idle time and poll-duration histograms. Requires building the app with `RUSTFLAGS="--cfg tokio_unstable"`, Tokio's `tracing` feature, and `console_subscriber::init()`. Long poll times identify tasks that block the executor.
- `tokio-metrics`: `TaskMonitor` exports slow-poll counts and scheduling delay for production metrics without the unstable cfg.
