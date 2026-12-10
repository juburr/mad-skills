# Allocation, Data Structures, and Memory Layout

Use when a profile shows time in `malloc`/`free`/`realloc`/`memcpy`, when a heap profiler shows churn, or when choosing collections for a hot path.

## Contents

- Reducing allocation count
- Small-buffer and inline types
- Arenas
- String interning
- Global allocator
- Hashing
- Map and set alternatives
- Type sizes
- Memory layout

## Reducing allocation count

| Pattern | Cost | Replacement |
|---|---|---|
| Growing a collection of known size | Repeated realloc + copy | `with_capacity(n)`, or `reserve(n)` once the size is known |
| `Vec::new()` / `String::new()` inside a loop | One allocation per iteration | Hoist it out, `.clear()` each iteration (capacity is kept) |
| Function returns a fresh `Vec` on every call | One allocation per call | Take `&mut Vec<T>` as an out-parameter, or return `impl Iterator` |
| `a = b.clone()` | Drops `a`'s buffer, allocates a new one | `a.clone_from(&b)` |
| `.collect::<Vec<_>>()` only to iterate again | Intermediate allocation | Keep chaining, or `extend` into an existing collection |
| `x.to_string()` / `format!` to build a key or compare | Temporary `String` | Compare as `&str`; `write!` into a reused buffer |
| `String`/`Vec` cloned to share read-only data | Deep copy per clone | `Arc<str>` / `Arc<[T]>` (clone is a refcount bump), or borrow |
| Sometimes-borrowed, sometimes-owned data | Always allocating | `Cow<'a, str>` |
| `Rc`/`Arc`/`Box` around values that are rarely shared | Allocation per value | Store inline |

`clone_from` details: `Vec`, `String`, and `VecDeque` reuse the destination buffer whenever capacity suffices. `Box<[T]>` reuses it only when the lengths are equal, and `HashMap`/`HashSet` only when the table sizes match; otherwise they reallocate. Clippy's `assigning_clones` (pedantic) finds candidates.

`Vec` never shrinks on its own. A long-lived buffer that once held a huge input keeps that capacity; call `shrink_to` when peak memory matters.

## Small-buffer and inline types

Measure the length distribution first (a histogram from `eprintln!` or a debug counter). These types only win when most instances fit inline.

| Crate | Type | Behavior |
|---|---|---|
| `smallvec` | `SmallVec<[T; N]>` (1.x) / `SmallVec<T, N>` (2.x) | Inline up to N, then spills to the heap |
| `arrayvec` | `ArrayVec<T, N>` | Fixed capacity, never allocates; `push` panics when full, `try_push` returns `Err` |
| `tinyvec` | `TinyVec<[T; N]>` | Like `SmallVec`, 100% safe code, requires `T: Default` |
| `compact_str` | `CompactString` | Same size as `String` (24 bytes), up to 24 bytes inline, mutable |
| `smol_str` | `SmolStr` | Immutable, O(1) clone, 23 bytes inline |
| `thin-vec` | `ThinVec<T>` | One pointer wide; shrinks structs that hold mostly-empty vectors |

Costs to weigh:

- Every `SmallVec` access checks inline-vs-heap, so element access is slightly slower than `Vec`.
- A large inline capacity makes the type expensive to move and bloats every enclosing struct.
- A `SmallVec` that usually spills is strictly worse than a `Vec`.

## Arenas

Use for many short-lived objects that die together: AST/IR nodes, per-request scratch data, graph construction.

```rust
use bumpalo::{collections::Vec as BumpVec, Bump};

let mut arena = Bump::new();
for request in requests {
    {
        let mut items = BumpVec::new_in(&arena);            // feature "collections"
        items.extend(request.ids.iter().copied());
        let label = bumpalo::format!(in &arena, "req-{}", request.id);
        handle(&items, &label);
    }
    arena.reset();   // O(1): keeps the chunk, next iteration allocates into the same memory
}
```

- `bumpalo` does not run `Drop` for arena-allocated values. Do not put types that own heap memory or other resources (`String`, `Vec`, file handles) in it unless they are wrapped in `bumpalo::boxed::Box`; use `bumpalo::collections` instead.
- `typed-arena` (`Arena<T>`) holds one type and does run `Drop`.
- The standard allocator API (`Vec::new_in`, `Box::new_in`, `std::alloc::Allocator`) is stable from Rust 1.100. `bumpalo`'s own `allocator_api` feature still requires nightly; rely on `bumpalo::collections` on stable.
- Arena references carry the arena's lifetime. Expect a lifetime parameter on every type that holds one.

## String interning

When the same strings repeat many times (identifiers, tags, column names), store each once and pass integer keys:

```rust
use lasso::{Rodeo, Spur};

let mut interner = Rodeo::default();
let a: Spur = interner.get_or_intern("status");
let b: Spur = interner.get_or_intern("status");
assert_eq!(a, b);                         // integer compare, no string hashing
let text: &str = interner.resolve(&a);
```

`Spur` is 4 bytes (and so is `Option<Spur>`) versus 24 for `String`. Use `ThreadedRodeo` across threads. `string-interner` is an alternative with the same model.

## Global allocator

Swap the allocator when a profile shows significant time inside `malloc`/`free`, when many threads allocate concurrently, or when targeting musl. Otherwise expect little change.

```rust
// cargo add mimalloc
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;
```

```rust
// cargo add tikv-jemallocator
#[cfg(not(target_env = "msvc"))]
#[global_allocator]
static GLOBAL: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;
```

- Only the final binary crate may declare `#[global_allocator]`. Never add one in a library.
- **musl**: its built-in allocator takes a global lock and collapses under multi-threaded allocation (a 7x slowdown in one published real-world benchmark, far worse in synthetic ones). Always benchmark an alternative allocator for static/Alpine builds.
- **jemalloc runtime options**: the crate prefixes jemalloc symbols by default, so the environment variable is `_RJEM_MALLOC_CONF`, not `MALLOC_CONF` (which is silently ignored). `MALLOC_CONF` applies only with the `unprefixed_malloc_on_supported_platforms` feature. Check that options took effect with `_RJEM_MALLOC_CONF=stats_print:true`.
- **Huge pages**: `_RJEM_MALLOC_CONF="thp:always,metadata_thp:always"` can cut TLB misses for large heaps. It needs transparent huge pages set to `madvise` or `always` on the host, raises RSS, and can regress small workloads.
- **jemalloc page size** is fixed at build time. A binary built on a 4K-page host aborts with `Unsupported system page size` on 16K/64K-page kernels (Asahi Linux, Raspberry Pi 5, some aarch64 servers). Set `JEMALLOC_SYS_WITH_LG_PAGE=16` when building for those targets.
- Remove or `cfg`-gate the allocator when running a heap profiler that installs its own (`dhat`).

## Hashing

`std::collections::HashMap` defaults to SipHash-1-3: resistant to HashDoS, slow for short keys. Change the hasher only when hashing shows up in a profile.

| Hasher | Crate | Notes |
|---|---|---|
| foldhash | `foldhash` | Fast general-purpose default; randomly seeded per process; the default hasher of the `hashbrown` crate |
| Fx | `rustc-hash` | Very fast for integers and short keys; fixed seed, no DoS resistance at all |
| aHash | `ahash` | Uses AES instructions only when compiled with them enabled (`-C target-cpu=native` or `+aes`); otherwise a multiply-based fallback |
| identity | `nohash-hasher` | Keys that are already uniformly random integers |

```rust
use std::collections::HashMap;

type FastMap<K, V> = HashMap<K, V, foldhash::fast::RandomState>;
let mut counts: FastMap<u64, u32> = FastMap::default();   // `new()` exists only for the default hasher

use rustc_hash::FxHashMap;
let mut ids: FxHashMap<u32, u32> = FxHashMap::default();
```

- None of these resist a determined HashDoS attacker. Keep SipHash for maps keyed by attacker-controlled input (HTTP headers, user-supplied JSON keys) and say so in a comment when switching.
- Enforce the choice project-wide with Clippy's `disallowed_types` (`clippy.toml`: `disallowed-types = ["std::collections::HashMap", "std::collections::HashSet"]`).
- Look up once: `map.entry(k).or_default()` instead of `contains_key` + `insert`.
- `entry` needs an owned key, so with `String` keys it allocates on every lookup. With std, probe by reference first and allocate only on a miss; `hashbrown::HashMap::entry_ref(&str)` does the same in one lookup:

```rust
match map.get_mut(key) {                       // key: &str, no allocation on a hit
    Some(count) => *count += 1,
    None => { map.insert(key.to_owned(), 1); }
}
```
- Iterating a `HashMap` visits every bucket: O(capacity), not O(len). A map that once held millions of entries stays slow to iterate after `clear`/`retain` until `shrink_to_fit`.
- Derived `Hash` on large structs hashes every field. Hash a precomputed ID instead when one exists.

## Map and set alternatives

| Situation | Structure |
|---|---|
| Dense small-integer keys | `Vec<T>` / `Vec<Option<T>>` indexed by key; no hashing at all |
| Fewer than a few dozen entries | `Vec<(K, V)>` with linear scan, or sorted + `binary_search_by_key` |
| Built once, queried many times | Sorted `Vec` + binary search; `phf` for compile-time string maps |
| Ordered iteration or range queries | `BTreeMap` / `BTreeSet` |
| Insertion order with O(1) lookup | `indexmap::IndexMap` (also iterates in O(len)) |
| Set of enum variants or small integers | Bitflags (`bitflags`, `enumflags2`) or a fixed bitset |
| Membership over `u32` IDs | `roaring::RoaringBitmap` or a plain bitset |

Also: `Vec::swap_remove` is O(1) where `remove` is O(n); `sort_unstable` avoids the allocation `sort` makes; `VecDeque` for queue behavior instead of `Vec::remove(0)`.

## Type sizes

Moving or copying a type larger than 128 bytes compiles to a `memcpy` call. Hot types (elements of big vectors, enum messages, values passed through channels) are worth shrinking.

- Find outliers on nightly: `RUSTFLAGS=-Zprint-type-sizes cargo +nightly build --release` (the `top-type-sizes` crate summarizes the output).
- An enum is as large as its largest variant. Box the rare large variant (Clippy `large_enum_variant`, on by default).
- `Box<[T]>` and `Box<str>` are 16 bytes versus 24 for `Vec<T>`/`String` when the data will not grow.
- Use `u32` indices instead of `usize` or pointers in large graphs and tables.
- `Option<Box<T>>`, `Option<&T>`, `Option<NonZero<u32>>`, and `Option<NonNull<T>>` cost no extra space. Use `NonZero*` for IDs that are never zero.
- `async fn` futures store every local that lives across an `.await`; a large buffer on the stack there makes the future large. Clippy `large_futures` (pedantic) flags them; `Box::pin` the offender.
- Pin a size once it is optimized:

```rust
const _: () = assert!(size_of::<Token>() <= 16);
```

## Memory layout

- The default `repr(Rust)` reorders fields to minimize padding. `repr(C)` keeps declaration order: use it only for FFI or a fixed layout, and then order fields from largest alignment to smallest.
- `repr(packed)` produces unaligned fields and worse code. Reserve it for wire/disk formats.
- **Hot/cold splitting**: keep fields touched in the hot loop together and move rarely-read data behind a `Box` or into a parallel `Vec`, so more hot elements fit per cache line.
- **Struct of arrays**: when a loop reads one or two fields of many elements, store each field in its own `Vec`. This raises cache density and lets the loop auto-vectorize. Keep array-of-structs when most fields are used together.

```rust
struct Particles {            // SoA: a position update never loads `mass` or `metadata`
    x: Vec<f32>,
    vx: Vec<f32>,
    mass: Vec<f32>,
}

fn step(p: &mut Particles, dt: f32) {
    for (x, vx) in p.x.iter_mut().zip(&p.vx) {
        *x += vx * dt;
    }
}
```

- Prefer indices into contiguous `Vec`s over `Box`/`Rc` pointer graphs (linked lists, trees of boxes): traversal becomes sequential memory access instead of pointer chasing.
