# Benchmarking

Commands for recording a baseline and proving that a change helped.

## Contents

- Choosing a benchmark
- hyperfine
- Criterion
- Gungraun (formerly iai-callgrind)
- Noise control

## Choosing a benchmark

Pick the benchmark by what must be proven:

| Question | Tool |
|---|---|
| Is the whole program faster on a real input? | `hyperfine` |
| Is this function/kernel faster? | Criterion |
| Did this PR regress performance, checked in CI? | Gungraun (instruction counts are deterministic; wall time on shared runners is not) |

## hyperfine

```bash
cargo install --locked hyperfine
hyperfine --warmup 3 './target/release/app-old input.dat' './target/release/app-new input.dat'
```

- Build both binaries first (copy the old one aside) and compare them in one invocation so they share machine state.
- hyperfine discards the command's stdout by default, which hides the cost of output. For programs that print a lot, add `--output pipe` (measured: 79 ms discarded vs 399 ms piped for the same binary).
- hyperfine 2.x runs commands without a shell; pass `--shell=default` when the command needs pipes or redirection.
- `--export-json` records every run for later comparison.

## Criterion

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

## Gungraun (formerly iai-callgrind)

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

## Noise control

- Close other workloads; on Linux pin with `taskset -c <core>` and use the `performance` governor for small deltas.
- Compare before/after in the same session on the same machine. Never compare against numbers from another machine or an earlier day.
- When the spread is large (shared or virtualized hosts often show 10-20%), interleave runs (A, B, A, B, ...) and compare medians or minimums rather than means.
- For small deltas use a deterministic metric as the tie-breaker: Callgrind's total instruction count, or `perf stat -e instructions`. Instruction counts ignore cache and syscall effects, so confirm large claims with wall time.
- Treat differences inside the run-to-run spread as "no change" and say so.
- A change that is sound but hidden by the noise of a much larger bottleneck is not disproven. Set it aside and re-measure after the larger bottleneck is fixed.
