---
name: go-web-service-stigs
description: Guides evidence-based DISA compliance reviews of custom Go HTTP and
  gRPC services against the ASD STIG, Web Server SRG, and API SRG. Use when
  scoping a benchmark, mapping Go and platform controls to versioned findings,
  reviewing code and deployment configuration, or preparing STIG evidence.
---

# Go Web Service STIG Reviews

Review custom Go services against the exact DISA benchmark package selected for the system. This skill is an assessment aid, not a substitute for the official XCCDF, a tailored checklist, or an Authorizing Official's applicability decision.

Use `go-security` when available for general Go vulnerability guidance. Use this skill to scope DISA requirements, assign responsibility, verify evidence, and report benchmark identifiers accurately.

## Non-Negotiable Review Rules

1. **Pin the benchmark.** Record the title, version, release, release date, and source package or checksum before mapping findings.
2. **Verify every identifier and title together.** A `V-` group ID, `SV-` rule ID, SRG rule ID, and CCI are different identifiers. Copy them from the assessed benchmark; never infer an ID from similar wording.
3. **Assess the deployed boundary.** Review application code, gateway/ingress, service mesh, identity provider, secret store, logging pipeline, and network policy as applicable.
4. **Separate implementation from evidence.** A code pattern can support a control, but does not prove the deployed service enforces it. Pair code with configuration, tests, and runtime evidence.
5. **Do not manufacture findings.** A scanner warning or risky primitive needs control-specific analysis. For example, a missing `ReadHeaderTimeout` is a DoS concern, but it is not automatically Web Server SRG `V-206410`.
6. **Do not auto-mark controls Not Applicable.** State the absent capability or out-of-scope boundary, cite the benchmark's applicability language, and identify who approved the determination.
7. **Inherit severity from the benchmark.** Do not assign a CAT level from perceived exploitability.

Before making version-sensitive claims, read `references/sources.md`. For exact mappings, read `references/controls.md`. For evidence and Go implementation guidance, read `references/reference.md`.

## Scope Intake

Answer these questions before reviewing code:

| Question | Apply or investigate |
|---|---|
| Which exact ASD STIG, Web Server SRG, and API SRG releases are in the tailored baseline? | Benchmark metadata and every in-scope rule |
| Is this service considered an API, a web server, or both? | Do not assume all three documents apply merely because Go serves HTTP |
| Where does TLS terminate, and how is every subsequent hop protected? | `TLS-App`, `TLS-Edge`, `FIPS` |
| Which protocols are accepted: HTTP/1.x, HTTP/2, HTTP/3, gRPC, WebSocket, SSE? | Protocol downgrade, smuggling, timeout, and streaming behavior |
| Is an API gateway required by the selected API SRG? Can clients bypass it? | `Gateway`, `SHARED` responsibility |
| How are users, workloads, and devices authenticated and authorized? | `Tokens`, `Cookies`, `APIKeys`, `LocalAuth`, mTLS/PKI |
| Does the service issue tokens or only validate tokens from an external issuer? | `Issuer` controls apply only to an issuer role |
| Does a browser send ambient credentials such as cookies? | `Cookies`, `CORS`, CSRF |
| Does the service query a database, use a cache, or store controlled data? | `DB`, `Cache`, data-at-rest controls |
| Does it call downstream dependencies or execute remote/privileged commands? | `Outbound`, `Cmd`, circuit-breaker and command-authentication controls |
| Are debug, metrics, admin, documentation, or static-file routes exposed? | Attack-surface and endpoint-exposure controls |
| Is FIPS or classified-data handling required, and for which cryptographic boundary? | `FIPS`; validated-module and operating-environment evidence |
| Which code, deployment, gateway, IdP, SIEM, and runtime artifacts are available? | Evidence gaps and `Not Reviewed` status |

`Always` in the crosswalk means always within a benchmark that is already in scope. It does not make the benchmark itself universally applicable.

## Responsibility Model

| Responsibility | Typical owner | Examples |
|---|---|---|
| **APP** | Go service | Input validation, object authorization, safe errors, route coverage |
| **EDGE** | Gateway, ingress, WAF, load balancer | External TLS, gateway enforcement, WAF, edge throttling |
| **PLATFORM** | Runtime and shared services | Network policy, SIEM, KMS/HSM, secret store, time sync |
| **IDP/ISSUER** | Identity system or token issuer | Authentication policy, token issuance, revocation, key custody |
| **SHARED** | Two or more layers | End-to-end TLS, token validation, audit correlation, rate limits |

Do not flag missing Go code when an in-scope platform control fully enforces the requirement. Instead, verify that component's configuration and runtime behavior and confirm the service cannot bypass or weaken it.

## Review Workflow

1. **Pin and tailor the benchmarks.** Capture release metadata and the approved applicability baseline.
2. **Draw the trust path.** Mark clients, gateways, proxies, service hops, identity systems, data stores, and administrative paths.
3. **Inventory the attack surface.** List listeners, routes, methods, protocols, public exceptions, admin/debug endpoints, and outbound integrations.
4. **Load the targeted crosswalk.** Use `references/controls.md` to locate likely controls, then confirm each title and ID in the pinned benchmark. Use the full benchmark for exhaustive coverage.
5. **Trace authentication and authorization.** Verify default-deny route coverage, issuer/key binding, resource-level authorization, privileged paths, and fail-closed behavior.
6. **Trace transport and proxy trust.** Verify every hop, accepted protocol versions, client-certificate validation, forwarded-header handling, and direct-access prevention.
7. **Trace audit events end to end.** Confirm actor, action/event type, time, component, source, outcome, correlation, redaction, delivery, retention, and failure alerts.
8. **Review data handling.** Check body limits, canonicalization, validation, SQL/command injection, output encoding, safe errors, caching, and secrets.
9. **Review sessions, tokens, and API keys.** Check generation, storage, claim validation, time bounds, rotation, revocation, replay resistance, cookie properties, and CSRF.
10. **Review availability controls.** Check throttling, per-client limits, concurrency bounds, timeouts, body/header limits, circuit breakers, and audit events.
11. **Verify FIPS claims.** Identify the exact module, certificate, approved mode, operating environment, build selection, runtime state, and all crypto outside that module.
12. **Collect independent evidence.** Prefer reproducible tests, configuration exports, deployment manifests, TLS scans, route tests, and representative audit records.
13. **Report every reviewed rule.** Use the benchmark's status vocabulary, distinguish evidence gaps from failures, and include a precise remediation owner.

## High-Signal Triage

These signals prioritize review; none is a finding without applicability and evidence analysis.

| Signal | Investigate | Likely controls |
|---|---|---|
| Plaintext listener or unprotected service hop | Trust boundary, listener binding, network policy, edge-to-app protection | API `SRG-APP-000014-API-000020`; Web `V-206439`; ASD `V-222596` |
| TLS below 1.2 or TLS 1.3 intentionally disabled | Client compatibility, gateway policy, runtime scan | API `SRG-APP-000439-API-001010`; Web `V-206439`; NIST SP 800-52 Rev. 2 |
| HTTP/1.x accepted where current Web Server SRG applies | HTTP/2 minimum, downgrade policy, smuggling defenses | Web `V-264362` through `V-264365` |
| `InsecureSkipVerify: true` | Outbound trust, hostname and chain validation | Transport requirement implicated by the affected data flow |
| `http.ListenAndServe` or missing server/body limits | Slowloris, unbounded bodies, streaming exceptions | Availability hardening; do not miscite `V-206410` |
| Public `pprof`, `expvar`, admin, or documentation routes | Authentication, listener separation, production route inventory | Web `V-206413`; API `SRG-APP-000141-API-000245` and `SRG-APP-000645-API-001385` |
| Forwarded identity or client IP trusted from any peer | Header stripping, authenticated proxy hop, trusted CIDRs | Web `V-206362`, `V-206363`; API audit-detail controls |
| Route-by-route auth wrapping with public-route denylist | Newly added route bypass, object authorization | API `SRG-APP-000033-API-000070`; Web `V-206355`; ASD `V-222425` |
| SQL built with formatting or concatenation | Tainted identifiers and values, ORM raw modes | API `SRG-APP-000447-API-001030`; ASD `V-222607` |
| Request data reaches `os/exec` or a remote-command API | Fixed executable, argument policy, command authentication | ASD `V-222604`; API `SRG-APP-000461-API-001075` |
| Raw headers, tokens, cookies, bodies, or API keys in logs | Allowlisted audit fields, redaction tests, downstream copies | ASD `V-222444`; API audit controls |
| Cookie session without `Secure`, `HttpOnly`, timeouts, rotation, or CSRF defense | Cookie scope and server-side lifecycle | Applicable Web and ASD session/cookie controls; confirm exact IDs in the pinned benchmark |
| JWT parser without algorithm, issuer, audience, and expiry policy | Key-to-issuer binding, token type, clock skew, replay | API token controls; RFC 8725 |
| Hardcoded password, token, certificate private key, or API key | Repository history, build artifacts, rotation | ASD `V-222642` |
| `GODEBUG=fips140=only` proposed for production or no build-time module selection | Current Go guidance, module version/certificate, approved mode | FIPS evidence gap; map only to an applicable crypto rule |

## Evidence and Status

Use the status values required by the target workflow, normally:

| Status | Use when |
|---|---|
| **Not a Finding** | The check was performed and sufficient evidence shows the requirement is met |
| **Open** | The requirement is applicable and evidence shows it is not met |
| **Not Applicable** | The requirement is outside the approved scope, with documented rationale |
| **Not Reviewed** | Evidence is unavailable or the check has not been completed |

Do not use `Not a Finding` for code that has not been built, deployed, or tested where the rule requires operational behavior.

For each rule, capture:

```text
Benchmark:        [title, version, release, release date]
Identifiers:      [V-ID, SV-/Rule ID, SRG ID, CCI exactly as published]
Title / Severity: [verbatim title and benchmark severity]
Applicability:    [applicable or N/A rationale and approval]
Responsibility:   [APP / EDGE / PLATFORM / IDP / SHARED]
Status:           [Not a Finding / Open / Not Applicable / Not Reviewed]
Evidence:         [artifact, command/test, timestamp, environment, result]
Analysis:         [how the evidence satisfies or fails the check text]
Remediation:      [specific change, owner, and validation step]
```

## Reference Files

| File | Load when |
|---|---|
| `references/controls.md` | Mapping a review observation to likely API SRG, Web Server SRG, or ASD STIG controls; checking applicability or responsibility |
| `references/reference.md` | Reviewing implementation and evidence for TLS, proxies, PKI, audit logs, tokens, sessions, API keys, CORS, rate limits, FIPS, or reporting |
| `references/sources.md` | Making a version-sensitive compliance, Go FIPS, TLS, or JWT claim; refreshing the benchmark snapshot |
