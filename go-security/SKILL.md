---
name: go-security
description: Guides security-focused implementation and review of Go applications
  and libraries. Use when auditing Go code, hardening HTTP or filesystem
  boundaries, handling untrusted input, reviewing authentication or cryptography,
  or assessing dependency and toolchain risk.
---

# Go Security

Use this skill for security-specific implementation and review, not as a generic Go style guide. Prefer current standard-library protections and repository-native patterns. Treat every static-analysis result as a lead until a source-to-sink path and security impact are confirmed.

## Start with Trust and Freshness

Before reading deeply or running commands:

1. **Classify the target's trust level.**
   - Start with read-only inspection for unfamiliar or untrusted repositories.
   - Do not run builds, tests, fuzz targets, generators, cgo, project binaries, or downloaded tools unless the target is trusted or execution is isolated and authorized.
2. **Determine the actual build toolchain.**
   - Read `go.mod` (`go`, `toolchain`, `require`, `replace`, `exclude`, and `retract` directives).
   - Inspect CI workflows, container images, `.go-version`, tool-version files, release configuration, and deployment manifests.
   - When execution is safe, confirm with `go env GOVERSION`; for a built binary, inspect `go version -m`.
   - Do not treat the `go` directive as proof of the compiler used in production.
3. **Check patch-level freshness.**
   - Compare the production toolchain with the [Go release history](https://go.dev/doc/devel/release).
   - Run `govulncheck` only after the execution trust gate.
   - Verify version-specific or FIPS claims against official sources at review time. The snapshot in `references/version-notes.md` is context, not an authority.

## Route the Task

### Security Review

1. Define the exposed entry points, attacker-controlled inputs, protected assets, privileges, and deployment controls.
2. Inventory dangerous primitives using the triage table below.
3. Trace each candidate from input to security-sensitive operation.
4. Identify the invariant that must hold at the narrowest shared boundary.
5. Check alternate encodings, aliases, redirects, symlinks, retries, concurrent paths, and copies of security-sensitive state.
6. Account for controls enforced by a trusted proxy, service mesh, operating system, database, or deployment platform before reporting an application finding.
7. Run tools or tests only after the trust gate, then manually validate their output.
8. Report evidence and remaining uncertainty using the finding format below.

### Secure Implementation

1. Identify the trust boundary and misuse cases before choosing an API.
2. Prefer a standard-library primitive that enforces the boundary structurally, such as `os.Root`, `html/template`, parameterized SQL, or normal TLS verification.
3. Bound bytes, item counts, nesting or recursion, concurrency, and time independently.
4. Reject unsafe state explicitly. Do not silently truncate, normalize, or reinterpret it into an accepted form.
5. Add focused tests for one malicious case, one alternate bypass class, and one legitimate control.
6. Run the narrowest repository-native validation that is safe for the target.

## Danger Signal Triage

Load only the focused references needed for the signals present; do not read every reference by default.

| Signal | Review focus | Reference |
|---|---|---|
| `unsafe`, `uintptr`, `import "C"`, `#cgo` | Pointer lifetime, layout, ownership, linked native code, sanitizer coverage | `references/filesystem-process.md` |
| `os/exec`, shell invocation, external tools | Executable lookup, argument/option injection, environment, cancellation | `references/filesystem-process.md` |
| User-influenced file paths, `http.Dir`, archive extraction | Lexical traversal, symlink escape, TOCTOU, overwrite and resource budgets | `references/filesystem-process.md` |
| `http.Server`, bare serve functions, uploads, pprof | Timeouts, body/header limits, temporary files, debug exposure | `references/web-http.md` |
| `ReverseProxy`, forwarded headers, custom proxy logic | `Rewrite`, hop-by-hop headers, trusted-proxy boundaries, query and cookie parsing | `references/web-http.md` |
| Outbound URLs, redirects, proxy environment variables | SSRF host policy, dialed IP policy, redirects, response limits | `references/web-http.md` |
| JWT, sessions, cookies, tenant or object access | Algorithm/key binding, claims, session integrity/confidentiality, authorization | `references/auth-crypto.md` |
| `tls.Config`, `VerifyPeerCertificate`, key or nonce handling | Normal verification, resumption, randomness, nonce uniqueness, secret lifetime | `references/auth-crypto.md` |
| SQL construction, templates, JSON/XML, compression | Injection, duplicate or trailing input, unsafe template sources, resource exhaustion | `references/parsing-resources.md` |
| Goroutines, shared maps, rate-limit or auth state | Data races, TOCTOU, leaks, unbounded work | `references/parsing-resources.md` |
| `go.mod`, `go:generate`, build tags, CI downloads | Vulnerable dependencies, native libraries, mutable tooling, workflow provenance | `references/tooling-supply-chain.md` |

## Cross-Cutting Review Rules

- Prefer an allowlist of intended behavior over a growing denylist.
- Distinguish lexical validation from an operating-system-enforced boundary.
- Treat timeouts and size limits as deployment-specific budgets; explain chosen values.
- Check every parsing or streaming boundary for bytes, counts, nesting, concurrency, and time.
- Check errors from authentication, authorization, cryptography, permission changes, persistence, flushing, and closing whenever failure affects the security invariant.
- Check both authentication and authorization. Authentication alone does not protect tenant or object access.
- Do not flag `0.0.0.0`, absent response headers, or internal debug listeners without checking the deployment boundary.
- Do not assume structured logging, an ORM, a JWT library, or a framework makes unsafe data flows safe automatically.
- Prefer current patched Go releases. Compatibility switches that restore legacy behavior require explicit risk acceptance.

## Finding Format

Order findings by severity. For each finding include:

- **Location:** file and line
- **Evidence:** attacker-controlled source, transformations, security-sensitive sink, and missing control
- **Impact:** concrete consequence and required preconditions
- **Confidence:** confirmed, likely, or needs runtime/deployment evidence
- **Remediation:** narrowest boundary-level fix
- **Validation:** malicious case, alternate bypass class, and legitimate control

Separate confirmed findings from hardening suggestions and tool-only signals. If no exploitable path is established, say so.

## Reference Files

| File | Load when |
|---|---|
| `references/filesystem-process.md` | Reviewing filesystem access, archives, static files, command execution, `unsafe`, cgo, or file permissions |
| `references/web-http.md` | Reviewing HTTP servers, uploads, CSRF, reverse proxies, forwarded headers, redirects, SSRF, or debug endpoints |
| `references/auth-crypto.md` | Reviewing authorization, JWTs, sessions, passwords, TLS, cryptographic randomness, nonces, FIPS, or secret memory |
| `references/parsing-resources.md` | Reviewing SQL, JSON/XML, templates, logs, decompression, concurrency, or resource-exhaustion risks |
| `references/tooling-supply-chain.md` | Reviewing modules, build configuration, CI, dependency tooling, gosec findings, tests, race detection, or fuzzing |
| `references/version-notes.md` | Needing current version-specific Go behavior, fixed-version context, FIPS module status, or authoritative source links |
