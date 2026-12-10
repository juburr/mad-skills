# Parsing, Injection, Resource Limits, and Concurrency

Load this reference for untrusted structured data, SQL, templates, logging, decompression, algorithmic complexity, goroutines, and fuzzing.

## Parse Only After Bounding Input

For every parser, identify:

- the byte limit before parsing;
- limits on nesting, item count, token length, expansion, and recursion;
- whether duplicate, unknown, malformed, or trailing values are accepted;
- whether a partial value remains usable after an error;
- the CPU, memory, disk, goroutine, and downstream work triggered by one input.

A transport timeout is not a parser limit, and a per-item limit is not a total-operation limit. Apply the cheapest limits before expensive validation.

## JSON

With `encoding/json` v1, use a bounded reader and enable the strictness the protocol requires:

```go
func decodeOneJSON(w http.ResponseWriter, r *http.Request, dst any) error {
    r.Body = http.MaxBytesReader(w, r.Body, maxJSONBodyBytes)

    dec := json.NewDecoder(r.Body)
    dec.DisallowUnknownFields()
    dec.UseNumber()

    if err := dec.Decode(dst); err != nil {
        return err
    }
    var extra any
    if err := dec.Decode(&extra); !errors.Is(err, io.EOF) {
        if err == nil {
            return fmt.Errorf("multiple JSON values")
        }
        return err
    }
    return nil
}
```

This pattern rejects trailing non-whitespace and multiple top-level values. It does not make JSON v1 reject duplicate object names or invalid UTF-8 in all cases.

- Decide whether unknown fields are forbidden for each endpoint. Strict request schemas are often safer; extensible event formats may require a different policy.
- Avoid decoding attacker-controlled numbers directly to `float64` when exact identifiers, money, sizes, or counters are expected.
- Validate field length, cardinality, relationships, and business rules after syntactic decoding.
- Do not continue with a partially populated destination after a decode error.
- If signatures cover JSON, define a canonical representation or sign the original bytes under a protocol that specifies how.

Go 1.27 introduced `encoding/json/v2` with stricter defaults, including rejection of duplicate object names and invalid UTF-8. Migration changes other semantics too; read the package and release documentation and add compatibility tests rather than swapping imports mechanically.

## XML and Other Formats

Go's standard `encoding/xml` does not fetch external DTDs by default, but XML can still consume excessive resources through large documents, deep structures, repeated elements, or application-level expansion.

- Bound input bytes and structural depth or item count where the parser permits it.
- Treat `Decoder.Strict = false`, custom entities, and token rewriting as security-sensitive.
- Check every token and decode error before using output.
- Review YAML, protobuf, image, archive, media, and document libraries for format-specific expansion and allocation behavior.
- Avoid deserializing to open-ended `map[string]any` when a small typed schema can express the boundary.

Keep parsers on patched versions. Standard-library parser security fixes arrive with Go patch releases, not only dependency updates.

## Numeric Conversions and Bounds

Go integer conversions can silently truncate or change signedness. Validate in the source type before converting:

- compare against the destination type's minimum and maximum;
- reject negative sizes and offsets before converting to an unsigned type;
- check addition and multiplication for overflow before allocating or slicing;
- do not cast a parsed `int64` to `int`, `int32`, or a protocol field until its range is established;
- keep length, offset, and total-budget calculations in a type large enough for the complete operation.

Gosec G109 and G115 find common truncating conversions, and G602 finds some slice-bound risks. Establish whether the converted value reaches an allocation, boundary check, index, authorization decision, or protocol field before assigning impact.

## SQL and Query Construction

Parameterize values:

```go
row := db.QueryRowContext(
    ctx,
    `SELECT id, owner_id FROM documents WHERE id = ? AND tenant_id = ?`,
    documentID,
    tenantID,
)
```

Placeholder syntax is driver-specific. Parameters do not substitute identifiers, keywords, sort direction, table names, or fragments. Map those choices through an allowlist:

```go
orderBy, ok := map[string]string{
    "created": "created_at",
    "title":   "title",
}[requestedOrder]
if !ok {
    return errInvalidOrder
}
query := `SELECT id, title FROM documents ORDER BY ` + orderBy
```

- Do not construct SQL with `fmt.Sprintf`, string concatenation, or templates containing untrusted values.
- Stored procedures and query builders are safe only when they preserve parameterization.
- Validate multi-tenant scope in the query, not only after fetching the row.
- Bound result count, execution time, and transaction lifetime.
- Review errors and logs for leaked queries, credentials, or sensitive values.

Gosec G201 and G202 find common SQL string-construction patterns.

## HTML, Templates, and Generated Content

Use `html/template` for HTML contexts. It performs context-sensitive escaping when templates are trusted:

```go
tmpl, err := template.New("profile").Parse(trustedTemplateSource)
if err != nil {
    return err
}
if err := tmpl.Execute(w, data); err != nil {
    return err
}
```

- Template source is executable presentation logic. Do not parse untrusted users' template text into a privileged application.
- Do not cast untrusted values to `template.HTML`, `template.JS`, `template.URL`, `template.CSS`, or related trusted-content types to silence escaping.
- Never treat `text/template` as an HTML escaping boundary.
- Validate URLs by scheme and application policy; HTML escaping does not make a dangerous URL safe.
- Set a deliberate Content-Type and browser security headers appropriate to the application.
- Check parse and execute errors. Streaming a partial response before an execution error may require buffering for sensitive output.

Gosec G203 flags common unescaped-template constructions. Review whether the value is genuinely trusted before suppressing it.

## Logs and Other Injection Sinks

Structured logging separates fields from message text, but the selected handler and downstream viewer still determine escaping and control-character behavior.

- Use stable event names and structured fields.
- Encode or reject CR, LF, terminal escapes, and delimiters when the sink can interpret them structurally.
- Redact credentials, session IDs, authorization headers, recovery tokens, private keys, and sensitive personal data at the logging boundary.
- Avoid logging entire request or response objects.
- Preserve original evidence in access-controlled forensic storage when incident-response requirements call for it; do not silently mutate all security evidence in place.
- Bound attacker-controlled field length and cardinality to prevent storage and metrics-label exhaustion.

Test the actual production formatter and viewer. A JSON encoder, console formatter, and SIEM pipeline may behave differently.

For email, reject CR and LF in caller-supplied header fields, parse addresses with `net/mail`, and do not concatenate untrusted values into SMTP commands or raw message headers. Gosec G707 detects common tainted SMTP command and header flows.

## Decompression and Expansion

Limit the expanded output, not only the compressed input. Check the total across all members and layers.

```go
var ErrTooLarge = errors.New("expanded data exceeds limit")

func copyAtMost(dst io.Writer, src io.Reader, maxBytes int64) (int64, error) {
    if maxBytes < 0 || maxBytes == math.MaxInt64 {
        return 0, ErrTooLarge
    }

    n, err := io.CopyN(dst, src, maxBytes+1)
    switch {
    case err == nil:
        return n, ErrTooLarge
    case errors.Is(err, io.EOF):
        return n, nil
    default:
        return n, err
    }
}
```

Unlike `io.Copy(dst, io.LimitReader(src, maxBytes))`, this detects data that exceeds the limit instead of silently accepting a truncated prefix.

Also bound:

- member count and member-name length;
- expanded bytes per member and in total;
- compression nesting depth;
- image dimensions and decoded pixel count;
- archive path depth;
- temporary disk use and cleanup;
- CPU time and concurrent decoders.

Delete partial output on failure. Do not publish or process a truncated result as complete.

## Algorithmic Complexity and Collections

- Bound map, slice, queue, cache, and channel growth from untrusted keys.
- Avoid quadratic repeated concatenation, search, or normalization on attacker-controlled input.
- Apply deadlines and cancellation to downstream database, DNS, HTTP, and storage work.
- Use admission control before allocating large buffers or starting goroutines.
- Keep error detail bounded; joining thousands of attacker-induced errors can itself exhaust memory.
- Prefer streaming when it actually reduces peak resource use, while preserving total limits and cleanup.

## Goroutines, Cancellation, and Shared State

Every goroutine should have an owner, a termination condition, and a bounded contribution to resource use.

- Propagate `context.Context` from request boundaries.
- Ensure sends, receives, timers, and I/O can unblock on cancellation.
- Avoid spawning one goroutine per unbounded input item.
- Stop tickers and timers where their lifetime is not automatic.
- Close channels only from the sending or owning side under a clear protocol.
- Protect maps and compound invariants with synchronization; do not infer safety merely because individual fields are atomic.
- Use bounded worker pools or semaphores for expensive work.

The race detector observes only executed paths. A clean `go test -race` run does not prove the absence of races. Go 1.27's goroutine leak profile can help diagnose leaked goroutines; it is an operational signal, not a substitute for lifecycle design.

Gosec G118 detects several lost-cancellation and context-propagation patterns. Confirm ownership and termination behavior directly, including paths the analyzer cannot observe.

## Rate Limits and Abuse Controls

Define the identity being limited and what happens when it is unavailable:

- authenticated account or tenant;
- API key or client credential;
- trusted client IP;
- resource owner or destination;
- global safety budget.

Use layered limits for high-risk actions. Bound limiter state, expire idle entries, and define behavior across replicas. A per-process IP map can be both bypassable and vulnerable to memory exhaustion.

Return stable errors and appropriate retry information without revealing sensitive account state.

## Fuzzing and Adversarial Tests

Fuzz parsers and protocol boundaries with invariants such as:

- no panic;
- no invalid partial result on error;
- round-trip preservation for canonical values;
- bounded allocations and completion time for bounded input;
- rejection of duplicate, truncated, overlong, or deeply nested forms;
- consistent interpretation across gateway and backend layers.

Run fuzzing only after the repository and test hooks are trusted or inside an appropriate isolation boundary. Go fuzzing targets exactly one package and one matching fuzz target per invocation:

```sh
go test ./path/to/package -run='^$' -fuzz='^FuzzDecodeRequest$' -fuzztime=30s
```

Persist a small, reviewed regression corpus for security-relevant crashes and semantic discrepancies. Fuzzing complements explicit boundary tests; it does not replace them.

## Parsing and Resource Checklist

- Is input bounded before parsing or allocation?
- Are duplicate, unknown, malformed, and trailing values handled deliberately?
- Can any error leave a partially trusted result?
- Are SQL values parameterized and dynamic fragments allowlisted?
- Are template sources trusted and bypass types justified?
- Do logs remain structurally safe and free of secrets in the real sink?
- Are decompressed bytes, entries, nesting, disk, CPU, and concurrency all bounded?
- Can cancellation stop every goroutine and downstream operation?
- Is rate-limit state itself bounded and meaningful across replicas?
- Do adversarial tests exercise parser differentials and limit edges?
