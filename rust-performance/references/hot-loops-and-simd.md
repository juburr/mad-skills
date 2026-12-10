# Hot Loops, Inlining, and SIMD

Use when a profile points at a small CPU-bound kernel. Confirm every change in the generated assembly (`cargo asm`, from the `cargo-show-asm` crate) and with a benchmark; the optimizer's behavior changes between compiler versions.

## Contents

- Bounds checks
- Auto-vectorization blockers
- Floating-point reductions
- Explicit SIMD
- Inlining and outlining
- Static vs dynamic dispatch
- Branches
- Iterator pitfalls

## Bounds checks

`slice[i]` compiles to a compare and a branch to `panic_bounds_check` unless the compiler can prove `i < len`. Remove them with safe code, in this order of preference:

1. **Iterate instead of indexing**: `for x in slice`, `iter().zip()`, `iter_mut()`.
2. **Fixed-size chunks**: `as_chunks::<N>()` (Rust 1.88+) yields `&[[T; N]]` plus a remainder, so indexing inside a chunk is statically in range. `chunks_exact(N)` is the older equivalent. Never `chunks(N)`, whose last chunk may be short.
3. **Windows**: `array_windows::<N>()` (Rust 1.94+) for stencils and adjacent-pair logic.
4. **Re-slice to a common length before the loop**, so one check covers every index.
5. **Assert the relationship once**: `assert!(b.len() >= a.len());` before the loop.
6. **Index with a type that cannot be out of range**: a `u8` index into a `[T; 256]` table needs no check.
7. **Last resort**: `get_unchecked` or `std::hint::assert_unchecked` inside `unsafe`, with a `// SAFETY:` comment stating the invariant and a test that exercises the boundary.

```rust
// One check per iteration on `b[i]`:
for i in 0..a.len() { sum += a[i] ^ b[i]; }

// No checks: both slices are proven to have length n.
let n = a.len().min(b.len());
let (a, b) = (&a[..n], &b[..n]);
for i in 0..n { sum += a[i] ^ b[i]; }

// No checks, and usually the clearest:
for (x, y) in a.iter().zip(b) { sum += x ^ y; }

// Stencil: `v[i - 1] + v[i] + v[i + 1]` carries several checks; windows carry none.
for (o, [l, c, r]) in out[1..].iter_mut().zip(v.array_windows::<3>()) { *o = l + c + r; }
```

Verify by searching the function's assembly for `panic_bounds_check`. A single check hoisted outside the loop is fine; one inside the loop body is the target.

## Auto-vectorization blockers

LLVM vectorizes a loop only when it can prove the transformation preserves behavior exactly.

| Blocker | Fix |
|---|---|
| Floating-point sum/product/dot product | See the next section. This is the most common surprise |
| Early exit (`return`, `break`, `?`, `find`, `any`, `position`) | Process fixed-size chunks and test once per chunk, or accumulate a flag: `fold(false, \|acc, &x\| acc \| (x == t))` |
| Bounds check inside the body | Techniques above |
| Call to a non-inlined function | `#[inline]` on the callee, or restructure so the loop body is self-contained |
| Loop-carried dependency (each iteration reads the previous result) | Restructure the algorithm; prefix sums and state machines do not vectorize |
| `overflow-checks = true` in the profile | Checked arithmetic adds a branch per operation; use `wrapping_*` in the kernel or disable the checks for release |
| Lookup tables (`table[x as usize]`) | Gathers are rarely profitable; compute the value arithmetically when possible |
| Baseline target features only | The default `x86_64` target has SSE2 only: 128-bit vectors. Wider code needs `-C target-cpu=...` or runtime dispatch |

Signs of success in the assembly: packed instructions (`paddd`, `addps`, `vfmadd231ps`, `ymm`/`zmm` registers). Scalar forms (`addss`, `mulsd`, `xmm` only with `ss`/`sd` suffixes) inside the loop mean it did not vectorize.

## Floating-point reductions

IEEE 754 addition is not associative, so the compiler must add elements strictly in order. `xs.iter().sum::<f32>()` and a naive dot product therefore run as scalar code no matter which target features are enabled. Measured on a 100k-element `f32` slice: naive sum ~8x slower than either fix below.

Fix 1, any Rust version: independent accumulators over fixed-size chunks.

```rust
pub fn dot(a: &[f32], b: &[f32]) -> f32 {
    let n = a.len().min(b.len());
    let (ac, ar) = a[..n].as_chunks::<8>();
    let (bc, br) = b[..n].as_chunks::<8>();
    let mut acc = [0.0f32; 8];
    for (x, y) in ac.iter().zip(bc) {
        for i in 0..8 {
            acc[i] += x[i] * y[i];
        }
    }
    acc.iter().sum::<f32>() + ar.iter().zip(br).map(|(x, y)| x * y).sum::<f32>()
}
```

Fix 2, Rust 1.98+: algebraic operations, which permit reassociation for that one operation.

```rust
let sum = xs.iter().fold(0.0f32, |acc, &x| acc.algebraic_add(x));
let dot = a.iter().zip(b).fold(0.0f32, |acc, (x, y)| acc.algebraic_add(x.algebraic_mul(*y)));
```

Both change the summation order, and therefore the result. Rust has no `-ffast-math` equivalent; this is the opt-in form, and it carries the same risks:

- For well-conditioned data (values of similar magnitude and sign) the difference is confined to the last digits, and pairwise accumulation is usually the more accurate of the two.
- With cancellation (large values of opposite sign) or widely mixed magnitudes the difference can be arbitrarily large, not just rounding noise.
- Intermediate overflow behaves differently. Sixteen alternating `f32::MAX` / `-f32::MAX` values sum to `0` sequentially but to `NaN` with the 8-lane version above: each lane overflows to `±inf` before anything cancels.
- NaN/infinity propagation and the sign of a zero result may differ.
- `algebraic_*` results are additionally unspecified across compiler versions, targets, and optimization levels, so they are not reproducible between builds.

Apply either fix only after checking the kernel's input range and the accuracy the workload needs, and compare old and new results on representative and adversarial inputs (extreme magnitudes, cancelling pairs, NaN/inf if they can occur). Never apply it where results must be bit-reproducible (hashes, checksums, consensus, golden-file tests). Report the change in numerical behavior to the user.

Integer reductions do not have this problem and vectorize as written.

## Explicit SIMD

Reach for intrinsics only after auto-vectorization has been tried and inspected.

| Option | Status |
|---|---|
| `std::arch` intrinsics | Stable. Since Rust 1.87 most intrinsics without pointer arguments are safe to call inside a function that enables the feature with `#[target_feature]` (safe `#[target_feature]` functions: Rust 1.86). AVX-512 intrinsics are stable from Rust 1.89 |
| `std::simd` (portable SIMD) | Nightly only (`portable_simd`). Do not use in stable code |
| `wide` crate | Portable SIMD types on stable |
| `multiversion` crate | Compiles one function for several feature sets and dispatches at runtime |

```rust
#[cfg(target_arch = "x86_64")]
mod simd {
    use std::arch::x86_64::*;

    /// Scalar reference and fallback: wrapping (mod 2^32) sum.
    pub fn wrapping_sum_scalar(xs: &[i32]) -> i32 {
        xs.iter().fold(0i32, |acc, &x| acc.wrapping_add(x))
    }

    #[target_feature(enable = "avx2")]
    fn wrapping_sum_avx2(xs: &[i32]) -> i32 {
        let (chunks, rest) = xs.as_chunks::<8>();
        let mut acc = _mm256_setzero_si256();                          // safe inside this fn
        for c in chunks {
            // SAFETY: `c` is a valid `[i32; 8]`; loadu has no alignment requirement.
            let v = unsafe { _mm256_loadu_si256(c.as_ptr().cast()) };
            acc = _mm256_add_epi32(acc, v);                            // wraps per lane
        }
        let mut lanes = [0i32; 8];
        // SAFETY: `lanes` is 32 writable bytes; storeu has no alignment requirement.
        unsafe { _mm256_storeu_si256(lanes.as_mut_ptr().cast(), acc) };
        wrapping_sum_scalar(&lanes).wrapping_add(wrapping_sum_scalar(rest))
    }

    pub fn wrapping_sum(xs: &[i32]) -> i32 {
        if is_x86_feature_detected!("avx2") {
            // SAFETY: the CPU supports AVX2, checked on the line above.
            unsafe { wrapping_sum_avx2(xs) }
        } else {
            wrapping_sum_scalar(xs)
        }
    }
}
```

- **Decide the overflow (or rounding) policy first, then implement it in every part**: the vector loop, the horizontal reduction, the remainder, and the scalar fallback. Integer SIMD adds always wrap, while `+` and `iter().sum()` panic on overflow in builds with overflow checks (debug and test by default). Mixing them makes the paths disagree: SIMD reorders the additions, so a checked horizontal sum can panic on input whose sequential sum never overflows, and lane wraparound can hide an overflow the scalar path would catch. Wrapping addition is associative, so the version above returns the same value on every path.
- When overflow must be detected rather than wrapped, widen instead (accumulate `i32` values in `i64` lanes) and check once at the end.
- Test the SIMD path against the scalar reference on the same inputs, including extreme values and lengths that are not a multiple of the lane count, in both debug and release builds.
- Calling a `#[target_feature]` function from code that does not enable the feature is still `unsafe`: the caller vouches for the CPU.
- Do the feature check once outside the hot loop, not per element. A `#[target_feature]` function cannot be inlined into a caller without the feature, so put the whole loop inside it.
- Always keep a scalar fallback.

## Inlining and outlining

What is eligible for inlining across crates:

| Function | Inlinable from another crate? |
|---|---|
| Generic function or method of a generic type | Yes (monomorphized in the caller's crate) |
| Marked `#[inline]` / `#[inline(always)]` | Yes |
| Small non-generic leaf function, no attribute | Yes, automatically (Rust 1.75+, optimized non-incremental builds) |
| Other non-generic function, no attribute | No, unless the build uses LTO |

Guidance:

- In a library crate, put `#[inline]` on small, hot, non-generic public functions (accessors, newtype wrappers, `From`/`Deref` impls). Within one crate the attribute rarely matters.
- `#[inline(always)]` is still only a strong hint. Reserve it for cases confirmed in the assembly and by a benchmark; indiscriminate use bloats code and slows the instruction cache.
- Inlining is not transitive: if `f` calls `g`, inlining `f` does not inline `g`.
- **Outline the cold path** so the hot path stays small enough to inline:

```rust
#[inline]
pub fn get(cache: &[u64], i: usize) -> u64 {
    match cache.get(i) {
        Some(&v) => v,
        None => compute_slow(i),
    }
}

#[cold]
#[inline(never)]
fn compute_slow(i: usize) -> u64 { /* rare, large */ }
```

- `std::hint::cold_path()` (Rust 1.95+) marks a branch as unlikely without extracting a function. `likely`/`unlikely` are not stable.
- `panic!`, `format!`, and error construction inside a hot function inflate it. Move them into a `#[cold]` function.
- `assert!` in a hot loop costs a branch per iteration; use `debug_assert!` when the check is not needed for memory safety.

## Static vs dynamic dispatch

- `dyn Trait` calls are indirect and cannot be inlined, which also blocks vectorization of the calling loop. The cost is the lost optimization, not the indirect jump itself (a predictable indirect call is cheap).
- In hot paths prefer generics (`impl Trait` / `T: Trait`) or, for a closed set of types, an enum with a `match` (the `enum_dispatch` crate generates it).
- `Box<dyn Trait>` adds a heap allocation per object on top of the dispatch. `&dyn Trait` avoids the allocation when the value can live on the caller's stack.
- Hoist dispatch out of loops: one `dyn` call that processes a whole slice beats one `dyn` call per element.
- Generics duplicate code per instantiation. For large generic functions with a thin generic surface, forward to a non-generic inner function to cut code size:

```rust
pub fn read_config<P: AsRef<Path>>(path: P) -> io::Result<Config> {
    fn inner(path: &Path) -> io::Result<Config> { /* large body, compiled once */ }
    inner(path.as_ref())
}
```

## Branches

- Unpredictable data-dependent branches (binary search steps, filters over random data) cost a misprediction each. `std::hint::select_unpredictable(cond, a, b)` (Rust 1.88+) requests a conditional move.
- Branchless arithmetic (`(x > t) as usize`, `min`/`max`, `clamp`) and sorting or partitioning the data beforehand often help more than hints.
- Match the most common case first only after a profile shows the branch matters; the compiler reorders freely.

## Iterator pitfalls

Iterator chains compile to the same code as hand-written loops in most cases. Known exceptions:

- `chain` produces a two-state iterator; a `for` loop over it re-checks the state on every element. Use `for_each`/`fold` on the chain (internal iteration handles each half as its own loop), or write two loops.
- `iter().copied()` over small `Copy` types is easier to optimize than iterating references.
- `filter_map` instead of `filter(..).map(..)` when the filter already computes the mapped value.
- `step_by`, `skip`, and `rev` on complex adapters can defeat vectorization; index a re-sliced array when they do.
- Custom iterators should implement `size_hint` (and `ExactSizeIterator` when exact) so `collect` and `extend` allocate once.
