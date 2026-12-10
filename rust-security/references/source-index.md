# Authoritative Source Index

Use primary sources for version-sensitive security claims. Resolve the project's
exact toolchain and dependency versions, prefer documentation or source at that
tag, and record the date checked. A link here is an entry point, not a claim that
the latest branch matches the reviewed project.

## Rust Language and Standard Library

- [Rust releases](https://github.com/rust-lang/rust/releases) — current stable
  releases and patch notes.
- [Rust Reference](https://doc.rust-lang.org/reference/) — language semantics.
- [Rustonomicon](https://doc.rust-lang.org/nomicon/) — unsafe Rust and FFI guidance.
- [Unsafe Code Guidelines reference](https://rust-lang.github.io/unsafe-code-guidelines/)
  — developing model for layout, validity, and unsafe code. Treat unresolved areas
  as such.
- [Rust 2024 unsafe extern](https://doc.rust-lang.org/edition-guide/rust-2024/unsafe-extern.html)
- [Rust 2024 unsafe attributes](https://doc.rust-lang.org/edition-guide/rust-2024/unsafe-attributes.html)
- [Rust 2024 unsafe operations in unsafe functions](https://doc.rust-lang.org/edition-guide/rust-2024/unsafe-op-in-unsafe-fn.html)
- [Rust 2024 newly unsafe functions](https://doc.rust-lang.org/edition-guide/rust-2024/newly-unsafe-functions.html)
- [Rust 2024 static mutable references](https://doc.rust-lang.org/edition-guide/rust-2024/static-mut-references.html)
- [`slice::from_raw_parts` safety contract](https://doc.rust-lang.org/std/slice/fn.from_raw_parts.html)
- [`CString::as_ptr` documentation](https://doc.rust-lang.org/std/ffi/struct.CString.html#method.as_ptr)
- [Rust FFI and unwinding](https://doc.rust-lang.org/nomicon/ffi.html#ffi-and-unwinding)
- [Standard filesystem module](https://doc.rust-lang.org/std/fs/) — platform and
  TOCTOU cautions.

Use the documentation corresponding to the project's declared or pinned Rust
version when behavior changed across releases.

## Cargo and the Rust Supply Chain

- [Cargo Reference](https://doc.rust-lang.org/cargo/reference/) — manifests,
  features, profiles, configuration, registries, build scripts, and environment.
- [Cargo build scripts](https://doc.rust-lang.org/cargo/reference/build-scripts.html)
- [Cargo configuration](https://doc.rust-lang.org/cargo/reference/config.html)
- [RustSec advisory database](https://github.com/RustSec/advisory-db) — canonical
  advisory records and status history.
- [RustSec advisory search](https://rustsec.org/advisories/) — live advisory lookup.
- [`cargo-audit`](https://github.com/RustSec/rustsec/tree/main/cargo-audit)
- [`cargo-deny`](https://github.com/EmbarkStudios/cargo-deny)
- [`cargo-vet`](https://github.com/mozilla/cargo-vet)
- [Rust security announcements](https://blog.rust-lang.org/security/) — compiler,
  standard library, and Cargo security notices.
- [crates.io policies](https://crates.io/policies) and
  [crates.io documentation](https://doc.rust-lang.org/cargo/reference/publishing.html)
  — publishing behavior and policy entry points.

Check upstream release notes and repository security advisories in addition to
RustSec, especially for native libraries, tools, and operational defects.

## Unsafe-Code Validation Tools

- [Miri README](https://github.com/rust-lang/miri/blob/master/README.md) — supported
  commands, current flags, isolation, aliasing models, and limitations.
- [Rust sanitizer documentation](https://doc.rust-lang.org/beta/unstable-book/compiler-flags/sanitizer.html)
  — use the current Unstable Book section for the selected nightly toolchain.
- [`cargo-fuzz`](https://github.com/rust-fuzz/cargo-fuzz)
- [`cargo-careful`](https://github.com/RalfJung/cargo-careful)
- [Loom](https://github.com/tokio-rs/loom) — model checking for small concurrent
  Rust programs.

Verify tool flags with the installed tool's `--help`; nightly-only behavior changes
frequently.

## Web and Application Security

- [OWASP Cheat Sheet Series](https://cheatsheetseries.owasp.org/) — maintained
  defensive guidance.
- [OWASP SSRF Prevention](https://cheatsheetseries.owasp.org/cheatsheets/Server_Side_Request_Forgery_Prevention_Cheat_Sheet.html)
- [OWASP CSRF Prevention](https://cheatsheetseries.owasp.org/cheatsheets/Cross-Site_Request_Forgery_Prevention_Cheat_Sheet.html)
- [OWASP Authentication](https://cheatsheetseries.owasp.org/cheatsheets/Authentication_Cheat_Sheet.html)
- [OWASP Password Storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html)
- [OWASP File Upload](https://cheatsheetseries.owasp.org/cheatsheets/File_Upload_Cheat_Sheet.html)
- [IANA IPv4 special-purpose registry](https://www.iana.org/assignments/iana-ipv4-special-registry/iana-ipv4-special-registry.xhtml)
- [IANA IPv6 special-purpose registry](https://www.iana.org/assignments/iana-ipv6-special-registry/iana-ipv6-special-registry.xhtml)

Framework and client documentation:

- [axum documentation](https://docs.rs/axum/)
- [tower-http documentation](https://docs.rs/tower-http/)
- [Actix Web documentation](https://docs.rs/actix-web/)
- [Rocket documentation](https://rocket.rs/guide/)
- [reqwest documentation](https://docs.rs/reqwest/)
- [reqwest DNS resolver source](https://github.com/seanmonstar/reqwest/blob/master/src/dns/resolve.rs)
- [reqwest redirect source](https://github.com/seanmonstar/reqwest/blob/master/src/redirect.rs)

Read documentation for the resolved version. Defaults for body extractors,
timeouts, redirects, and TLS providers are not stable cross-version facts.

## Cryptography and Secrets

- [RustCrypto organization](https://github.com/RustCrypto) — primitive and protocol
  crate repositories, release notes, and security policies.
- [rustls documentation](https://docs.rs/rustls/) and
  [rustls repository](https://github.com/rustls/rustls) — versioned provider and TLS
  configuration guidance.
- [AWS-LC-RS repository](https://github.com/aws/aws-lc-rs)
- [AWS-LC-FIPS sys guidance](https://github.com/aws/aws-lc-rs/tree/main/aws-lc-fips-sys)
- [NIST Cryptographic Module Validation Program](https://csrc.nist.gov/projects/cryptographic-module-validation-program)
  — module certificates and modules in process.
- [rand repository and changelog](https://github.com/rust-random/rand)
- [secrecy changelog](https://github.com/iqlusioninc/crates/blob/main/secrecy/CHANGELOG.md)
- [subtle constant-time primitives](https://github.com/dalek-cryptography/subtle)
- [Argon2 specification](https://www.rfc-editor.org/rfc/rfc9106)

For compliance, the NIST record and module security policy take precedence over a
crate feature description. Confirm module version, platform, build, algorithms,
and operational rules with the compliance owner.

## Async and Concurrency

- [Tokio mutex documentation](https://docs.rs/tokio/latest/tokio/sync/struct.Mutex.html)
  — when a standard mutex can be appropriate and when an async mutex is needed.
- [Tokio task documentation](https://docs.rs/tokio/latest/tokio/task/)
- [Tokio `spawn_blocking`](https://docs.rs/tokio/latest/tokio/task/fn.spawn_blocking.html)
- [Rust `Send` documentation](https://doc.rust-lang.org/std/marker/trait.Send.html)
- [Rust `Sync` documentation](https://doc.rust-lang.org/std/marker/trait.Sync.html)

Runtime behavior depends on enabled features and runtime configuration; verify the
project's actual setup.

## CI and Provenance

- [GitHub Actions security hardening](https://docs.github.com/en/actions/security-for-github-actions/security-guides/security-hardening-for-github-actions)
- [GitHub workflow permissions](https://docs.github.com/en/actions/writing-workflows/workflow-syntax-for-github-actions#permissions)
- [OpenID Connect in GitHub Actions](https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/about-security-hardening-with-openid-connect)
- [SLSA specification](https://slsa.dev/spec/)

Review the CI provider's current documentation for untrusted contributions,
reusable workflows, secrets, caches, artifacts, environments, and identity tokens.

## Source Verification Rules

When citing a fact:

1. Prefer a specification, official documentation, source at the relevant tag, or
   canonical advisory over a blog summary.
2. Record the exact version/commit and date checked.
3. Quote the narrow behavior that supports the finding.
4. Separate current upstream behavior from behavior in the reviewed version.
5. Treat withdrawn advisories, provider defaults, certification status, and nightly
   tool flags as especially volatile.
6. If authoritative sources disagree or the relevant material is unavailable,
   mark the finding unverified instead of filling the gap from memory.
