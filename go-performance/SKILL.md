---
name: go-performance
description: Guides Go performance optimization and performance-focused code review, covering benchmarking with benchstat, pprof and execution-trace profiling, allocation and GC reduction, lock contention, goroutine leaks, runtime tuning (GOGC, GOMEMLIMIT, GOMAXPROCS), and PGO. Use when optimizing Go code for throughput, latency, or memory, diagnosing performance regressions, writing or interpreting Go benchmarks and profiles, tuning GC or container settings, or reviewing Go code for performance pitfalls.
---

# Go Performance

Make Go code faster or leaner with evidence, and review Go code for performance risk across CPU time, allocation rate / GC cost, memory footprint, contention, and I/O.

## Ground Rules

- Never optimize without a measured bottleneck. A benchmark or profile must name the hot spot before code changes.
- Change one thing at a time, then re-measure with `benchstat`. Revert changes that show no significant gain.
- Before recommending a version-dependent feature, read the `go` directive in `go.mod` and run `go version`. Some runtime defaults follow the `go` directive of the main module, not the toolchain. See [Version Gates](#version-gates).
- In reviews, back each finding with evidence (profile line, benchmark delta, or compiler diagnostic). Label unmeasured concerns as hypotheses.
- Prefer the simplest fix. Do not trade readability for an unmeasured gain.

## Workflow

1. **Baseline** - benchmark the current code with allocation stats, 10+ runs.
2. **Classify** - CPU, allocations/GC, memory footprint, contention, or I/O?
3. **Profile** - pick the tool for that class from the table below.
4. **Fix** - apply one targeted change.
5. **Compare** - re-run the same benchmark and compare with `benchstat`.

| Bottleneck | Primary tool | Secondary tool |
|---|---|---|
| CPU time | CPU pprof | execution trace |
| Allocation rate / GC | heap pprof (`alloc_space`), `-benchmem` | escape analysis (`-gcflags=-m`) |
| Memory footprint | heap pprof (`inuse_space`) | `runtime/metrics`, `GODEBUG=gctrace=1` |
| Lock contention | mutex pprof | block pprof |
| Latency, scheduling, off-CPU waits | execution trace | fgprof (wall-clock profile) |
| Goroutine leak | `goroutineleak` pprof | goroutine pprof (`?debug=2`) |

## Benchmarking

```go
func BenchmarkEncode(b *testing.B) {
    input := makeInput() // setup: excluded from timing automatically
    b.ReportAllocs()
    for b.Loop() {
        Encode(input)
    }
}
```

- `b.Loop()` (Go 1.24+) resets the timer on first call and keeps call arguments and results alive. Do not add `b.ResetTimer()` or sink variables.
- The loop condition must be written exactly `b.Loop()`.
- On Go 1.24 and 1.25, `b.Loop()` blocks inlining into the loop body, which can show allocations that production code does not have. Fixed in Go 1.26.
- Before Go 1.24, use `for i := 0; i < b.N; i++` with `b.ResetTimer()` after setup and assign results to a package-level sink.

```bash
go test -run='^$' -bench=BenchmarkEncode -benchmem -count=10 ./pkg > old.txt
# apply the change, then:
go test -run='^$' -bench=BenchmarkEncode -benchmem -count=10 ./pkg > new.txt
benchstat old.txt new.txt   # go install golang.org/x/perf/cmd/benchstat@latest
```

Run both sides on the same quiet machine. Treat a `~` in the `benchstat` delta column as "no measurable change".

## Profiling Quick Reference

```bash
# CPU + allocation profiles from a benchmark (also writes ./pkg.test)
go test -run='^$' -bench=BenchmarkEncode -cpuprofile cpu.prof -memprofile mem.prof ./pkg

# Read profiles as text (works without a browser)
go tool pprof -top -cum -nodecount=30 pkg.test cpu.prof
go tool pprof -list='^example\.com/mod/pkg\.Encode$' pkg.test cpu.prof
go tool pprof -top -sample_index=alloc_space pkg.test mem.prof

# Live service exposing net/http/pprof on a private port
curl -o cpu.prof 'http://localhost:6060/debug/pprof/profile?seconds=30'
curl -o trace.out 'http://localhost:6060/debug/pprof/trace?seconds=5'
```

- Use `-top`, `-list`, and `-peek` to read profiles directly. Offer `go tool pprof -http=localhost:8080 ...` when a person wants the flame graph UI.
- Benchmark heap profiles default to `inuse_space`, which is near-empty after a benchmark. Use `-sample_index=alloc_space`.
- Quote profile URLs; an unquoted `?` is a glob character in some shells.
- Never expose `/debug/pprof` to untrusted networks. Serve it on localhost or an admin-only listener.
- Mutex and block profiles are empty until enabled with `runtime.SetMutexProfileFraction` and `runtime.SetBlockProfileRate`.

For profile modes, diffing, labels, tracing, the flight recorder, leak profiles, and compiler diagnostics, read `references/measurement.md`.

## Code Review Checklists

Treat each row as a prompt to measure, not a rule to apply blindly.

### CPU hot path

| Signal | Risk | Action |
|---|---|---|
| `fmt.Sprintf` / `fmt.Fprintf` in hot loop | Format parsing and reflection per call | `strconv.Append*` into a reused buffer, or `strings.Builder` |
| `regexp.MustCompile` or `template.Parse` inside a function | Recompiled on every call | Compile once at package level |
| `reflect.*` in hot path | Far slower than static code | Cache per-type work, use type switches, or generate code |
| Interface method call in tight loop | Indirect call blocks inlining; arguments may escape | Use concrete types; PGO devirtualizes hot call sites |
| `sort.Slice` / `sort.Sort` | Reflection-based swapper and indirect calls | `slices.Sort` / `slices.SortFunc` |
| `for _, v := range bigStructs` | Copies each element | Index (`for i := range s`) and use `&s[i]` |
| Repeated indexing with provable bounds | Bounds check per access | Hoist one check (`_ = s[n-1]`); verify with `check_bce` |
| `defer` in tiny hot function | Any `defer` makes the function non-inlinable | Only if the profile shows call overhead: unlock explicitly or outline the slow path |

### Allocations and memory

| Signal | Risk | Action |
|---|---|---|
| `s += x` in loop | Quadratic copying, allocation per iteration | `strings.Builder` with `Grow` |
| `append` or `make(map)` without size when size is known | Repeated growth and copying | `make([]T, 0, n)`, `make(map[K]V, n)` |
| Non-pointer value stored in `any` / interface (`fmt` args, `context.WithValue`, `[]any`) | Boxing usually heap-allocates the value | Concrete types or typed APIs on hot paths |
| Function returns `*T` or stores pointers to locals | Value escapes to heap unless inlined | Return `T` by value when small; confirm with `-gcflags=-m` |
| Small subslice or substring of a large buffer kept long-term | Pins the whole backing array | `bytes.Clone`, `slices.Clone`, `strings.Clone` |
| Per-request buffer, encoder, or scratch struct | Allocation per request | `sync.Pool`; reset before reuse; drop oversized items |
| `[]*T`, pointer-rich maps, many tiny long-lived objects | GC traces every pointer | `[]T`, integer indices, pointer-free key/value types |
| `io.ReadAll`, or `json.Decoder.Decode` of one huge document | Whole payload in memory; `Decode` buffers a full value | `io.Copy` for pass-through; decode element by element; bound with `http.MaxBytesReader` |
| `string(b)` / `[]byte(s)` on hot path | Copy and allocation unless the compiler elides it | Check the elision table in the allocations reference |
| `time.After` in a hot `select` loop | New timer and channel per iteration | Reuse a `time.Timer` with `Reset`, or use a context deadline |
| JSON encode/decode dominating a profile | Reflection-driven encoding | Benchmark with real payloads; Go 1.27+ decodes faster; compare alternatives in the I/O reference |

### Concurrency and contention

| Signal | Risk | Action |
|---|---|---|
| Goroutine per item with no bound | Memory blowup, downstream overload | `errgroup.SetLimit`, semaphore, or worker pool |
| Send or receive with no exit path (early return, missing `ctx.Done()`) | Goroutine leak: stack plus everything it references | Buffer the channel or select on `ctx.Done()`; find with the `goroutineleak` profile |
| Hot `sync.Mutex` | Serializes the fast path | Shrink the critical section, shard, or use atomics |
| `sync.RWMutex` with short read sections on many cores | `RLock` still writes a shared cache line | Shard, or publish snapshots via `atomic.Pointer[T]` |
| Channel used as lock or counter | Costlier than `sync.Mutex` / `atomic` | Use the dedicated primitive |
| `sync.Map` as a general-purpose map | Slower than a guarded map outside its niches | Keep for write-once/read-many or disjoint key sets |
| Fields written by different goroutines adjacent in a struct | False sharing | Separate with `cpu.CacheLinePad` after measuring |

### I/O

| Signal | Risk | Action |
|---|---|---|
| `http.Client` / `http.Transport` created per request | No connection reuse | Share one client per configuration |
| Many concurrent requests to one host on default transport | `MaxIdleConnsPerHost` is 2; connection churn | Clone `http.DefaultTransport` and raise it |
| Response body not closed, or closed unread before Go 1.27 | Connection leaked or not reused | Always `Close`; drain first on older toolchains |
| `database/sql` pool left at defaults | 2 idle connections, unlimited open | `SetMaxOpenConns`, `SetMaxIdleConns`, `SetConnMaxLifetime` |
| Many small writes to a file or socket | Syscall per write | `bufio.Writer` and `Flush` |
| Manual read/write copy loop | Bypasses `sendfile`/`splice` fast paths | `io.Copy` |

For patterns and verified examples behind these rows, read `references/allocations-and-data.md` and `references/concurrency-and-io.md`.

## Runtime and Build Tuning

| Knob | Guidance |
|---|---|
| `GOMEMLIMIT` | In a container with a fixed memory limit, set it 5-10% below the limit. The runtime does not read the container memory limit itself. |
| `GOGC` | Default 100. Raise it to trade memory for less GC CPU. Use `GOGC=off` only with `GOMEMLIMIT` and only when the Go process does not share that memory. |
| `GOMAXPROCS` | Leave unset on Go 1.25+ with `go 1.25` or later in `go.mod`; the runtime follows the cgroup CPU limit. On older setups, set it from the CPU limit. |
| PGO | Commit a representative production CPU profile as `default.pgo` in the main package directory; `go build` applies it automatically. Typical gain is 2-14%. |
| `GOAMD64=v3` | Lets the compiler use newer x86-64 instructions when every target CPU supports that level. |

Ballast allocations (`make([]byte, 1<<30)`) are obsolete; use `GOMEMLIMIT`.

For the GC cost model, container CPU details, PGO workflow, inlining, bounds-check elimination, and SIMD, read `references/runtime-and-build.md`.

## Version Gates

Minimum Go version for features this skill relies on. Rows marked *go.mod* also need that version in the main module's `go` directive.

| Go | Performance-relevant change |
|---|---|
| 1.19 | `GOMEMLIMIT` / `debug.SetMemoryLimit` |
| 1.21 | PGO on by default via `default.pgo`; `slices`, `maps`, `clear` |
| 1.22 | Per-iteration loop variables (*go.mod*); PGO devirtualizes more calls |
| 1.23 | `unique` package; unreferenced timers and tickers are collected without `Stop` (*go.mod*) |
| 1.24 | `testing.B.Loop`; Swiss-table maps; faster `sync.Map`; `weak`; `runtime.AddCleanup`; `#cgo noescape` / `nocallback` |
| 1.25 | Container-aware `GOMAXPROCS` (*go.mod*); `trace.FlightRecorder`; slice backing stores stack-allocated more often |
| 1.26 | Green Tea GC by default; `b.Loop` inlining fix; cgo calls ~30% cheaper; faster `io.ReadAll`; `simd/archsimd` experiment (amd64) |
| 1.27 | `goroutineleak` profile; `encoding/json` rebuilt on `encoding/json/v2` (faster decode); HTTP/1 `Body.Close` drains small unread bodies; cheaper small allocations |

For toolchains newer than this table, read `https://go.dev/doc/go1.N` release notes instead of assuming. Details and experiment flags are in `references/runtime-and-build.md`.

## Reference Files

| File | Contents | Load when |
|---|---|---|
| `references/measurement.md` | Benchmark design, `benchstat`, pprof modes and diffing, profiler labels, mutex/block profiles, execution traces, flight recorder, goroutine leak profile, fgprof, compiler diagnostics | Writing benchmarks, collecting or reading any profile or trace, or checking escape/inlining/bounds-check decisions |
| `references/allocations-and-data.md` | Escape analysis, slices, strings and byte conversions, `sync.Pool`, interface boxing, maps, struct layout, false sharing, GC-friendly data layout | The bottleneck is allocation rate, GC cost, or memory footprint |
| `references/concurrency-and-io.md` | Bounded concurrency, goroutine leaks, contention strategies, atomics, `sync.Map`, timers, HTTP client and `database/sql` pools, buffered I/O, JSON | The bottleneck is contention, goroutine growth, network/disk I/O, or serialization |
| `references/runtime-and-build.md` | `GOGC` / `GOMEMLIMIT` model, GC diagnostics, Green Tea GC, huge pages, container `GOMAXPROCS`, PGO workflow, inlining, bounds-check elimination, compiler directives, `GOAMD64`, SIMD, cgo | Tuning GC or container settings, setting up PGO, or doing compiler-level optimization |
