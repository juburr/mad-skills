# Build Configuration

Compiler, linker, and profile settings that change runtime speed without touching source. Each setting is an experiment: change one at a time and benchmark.

## Contents

- Release profile
- LTO tiers
- Target CPU features
- Where flags go
- Profile-guided optimization
- Settings that are not speed settings

## Release profile

Cargo's default `release` profile is tuned for build time, not peak speed: `opt-level = 3`, thin-local LTO, 16 codegen units. For maximum runtime speed:

```toml
# Workspace ROOT Cargo.toml. Profiles in member crates are ignored (Cargo warns).
[profile.release]
codegen-units = 1    # whole-crate optimization; slower compile
lto = "fat"          # try "thin" first when link time matters
panic = "abort"      # optional; read the caveats below
```

| Setting | Effect | Caveat |
|---|---|---|
| `codegen-units = 1` | Better inlining and optimization within each crate | Slower builds |
| `lto` | Cross-crate inlining and dead-code removal | Much slower links with `"fat"` |
| `panic = "abort"` | Removes unwinding landing pads; slightly smaller and sometimes faster | Process dies on any panic: `catch_unwind` stops working, and a panicking Tokio task or Rayon job takes the whole service down instead of being isolated. Decided by the final binary, never by a library |

Facts that are often stated wrong:

- `panic = "abort"` does not remove unwind tables on Linux (Rust 1.92+ emits them so backtraces keep working). Add `-C force-unwind-tables=no` only when chasing binary size.
- A profile without `debug` already strips debug info (`strip = "debuginfo"` is implied since Cargo 1.77). `strip = "symbols"` additionally removes the symbol table, which breaks profilers and symbolized backtraces: keep it off for anything that will be profiled.
- Library crates cannot set any of this for their users. Document recommended settings instead.

Speed up optimized dependencies in dev/test builds (useful when tests are slow because of an unoptimized dependency such as a compression or crypto crate):

```toml
[profile.dev.package."*"]
opt-level = 3
```

## LTO tiers

| Value | Meaning |
|---|---|
| `"off"` | No LTO at all |
| `false` (default) | Thin-local LTO: across the codegen units of each crate only |
| `"thin"` | Cross-crate ThinLTO; most of the benefit of fat at a fraction of the link time |
| `"fat"` / `true` | Whole-program LTO; best optimization, slowest link |

LTO is what lets non-generic functions without `#[inline]` be inlined across crate boundaries. Code that is slow only when called from another crate is a sign that LTO (or an `#[inline]` attribute) is missing.

## Target CPU features

The default `x86_64` target only assumes SSE2, so auto-vectorized loops use 128-bit vectors and no FMA/BMI/POPCNT unless told otherwise.

| Goal | Setting |
|---|---|
| Binary runs only on the build machine | `-C target-cpu=native` |
| Fleet with a known baseline | `-C target-cpu=x86-64-v3` (AVX2, FMA, BMI2) or `x86-64-v4` (AVX-512) |
| Portable binary, fast paths on capable CPUs | Leave the baseline; use runtime dispatch (`is_x86_feature_detected!` + `#[target_feature]` functions, or the `multiversion` crate) |

- A binary built for features the CPU lacks dies with SIGILL. There is no fallback.
- Inspect what a setting enables: `rustc --print cfg -C target-cpu=x86-64-v3 | grep target_feature`.
- The precompiled standard library is not rebuilt; only the workspace and its dependencies pick up the features.
- `aarch64` targets already include NEON in the baseline, so gains from `native` are usually smaller there.

## Where flags go

```toml
# .cargo/config.toml (workspace root) - persistent and visible in review
[target.x86_64-unknown-linux-gnu]
rustflags = ["-C", "target-cpu=x86-64-v3"]
```

```bash
RUSTFLAGS="-C target-cpu=native" cargo build --release    # one-off experiment
```

- The `RUSTFLAGS` environment variable replaces (does not merge with) `rustflags` from config files.
- Changing rustflags rebuilds everything, including dependencies.
- Without an explicit `--target`, rustflags also apply to build scripts and proc macros. Harmless for `target-cpu=native`, wrong for cross-compilation.

## Profile-guided optimization

PGO feeds real execution counts back into inlining and code layout. Worth it for binaries that are built once and run a lot (CLIs, servers, compilers); the Rust Performance Book cites 10% or more.

```bash
cargo install cargo-pgo
rustup component add llvm-tools-preview     # provides llvm-profdata
cargo pgo build                             # instrumented binary in target/<triple>/release/
./target/<triple>/release/my-app <representative workload>   # run several realistic inputs
cargo pgo optimize                          # rebuild using the collected profiles
```

- The training workload decides the result. Profiles from a toy input optimize for the toy input.
- With `cargo-pgo`, custom flags must live under `[target.<triple>] rustflags`, not `[build] rustflags`, or they are overridden.
- BOLT post-link optimization (`cargo pgo bolt build` / `cargo pgo bolt optimize`, needs `llvm-bolt`) is experimental; it can add a further gain on large binaries with front-end-bound profiles.
- Sample-based PGO from `perf` data is available through `-C profile-sample-use` (Rust 1.100+) for services where instrumented builds cannot be deployed.

## Settings that are not speed settings

- `opt-level = "s"` / `"z"`: optimize for size. Occasionally faster for instruction-cache-bound code, usually slower. Only for size goals.
- `overflow-checks` and `debug-assertions`: off in `release` by default. A profile that turns them on pays for a check on every arithmetic operation; look for this when a "release" build is unexpectedly slow.
- `incremental = true` in a release-like profile turns off automatic cross-crate inlining of small functions and weakens optimization. Keep it off for benchmarks.
- Linker choice (LLD, mold, wild) affects link time, not runtime speed.
