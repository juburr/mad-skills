# Profiling

Commands for locating a bottleneck. `bash scripts/check-env.sh` reports which of these tools are installed.

## Contents

- First look: user vs system time
- Profiling build
- CPU profilers
- Heap profiling with dhat
- Inspecting machine code

## First look: user vs system time

```bash
time ./target/release/my-app <workload>
```

| Split | Meaning | Next |
|---|---|---|
| Mostly `sys` | Syscall-bound: unbuffered I/O, tiny reads/writes, excessive `mmap`/`munmap` from allocation | Fix I/O buffering before profiling further |
| `real` far above `user + sys` | Waiting: locks, sleeps, network, disk, or an idle async runtime | Off-CPU problem; a CPU profiler will not show it |
| `user + sys` far above `real` | Multi-threaded; check whether the extra CPU buys throughput | Contention if scaling is poor |
| Mostly `user` | CPU-bound | CPU profiler |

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
valgrind --tool=callgrind --collect-systime=nsec ./target/profiling/my-app && callgrind_annotate callgrind.out.*
```

Linux sampling needs `kernel.perf_event_paranoid <= 1` for `samply`. Lowering it (`sudo sysctl kernel.perf_event_paranoid=1`) changes a system-wide security setting: ask the user first. Where it cannot be changed (CI, containers), use Callgrind.

Callgrind caveats:

- It runs the program 20-50x slower. Shrink the workload until the native run takes about a second.
- It counts instructions, so time spent blocked in syscalls is invisible: an I/O-bound program looks cheap. Add `--collect-systime=nsec` to record syscall counts and time per call site, and always check the `time` user/sys split first.
- The total instruction count (`Collected :` line) is deterministic to a fraction of a percent, which makes it a reliable before/after metric when wall time is noisy.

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
