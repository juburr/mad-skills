# Concurrency, Contention, and I/O

Patterns for goroutine management, lock contention, network and disk I/O, and serialization in Go. Self-contained; version notes state the minimum Go release.

## Contents

- [Bounded concurrency](#bounded-concurrency)
- [Goroutine leaks](#goroutine-leaks)
- [Reducing lock contention](#reducing-lock-contention)
- [sync.Map](#syncmap)
- [Timers](#timers)
- [HTTP client](#http-client)
- [database/sql pool](#databasesql-pool)
- [Buffered and zero-copy I/O](#buffered-and-zero-copy-io)
- [JSON](#json)

## Bounded concurrency

Default to `errgroup` with a limit. `g.Go` blocks while `limit` goroutines are running, which gives backpressure without a channel:

```go
func processAll(ctx context.Context, items []Item, limit int) error {
    g, gctx := errgroup.WithContext(ctx)
    g.SetLimit(limit)
    skipped := false
    for _, item := range items {
        if gctx.Err() != nil {
            skipped = true // a task failed or the caller cancelled; stop submitting
            break
        }
        g.Go(func() error { return process(gctx, item) })
    }
    if err := g.Wait(); err != nil {
        return err
    }
    if skipped {
        return ctx.Err() // caller cancelled; skipped items must not look like success
    }
    return nil
}
```

`g.Wait` returns only errors from submitted functions. It does not report cancellation of the parent context, so a loop that stops submitting must return that error itself.

Use a fixed worker pool reading from a channel instead when each worker holds expensive state (a connection, a large scratch buffer, a per-worker encoder).

| Workload | Starting limit |
|---|---|
| CPU-bound | `runtime.GOMAXPROCS(0)` |
| I/O-bound | The downstream's safe concurrency (connection pool size, rate limit), not the CPU count |
| Mixed | Benchmark; start near the I/O limit |

Before Go 1.22 the loop variable is shared across iterations; closures in `g.Go` must copy it first (`item := item`).

## Goroutine leaks

A leaked goroutine keeps its stack and everything reachable from it alive. Common causes:

| Cause | Fix |
|---|---|
| Sender on an unbuffered channel after the receiver returned early | Buffer the channel to the number of senders, or select on `ctx.Done()` |
| Receiver ranging over a channel that is never closed | The producer closes the channel in a `defer` |
| Goroutine waiting on work with no shutdown path | Pass a `context.Context` and return on `ctx.Done()` |
| `time.Ticker` loop without an exit condition | Select on `ctx.Done()` alongside the ticker |
| HTTP response body never closed | `defer resp.Body.Close()`; the transport's read loop goroutine otherwise stays |

```go
// Leaks every remaining worker when an early error returns before all sends are received
ch := make(chan result)

// Fix: each worker can always complete its send
ch := make(chan result, len(work))
```

Detect with the `goroutineleak` profile (Go 1.27+, experiment in 1.26) or by diffing `goroutine` profiles over time. In tests, `go.uber.org/goleak` fails a test that leaves goroutines behind.

## Reducing lock contention

Confirm with a mutex profile before changing locking. Then, in order of preference:

1. **Shrink the critical section.** Do allocation, I/O, encoding, and logging outside the lock.
2. **Replace with atomics** for counters, flags, and single-pointer state.
3. **Publish immutable snapshots** for read-mostly data.
4. **Shard** the state so goroutines rarely pick the same lock.

Typed atomics (`atomic.Int64`, `atomic.Bool`, `atomic.Pointer[T]`) are preferred over the function forms: they cannot be accessed non-atomically by mistake and are correctly aligned on 32-bit platforms.

Copy-on-write snapshot for read-mostly configuration or routing tables:

```go
type Registry struct {
    mu   sync.Mutex                         // serializes writers only
    snap atomic.Pointer[map[string]Handler] // readers never lock
}

func (r *Registry) Lookup(name string) (Handler, bool) {
    m := r.snap.Load()
    if m == nil {
        return nil, false
    }
    h, ok := (*m)[name]
    return h, ok
}

func (r *Registry) Register(name string, h Handler) {
    r.mu.Lock()
    defer r.mu.Unlock()
    next := map[string]Handler{}
    if old := r.snap.Load(); old != nil {
        next = maps.Clone(*old)
    }
    next[name] = h
    r.snap.Store(&next)
}
```

Sharding for write-heavy maps or counters:

```go
type shard struct {
    mu sync.Mutex
    m  map[string]int
    _  cpu.CacheLinePad // keep neighbouring shards off the same cache line
}

// Shard count: several times GOMAXPROCS so two goroutines rarely pick the same lock.
type Counter struct{ shards [64]shard } // each shard's map is created in the constructor

var seed = maphash.MakeSeed()

func (c *Counter) Inc(key string) {
    s := &c.shards[maphash.String(seed, key)%uint64(len(c.shards))]
    s.mu.Lock()
    s.m[key]++
    s.mu.Unlock()
}
```

`sync.RWMutex` helps only when read sections are long enough to outweigh its bookkeeping. With short read sections on many cores, every `RLock` still writes the same cache line and throughput stops scaling. Prefer a snapshot or shards there.

A channel is the right tool for handing off ownership or signalling. For mutual exclusion or counting, `sync.Mutex` and atomics are cheaper.

## sync.Map

Use `sync.Map` for the two cases its documentation names:

- Entries written once and read many times (caches that only grow).
- Goroutines that read, write, and overwrite disjoint sets of keys.

Elsewhere, a `sync.Mutex`- or `sync.RWMutex`-guarded map, or a sharded map, is usually faster and keeps type safety. `sync.Map` stores `any`, so non-pointer keys and values box on every store.

From Go 1.24, `sync.Map` modifications of disjoint keys contend much less on large maps and there is no warm-up period before reads become cheap. Re-benchmark before replacing an existing `sync.Map` with a hand-rolled sharded map.

## Timers

| Go version / `go.mod` | Behavior |
|---|---|
| Before 1.23, or `go` directive below 1.23 | An unstopped `Timer` is not collected until it fires; an unstopped `Ticker` is never collected. `time.After` in a loop accumulates live timers. |
| 1.23+ with `go 1.23` or later | Unreferenced timers and tickers are collected immediately, without `Stop`. Timer channels are unbuffered, so `Reset` and `Stop` never leave a stale value. |

`time.After` in a hot loop still allocates a timer and channel per iteration on every version. Reuse one timer:

```go
t := time.NewTimer(timeout)
defer t.Stop()
for {
    t.Reset(timeout)
    select {
    case v := <-work:
        handle(v)
    case <-t.C:
        return errIdle
    }
}
```

The drain-before-`Reset` idiom (`if !t.Stop() { <-t.C }`) is only needed for the pre-1.23 behavior.

## HTTP client

Start from the default transport so proxy, dial timeouts, HTTP/2, and TLS settings are preserved:

```go
t := http.DefaultTransport.(*http.Transport).Clone()
t.MaxIdleConnsPerHost = 100 // default is 2
t.MaxConnsPerHost = 100     // default 0 = unlimited

client := &http.Client{
    Transport: t,
    Timeout:   10 * time.Second, // whole exchange, including reading the body
}
```

| Rule | Reason |
|---|---|
| Create clients and transports once and share them | Each `Transport` owns its own connection pool; a new one per request never reuses connections |
| Raise `MaxIdleConnsPerHost` for high fan-in to one host | With the default of 2, extra connections are closed after each burst and re-dialed, including TLS handshakes |
| Set `MaxConnsPerHost` when the backend needs protecting | Unlimited by default; requests queue once the cap is reached |
| Always close the response body | An unclosed body leaks the connection and a goroutine |
| Before Go 1.27, read HTTP/1 bodies to EOF before closing | A connection with unread body bytes is discarded instead of reused |
| Use separate clients only for genuinely different settings | Idle connections are already pooled per host |

```go
resp, err := client.Do(req)
if err != nil {
    return err
}
defer resp.Body.Close()
// Needed for connection reuse before Go 1.27 when the body may be partly unread:
defer io.Copy(io.Discard, io.LimitReader(resp.Body, 256<<10))
```

From Go 1.27, closing an HTTP/1 response body drains up to 256 KiB of unread data automatically (for at most 50 ms), so the explicit drain is unnecessary. HTTP/2 never needed it.

## database/sql pool

`sql.DB` is a connection pool. Its defaults suit a demo, not a service:

| Setting | Default | Guidance |
|---|---|---|
| `SetMaxOpenConns` | Unlimited | Set to what the database can sustain per instance; unlimited lets a traffic spike exhaust the server |
| `SetMaxIdleConns` | 2 | Raise to match `MaxOpenConns` for steady traffic, or connections churn after every burst |
| `SetConnMaxLifetime` | Unlimited | Set below any proxy or load-balancer idle cutoff so connections rotate cleanly |
| `SetConnMaxIdleTime` | Unlimited | Set to release connections after quiet periods |

Read `db.Stats()`: a growing `WaitCount` / `WaitDuration` means the pool is the bottleneck; a high `MaxIdleClosed` means `MaxIdleConns` is too low.

Always `rows.Close()` (or iterate to the end) and prefer prepared statements or the driver's batch API for repeated queries.

## Buffered and zero-copy I/O

- Wrap files and sockets in `bufio.Writer` / `bufio.Reader` when doing many small operations. Each unbuffered `Write` is a syscall. `Flush` before closing and check its error.
- `bufio.Scanner` fails with `bufio.ErrTooLong` on tokens over 64 KiB (`bufio.MaxScanTokenSize`). Call `Scanner.Buffer(buf, max)` before scanning long lines.
- Use `io.Copy` / `io.CopyN` instead of manual loops. On Linux it uses `sendfile`, `splice`, or `copy_file_range` when both sides are the right concrete types (`*os.File`, `*net.TCPConn`). Wrapping either side in another type usually disables the fast path.
- `io.CopyBuffer` with a pooled buffer avoids the 32 KiB allocation per copy when no fast path applies.
- `io.ReadAll` holds the whole input in memory. Process incrementally when the size is large or attacker-controlled (`io.Copy` for pass-through, element-wise decoding for JSON), and bound it with `io.LimitReader` or `http.MaxBytesReader`. Go 1.26 made `io.ReadAll` about twice as fast with roughly half the allocation, which removes most reasons for hand-written replacements.
- Pool `bufio.Reader` / `bufio.Writer` with `sync.Pool` and `Reset(conn)` in servers with many short connections.

## JSON

`encoding/json` drives encoding through reflection with cached per-type plans. It is adequate for most services; act only when a profile shows it dominating.

Steps, cheapest first:

1. Process large inputs incrementally instead of holding whole documents (see the table below).
2. Decode into structs, not `map[string]any` or `any`.
3. Avoid double encoding (`json.RawMessage` for pass-through fragments).
4. Move to Go 1.27+: `encoding/json` runs on the `encoding/json/v2` engine with the same behavior. The Go team reports significantly faster decoding and encoding at parity; confirm with your payloads.
5. Only then evaluate a third-party encoder, benchmarking with production payloads.

| Library | Approach | Trade-offs |
|---|---|---|
| `encoding/json` | Reflection with cached type plans | No dependency; v2 engine from Go 1.27 (`GOEXPERIMENT=nojsonv2` restores the old one temporarily) |
| `encoding/json/v2` | New API on the same engine (Go 1.27+; experiment `GOEXPERIMENT=jsonv2` in 1.25-1.26) | Stricter defaults: rejects invalid UTF-8 and duplicate object names; options per call |
| `github.com/goccy/go-json` | Runtime-built per-type encoders using `unsafe`, no code generation | Drop-in API; relies on runtime internals |
| `github.com/bytedance/sonic` | JIT and SIMD native code | amd64 and arm64 only; needs `ConfigStd` for stdlib-compatible output; silently falls back to `encoding/json` on Go versions newer than the release supports |
| `github.com/mailru/easyjson` | Generated marshalers | No reflection; generated code must be regenerated when types change |

### Incremental processing

Swapping `json.Unmarshal` for `json.NewDecoder(r).Decode(&v)` does not reduce memory: `Decoder.Decode` buffers the complete next JSON value before unmarshaling, and `Encoder.Encode` builds the complete output before one `Write`. This holds on the v2 engine too.

| Goal | API | Memory held |
|---|---|---|
| Decode one large document into one value | `json.Decoder.Decode(&v)` | Whole document plus the result |
| Same, Go 1.27+ | `jsonv2.UnmarshalRead(r, &v)` | A small read buffer plus the result |
| Walk a large array or a stream of values | `dec.Token()` for `[`, then `for dec.More() { dec.Decode(&elem) }` | One element |
| Same, Go 1.27+ | `jsontext.Decoder` with `jsonv2.UnmarshalDecode(dec, &elem)` | One element |
| Encode one large value | `json.Encoder.Encode(v)` | Whole output |
| Same, Go 1.27+ | `jsonv2.MarshalWrite(w, v)` | Written in small chunks |
| Encode many values | One `Encode` per element, writing delimiters yourself | One element |

```go
dec := json.NewDecoder(r)
if _, err := dec.Token(); err != nil { // consume the opening [
    return err
}
for dec.More() {
    var e Event
    if err := dec.Decode(&e); err != nil {
        return err
    }
    handle(e)
}
_, err := dec.Token() // consume the closing ]
return err
```

After a Go toolchain upgrade, re-run JSON benchmarks: `unsafe`- and JIT-based libraries can lose their fast path or fall back until they release support for the new version.
