# Unsafe Rust and FFI Review

Use this checklist for unsafe blocks and functions, raw pointers, unsafe traits,
foreign interfaces, generated bindings, manual layout, and thread-safety claims.

## Establish the Contract

For every unsafe operation, write down:

1. the operation's complete safety preconditions;
2. which earlier checks or type invariants establish each precondition;
3. how long the invariant must remain true;
4. which safe callers can reach the operation;
5. whether panic, cancellation, reentrancy, or callbacks can interrupt it.

An unsafe block should be small and preceded by a `// SAFETY:` explanation. The
comment must describe the local proof, not merely restate the operation. An
`unsafe fn` transfers documented obligations to its caller; it does not make the
function body implicitly correct.

Enable `unsafe_op_in_unsafe_fn` and `clippy::undocumented_unsafe_blocks`. Consider
`clippy::multiple_unsafe_ops_per_block` when it improves proof locality.

## High-Risk Operations

| Operation | Required evidence |
|---|---|
| Raw pointer dereference | Non-null where required, aligned, initialized, in-bounds, live for the access, and compatible with aliasing/provenance rules |
| `slice::from_raw_parts` | Entire range is one allocation, readable and initialized, aligned even for zero length, immutable for the returned lifetime, and no size arithmetic exceeds `isize::MAX` |
| `slice::from_raw_parts_mut` | The immutable requirements plus exclusive access for the returned lifetime |
| `Vec::from_raw_parts` / `String::from_raw_parts` | Pointer, length, and capacity came from the compatible allocator and layout; ownership is transferred exactly once |
| `set_len` | All newly exposed elements are fully initialized and within capacity before any safe observation or drop |
| `MaybeUninit::assume_init` | The value satisfies every validity invariant of the destination type, including discriminants and references |
| `transmute` / `transmute_copy` | Size, alignment, validity, ownership, padding, and lifetime rules all hold; prefer explicit conversions |
| `get_unchecked` / pointer offset | Index arithmetic is in-bounds without wrapping and remains within the allocation |
| `unreachable_unchecked` | The path is impossible for every safe caller and every build configuration |
| `Pin` projection | Pinned fields cannot move or be replaced unless their type permits it |

Never create a reference merely to inspect an untrusted pointer. Constructing an
invalid or misaligned reference is already undefined behavior.

## Rust 2024 Boundaries

- Use `unsafe extern` blocks. Mark an individual imported function `safe` only if
  every Rust caller can satisfy its contract without an unsafe obligation.
- Treat `no_mangle`, `export_name`, and `link_section` as unsafe attributes. Review
  uniqueness, ABI, linker, and global namespace assumptions before writing
  `#[unsafe(...)]`.
- Keep unsafe operations in explicit blocks inside `unsafe fn`.
- Audit `std::env::set_var`, `std::env::remove_var`, and pre-exec hooks according to
  the project's edition and platform. Process-environment mutation is not generally
  safe in a multithreaded process.
- Do not create references to `static mut`. Replace it with ownership,
  synchronization, atomics, or a documented raw-pointer protocol.

## C Strings and Borrowed Pointers

A temporary `CString` remains alive through the statement containing a direct
foreign call. The call below is valid only when the callee finishes using the
pointer before it returns:

```rust
use std::ffi::{c_char, CString, NulError};

unsafe extern "C" fn consume_immediately(_value: *const c_char) {}

fn call() -> Result<(), NulError> {
    let value = CString::new("hello")?;
    // SAFETY: `value` is NUL-terminated and the API does not retain the pointer.
    unsafe { consume_immediately(value.as_ptr()) };
    Ok(())
}
# fn main() {}
```

The vulnerability appears when a pointer outlives its owner—for example, when it
is returned, stored for a later statement, registered as callback state, or
retained by the foreign library. Binding the `CString` fixes only the immediate
statement; its owner must live until the foreign side is finished.

For pointers received from C, a null check is never a complete validation. Foreign
code can lie about alignment, allocation extent, initialization, aliasing, and
lifetime. Encode those facts as an unsafe caller contract or use an owned copy or
opaque-handle API that makes them enforceable.

```rust
use std::slice;

const MAX_INPUT: usize = 1024 * 1024;

/// # Safety
/// For `len > 0`, `ptr` must identify `len` initialized bytes in one live
/// allocation. The memory must remain readable and unmodified for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn inspect(ptr: *const u8, len: usize) -> i32 {
    if len == 0 {
        return 0;
    }
    if ptr.is_null() || len > MAX_INPUT || len > isize::MAX as usize {
        return -1;
    }

    // SAFETY: the foreign caller contract establishes allocation, alignment,
    // initialization, lifetime, and immutability; checks above bound the length.
    let bytes = unsafe { slice::from_raw_parts(ptr, len) };
    process(bytes)
}

fn process(_bytes: &[u8]) -> i32 { 0 }
# fn main() {}
```

The example documents rather than proves pointer validity. If the foreign caller
is adversarial, redesign the boundary; no local check can recover missing
allocation metadata.

## Layout and ABI

- Use `#[repr(C)]` for shared structs and unions. Specify integer widths and avoid
  Rust-only layout assumptions for enums, trait objects, slices, and `bool`.
- Verify alignment, packing, endianness, calling convention, and ownership on every
  supported target. Packed fields require unaligned access and must not be
  referenced normally.
- Do not pass `Vec`, `String`, `Box`, or Rust references through C unless both sides
  use a deliberately specified ABI and allocator protocol.
- Pair every foreign allocation with the matching deallocator. Make ownership
  transfer and double-free prevention explicit.
- Review bindgen output together with the exact headers and compiler flags that
  produced it. Generated declarations do not prove the foreign implementation is
  safe to call.

## Panics and Foreign Unwinding

- A panic must not cross a non-unwinding ABI boundary. `extern "C"` aborts when a
  Rust panic attempts to escape on supported modern toolchains; do not rely on that
  as error handling.
- Convert failures to explicit status codes or owned error objects at the boundary.
- `catch_unwind` catches only unwinding panics, not `panic=abort`, process aborts,
  stack overflow, or undefined behavior. Also review whether partially completed
  foreign state remains valid after a caught panic.
- Use an unwinding ABI only when both languages and toolchains define a compatible
  unwind contract. Foreign exceptions entering Rust through the wrong ABI can be
  undefined behavior.
- Never allow a panic in a destructor during unwinding; a double panic aborts.

## Manual `Send` and `Sync`

An `unsafe impl Send` or `Sync` is a public soundness claim for every safe caller.
Verify:

- the foreign library's thread-safety and reentrancy documentation;
- whether handles are thread-affine or callbacks can occur concurrently;
- whether interior mutation is synchronized;
- whether destruction can race outstanding operations;
- whether fork, signal, or runtime shutdown changes the guarantee.

Prefer a non-`Send` wrapper using marker fields when the guarantee is uncertain.
Do not infer thread safety from a C pointer being opaque.

## Validation

After static review and only under the execution trust gate, consider:

- Miri for supported pure-Rust paths;
- AddressSanitizer for bounds and lifetime bugs;
- MemorySanitizer for uninitialized reads on supported targets;
- ThreadSanitizer for race-prone native integrations;
- property tests or fuzzing around the safe wrapper rather than arbitrary calls to
  an unconstrained foreign API.

Passing a dynamic tool is evidence for exercised paths, not a proof of soundness.
