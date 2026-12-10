# Measurement: Benchmarks, Profiles, Traces, Compiler Diagnostics

How to produce and read performance evidence for Go code. Self-contained; version notes state the minimum Go release.

## Contents

- [Benchmark design](#benchmark-design)
- [Running and comparing](#running-and-comparing)
- [pprof](#pprof)
- [Heap profile modes](#heap-profile-modes)
- [Mutex and block profiles](#mutex-and-block-profiles)
- [Goroutine and leak profiles](#goroutine-and-leak-profiles)
- [Execution traces and the flight recorder](#execution-traces-and-the-flight-recorder)
- [Wall-clock profiling](#wall-clock-profiling)
- [Compiler diagnostics](#compiler-diagnostics)

## Benchmark design

```go
func BenchmarkParse(b *testing.B) {
    for _, size := range []int{64, 4096, 1 << 20} {
        input := makeInput(size)
        b.Run(fmt.Sprintf("size=%d", size), func(b *testing.B) {
            b.SetBytes(int64(size)) // adds MB/s to the output
            b.ReportAllocs()
            for b.Loop() {
                Parse(input)
            }
        })
    }
}
```

| Rule | Reason |
|---|---|
| Use `for b.Loop()` on Go 1.24+ | Timer management is automatic and the benchmark function runs once per measurement, so expensive setup is not repeated |
| Write the condition exactly as `b.Loop()` | The keep-alive of arguments and results applies only to statements directly inside that loop |
| Benchmark realistic sizes with `b.Run` sub-benchmarks | Constant or tiny inputs let the compiler fold work away and hide scaling behavior |
| Use `b.RunParallel` for code that contends | Single-goroutine benchmarks cannot show lock or cache-line contention |
| Use `b.ReportMetric(v, "unit")` for domain metrics | `benchstat` compares custom units too |
| Never mix `b.Loop()` and a `b.N` loop in one benchmark | Documented as unsupported |

Go 1.24 and 1.25 only: `b.Loop()` prevents inlining of calls in the loop body, which can report allocations and time that inlined production code does not pay. If a result looks wrong on those versions, compare against a `b.N` loop or move to Go 1.26+.

Pre-1.24 form:

```go
var sink Result

func BenchmarkParse(b *testing.B) {
    input := makeInput(4096)
    b.ReportAllocs()
    b.ResetTimer()
    for i := 0; i < b.N; i++ {
        sink = Parse(input) // sink defeats dead-code elimination
    }
}
```

## Running and comparing

```bash
go install golang.org/x/perf/cmd/benchstat@latest

go test -run='^$' -bench=. -benchmem -count=10 ./pkg > old.txt
# apply the change
go test -run='^$' -bench=. -benchmem -count=10 ./pkg > new.txt
benchstat old.txt new.txt
```

| Flag | Use |
|---|---|
| `-run='^$'` | Skip unit tests so they do not add noise or time |
| `-count=10` | `benchstat` needs at least 6 samples per side to report a 95% confidence interval |
| `-benchtime=2s` or `-benchtime=1000x` | Longer or fixed-iteration runs for noisy or very fast benchmarks |
| `-cpu=1,4,16` | Run at several `GOMAXPROCS` values to expose scaling problems |
| `-benchmem` | Report `B/op` and `allocs/op` (same as `b.ReportAllocs()` for every benchmark) |

Reading `benchstat`:

- `~` in the delta column means the difference is not statistically significant. Do not claim a win.
- Compare `allocs/op` and `B/op` as well as `sec/op`; allocation changes are deterministic and need fewer runs.
- Keep both result files from the same machine, power state, and load. Do not compare numbers across machines.

To compare the working tree against another revision, build one test binary per revision and alternate them, so drift in machine load hits both sides equally. Build the base in a separate worktree so the working tree is never touched:

```bash
base=$(mktemp -d)
git worktree add --detach "$base" main   # any base ref: a branch, tag, or commit
out=$PWD
(cd "$base" && go test -c -o "$out/old.test" ./pkg)
go test -c -o new.test ./pkg             # current working tree, committed or not
git worktree remove "$base"

for i in 1 2 3 4 5 6 7 8 9 10; do
  ./old.test -test.run='^$' -test.bench=. -test.benchmem >> old.txt
  ./new.test -test.run='^$' -test.bench=. -test.benchmem >> new.txt
done
benchstat old.txt new.txt
```

Delete `old.test`, `new.test`, and the result files afterwards so they are not committed.

## pprof

Collect:

```bash
# From a benchmark. Also leaves the test binary (pkg.test) in the current directory.
go test -run='^$' -bench=BenchmarkParse -cpuprofile cpu.prof -memprofile mem.prof ./pkg

# From a running service
curl -o cpu.prof  'http://localhost:6060/debug/pprof/profile?seconds=30'
curl -o heap.prof 'http://localhost:6060/debug/pprof/heap'
```

Read as text:

```bash
go tool pprof -top -nodecount=30 pkg.test cpu.prof          # hottest functions by self time
go tool pprof -top -cum -nodecount=30 pkg.test cpu.prof     # by cumulative time
go tool pprof -list='Parse' pkg.test cpu.prof               # per-line cost; regex on function name
go tool pprof -peek='Parse$' pkg.test cpu.prof              # callers and callees
go tool pprof -top -diff_base=old.prof pkg.test new.prof    # what changed between two profiles
```

Interactive UI for people: `go tool pprof -http=localhost:8080 pkg.test cpu.prof`. From Go 1.26 it opens on the flame graph view.

Avoid `-http=:0`: pprof listens on a random port but prints and opens `localhost:0`. Use an explicit port, or `-http=localhost:` to let pprof choose one and report it.

### Exposing profiles from a service

```go
import _ "net/http/pprof" // registers on http.DefaultServeMux

go func() {
    log.Println(http.ListenAndServe("localhost:6060", nil))
}()
```

- Serve pprof on localhost or a separate admin listener. Profiles expose source paths, command lines, and memory contents.
- If the application serves `http.DefaultServeMux` publicly, the blank import exposes pprof publicly. Register the handlers from `net/http/pprof` on a private mux instead.
- From Go 1.22 the default registrations match only `GET` requests.

### Attributing cost with labels

```go
pprof.Do(ctx, pprof.Labels("tenant", tenantID, "route", route), func(ctx context.Context) {
    handle(ctx, req)
})
```

```bash
go tool pprof -tags cpu.prof                          # label keys and value distribution
go tool pprof -top -tagfocus=tenant=acme cpu.prof     # only samples carrying that label
```

Goroutines started inside `pprof.Do` inherit the labels. Keep label cardinality low.

## Heap profile modes

Select with `-sample_index=<mode>`:

| Mode | Shows | Use for |
|---|---|---|
| `inuse_space` (default) | Bytes live as of the last GC | Memory footprint, leaks |
| `inuse_objects` | Live object count | GC scan cost from many small objects |
| `alloc_space` | Total bytes allocated since start | Allocation-rate hot spots |
| `alloc_objects` | Total allocation count | Finding `allocs/op` sources |

- Heap profiles are sampled, by default about one sample per 512 KiB allocated (`runtime.MemProfileRate`). For exact attribution in a benchmark add `-memprofilerate=1`.
- A benchmark's heap profile is written after the run, so `inuse_*` is usually near zero. Use `alloc_*`.
- For leaks, take two heap profiles minutes apart and compare with `-diff_base`.

## Mutex and block profiles

Both are off by default in a running program.

| Profile | Enable | Measures |
|---|---|---|
| mutex | `runtime.SetMutexProfileFraction(n)` | Time goroutines spent waiting on contended `sync.Mutex` / `RWMutex`, attributed to the unlocker; samples 1 in `n` events |
| block | `runtime.SetBlockProfileRate(ns)` | Time blocked on channels, `select`, mutexes, `sync.Cond`, `WaitGroup`; about one sample per `ns` nanoseconds blocked |

- `SetBlockProfileRate(1)` records every event and is expensive. Use a coarse rate in production and set `0` to disable.
- `go test -mutexprofile mutex.prof -blockprofile block.prof` enables both for a benchmark. Pair with `-cpu` above 1 or `b.RunParallel`, otherwise there is nothing to contend.
- Block profiles include intentional waiting (idle workers on a channel). Mutex profiles are the cleaner signal for lock contention.

## Goroutine and leak profiles

```bash
curl 'http://localhost:6060/debug/pprof/goroutine?debug=1'       # stacks grouped with counts
curl 'http://localhost:6060/debug/pprof/goroutine?debug=2'       # every goroutine, with wait reason and duration
curl 'http://localhost:6060/debug/pprof/goroutineleak?debug=1'   # goroutines that can never be unblocked
```

`goroutineleak` reports goroutines blocked on a channel, mutex, or `sync.Cond` that is unreachable from any runnable goroutine. It costs nothing unless collected.

| Go version | How to get it |
|---|---|
| 1.27+ | Always available: `pprof.Lookup("goroutineleak")` and the HTTP endpoint |
| 1.26 | Build with `GOEXPERIMENT=goroutineleakprofile` |
| older | Not available; diff `goroutine` profiles over time, or use `go.uber.org/goleak` in tests |

- Remove `GOEXPERIMENT=goroutineleakprofile` when moving to Go 1.27; the flag no longer exists and the build fails.
- Leaks blocked on primitives reachable from globals or from live goroutines are not detected. A growing `goroutine?debug=1` count for one stack is still the fallback signal.

## Execution traces and the flight recorder

Use a trace when the question is "why was this slow" rather than "where is CPU spent": scheduler latency, GC pauses and assists, goroutines blocked on I/O, locks, or syscalls.

```bash
go test -run='^$' -bench=BenchmarkParse -trace trace.out ./pkg
curl -o trace.out 'http://localhost:6060/debug/pprof/trace?seconds=5'
go tool trace trace.out   # serves a browser UI
```

Traces grow fast. Capture seconds, not minutes.

For rare slow events, keep a ring buffer running and snapshot it when the event happens (Go 1.25+):

```go
fr := trace.NewFlightRecorder(trace.FlightRecorderConfig{
    MinAge:   5 * time.Second, // keep at least the last 5s of events
    MaxBytes: 16 << 20,        // cap the window at about 16 MiB; takes precedence over MinAge
})
if err := fr.Start(); err != nil {
    return err
}
defer fr.Stop()

// In the slow path, for example when a request exceeds its latency budget:
if elapsed > budget {
    f, err := os.Create("slow-request.trace")
    if err == nil {
        _, err = fr.WriteTo(f)
        f.Close()
    }
}
```

- Only one flight recorder can be active per process. Guard snapshots so concurrent slow requests do not all write at once.
- Add `trace.WithRegion` / `trace.NewTask` around request stages to make the trace UI attribute latency to application-level steps.

## Wall-clock profiling

The CPU profiler samples only running goroutines. Time spent waiting on I/O, locks, or sleeps does not appear.

| Need | Tool |
|---|---|
| Where goroutines wait, with full timeline | Execution trace |
| One flame graph mixing on-CPU and off-CPU time | `github.com/felixge/fgprof` (serves a pprof-compatible handler) |
| Current blocking points only | `goroutine?debug=2` |

fgprof polls all goroutine stacks about 99 times per second, so its overhead grows with goroutine count. Expect noticeable cost at 10k+ goroutines.

On Linux, `perf record -g` also works with Go binaries and adds kernel and hardware-counter visibility.

## Compiler diagnostics

```bash
go build -gcflags='-m' ./pkg 2>&1 | grep -E 'escapes to heap|moved to heap'   # escape decisions
go build -gcflags='-m=2' ./pkg 2>&1 | grep -E 'can inline|cannot inline'      # inlining decisions with cost and reason
go build -gcflags='-d=ssa/check_bce/debug=1' ./pkg                            # remaining bounds checks
go build -gcflags='-S' ./pkg 2> asm.txt                                       # generated assembly
```

- `-gcflags` applies only to the packages named on the command line. Use `-gcflags='all=-m'` to include dependencies.
- `-m=2` explains each decision, for example `cannot inline f: function too complex: cost 151 exceeds budget 80` or `unhandled op DEFER`.
- gopls can show the same escape, inlining, and bounds-check details inline in editors through its compiler-optimization-details action.
