# Input, Parsing, and Resource Safety

Use this checklist for arithmetic, casts, indexing, deserialization, parsers,
compression, regex, recursion, collections, and other attacker-influenced work.

## Define Limits Before Parsing

Apply limits at the earliest boundary and propagate them through every layer:

- encoded bytes and decompressed bytes;
- nesting or recursion depth;
- string, collection, and map entry counts;
- numeric magnitude and allocation size;
- CPU time, regex/program complexity, and parser steps;
- concurrent operations and queued work.

A per-item limit does not replace a total limit. An input containing many legal
items can still exhaust memory, CPU, file descriptors, or inodes.

## Arithmetic and Conversions

Cargo's default release profile disables integer overflow checks for many
operations, but profiles and compiler flags can change that behavior. Do not make
security depend on whether overflow happens to panic.

- Use `checked_add`, `checked_mul`, and related methods for sizes, offsets,
  financial values, quotas, and attacker-controlled arithmetic.
- Use `saturating_*` only when clamping is the intended security behavior.
- Use `wrapping_*` only when modular arithmetic is part of the algorithm.
- Treat division, remainder, shifts, negation, and absolute value as checked
  operations too; edge cases are not limited to `+` and `*`.
- Replace truncating `as` casts at trust boundaries with `TryFrom`/`TryInto` and
  handle failure. Review signedness and pointer-width changes across targets.
- Perform bounds checks before allocation and after every size transformation.

Enabling `overflow-checks = true` in release profiles is useful defense in depth,
but a resulting panic can still be a denial of service.

## Panic and Termination Paths

Review `.unwrap()`, `.expect()`, indexing, assertions, `unreachable!`, parsing,
channel sends, lock poisoning, integer division, and allocation assumptions on
attacker-reachable paths.

- Prefer typed errors and `?` at recoverable boundaries.
- Use `.get()` for untrusted indices.
- Do not replace a meaningful error with a default that weakens authorization or
  validation.
- Treat process abort, OOM, stack overflow, and `panic=abort` as outside
  `catch_unwind`. Stack-overflow behavior is platform-dependent and commonly
  terminates the process.
- Never panic from `Drop`, especially while another panic may be unwinding.

Panics in isolated tasks or handlers can still lose work, poison shared state,
restart workers repeatedly, or become an availability attack.

## Recursion and Nested Data

- Set an explicit depth budget before descending.
- Prefer iterative traversal where input can be deeply nested.
- Account for both parser recursion and recursive destruction of a successfully
  constructed value.
- Do not disable a serializer's recursion limit for untrusted input without a
  replacement bound.
- Ensure error formatting and logging do not recursively walk the same hostile
  structure.

## Deserialization

Serde provides data mapping, not a complete validation policy.

- Bound the input before deserialization and configure format-specific limits for
  allocation, depth, and container length where available.
- Validate semantic invariants after decoding: ranges, relationships, canonical
  forms, authorization context, and duplicate-key policy.
- Use `#[serde(deny_unknown_fields)]` when accepting extra fields would be unsafe.
  Apply versioning deliberately when compatibility requires unknown fields.
- Review custom `Deserialize` implementations and visitor methods for unchecked
  lengths, recursive calls, and partial initialization.
- Treat binary formats that encode collection lengths as allocation-bomb surfaces.

Do not recommend a replacement format solely because another crate is
unmaintained. Check live advisories and maintenance for the exact resolved
version. Zero-copy and archived formats can expose memory-safety bugs in checked
APIs; verify validation guarantees before accepting hostile bytes.

### Untagged Enums

`#[serde(untagged)]` tries variants in declaration order. Struct variants ignore
unknown fields by default, so overlapping shapes can silently select a less
restrictive variant:

```rust
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(untagged)]
enum Subject {
    Basic { id: u64 },
    Privileged { id: u64, privileged: bool },
}
```

An object containing both `id` and `privileged` may match `Basic` first unless the
shape is made strict. Prefer an explicitly tagged enum. If untagged input is
required, make variants non-overlapping, deny unexpected fields, and test every
ambiguous shape and variant order.

## Regex and User-Defined Patterns

- Rust's `regex` crate avoids catastrophic backtracking, but large patterns and
  large haystacks still consume bounded-but-significant resources. Configure size
  and DFA cache limits for user-supplied patterns.
- Treat backtracking engines such as `fancy-regex` as ReDoS surfaces. Bound input,
  pattern complexity, and execution time or reject user-defined patterns.
- Review replacement strings and capture expansion separately from matching.
- Do not assume glob, routing, or parser-combinator libraries share `regex`'s
  complexity guarantees.

## Compression and Streaming

- Enforce both compressed-input and decompressed-output limits.
- Count bytes after all decoding layers, not only the `Content-Length` header.
- Reject output exceeding a limit. `Read::take(limit)` alone silently reports EOF
  at the limit and can create a truncated value that appears successful; read up
  to `limit + 1` or use an API that signals overflow.
- Bound item count and expansion ratio in addition to total bytes.
- Stream where possible, but remember that an unbounded stream is still unbounded
  work. Apply deadlines and cancellation.

## Collections, Queues, and Cardinality

- Validate declared lengths before `with_capacity`, `reserve`, or collection
  construction.
- Use checked multiplication when converting element counts to byte sizes.
- Bound uniqueness work: hostile map keys can create large state even with a small
  encoded input.
- Bound channels, task creation, connection pools, and retry queues. Backpressure
  must eventually reject or shed work.
- Review caches for attacker-controlled keys, eviction behavior, and tenant
  isolation.

## Validation Strategy

Test at each boundary:

- exactly at, below, and above every limit;
- maximum numeric values and failed conversions;
- empty, truncated, duplicate, deeply nested, and non-canonical inputs;
- decompression expansion and many-small-item cases;
- error paths under cancellation and partial reads.

Use property tests and fuzzing only after satisfying the execution trust gate.
Seed regression tests with minimized inputs for every confirmed bug.
