# Allocations, Memory, and Data Layout

Patterns for cutting allocation rate, GC cost, and memory footprint in Go. Self-contained; version notes state the minimum Go release.

## Contents

- [Escape analysis](#escape-analysis)
- [Slices](#slices)
- [Strings and byte slices](#strings-and-byte-slices)
- [Interface boxing](#interface-boxing)
- [Buffer reuse and sync.Pool](#buffer-reuse-and-syncpool)
- [Maps](#maps)
- [Struct layout](#struct-layout)
- [False sharing](#false-sharing)
- [GC-friendly data layout](#gc-friendly-data-layout)
- [Interning, weak pointers, and cleanups](#interning-weak-pointers-and-cleanups)

## Escape analysis

A value that the compiler can prove does not outlive its function stays on the stack and costs the GC nothing. Check decisions instead of guessing:

```bash
go build -gcflags='-m' ./pkg 2>&1 | grep -E 'escapes to heap|moved to heap'
```

| Escape trigger | Fix |
|---|---|
| Returning a pointer to a local from a function that is not inlined | Return by value when the type is small; or let the caller pass a destination |
| Storing a pointer in a heap object, global, map, or channel | Store the value or an index |
| Converting a non-pointer value to an interface | Keep hot paths on concrete types |
| Closure that outlives the frame (`go` statement, stored callback) capturing locals | Captured variables move to the heap; restructure so the hot path has no escaping closure |
| Passing to a function the compiler cannot see through (interface method, function value) | Arguments are assumed to escape; call concrete functions on hot paths |
| `make` with a large or unbounded size | Large backing stores always go to the heap; reuse a buffer |

Slices that do not escape are increasingly stack-allocated: Go 1.25 and 1.26 extended this to `make` with a variable size and to `append` starting from an empty slice, when the result is small. Do not contort code to avoid a small non-escaping slice; measure with `-benchmem` first.

## Slices

```go
// One allocation instead of O(log n) growth steps
out := make([]Item, 0, len(inputs))
for _, in := range inputs {
    out = append(out, convert(in))
}
```

| Need | Use |
|---|---|
| Reserve room for `n` more elements | `s = slices.Grow(s, n)` |
| Reuse a buffer across iterations | `buf = buf[:0]` then `append` |
| Zero a slice or empty a map in place | `clear(s)`, `clear(m)` |
| Keep a small piece of a large buffer | `bytes.Clone(buf[i:j])`, `slices.Clone(s[i:j])` |
| Stop a slice of pointers from pinning removed elements | `slices.Delete` / `clear` the tail (the `slices` functions zero vacated elements from Go 1.22) |

A subslice keeps the whole backing array reachable:

```go
// Pins the entire read buffer for as long as the token lives
func token(buf []byte) []byte { return buf[10:20] }

// Copies 10 bytes; the read buffer can be collected or reused
func token(buf []byte) []byte { return bytes.Clone(buf[10:20]) }
```

The same applies to substrings: `strings.Clone(s[i:j])` detaches a small substring from a large string.

### Append-style APIs

Let callers own the buffer so repeated calls allocate nothing:

```go
func AppendRecord(dst []byte, r Record) []byte {
    dst = strconv.AppendInt(dst, r.ID, 10)
    dst = append(dst, ',')
    dst = append(dst, r.Name...)
    return dst
}

buf = AppendRecord(buf[:0], rec) // reuses buf's capacity
```

The standard library follows this shape: `strconv.Append*`, `fmt.Append*`, `time.Time.AppendFormat`, `binary.Append`.

## Strings and byte slices

```go
var b strings.Builder
b.Grow(n) // one allocation when n is a good estimate
for _, p := range parts {
    b.WriteString(p)
}
s := b.String() // no copy
```

`bytes.Buffer.String()` copies; `strings.Builder.String()` does not.

### Conversion elision

`string(b)` and `[]byte(s)` copy unless the compiler can prove the copy is unobservable:

| Expression (`b []byte`, `s string`) | Allocates? |
|---|---|
| `m[string(b)]` map lookup | No |
| `string(b) == "lit"`, `switch string(b)` | No |
| `"<" + string(b) + ">"` | Only the result; the conversion is free when the concatenation includes a non-empty string literal |
| `string(b) + s` (no literal operand) | Conversion and result both allocate |
| `x := string(b)` where `x` does not escape | No for results up to 32 bytes; yes above that |
| `x := string(b)` where `x` escapes or is stored | Yes |
| `for i, c := range []byte(s)` | No |
| `[]byte(s)` that does not escape and is never written (Go 1.22+) | No |
| `m[string(b)] = v` map assignment | Yes, even when the key already exists; look up first if most keys are present |

For read-only reinterpretation that the compiler cannot elide, `unsafe.String(unsafe.SliceData(b), len(b))` and `unsafe.Slice(unsafe.StringData(s), len(s))` avoid the copy. The bytes must never be modified afterwards, and the source must stay alive. Use only with a profile that justifies it.

## Interface boxing

Converting a non-pointer value to `any` or another interface normally heap-allocates a copy. This hides in:

- `fmt` and logging calls with `...any` parameters
- `context.WithValue`, `sync.Map`, `atomic.Value`, `container/list`
- `[]any` and `map[string]any` payloads
- `errors` created per call: prefer package-level sentinel errors on hot paths

The allocation is avoided for constants, zero-sized values, integers below 256, and interface values that provably do not escape. Pointers are stored directly and never box.

## Buffer reuse and sync.Pool

```go
// Largest buffer worth keeping. One huge request must not pin memory in the pool forever.
const maxPooledCap = 64 << 10

var bufPool = sync.Pool{New: func() any { return new(bytes.Buffer) }}

func render(w io.Writer, v View) error {
    buf := bufPool.Get().(*bytes.Buffer)
    buf.Reset()
    defer func() {
        if buf.Cap() <= maxPooledCap {
            bufPool.Put(buf)
        }
    }()
    v.writeTo(buf)
    _, err := w.Write(buf.Bytes())
    return err
}
```

| Rule | Reason |
|---|---|
| Pool only objects that dominate the allocation profile | A pool adds per-P bookkeeping and complexity |
| Store pointers (`*bytes.Buffer`, `*[]byte`) | Putting a slice header or struct value boxes it and allocates on every `Put` |
| Reset on `Get` or before `Put`, consistently | Prevents data from one request leaking into another |
| Drop items that grew past a cap | Otherwise one outlier keeps large buffers alive indefinitely |
| Never retain a reference after `Put` | Another goroutine may already be using the object |
| Do not rely on items surviving | The pool is emptied across GC cycles; `New` must always work |

For a `[]byte` pool, store `*[]byte`, and write the resliced value back before `Put`:

```go
bp := pool.Get().(*[]byte)
buf := (*bp)[:0]
buf = AppendRecord(buf, rec)
use(buf)
*bp = buf
pool.Put(bp)
```

## Maps

- Pass a size hint when the final size is known or estimable: `make(map[K]V, n)`.
- `clear(m)` empties a map and keeps its storage for reuse.
- Neither `delete` nor `clear` returns a map's memory. Replace a map that had a large transient peak with a new one.
- Map values cannot be modified in place: `v := m[k]; v.n++; m[k] = v` hashes twice and copies the value twice. Store `*V` when large values are updated often.
- Maps whose key and value types contain no pointers are cheaper for the GC to scan.
- From Go 1.24 the builtin map is a Swiss table. Old rules of thumb such as "use a sorted slice instead of a map below 50 elements" no longer hold in general: a linear scan can win for a handful of elements, and beyond that the map usually wins, especially with string keys. Benchmark with real key types before replacing a map.

## Struct layout

Fields are aligned to their own size, so ordering changes the struct size:

```go
type Loose struct { // 24 bytes on 64-bit
    a bool  // 1 + 7 padding
    b int64 // 8
    c bool  // 1 + 7 padding
}

type Tight struct { // 16 bytes
    b int64 // 8
    a bool  // 1
    c bool  // 1 + 6 padding
}
```

- Order fields from largest to smallest alignment only for types with very many live instances. For everything else, keep the order that reads best.
- `go run golang.org/x/tools/go/analysis/passes/fieldalignment/cmd/fieldalignment@latest ./...` reports structs that could be smaller. Its suggested order is the most compact, not necessarily the fastest, and can place independently written fields on one cache line.
- Placing pointer-containing fields first shortens the prefix the GC must scan.
- Check sizes with `unsafe.Sizeof` in a test rather than by hand.

## False sharing

Goroutines writing different variables that share a cache line slow each other down even without a lock.

```go
import "golang.org/x/sys/cpu"

type Stats struct {
    reads  atomic.Int64
    _      cpu.CacheLinePad // keeps writes off the cache line that holds reads
    writes atomic.Int64
}
```

- `cpu.CacheLinePad` is sized per architecture (64 bytes on amd64, 128 on arm64). Do not hard-code 64.
- Per-shard structs in a slice need padding too, or adjacent shards share a line.
- Padding costs memory. Add it only when a parallel benchmark (`b.RunParallel`, `-cpu=1,N`) shows scaling that it fixes.

## GC-friendly data layout

GC mark cost follows the amount of live memory that contains pointers, not the number of allocations made.

| Instead of | Prefer | Effect |
|---|---|---|
| `[]*T` for owned elements | `[]T` | One allocation, contiguous, no per-element pointer |
| Pointers between nodes | Integer indices into a slice | The slice becomes pointer-free if the rest of `T` is |
| `map[string]*T` with millions of entries | `map[uint64]T` or a sorted `[]T` with pointer-free `T` | The GC does not scan the contents |
| Many small long-lived objects | Batch-allocate in slabs (`make([]T, n)`) | Fewer objects to track |
| Long-lived `string` fields with few distinct values | `unique.Handle[string]` or small integer IDs | Deduplicated storage, cheap comparison |

Shrinking the live heap lowers the cost of every GC cycle, because each cycle marks less.

## Interning, weak pointers, and cleanups

`unique` (Go 1.23+) canonicalizes comparable values. Handles compare by pointer, and unused canonical values are collected automatically:

```go
type Span struct {
    Service unique.Handle[string] // millions of spans, a few hundred service names
}

s := Span{Service: unique.Make(name)}
same := s.Service == other.Service // pointer comparison
str := s.Service.Value()
```

`weak.Pointer[T]` (Go 1.24+) references a value without keeping it alive. `Value()` returns nil after collection. Use it for caches and canonicalization maps whose entries should disappear when nothing else holds them:

```go
wp := weak.Make(obj)
if p := wp.Value(); p != nil {
    // still alive
}
```

`runtime.AddCleanup(ptr, fn, arg)` (Go 1.24+) replaces `runtime.SetFinalizer`. Unlike finalizers, cleanups work with cycles, allow several per object, and do not delay freeing the object. `arg` must not reference `ptr`, or the object is never collected.
