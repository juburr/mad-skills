# Go Implementation and Evidence Reference

Use these patterns to review implementation and design evidence. They are not drop-in compliance guarantees. Adapt them to the service's Go version, router, streaming behavior, deployment boundary, and organization-defined policy, then test the deployed result.

## Evidence by Layer

| Layer | Useful evidence | Common gap |
|---|---|---|
| Go application | Source at reviewed commit, route inventory, unit/integration tests, build metadata | Code exists but is not on every route or in the deployed artifact |
| Gateway/edge | Exported listener, TLS, route, WAF, auth, and rate-limit policy | Screenshot without version, scope, or proof clients cannot bypass it |
| Platform | Network policy, workload identity, secret/KMS policy, time sync, deployment manifest | Declared platform feature with no resource-specific configuration |
| Identity provider | Issuer metadata, client/resource config, token/session policy, signing-key custody | Token sample without policy or negative validation tests |
| Logging/SIEM | Event schema, representative records, pipeline config, retention, alerts | Application log exists but delivery/failure behavior is untested |
| Runtime | TLS/protocol scan, route tests, negative auth tests, load/failure tests | Test targets a different environment or endpoint than the assessed system |

Record the environment, artifact digest or commit, command/test, timestamp, and result for reproducibility. Redact evidence copies without removing fields needed to evaluate the control.

## TLS and HTTP Protocols

### Go TLS termination

Use TLS 1.2 as the minimum when the Go process terminates TLS. Leave `MaxVersion` unset unless an approved policy requires otherwise so current Go releases can negotiate TLS 1.3.

```go
func newServer(handler http.Handler) *http.Server {
    return &http.Server{
        Addr:    ":8443",
        Handler: handler,
        TLSConfig: &tls.Config{
            MinVersion: tls.VersionTLS12,
        },
        ReadHeaderTimeout: 5 * time.Second,
        IdleTimeout:       60 * time.Second,
        MaxHeaderBytes:    1 << 20,
    }
}
```

Set `ReadTimeout`, `WriteTimeout`, and per-handler deadlines from actual request and response semantics. A global `WriteTimeout` can break gRPC streams, WebSockets, SSE, long polling, and large downloads. Document deliberate exceptions and apply other bounds.

Do not hardcode a TLS 1.2 cipher list merely to appear compliant:

- NIST SP 800-52 Rev. 2 allows multiple NIST-approved suites and no longer mandates one fixed subset.
- Go does not expose configuration of TLS 1.3 cipher suites.
- A static list reduces cryptographic agility and may silently exclude suites needed by the service certificate type.
- In native Go FIPS mode, `crypto/tls` filters out protocol versions, cipher suites, signature algorithms, and key exchanges that are not approved by the module.

If policy mandates an explicit TLS 1.2 list, derive it from the current policy and certificate type, test interoperability, and verify the deployed listener with a TLS scanner.

### TLS at a gateway or service mesh

Map every hop rather than treating “TLS terminated at the ingress” as complete evidence:

1. External client to gateway.
2. Gateway to service or sidecar.
3. Sidecar to workload, if applicable.
4. Service to downstream dependencies.
5. Administrative and health/metrics paths.

For any plaintext hop, document the protected boundary, why the selected benchmark permits it, network isolation, peer authentication, and the absence of a bypass path. “Internal network” alone is not sufficient evidence.

### HTTP/2 and request smuggling

When the current Web Server SRG is in scope, verify HTTP/2 minimum and downgrade requirements at every exposed listener. Do not infer protocol support from source alone.

Test at least:

- Negotiated protocol (`h2`, `h3`, or tailored exception).
- Whether HTTP/1.x is accepted directly or through a downgrade path.
- Conflicting `Content-Length` and `Transfer-Encoding` inputs.
- Ambiguous absolute-form requests, malformed authority/Host, and duplicate framing headers.
- Whether an edge and the Go server parse and normalize the same request boundaries.
- Connection termination and audit behavior on parser/server exceptions.

### Transport evidence

- Reviewed `tls.Config` or edge TLS policy.
- Certificate type, chain, validity, and private-key custody.
- Runtime protocol/cipher scan from the relevant network path.
- Listener and network-policy inventory showing no bypass.
- Negative tests for legacy protocols and direct backend access.
- Evidence that FIPS mode applies to the deployed binary when required.

## Native Go FIPS 140-3

Go 1.24 introduced the native Go Cryptographic Module. Build-time module selection and runtime approved mode are distinct:

```bash
# Select the latest CMVP-certified module known to this Go toolchain.
GOFIPS140=certified go build -trimpath -o myapp .
```

At startup, record both approved-mode state and the linked module version without exposing sensitive configuration:

```go
import "crypto/fips140"

func verifyFIPS(required bool) error {
    if required && !fips140.Enabled() {
        return errors.New("FIPS 140-3 approved mode is required")
    }
    slog.Info("cryptographic module state",
        "fips_enabled", fips140.Enabled(),
        "module_version", fips140.Version(),
    )
    return nil
}
```

Review rules:

- Prefer `GOFIPS140=certified` or an explicitly approved frozen module version at build time. Record which version the alias resolved to.
- `GODEBUG=fips140=on` can enable approved mode at runtime but does not, by itself, select a frozen CMVP-certified module at build time.
- `GODEBUG=fips140=only` is a best-effort testing and assessment mode. Current Go documentation says it is not intended for production and may panic, return errors, and produce false positives or negatives.
- A successful `fips140.Enabled()` check proves mode state, not end-to-end system compliance.
- Confirm that the module certificate is active and that the deployed OS, architecture, and environment are covered by its Security Policy.
- Inventory third-party, cgo, HSM, database-driver, TLS-terminator, and sidecar cryptography. Native Go mode does not validate crypto outside the Go Cryptographic Module.
- Do not confuse CAVP algorithm certificates with a CMVP module validation certificate.
- Do not cite the API token-signature rule as a generic TLS or hashing requirement. Apply it only to the token-issuance boundary described by the rule.

Minimum FIPS evidence:

| Evidence | What it establishes |
|---|---|
| Exact Go toolchain and build command | Which selection mechanism was available and requested |
| `crypto/fips140.Version()` from the deployed artifact | Linked Go Cryptographic Module version |
| `crypto/fips140.Enabled()` from the deployed artifact | Approved mode active at runtime |
| Current CMVP certificate and Security Policy | Validation status, caveats, and covered operating environments |
| Artifact digest and provenance | The tested binary is the promoted binary |
| Runtime TLS/crypto tests | Actual negotiated behavior |
| Crypto inventory | No unassessed crypto path sits outside the claimed boundary |

## Mutual TLS and DoD PKI

A minimal server-side mTLS configuration verifies a presented chain against configured roots:

```go
func newMTLSServer(handler http.Handler, clientRoots *x509.CertPool) *http.Server {
    return &http.Server{
        Addr:    ":8443",
        Handler: handler,
        TLSConfig: &tls.Config{
            MinVersion: tls.VersionTLS12,
            ClientAuth: tls.RequireAndVerifyClientCert,
            ClientCAs:  clientRoots,
        },
        ReadHeaderTimeout: 5 * time.Second,
    }
}
```

This is incomplete for many DoD PKI assessments. Go's normal chain verification does not automatically prove the required CRL or OCSP status checks. Verify one of these designs:

- A gateway validates chain, EKU, policy, trust anchor, and revocation before forwarding an authenticated identity over an authenticated protected hop.
- The Go service implements an approved, tested certificate-status mechanism and fails closed according to policy.

Map identity from organization-approved SAN fields or certificate policy, not blindly from `Subject.CommonName`. Check uniqueness, normalization, issuer binding, EKU, certificate policy OIDs, expiration, revocation, and authorization mapping.

For edge-terminated mTLS, require all of the following:

- The service authenticates the gateway or sidecar, preferably with mTLS/workload identity.
- Network policy prevents direct untrusted access.
- The gateway strips client-supplied identity headers and writes its own canonical value.
- The service accepts those headers only from the authenticated gateway path.
- Audit records retain both the end-user/workload identity and the forwarding component.

## Forwarded Headers and Client Address

Never trust `X-Forwarded-For`, `Forwarded`, `X-Real-IP`, `X-Forwarded-Proto`, or forwarded identity headers solely because they are present.

Establish and test a single proxy contract:

1. Enumerate exact proxy addresses or narrowly scoped CIDRs; broad private ranges are not a trust policy.
2. Require the edge to remove untrusted forwarded headers before appending canonical values.
3. Accept forwarded data only when `RemoteAddr` is an expected proxy on an authenticated/protected path.
4. Parse the address chain strictly. On malformed or overlong input, fall back to the immediate peer or reject according to policy.
5. Walk from the nearest hop toward the client and stop at the first untrusted address.
6. Cap hop count and header length.
7. Use the same derived client identity for audit and rate limiting, or document why they differ.
8. Test spoofed, malformed, duplicated, IPv4, IPv6, and multiple-proxy cases.

Do not log raw forwarded headers as “safe” metadata. They are attacker-controlled until validated and may contain personal data, control characters, or high-cardinality content.

## Route Authorization

Build a route matrix from the deployed router, not only from design documentation:

| Route data | Review question |
|---|---|
| Method and route template | Is the operation necessary and documented? |
| Authentication mechanism | Is authentication applied by default? |
| Coarse permission | Is the required role/scope enforced? |
| Resource authorization | Can the actor access this tenant/object instance? |
| Privileged flag | Is step-up/recent authentication required? |
| Public exception | Is the exception explicit, minimal, and tested? |
| Audit action | Does a stable event name record the decision and outcome? |

Prefer a router/middleware structure that protects a subtree by default and explicitly mounts public routes. Tests should enumerate registered routes and fail when a new route lacks a declared access policy.

Fail closed when token parsing, key lookup, policy lookup, tenant resolution, or authorization dependencies fail. Distinguish authentication (`401`) from authenticated-but-forbidden (`403`) without leaking policy internals.

## JWT and OAuth 2.0 Access Tokens

The following `github.com/golang-jwt/jwt/v5` shape illustrates parser options, not JWKS retrieval or a complete authorization design:

```go
type Claims struct {
    jwt.RegisteredClaims
    Scope string `json:"scope"`
}

func validateAccessToken(raw string, keyFunc jwt.Keyfunc) (*Claims, error) {
    claims := new(Claims)
    token, err := jwt.ParseWithClaims(raw, claims, keyFunc,
        jwt.WithValidMethods([]string{"RS256", "ES256"}),
        jwt.WithIssuer(expectedIssuer),
        jwt.WithAudience(expectedAudience),
        jwt.WithExpirationRequired(),
        jwt.WithIssuedAt(),
        jwt.WithLeeway(allowedClockSkew),
    )
    if err != nil || !token.Valid {
        return nil, errors.New("invalid access token")
    }

    if maxTokenAge > 0 {
        if claims.IssuedAt == nil {
            return nil, errors.New("access token is missing iat")
        }
        age := time.Since(claims.IssuedAt.Time)
        if age < -allowedClockSkew || age > maxTokenAge+allowedClockSkew {
            return nil, errors.New("access token age is outside policy")
        }
    }
    return claims, nil
}
```

Review the complete token profile:

- Allowlist algorithms and bind each verification key to one expected algorithm/key type.
- Bind JWKS keys to the configured issuer. Do not follow token-supplied `jku` or `x5u` URLs.
- Select `kid` only within the trusted issuer's key set; bound cache size, refresh, and stale-key behavior.
- Require issuer, audience, expiration, and any policy-required subject, issuance time, not-before, authorized-party/client, or token-type claims.
- Reject ID tokens, refresh tokens, or tokens for another API when an access token is required.
- Use mutually exclusive validation rules or explicit `typ` values when one issuer produces multiple token kinds.
- Define clock skew narrowly and test exact boundary behavior.
- Enforce object/tenant authorization after token validation; a valid token is not an authorization decision.
- Fail closed when keys or policy are unavailable unless an approved bounded stale-cache policy applies.
- Never log or return the raw token.

For privileged/replay-sensitive operations, assess short lifetimes, recent authentication, sender-constrained tokens where available, nonce or transaction binding, refresh-token rotation/reuse detection, and idempotency separately. A `jti` claim alone does not prevent replay unless the application tracks or binds it.

## API Key Lifecycle

Generate independent high-entropy secret material and a non-secret identifier. A useful presented format is `identifier.secret`, allowing lookup without storing or logging the secret.

For server-generated 256-bit random secrets, a SHA-256 verifier is resistant to practical offline guessing; an HMAC-SHA-256 verifier with a separately protected server pepper also limits the impact of a database-only compromise. Follow the approved cryptographic and key-management design for the system. Do not apply password-hashing advice to a full-entropy machine key without considering the actual threat model.

Required lifecycle checks:

- Generate with `crypto/rand` and fail if randomness fails.
- Display the secret once; never persist plaintext in logs, events, traces, tickets, or analytics.
- Store a verifier and non-secret key ID; compare verifiers with `hmac.Equal` or `subtle.ConstantTimeCompare`.
- Scope by client, environment, operation/method, and any approved network restriction.
- Record creation, owner, expiry, last use, rotation, revocation, and status without recording the secret.
- Support overlapping keys for controlled rotation and immediate revocation.
- Test revoked, expired, wrong-environment, wrong-scope, and malformed keys.
- Rate-limit failed validation without creating an account-enumeration oracle.
- In FIPS scope, prove the RNG and verifier/encryption operation are inside an approved validated module.

## Audit Events and Redaction

### Event schema

Define stable, bounded fields. A representative schema is:

```go
type AuditEvent struct {
    Time       time.Time `json:"time"`
    EventType  string    `json:"event_type"`
    Action     string    `json:"action"`
    Service    string    `json:"service"`
    Component  string    `json:"component"`
    Route      string    `json:"route"`
    Method     string    `json:"method"`
    ActorID    string    `json:"actor_id"`
    ActorType  string    `json:"actor_type"`
    SourceIP   string    `json:"source_ip"`
    Outcome    string    `json:"outcome"`
    Status     int       `json:"status"`
    RequestID  string    `json:"request_id"`
    DurationMS int64     `json:"duration_ms"`
    ErrorClass string    `json:"error_class,omitempty"`
}
```

Populate route templates or operation names rather than raw paths containing user identifiers. Generate a trusted correlation ID or strictly validate and bound an inbound ID; preserve an untrusted external ID in a separately labeled field if needed.

An HTTP response recorder must correctly capture implicit `200` writes, ignore duplicate `WriteHeader` status changes, and preserve interfaces needed by streaming, flushing, hijacking, and protocol upgrades. Prefer a well-tested framework wrapper over a minimal example that changes handler behavior. Place panic recovery and audit middleware so failures still produce an audit outcome.

### Never log by default

- `Authorization`, `Proxy-Authorization`, cookies, session IDs, bearer tokens, refresh tokens, or API key secrets.
- Passwords, PINs, private keys, client secrets, raw certificate private material, or secret-store values.
- Raw request/response bodies.
- Arbitrary headers, query strings, or URLs.
- Full internal errors that may contain SQL, paths, credentials, payload fragments, or personal data.

Use an allowlist of semantic fields, then cap length, normalize control characters, and apply field-specific redaction. `Referer`, `Origin`, `User-Agent`, `Host`, and forwarded headers are not inherently safe.

### Pipeline evidence

Prove more than successful local serialization:

- Required events are emitted on success, denial, error, startup/shutdown, privilege use, and throttling.
- The application handles sink backpressure without silently dropping required records.
- Delivery to the central repository is observable and correlated.
- Audit-processing failure and storage-threshold alerts reach named roles.
- Access, immutability, retention, backup, and time synchronization are configured.
- Redaction tests use adversarial tokens, headers, multiline input, and oversized fields.

## Input, SQL, Commands, and Safe Errors

### Bound and strictly decode bodies

```go
func decodeJSON(w http.ResponseWriter, r *http.Request, maxBytes int64, dst any) error {
    r.Body = http.MaxBytesReader(w, r.Body, maxBytes)
    dec := json.NewDecoder(r.Body)
    dec.DisallowUnknownFields()

    if err := dec.Decode(dst); err != nil {
        return fmt.Errorf("decode request: %w", err)
    }
    var extra any
    if err := dec.Decode(&extra); !errors.Is(err, io.EOF) {
        return errors.New("request must contain one JSON value")
    }
    return nil
}
```

Also validate media type, required fields, Unicode/normalization policy, collection counts, string lengths, numeric bounds, semantic relationships, and authorization-relevant canonical form. Decode and normalize before authorization, but retain enough raw context for safe rejection and investigation without logging secrets.

### SQL

Parameterize values:

```go
row := db.QueryRowContext(ctx,
    `SELECT email FROM users WHERE id = $1 AND tenant_id = $2`,
    userID, tenantID,
)
```

Placeholders do not parameterize table names, column names, sort direction, or SQL fragments. Map those from a fixed allowlist. Review ORM raw-query and expression APIs as carefully as `database/sql`.

### Local and remote commands

Avoid command execution for request-driven behavior. If required:

- Use a fixed absolute executable or an authenticated remote-command API.
- Map request choices to a fixed operation and fixed argument schema.
- Never invoke `sh -c`, `bash -c`, or `cmd.exe /C` with request-derived text.
- Set a minimal environment and working directory.
- Apply context deadlines, output limits, privilege separation, and concurrency bounds.
- Authenticate and authorize the caller and target independently.
- Audit the approved operation name and outcome, not secret arguments or raw output.

`exec.Command` does not invoke a shell, but the target program can still interpret malicious option values, filenames, configuration, environment variables, or response files.

### Safe error contract

Return a stable public code, generic message, and correlation ID. Keep internal diagnostic details in a separately protected channel, and sanitize errors before logging because upstream error strings can contain secrets.

Test errors from parsers, databases, policy engines, IdPs, TLS, caches, and panics. Client responses must not expose stack traces, SQL, filesystem paths, module versions, private identifiers, or raw dependency responses.

## Cookie Sessions, CSRF, and CORS

### Cookie shape

```go
func setSessionCookie(w http.ResponseWriter, sessionID string, ttl time.Duration) {
    http.SetCookie(w, &http.Cookie{
        Name:     "__Host-session",
        Value:    sessionID,
        Path:     "/",
        Secure:   true,
        HttpOnly: true,
        SameSite: http.SameSiteLaxMode,
        MaxAge:   int(ttl.Seconds()),
    })
}
```

The `__Host-` prefix requires `Secure`, `Path=/`, and no `Domain` attribute in supporting browsers. Tailor `SameSite` to the actual flow; `SameSite=None` requires `Secure` and usually requires a separate CSRF defense.

Cookie expiry is not server-side invalidation. Store server-side expiry/revocation state, enforce absolute and inactivity timeouts, rotate the ID on authentication and privilege change, and reject a replayed ID after logout.

Generate at least 256 bits with `crypto/rand`, encode with base64url, and never accept a client-chosen identifier. In FIPS scope, prove that the deployed random source is within the validated module.

### CSRF

CORS is not a CSRF control. For cookie-authenticated state changes:

- Reject state changes over safe methods such as `GET` and `HEAD`.
- Validate a CSRF token and/or strict `Origin`/Fetch Metadata policy appropriate to the architecture.
- Set `SameSite` as defense in depth, not the only control when cross-site flows are required.
- Test simple form content types, missing/`null` origins, redirects, login/logout, and CORS-independent browser requests.

### CORS

Prefer a mature, tested middleware or a narrow implementation with these properties:

- Exact, normalized origin allowlist per environment; no suffix or substring matching.
- Credentials enabled only when required; never combine credentialed access with wildcard origin.
- Methods and request headers allowlisted per route, not advertised globally.
- Preflight requests rejected when origin, method, or headers are not authorized; do not return `204` for every `OPTIONS` request.
- `Vary` includes `Origin` and the relevant preflight request headers without overwriting existing values.
- Private-network and `null` origins handled by explicit policy.
- Runtime browser/preflight tests cover accepted and rejected cases.

## Rate Limiting and Circuit Breakers

Use the gateway for global policy when the API SRG requires a gateway. App-level limits can add defense in depth but an in-memory limiter is per process and does not prove a multi-replica policy.

Rate-limit design evidence should identify:

- Stable client key: authenticated subject/client or non-secret API key ID; use IP only with a validated proxy chain and an explicit fallback policy.
- Scope: global, client, tenant, route, and expensive-operation limits.
- Algorithm, rate, burst, concurrency, queue, and retry behavior.
- Bounded storage and eviction resistant to high-cardinality key exhaustion.
- Behavior across replicas, restarts, partitions, and shared-store failure.
- `429` response contract and `Retry-After` policy where appropriate.
- Required audit event on enforcement without recording secrets.
- Load tests proving enforcement and acceptable collateral impact.

Avoid copying a mutex-protected map with O(n) eviction into production; an attacker can turn key cardinality and eviction work into a denial of service.

For outbound dependencies, combine context deadlines, bounded retries with jitter, and a circuit breaker. Define which failures count, open/half-open thresholds, recovery probes, and fail-secure behavior. Audit/observe breaker state changes without leaking request data.

## HTTP Methods, Host, and Browser Headers

### Methods

Declare allowed methods per route and return `405 Method Not Allowed` with a deterministic `Allow` header for a known route. Do not globally block `PATCH` or `OPTIONS` when the API contract requires them. Make CORS preflight handling route-aware.

### Host and authority

Do not use `r.Host` or forwarded host/proto values to build redirects, password-reset links, issuer URLs, or security decisions until validated against environment configuration. Handle ports, IPv6 literals, case, trailing dots, and internationalized names deliberately; reject malformed authority rather than attempting permissive repair.

At a trusted edge, prefer overwriting a single canonical external host/scheme value and authenticate the edge-to-app hop.

### Security headers

- Set HSTS at the externally visible TLS terminator and only over HTTPS. HSTS does not itself satisfy the TLS transport finding.
- Use `includeSubDomains` or preload only after verifying the entire domain estate; these settings can make unrelated sites unreachable.
- Set CSP, `frame-ancestors`, and related browser headers for HTML content according to that UI's needs. They add little to a JSON-only API response.
- Apply `Cache-Control: no-store` to sensitive responses, not indiscriminately to every asset and endpoint.
- Verify headers in runtime responses through the real edge path.

## Compliance Evidence Template

```text
Benchmark:        [exact title, version/release, release date]
Source package:   [official URL or repository, filename, checksum]
Identifiers:      [V-ID, SV-/rule ID, SRG ID, CCI]
Title / Severity: [verbatim from benchmark]
Applicability:    [Applicable / Not Applicable + rationale and approval]
Responsibility:   [APP / EDGE / PLATFORM / IDP / SHARED]
Status:           [Not a Finding / Open / Not Applicable / Not Reviewed]
Evidence:
  - [artifact or test, version/commit, environment, timestamp, result]
Analysis:         [explicit link from evidence to check text]
Evidence gaps:    [unavailable artifacts or untested behavior]
Remediation:      [specific action, owner, validation test]
```

## Tooling as Supporting Evidence

```bash
# Source analysis; review and triage every result.
gosec -fmt sarif -out gosec.sarif ./...

# Known Go dependency and standard-library vulnerabilities.
govulncheck ./...

# Tests and concurrency defects.
go test -race -count=1 ./...

# Example FIPS build selection; verify current toolchain support first.
GOFIPS140=certified go build -trimpath -o myapp .
```

Useful gosec signals include G108 (profiling endpoint), G112/G114 (HTTP server timeout patterns), G201/G202 (SQL construction), G204 (command execution), G402 (TLS configuration), and G404 (non-cryptographic randomness). Rule availability changes by gosec version.

Scanner output is not a STIG result. Record the scanner version and configuration, remove false positives with analysis, test the deployed behavior, and map only when the benchmark check text actually matches.

## Frequent Assessment Errors

- Treating this targeted reference as full ASD or Web Server SRG coverage.
- Citing a `V-` ID without the benchmark version, rule title, or check text.
- Marking application code Open when the gateway fully owns and proves the control.
- Marking a gateway control Not a Finding without proving direct backend access is blocked.
- Treating HSTS as proof of TLS configuration.
- Treating `crypto/rand` alone as proof of FIPS validation.
- Treating `GODEBUG=fips140=only` as a recommended production mode.
- Treating a trusted CIDR alone as proof that forwarded identity headers are authentic.
- Treating successful JWT signature verification as authorization.
- Treating cookie `MaxAge` as server-side session termination.
- Treating CORS as CSRF protection.
- Logging raw request metadata to satisfy audit-detail requirements.
- Treating gosec or govulncheck results as direct benchmark findings.
