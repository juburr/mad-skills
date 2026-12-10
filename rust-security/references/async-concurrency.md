# Async and Concurrency Security

Use this checklist for Tokio or other async runtimes, threads, locks, channels,
background work, cancellation, retries, and shutdown.

Rust prevents data races in safe code; it does not prevent deadlock, logical races,
lost updates, stale authorization, starvation, resource exhaustion, or incorrect
cleanup.

## Locks and Shared State

- Keep critical sections small and avoid I/O, callbacks, logging hooks, or other
  reentrant work while holding a lock.
- A standard mutex can be appropriate in async code when it protects ordinary data,
  is never held across `.await`, and contention is brief. Use an async mutex when
  the protected operation must span `.await`; do not switch types mechanically.
- Make lock ordering explicit and test uncommon error paths for inversions.
- Treat lock poisoning deliberately. Recover only when the protected invariant can
  be re-established; blindly discarding poison may expose corrupt state.
- Review `RwLock` fairness and writer starvation assumptions.
- Do not hold a borrowed guard in a future that can migrate or be cancelled unless
  the guard and invariant are designed for it.

## Cancellation Safety

Every `.await` is a cancellation point when its future may be dropped.

- Identify state changes that occur before and after each await.
- Ensure cancellation cannot lose money/messages, leave a lock or lease logically
  held, publish a partial result, skip credential cleanup, or consume only part of
  a framed message.
- Use transactions, idempotency keys, two-phase state, or rollback guards where an
  operation must be atomic across awaits.
- Review `select!` branches for dropped futures and biased selection. Confirm that
  retrying a cancelled operation is safe.
- A destructor must not perform fallible async cleanup. Provide explicit shutdown
  and use `Drop` only for a safe synchronous fallback.

## Bounded Work and Backpressure

- Bound channels, task creation, join sets, connection pools, blocking jobs, retry
  queues, and per-tenant work.
- Acquire capacity before reading or allocating the full request where possible.
- Define overload behavior: reject, shed, delay, or degrade. An unbounded queue only
  moves the denial-of-service point.
- Apply deadlines to queue wait, execution, and downstream calls. A timeout should
  cancel or otherwise account for the underlying operation, not merely stop waiting
  for its result.
- Bound retry attempts and total elapsed time; add jitter using a non-security RNG
  unless the schedule itself is sensitive.

## Blocking and CPU-Heavy Work

- Do not perform blocking filesystem/network calls, thread sleeps, expensive
  compression, password hashing, or large parsing directly on runtime worker
  threads.
- Use the runtime's blocking pool or a separately bounded worker service.
- `spawn_blocking` work may not be cancellable once started. Bound its input and
  concurrency before spawning, and design shutdown accordingly.
- CPU-bound adversarial work needs both concurrency limits and per-job complexity
  limits.

## Logical Races and Authorization

- Avoid check-then-act sequences across awaits. State, ownership, permissions, or
  object versions can change while the task is suspended.
- Perform authorization and mutation in one database transaction where possible.
- Use compare-and-swap, version columns, leases, or idempotency records for
  concurrent updates.
- Revalidate short-lived credentials and object ownership at the point of the
  privileged action, not only when a job is enqueued.
- Do not pass privileged ambient context into background tasks after the originating
  request ends unless that delegation is explicit and auditable.

## Tasks, Panics, and Errors

- Retain and inspect join handles for security-relevant tasks. Detached failures can
  silently disable cleanup, auditing, refresh, or authorization services.
- A task panic may be isolated from the runtime yet still create a service-level
  outage. `panic=abort` terminates the process.
- Ensure errors are observed and do not expose secrets through debug formatting.
- Use structured cancellation for child tasks so a failed parent does not leave
  privileged work running indefinitely.

## Unsafe Thread-Safety Claims

- Review every `unsafe impl Send` and `Sync` as a public soundness guarantee.
- Check thread affinity, callback concurrency, destruction races, interior
  mutability, and foreign-library guarantees.
- Async tasks can migrate between runtime threads. A type that is safe on one thread
  may not be safe across `.await` in a spawned task.
- Prefer making a wrapper non-`Send`/`Sync` when the external contract is uncertain.

## Shutdown

- Stop accepting work, cancel or drain tasks according to policy, flush durable
  state, revoke leases, close channels, and wait for bounded completion.
- Define what happens to in-flight transactions and partially written artifacts.
- Keep shutdown deadlines from skipping mandatory security cleanup without an
  explicit recovery plan.
- Test repeated signals, panic during shutdown, downstream outage, and process
  restart with leftover state.

## Validation

Exercise cancellation at each await, queue saturation, slow consumers, task panic,
lock contention, shutdown during mutation, duplicate delivery, retries after
partial success, and authorization changes between enqueue and execution. Use
loom or model checking for small synchronization protocols when justified and only
after satisfying the execution trust gate.
