# Runtime Tuning and Build-Level Optimization

GC and scheduler settings, container behavior, PGO, and compiler-level techniques for Go. Self-contained; version notes state the minimum Go release.

## Contents

- [GC cost model](#gc-cost-model)
- [GOMEMLIMIT](#gomemlimit)
- [GC diagnostics](#gc-diagnostics)
- [Green Tea GC](#green-tea-gc)
- [Linux transparent huge pages](#linux-transparent-huge-pages)
- [GOMAXPROCS in containers](#gomaxprocs-in-containers)
- [Profile-guided optimization](#profile-guided-optimization)
- [Inlining](#inlining)
- [Bounds-check elimination](#bounds-check-elimination)
- [Compiler directives](#compiler-directives)
- [CPU feature levels and SIMD](#cpu-feature-levels-and-simd)
- [cgo](#cgo)
- [Experiment flags by version](#experiment-flags-by-version)

## GC cost model

```
Target heap = Live heap + (Live heap + GC roots) * GOGC / 100
```

- `GOGC` (default 100) sets how much new heap may be allocated, relative to live heap, before the next cycle.
- Doubling `GOGC` roughly halves GC CPU cost and doubles heap overhead (the memory above the live heap). Halving it does the reverse.
- GC CPU cost is driven by allocation rate and the size of the pointer-containing live heap. Reducing allocations beats tuning.
- Set at runtime with `debug.SetGCPercent` and `debug.SetMemoryLimit`; both can be changed while the program runs.

## GOMEMLIMIT

A soft limit (Go 1.19+) on total memory managed by the Go runtime. As usage approaches it, the GC runs more often regardless of `GOGC`.

| Situation | Setting |
|---|---|
| Container or VM with a fixed memory limit, Go process is the only tenant | `GOMEMLIMIT` at 90-95% of the limit, `GOGC=100` |
| Same, with spare memory and GC CPU to recover | Raise `GOGC`, or `GOGC=off` so the GC runs only as the limit approaches |
| Memory shared with co-tenant processes or sidecars | Keep a finite `GOGC`; a limit with `GOGC=off` will take all of the shared memory |
| CLI tool, desktop app, or input-proportional memory on unknown machines | No limit |
| Process already running close to its memory limit | No limit; raise the container limit or lower `GOGC` instead |

```bash
# 512 MiB container
GOMEMLIMIT=460MiB ./server
```

- The runtime does not read the container memory limit. Set `GOMEMLIMIT` explicitly, for example from the deployment manifest, or with a library such as `github.com/KimMachineGun/automemlimit`.
- The limit does not cover memory from cgo, `mmap`, or the kernel. Leave headroom for them.
- The limit is soft. When live memory really exceeds it, the runtime caps GC at roughly 50% of CPU (measured over a `2 * GOMAXPROCS` CPU-second window) and lets memory grow past the limit rather than thrash. A sustained ~50% GC CPU share means the limit is too low.
- Heap ballast (`make([]byte, 1<<30)` kept alive to delay GC) is obsolete. Use `GOMEMLIMIT` with a higher `GOGC`.

## GC diagnostics

```bash
GODEBUG=gctrace=1 ./server        # one line per GC cycle on stderr: heap sizes, pause times, CPU share
GODEBUG=schedtrace=1000 ./server  # scheduler state every 1000 ms: run queue lengths, idle Ps
```

Prefer `runtime/metrics` over `runtime.ReadMemStats` in production; it does not stop the world.

| Metric | Meaning |
|---|---|
| `/gc/heap/live:bytes` | Live heap after the last cycle |
| `/memory/classes/total:bytes` | All memory mapped by the runtime (what `GOMEMLIMIT` constrains, minus released memory) |
| `/gc/heap/allocs:bytes` | Cumulative allocated bytes; the rate is the allocation rate |
| `/cpu/classes/gc/total:cpu-seconds` | Cumulative GC CPU; compare with `/cpu/classes/total:cpu-seconds` |
| `/sched/pauses/total/gc:seconds` | Stop-the-world pause distribution caused by GC |
| `/sched/latencies:seconds` | Time goroutines waited runnable before running; high values mean CPU saturation |
| `/sync/mutex/wait/total:seconds` | Cumulative time blocked on mutexes |
| `/sched/gomaxprocs:threads` | Effective `GOMAXPROCS` |

When the GC share of CPU is the problem, reduce allocation rate first, then raise `GOGC` if memory allows.

## Green Tea GC

A redesign of mark and scan that processes small objects page by page for better locality and CPU scaling. The Go team reports 10-40% less GC overhead in GC-heavy programs, and about 10% more on newer amd64 CPUs (Intel Ice Lake, AMD Zen 4, and later) where it scans with vector instructions.

| Go version | Status |
|---|---|
| 1.25 | Opt in at build time: `GOEXPERIMENT=greenteagc` |
| 1.26+ | Default. Opt out at build time with `GOEXPERIMENT=nogreenteagc` while that flag still exists |

No code changes are needed. When moving a GC-heavy service to Go 1.26+, re-baseline GC CPU before retuning `GOGC`.

## Linux transparent huge pages

From the Go GC guide:

- THP can improve throughput for large heaps (1 GiB and above) with little extra memory. Small heaps may use noticeably more memory for no gain.
- When THP is enabled, set `/sys/kernel/mm/transparent_hugepage/defrag` to `defer` or `defer+madvise`.
- Set `/sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none` to `0`. The kernel default can undo the runtime's work of returning memory to the OS. If memory use rose after upgrading to Go 1.21.1 or later, apply this setting first.

## GOMAXPROCS in containers

| Setup | Default `GOMAXPROCS` |
|---|---|
| Go 1.25+ toolchain and `go 1.25` or later in the main module's `go.mod`, on Linux | `min(logical CPUs, cgroup CPU limit)`, re-evaluated periodically as limits change |
| Go 1.25+ toolchain but an older `go` directive | Logical CPU count (the new behavior is off by default) |
| Go 1.24 and earlier | Logical CPU count of the host |

Details of the container-aware default:

- It reads the cgroup CPU *limit* (Kubernetes `resources.limits.cpu`). CPU *requests* are ignored.
- Fractional limits round up, and the result is never below 2. A 500m limit still yields `GOMAXPROCS=2`, so CFS throttling remains possible; check `nr_throttled` in the cgroup's `cpu.stat`.
- Setting the `GOMAXPROCS` environment variable or calling `runtime.GOMAXPROCS(n)` disables both the cgroup default and the periodic updates.
- `GODEBUG=containermaxprocs=0,updatemaxprocs=0` turns the behavior off; `=1` turns it on for a module with an older `go` directive. A `godebug` line in `go.mod` does the same at build time.

On older setups a Go process in a CPU-limited container starts one P per host core and gets throttled. Set `GOMAXPROCS` from the limit in the deployment manifest, or import `go.uber.org/automaxprocs`. Remove `automaxprocs` once the module is on `go 1.25` or later.

Verify with `runtime.GOMAXPROCS(0)` or `/sched/gomaxprocs:threads`.

## Profile-guided optimization

The compiler uses a CPU profile to make better inlining, devirtualization, and layout decisions. The Go team reports 2-14% CPU improvement on representative programs.

1. Build and deploy normally.
2. Collect CPU profiles from production. Take several 30-second profiles at different times and instances.
   ```bash
   curl -o cpu1.pprof 'http://localhost:6060/debug/pprof/profile?seconds=30'
   ```
3. Merge them and store the result as `default.pgo` next to `main.go`:
   ```bash
   go tool pprof -proto cpu1.pprof cpu2.pprof cpu3.pprof > cmd/server/default.pgo
   ```
4. Commit `default.pgo`. `go build` detects it automatically (`-pgo=auto` is the default from Go 1.21).
5. Deploy, confirm the gain, and refresh the profile periodically from the PGO-built binary.

| Fact | Detail |
|---|---|
| Hot-call inlining | Hot call sites get a budget of 2000 instead of 80 |
| Devirtualization | Hot interface calls and indirect function calls become guarded direct calls, which can then be inlined |
| Layout | Hot loop blocks are aligned on amd64 and 386 (Go 1.23+) |
| Scope | Applies to the whole program, including dependencies and the standard library |
| Stale profiles | Tolerated by design; matching is by function name and line offset within the function, so renames and moves between packages lose their optimizations until the next profile |
| Profile source | Production or a realistic load test. Microbenchmark profiles optimize only what the benchmark exercises |
| Merging | Samples are summed, so give each input the same duration |
| Build cost | The first build with a new profile recompiles every package; later builds are cached. Binaries grow slightly |
| Several binaries | `-pgo=<file>` applies one profile to every main package on the command line; build each binary separately with its own profile |
| Check it was applied | `go version -m ./server` lists a `-pgo=` build setting |

Use `-pgo=off` to build a baseline for comparison.

## Inlining

A function is inlined when its cost is at most 80 on the compiler's internal scale (not line count) and it contains nothing that blocks inlining.

```bash
go build -gcflags='-m=2' ./pkg 2>&1 | grep -E 'can inline|cannot inline'
```

| Construct | Effect |
|---|---|
| `defer` | Never inlined (`unhandled op DEFER`) |
| `recover()` | Never inlined |
| `go` statement | Never inlined |
| Loops, `select`, closures, type switches | Inlinable when within budget |
| Each non-inlined call inside the function | Adds 57 to the cost, so a function making two such calls is itself never inlined |
| `//go:noinline` | Forces no inlining; for benchmarks and debugging |

Technique: keep the common case small and move the rare case into a separate function, so the fast path inlines into callers.

```go
func (b *Buf) WriteByte(c byte) {
    if len(b.p) < cap(b.p) { // fast path: inlined into callers
        b.p = append(b.p, c)
        return
    }
    b.writeByteSlow(c) // growth and bookkeeping live here
}
```

Do not remove `defer mu.Unlock()` by default. The cost of `defer` itself is negligible; only the lost inlining matters, and only for tiny functions on a measured hot path.

## Bounds-check elimination

```bash
go build -gcflags='-d=ssa/check_bce/debug=1' ./pkg   # prints each remaining "Found IsInBounds" / "IsSliceInBounds"
```

Give the compiler one proof that covers later accesses:

```go
func le32(b []byte) uint32 {
    _ = b[3] // one check; the four loads below need none
    return uint32(b[0]) | uint32(b[1])<<8 | uint32(b[2])<<16 | uint32(b[3])<<24
}

func sum(a, b []int) (t int) {
    b = b[:len(a)] // proves len(b) == len(a); b[i] needs no check
    for i := range a {
        t += a[i] * b[i]
    }
    return t
}
```

- `for i := range s` and `for _, v := range s` are already check-free for `s`.
- Indexing with a value the compiler cannot bound (map results, struct fields, arithmetic) keeps the check.
- Use `encoding/binary` (`binary.LittleEndian.Uint32`) for byte decoding; it is already written this way and compiles to a single load.

## Compiler directives

| Directive | Purpose | Guidance |
|---|---|---|
| `//go:noinline` | Prevent inlining | Safe; benchmarks and debugging only |
| `//go:nosplit` | Omit the stack-growth check | Runtime-level code only; can overflow the stack |
| `//go:noescape` | Declare that an assembly function's pointer arguments do not escape | Only on bodyless declarations backed by assembly; a wrong claim corrupts memory |
| `//go:linkname` | Reference an unexported symbol in another package | From Go 1.23 the linker rejects new references to standard-library internals not explicitly opened for it; breaks across Go releases |

Do not introduce `nosplit`, `noescape`, or `linkname` in application code for performance.

## CPU feature levels and SIMD

`GOAMD64` selects the x86-64 microarchitecture level the compiler may assume:

| Value | Adds (roughly) | Note |
|---|---|---|
| `v1` (default) | Baseline x86-64 | Runs everywhere |
| `v2` | SSE4.2, POPCNT | |
| `v3` | AVX2, BMI1/2, FMA, LZCNT, MOVBE | Intel Haswell, AMD Excavator and Zen, and later |
| `v4` | AVX-512 | |

- A binary built for a level refuses to start on a CPU without it. Set it only when every deployment target qualifies.
- Gains are workload-specific: bit manipulation, `math.FMA`, and some copy and hashing paths benefit most. Measure.
- `GOARM64` plays the same role on arm64 (for example `GOARM64=v8.1` enables LSE atomics by default).

The Go compiler does not auto-vectorize loops. Options when a profile shows a scalar loop that should be vectorized:

| Option | Availability |
|---|---|
| Standard-library routines already written in assembly (`bytes.IndexByte`, `bytes.Equal`, `strings.Index`, `crypto/*`, `hash/crc32`) | Always; restructure code to call them |
| `simd/archsimd` (architecture-specific vector types such as `Int8x16`) | Experimental, `GOEXPERIMENT=simd`: amd64 in Go 1.26; amd64, arm64, and wasm in 1.27. API unstable |
| `simd` (portable, vector-size-agnostic types) | Experimental, `GOEXPERIMENT=simd`, Go 1.27. API unstable |
| Hand-written or generated assembly (`github.com/mmcloughlin/avo`) | Always; high maintenance cost, assembly functions are never inlined |

Do not ship code that depends on a `GOEXPERIMENT` package without pinning the toolchain version.

## cgo

- Each cgo call has fixed overhead far above a Go call (tens of nanoseconds), and Go 1.26 reduced it by about 30%. Batch work so each call does a lot.
- A goroutine in a long cgo call holds an OS thread. Many concurrent blocking calls create many threads.
- Pointer arguments to C normally force the pointed-to Go memory to escape. From Go 1.24, `#cgo noescape funcName` and `#cgo nocallback funcName` in the cgo preamble let the compiler keep arguments on the stack and skip callback preparation, when those promises are true.
- Memory allocated by C is invisible to the Go GC and to `GOMEMLIMIT`.

## Experiment flags by version

`GOEXPERIMENT` values are set at build time and are removed once a feature graduates. An unknown value fails the build, so remove stale flags when upgrading.

| Flag | Meaning | Valid in |
|---|---|---|
| `greenteagc` / `nogreenteagc` | Opt in / out of Green Tea GC | Opt in: 1.25. Opt out: 1.26 and later while supported |
| `jsonv2` / `nojsonv2` | Opt in / out of the v2 JSON engine | Opt in: 1.25-1.26. Opt out: 1.27 and later while supported |
| `goroutineleakprofile` | Enable the `goroutineleak` profile | 1.26 only; removed in 1.27 where the profile is always available |
| `simd` | Enable `simd/archsimd` (1.26+) and `simd` (1.27+) | 1.26 and later while experimental |
| `nosizespecializedmalloc` | Opt out of size-specialized allocation paths | 1.27 and later while supported |

Check which experiments a binary was built with using `go version -m ./binary`.
