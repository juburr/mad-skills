# Cryptography and Secret Handling

Use this checklist for keys, tokens, nonces, password storage, TLS, signatures,
randomness, secret lifecycle, and compliance requirements.

## Begin With the Protocol

- Use a maintained, reviewed implementation of a standard protocol. Do not combine
  primitives into a new protocol without expert review.
- Define attacker capabilities, authenticated context, key ownership, replay
  behavior, rotation, revocation, and failure handling before selecting an API.
- Identify the exact crate version, enabled features, cryptographic provider, and
  target-specific backend. A safe default in one feature set may not apply to
  another.
- Treat parsing, canonicalization, and serialization as part of the cryptographic
  protocol. A valid signature over ambiguous data can still be insecure.

## Randomness

Use an operating-system-backed cryptographically secure generator or a CSPRNG that
implements the ecosystem's cryptographic RNG marker traits and is seeded correctly.
Names and exports change between rand releases; verify the API for the resolved
version rather than copying a versionless `OsRng` example.

- Never use fast non-cryptographic generators for keys, tokens, salts, or nonces.
- Handle entropy-source failure. Do not silently fall back to predictable values.
- Review fork and virtual-machine snapshot behavior. Thread-local generators may
  require explicit reseeding after a fork, and snapshots can duplicate state.
- Generate enough entropy for the intended attack cost and encode without reducing
  it through truncation or biased sampling.

## AEAD and Nonces

AEAD security requires a nonce policy per key.

- For AES-GCM and ChaCha20-Poly1305, nonce reuse can reveal relationships and enable
  forgery. Treat reuse as a key-compromise event.
- Enforce the construction's documented per-key message and byte limits; the point
  at which a birthday collision becomes likely is not an acceptable operating
  limit.
- For counters, persist state across restarts, prevent rollback, partition counters
  across writers, and rekey before exhaustion.
- For random nonces, prefer a construction with a sufficiently large nonce space
  and enforce a conservative rekey policy.
- Misuse-resistant constructions such as GCM-SIV reduce damage from accidental
  reuse; they do not make repeated nonces consequence-free.
- Authenticate protocol version, tenant, object identity, sequence information, or
  other required context as associated data.
- Never release unauthenticated plaintext. Use APIs that verify the tag before the
  caller can process the message.

Store the nonce with the ciphertext when the protocol permits; it normally need
not be secret. Keys must remain separate and access-controlled.

## Password Storage

- Use a password-hashing function designed for interactive password storage, such
  as Argon2id, through a maintained password-hash API.
- Consult current OWASP and library guidance, then benchmark memory, iterations,
  and parallelism on production-class hardware. Parameters must make verification
  expensive for attackers without enabling trivial login DoS.
- Generate a unique random salt for every password and store algorithm identifiers
  and parameters with the hash.
- Support parameter upgrades after successful authentication.
- Bound password input bytes before hashing, while applying a clear Unicode and
  normalization policy. Do not silently truncate.
- Keep any pepper in a managed secret store separate from the password database and
  plan rotation explicitly.
- Rate-limit attempts independently of hash cost.

## Signatures, MACs, and Tokens

- Use domain separation and sign/MAC a canonical, versioned representation.
- Verify algorithm and key identity from trusted configuration, not attacker-
  controlled token fields.
- Check expiry, not-before time, audience, issuer, subject, and replay requirements
  after cryptographic verification.
- Do not confuse public-key signatures with encryption or MACs with password hashes.
- Return a uniform authentication failure when detailed cryptographic errors would
  create an oracle.

## Constant-Time Comparison

Constant-time comparison is meaningful only for values with a fixed public length.
Slice implementations may return immediately when lengths differ.

```rust
use subtle::ConstantTimeEq;

fn equal_tag(expected: &[u8; 32], supplied: &[u8; 32]) -> bool {
    bool::from(expected.ct_eq(supplied))
}
```

Decode and validate length before comparison, or compare a fixed-length MAC/digest
of the supplied token. Length, network behavior, parsing, database lookup, and
error messages can still leak information. Prefer the protocol library's verify
method over a hand-written comparison.

## TLS

- Keep certificate-chain and hostname verification enabled. Add a specific private
  trust anchor rather than accepting invalid certificates or hostnames.
- Verify provider selection, supported algorithms, protocol versions, client-auth
  policy, and feature flags for the resolved rustls or native TLS version.
- Pinning adds rotation and outage risk. Use it only with a documented multi-key
  rollout and recovery design.
- Treat mTLS identity as authentication, not complete authorization.
- Protect private keys from logs, panic output, crash dumps, backups, and overly
  broad filesystem permissions.

## FIPS and Other Compliance Claims

Do not reduce FIPS status to a crate or feature checkbox. Establish all of:

- the exact validated cryptographic module and certificate status;
- the module/library version and allowed build configuration;
- the target operating system, architecture, and operational environment;
- approved algorithms, modes, key sizes, self-tests, and error behavior;
- whether the application actually operates within the module's security policy;
- evidence and sign-off required by the organization's compliance program.

`aws-lc-rs` can provide access to AWS-LC-FIPS builds, but enabling a `fips` feature
does not by itself prove that a deployed application is validated. Check the
current AWS-LC-FIPS documentation, NIST module status, and security policy with the
compliance owner. Describe a dependency as “FIPS-capable” until those conditions
are verified.

## Secret Lifecycle

- Prevent accidental `Debug`, `Display`, serialization, tracing, metrics, and error
  exposure. Current secrecy APIs include purpose-built secret wrappers; verify the
  API for the resolved version rather than assuming the older generic `Secret<T>`.
- Use `zeroize` or an equivalent for owned buffers when clearing is useful, but
  state its limits: copies, allocator behavior, registers, swap, crash dumps, and
  kernel or device buffers may retain data.
- Avoid unnecessary cloning and string conversion. Prefer short-lived byte buffers
  with clear ownership.
- Memory locking can reduce swapping but has platform limits and does not solve
  logging, copying, or process compromise.
- Rotate and revoke keys with versioned identifiers. Keep old decrypt/verify keys
  only for the required migration window.
- Ensure backups, telemetry, test fixtures, and panic reports follow the same secret
  policy as production storage.

## Validation

Use known-answer tests from the selected standard or library, negative tests for
modified ciphertext/signatures/context, nonce-uniqueness tests across restarts and
writers, key-rotation tests, malformed-input tests, and checks that logs and errors
do not contain secrets. Dynamic timing tests can detect regressions but cannot
prove constant-time behavior on every target.
