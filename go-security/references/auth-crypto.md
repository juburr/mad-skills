# Authentication, Authorization, Sessions, and Cryptography

Load this reference for identity, access control, tokens, cookies, password storage, randomness, encryption, TLS, secret handling, and FIPS questions.

## Authentication and Authorization

Authentication establishes an identity. Authorization decides whether that identity may perform a specific action on a specific resource. A valid login or token is never, by itself, proof of resource access.

Review the complete path from route registration to data access:

1. Identify which middleware actually runs for the route.
2. Determine which identity and tenant values are trusted.
3. Check the action, object, and tenant at the point of use.
4. Ensure batch, export, websocket, background-job, and administrative paths enforce equivalent policy.
5. Verify denial behavior and audit events without leaking the existence of inaccessible objects.

Prefer default-protected route groups. Public routes should be an explicit, small allowlist. Do not trust client-supplied role, owner, account, organization, or tenant fields when a server-side identity can supply them.

For object-level access, scope the query itself when practical:

```go
row := db.QueryRowContext(
    ctx,
    `SELECT body FROM documents WHERE id = ? AND tenant_id = ?`,
    documentID,
    principal.TenantID,
)
```

Central policy helpers improve consistency, but verify that callers cannot bypass them through a lower-level repository or alternate transport.

## JWT and Other Signed Tokens

Treat every token field as untrusted until signature verification and claim validation both succeed.

With `github.com/golang-jwt/jwt/v5`, constrain the method and validate the application claims:

```go
token, err := jwt.ParseWithClaims(
    rawToken,
    &jwt.RegisteredClaims{},
    func(token *jwt.Token) (any, error) {
        if token.Method.Alg() != jwt.SigningMethodRS256.Alg() {
            return nil, fmt.Errorf("unexpected signing method")
        }
        return verificationKey, nil
    },
    jwt.WithValidMethods([]string{jwt.SigningMethodRS256.Alg()}),
    jwt.WithIssuer(expectedIssuer),
    jwt.WithAudience(expectedAudience),
    jwt.WithExpirationRequired(),
)
if err != nil || !token.Valid {
    return errInvalidToken
}
```

Adapt the method and key type to the protocol; do not copy RS256 by default.

- Migrate away from the archived `github.com/dgrijalva/jwt-go`; use a maintained library and review its advisories and parser options.
- Pin the allowed algorithm or algorithms. Never derive accepted algorithms from the token header alone.
- Validate issuer, audience, expiry, not-before, token purpose, and any protocol-specific nonce.
- Use a modest, documented clock tolerance only when necessary.
- Treat `kid`, `jku`, `x5u`, and similar header values as selectors, not trusted paths or URLs. Resolve only against a local allowlist or a tightly controlled, cached key set.
- Reject duplicate or ambiguous JSON representations. Confirm how the selected library handles duplicate keys and numeric dates.
- Keep access tokens short-lived. Design revocation, key rotation, and incident response for the actual threat model.
- Never log raw bearer tokens.

Typed verification keys reduce some algorithm-confusion mistakes, but do not replace an explicit allowed-method policy.

## Sessions and Cookies

Prefer opaque, high-entropy session identifiers when the server can maintain session state.

- Generate identifiers with `crypto/rand`.
- Rotate the identifier after authentication, privilege change, and other fixation-sensitive transitions.
- Revoke server-side state on logout and material account changes.
- Store only a verifier or keyed digest when disclosure of the session store is in scope.
- Bound absolute and idle lifetime.

Cookie settings should match the deployment:

```go
http.SetCookie(w, &http.Cookie{
    Name:     "__Host-session",
    Value:    encodedSession,
    Path:     "/",
    Secure:   true,
    HttpOnly: true,
    SameSite: http.SameSiteLaxMode,
    MaxAge:   sessionMaxAgeSeconds,
})
```

The `__Host-` prefix requires `Secure`, `Path=/`, and no `Domain`. Use `SameSite=None` only with `Secure` and when cross-site behavior is intentional. Avoid a broad `Domain` unless subdomains must share the cookie.

Signing provides integrity and authenticity, not confidentiality. Encrypt a cookie when its contents must be hidden, and still authenticate the ciphertext. Prefer a maintained session library or an AEAD construction over a custom encoding. Include key identifiers and support overlap during rotation.

Gosec G124 flags common missing `Secure`, `HttpOnly`, and `SameSite` cookie attributes. Confirm whether the cookie is security-sensitive and whether a trusted component modifies it before reporting.

## Passwords and Recovery Secrets

Use a password hashing function designed for password storage, such as Argon2id or bcrypt, with a unique random salt and a cost appropriate to the service's latency and memory budget.

- Store the algorithm, parameters, salt, and hash in a versioned encoding.
- Rehash after successful authentication when parameters are outdated.
- Cap request body size before hashing and rate-limit authentication and recovery paths.
- Prevent user enumeration with consistent responses and broadly similar work.
- Treat bcrypt inputs longer than 72 bytes deliberately; reject them or use a documented pre-hashing design that avoids ambiguous truncation.
- Use independent high-entropy, single-use, expiring recovery and verification tokens. Store a digest rather than the raw token when practical.
- Do not use fast general-purpose hashes such as SHA-256 alone for passwords.

Gosec G404 detects insecure randomness. G401 through G406 and G501 through G507 cover weak primitives, configurations, and imports; a finding still requires context.

## API Keys, MACs, and Secret Comparisons

- Generate API keys and recovery secrets with enough `crypto/rand` entropy; do not derive them from timestamps, counters, usernames, or UUID versions without the required unpredictability.
- Use a public prefix only as a lookup identifier. Store a fixed-size digest or keyed verifier for the secret portion, and scope, expire, rotate, and revoke the credential.
- Use `hmac.Equal` to verify MACs and `subtle.ConstantTimeCompare` for equal-length secret values when no higher-level verification API exists.
- Parse and normalize public structure before the constant-time comparison; do not invent a custom signature or MAC format.
- Use the standard signature verification API and check its error. A constant-time byte comparison does not verify a digital signature.
- Rate-limit verification even for high-entropy credentials, and never log the presented secret.

Constant-time comparison does not make low-entropy passwords or PINs safe to store with a fast hash.

## Randomness and Key Generation

Use `crypto/rand` for secrets, tokens, nonces that must be unpredictable, salts, and key material. Do not seed `math/rand` from time and use it for security decisions.

Recent Go releases let several cryptographic APIs obtain randomness internally and may ignore legacy randomness parameters. Check the documentation for the exact API and supported Go version rather than generalizing this behavior. For example, explicit non-nil randomness remains the conventional call for `ed25519.GenerateKey`:

```go
publicKey, privateKey, err := ed25519.GenerateKey(rand.Reader)
```

Handle randomness errors. Use deterministic randomness only in tests, with test-only scope that cannot enter production builds.

Use `testing/cryptotest` only for test-time behavioral checks of cryptographic implementations. It does not prove that a design or implementation is secure.

## Authenticated Encryption

Prefer an AEAD such as AES-GCM or ChaCha20-Poly1305. A nonce must never repeat for the same key.

For Go 1.24 and later, `cipher.NewGCMWithRandomNonce` generates and prepends a random nonce:

```go
block, err := aes.NewCipher(key)
if err != nil {
    return nil, err
}
aead, err := cipher.NewGCMWithRandomNonce(block)
if err != nil {
    return nil, err
}
ciphertext := aead.Seal(nil, nil, plaintext, associatedData)
```

When managing nonces yourself:

- Generate a nonce of `aead.NonceSize()` with `crypto/rand`, or use a construction with a safely managed counter.
- Make nonce allocation atomic across processes and restarts if counters are used.
- Store or transmit the nonce with the ciphertext; it need not be secret.
- Authenticate context such as record type, version, tenant, or immutable identifier as associated data.
- Rotate keys before any construction-specific usage limit.

Do not use unauthenticated encryption or invent an encrypt-then-MAC format without a protocol review. Gosec G407 flags hard-coded nonces; also review dynamically repeated nonces.

## TLS

Start with normal certificate and hostname verification:

```go
transport := &http.Transport{
    TLSClientConfig: &tls.Config{
        MinVersion: tls.VersionTLS12,
    },
}
```

For an `http.Transport`, the request URL normally supplies the TLS server name. A direct `tls.Client` or unusual custom dial path must set `ServerName` or otherwise implement correct peer verification.

- Do not set `InsecureSkipVerify` in production merely to accept a private CA or hostname mismatch. Supply an appropriate root pool and correct names.
- If a specialized protocol truly needs custom verification, use `VerifyConnection` and document the full invariant. `VerifyPeerCertificate` is not called on resumed connections, while `VerifyConnection` is.
- Remember that `InsecureSkipVerify` also disables normal hostname verification unless custom verification replaces it.
- Keep root pools scoped to the intended trust domain. Appending a private CA to system roots broadens trust.
- Prefer the default cipher-suite and curve choices on supported Go versions unless an interoperability or compliance requirement says otherwise.
- Protect private keys at rest and in memory, and plan certificate rotation.
- Never enable `KeyLogWriter` in production; its output permits TLS traffic decryption.
- Keep the Go patch release current. TLS and X.509 fixes often cannot be mitigated solely by application code.

Gosec G402 detects many insecure TLS configurations. Gosec G123 specifically detects configurations where session resumption can bypass `VerifyPeerCertificate` because `VerifyConnection` is unset.

## SSH

- Never use `ssh.InsecureIgnoreHostKey` outside a tightly scoped test. Use `knownhosts.New`, a pinned host key, or a deliberately managed host-certificate authority.
- Do not accept a host key merely because its algorithm is familiar; bind the expected key or CA to the intended host identity.
- On SSH servers, keep `PublicKeyCallback` decisions connection-local and avoid shared mutable authentication state that can carry approval from one key or connection to another.
- Constrain commands, forwarding, subsystems, and environment variables independently after authentication.

Gosec G106 flags `ssh.InsecureIgnoreHostKey`; G408 flags stateful `ssh.PublicKeyCallback` misuse.

## Algorithms and Protocol Choices

Avoid MD5, SHA-1 signatures, DES, RC4, Blowfish, and legacy CBC designs for new security protocols. A non-cryptographic checksum is acceptable for accidental-corruption detection when it is not used as an authenticity boundary.

Current gosec releases include:

- G401 for MD5 or SHA-1 use and G501/G505 for those imports;
- G403 for RSA keys shorter than 2048 bits;
- G405 for DES or RC4 and G502/G503 for those imports;
- G406 for MD4 or RIPEMD-160 and G506/G507 for those imports;
- G407 for a hard-coded IV or nonce;
- G408 for stateful misuse of `ssh.PublicKeyCallback`, which can cause an authentication bypass.

Post-quantum or hybrid primitives added by recent Go releases are protocol building blocks, not automatic upgrades. Interoperability, message formats, downgrade handling, key lifecycle, and the applicable standard still need review.

## FIPS 140

Do not claim compliance solely because an application imports approved algorithms or sets a `GODEBUG` flag.

- Select the correct certified Go Cryptographic Module and a Go patch release that contains it.
- Enable it with `GOFIPS140` according to the official Go FIPS documentation.
- Use `fips140.Enabled` and `fips140.Version` where the application must verify runtime state.
- Treat `GODEBUG=fips140=only` as an assessment aid. The Go documentation explicitly describes it as best effort and not for production use.
- Validate the complete operational environment, build, key management, and deployment against the organization's compliance requirements.

The authoritative certificate mapping changes over time: <https://go.dev/doc/security/fips140>.

## Secret Lifetime and Memory

- Do not place secrets in URLs, command-line arguments, panic messages, metrics labels, traces, or ordinary logs.
- Redact at structured logging boundaries and test the redactor. Preserve enough information for security investigations without copying credentials.
- Do not use `sync.Pool` for secret-bearing buffers; pooled data can be retained and observed by unrelated work.
- Zero mutable key material when it materially reduces exposure, but do not promise reliable erasure for immutable strings or arbitrary Go heap objects.
- The experimental `runtime/secret` package can suppress participating goroutine stacks from profiling and debugging and erase some temporaries, but it does not replace access control, redaction, or process isolation.

## Authentication and Cryptography Checklist

- Is authorization enforced for the action, object, and tenant at the point of use?
- Are public routes and privileged bypasses explicit and narrow?
- Are token algorithms, issuers, audiences, lifetimes, and key selectors constrained?
- Do cookies have appropriate scope, lifetime, rotation, and browser protections?
- Are password and recovery workflows rate-limited and resistant to enumeration?
- Are random values generated by a cryptographically secure source?
- Can an AEAD nonce repeat for the same key?
- Does TLS retain normal chain and hostname verification?
- Are cryptographic choices current for the protocol and supported Go version?
- Are FIPS statements tied to the official module certificate and deployment evidence?
