# Go Security Version Notes

This is a time-stamped research aid, not a timeless minimum-version policy.

**Snapshot verified: 2026-12-10.** Recheck the official download feed, release history, package documentation, vulnerability database, and FIPS page whenever this reference is used.

## Supported Patch Releases at This Snapshot

The Go project supports security fixes for the two most recent major releases. On 2026-12-10, the current supported patch releases are:

- Go 1.27.5, released 2026-12-08;
- Go 1.26.12, released 2026-12-08.

Go 1.27.5 includes security fixes in `encoding/json`, `encoding/json/v2`, `mime`, `mime/multipart`, and `net/http`. Go 1.26.12 includes security fixes in `mime`, `mime/multipart`, and `net/http`.

Do not turn these numbers into a permanent “minimum safe version.” Determine the application's effective toolchain, then compare it to:

- downloads: <https://go.dev/dl/>;
- release history and patch notes: <https://go.dev/doc/devel/release>;
- Go security policy and advisories: <https://go.dev/security/>;
- Go vulnerability database: <https://pkg.go.dev/vuln/>.

## Go 1.27 Security-Relevant Changes

Read the complete release notes: <https://go.dev/doc/go1.27>.

- `encoding/json/v2` and `encoding/json/jsontext` are available without the earlier experiment gate. Their defaults are stricter than JSON v1 in important ways, including rejection of duplicate object names and invalid UTF-8. Migration changes other behavior too; add protocol compatibility tests.
- `http.Server.MaxHeaderValueCount` and `http.DefaultMaxHeaderValueCount` can cap the number of accepted header values.
- The `goroutineleak` runtime/pprof profile is generally available, including at `/debug/pprof/goroutineleak` when pprof endpoints are exposed. It detects an important but incomplete class of permanently blocked goroutines.
- Goroutines created while `runtime/secret` secret mode is active now inherit secret mode.
- `crypto/mldsa` implements ML-DSA, X.509 and TLS add ML-DSA support, and TLS can enable MLKEM1024. These are protocol capabilities, not automatic application migrations.
- `tls.Config.Rand` is deprecated. Deterministic cryptographic testing should use test-only facilities such as `testing/cryptotest.SetGlobalRandom`.

The new pprof endpoint is also an exposure to review: a production import of `net/http/pprof` can publish more operational data than an older endpoint allowlist anticipated.

## Go 1.26 Security-Relevant Changes

Read the complete release notes: <https://go.dev/doc/go1.26>.

- Heap base-address randomization is enabled on 64-bit platforms as a defense-in-depth improvement, especially for cgo memory-safety defects.
- The experimental `runtime/secret` package can erase some temporaries and suppress secret-mode execution from profiles and debugging. It does not guarantee erasure of arbitrary Go values.
- `httputil.ReverseProxy.Director` is deprecated because a malicious client can use hop-by-hop headers to remove headers that `Director` added. Use `Rewrite`.
- `net/url.Parse` rejects malformed host subcomponents containing invalid colons.
- Hybrid `SecP256r1MLKEM768` and `SecP384r1MLKEM1024` TLS exchanges are enabled by default.
- Multiple cryptographic APIs now ignore legacy caller-supplied randomness parameters and use an internal secure source. This change is API-specific. `ed25519.GenerateKey` changes only the behavior of a nil parameter; explicit non-nil readers remain accepted.
- `testing/cryptotest.SetGlobalRandom` provides deterministic test-scoped cryptographic randomness.
- Go Cryptographic Module v1.26.0 can be selected with `GOFIPS140`.

Avoid broad claims such as “all crypto randomness parameters are ignored.” Check the exact API documentation for the effective Go release.

## Go 1.25 Security-Relevant Changes

Read the complete release notes: <https://go.dev/doc/go1.25>.

- `http.CrossOriginProtection` rejects non-safe cross-origin browser requests using Fetch Metadata and origin signals. Go 1.25.0 was affected by CVE-2025-47910; use Go 1.25.1 or later when relying on the control, and prefer a currently supported release.
- SHA-1 signature algorithms are disabled by default in TLS 1.2. The `tlssha1=1` compatibility switch weakens that default and should be exceptional and temporary.
- `go build -asan` enables C allocation leak detection by default, useful for cgo testing.

The Go 1.25 release line is no longer one of the two supported lines at this snapshot. Historical feature availability does not make an old patch line a sound deployment target.

## Go 1.24 Security-Relevant Changes

Read the complete release notes: <https://go.dev/doc/go1.24>.

- `os.Root` and `os.OpenRoot` provide directory-scoped filesystem operations that prevent escapes, including through symlinks. The `os` package received a related security fix in Go 1.24.3; use a current supported release rather than treating 1.24.0 as a safe baseline.
- `cipher.NewGCMWithRandomNonce` generates and prepends a random AES-GCM nonce.
- `crypto/mlkem` implements ML-KEM-768 and ML-KEM-1024.
- TLS enables the hybrid X25519MLKEM768 key exchange by default when curve preferences are not overridden.
- Go introduced the current `GOFIPS140` and `GODEBUG=fips140=...` mechanisms.

`os.Root` is an operating-system-enforced boundary. `filepath.IsLocal`, `filepath.Localize`, prefix checks, and lexical cleaning are useful validation tools but do not independently provide the same symlink-safe containment.

## Current Go FIPS 140-3 Status

Always consult <https://go.dev/doc/security/fips140>; aliases, certificate status, supported environments, and available modules change.

At the 2026-12-10 snapshot:

- Go Cryptographic Module v1.26.0 is covered by CMVP Certificate #5581 and CAVP Certificate A8028. The certified iteration is available from Go 1.26.12, Go 1.27.5, and Go 1.28.
- Go Cryptographic Module v1.0.0 is covered by CMVP Certificate #5247 and CAVP Certificate A6650. It is available from Go 1.24.8, Go 1.25.2, and Go 1.26.
- `GOFIPS140=v1.26.0` or another explicit module version selects that module and enables FIPS mode by default.
- `GOFIPS140=certified` selects the latest module with a CMVP validation certificate. `inprocess` selects the latest module on the CMVP Modules In Process list. These aliases update only in major Go releases.
- `GODEBUG=fips140=on` enables FIPS mode at runtime. `GODEBUG=fips140=only` additionally tries to reject noncompliant algorithms, but the Go documentation calls it a best-effort testing, assessment, and debugging mode that is not intended for production.
- `crypto/fips140.Enabled` reports whether FIPS mode is active, and `crypto/fips140.Version` reports the selected module.

A module certificate alone does not certify an application's full build, deployment, key management, operating environment, or operational procedures. Tie any compliance claim to the applicable Security Policy and organizational assessment.

## Version Review Procedure

For each review:

1. Identify the effective Go version for every build artifact.
2. Check whether the major release is still supported.
3. Compare the exact patch against release history and applicable Go vulnerability entries.
4. Check version-sensitive semantics used by the code, including URL parsing, HTTP controls, JSON behavior, TLS defaults, `os.Root`, and FIPS selection.
5. Inspect compatibility `GODEBUG` and `GOEXPERIMENT` settings that restore older behavior.
6. Record evidence and dates in the finding; avoid unsupported claims such as “latest” or “safe.”
