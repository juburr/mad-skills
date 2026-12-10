# Rust Security Review Checklist

Use this rubric for a full audit. Mark each item reviewed, not applicable, or not
verified, and explain material gaps.

## Scope and Evidence

- [ ] Record the reviewed commit, workspace members, packages, lockfile, and dirty
      working-tree state.
- [ ] Record Rust version/MSRV, edition, supported targets, production features,
      profiles, and deployment environment.
- [ ] Identify attacker capabilities, protected assets, trust boundaries, and
      privileged components.
- [ ] State whether source, dependencies, build/CI, infrastructure, and deployment
      configuration are in scope.
- [ ] Separate static inspection from commands actually executed.
- [ ] Record uninspected generated, vendored, native, or remote material.

## Execution Safety

- [ ] Inspect `.cargo/config*`, toolchain files, build scripts, proc macros,
      workspace members, source patches, git dependencies, and CI before building.
- [ ] Obtain authorization before running target-supplied code or installing tools.
- [ ] Remove secrets and restrict network/filesystem access for untrusted code.
- [ ] Record every command, tool version, target, feature set, and relevant output.

## Unsafe and FFI

- [ ] Inventory `unsafe`, unsafe traits, unsafe attributes, raw pointers,
      `MaybeUninit`, raw-parts constructors, unchecked APIs, and transmutation.
- [ ] Verify a complete local proof and `// SAFETY:` explanation for each unsafe
      operation.
- [ ] Check validity, initialization, aliasing, provenance, alignment, allocation,
      lifetime, size arithmetic, and unwind assumptions.
- [ ] Verify FFI ABI/layout, ownership, allocator pairing, string lifetime, callback
      lifetime, and panic/exception behavior.
- [ ] Justify every manual `Send`/`Sync` implementation, including foreign-library
      thread-safety and destruction races.
- [ ] Apply Rust 2024 unsafe extern, unsafe attribute, unsafe-op, environment, and
      `static mut` rules when relevant.

## Input and Availability

- [ ] Bound encoded bytes, decoded bytes, collection size, nesting, numeric range,
      processing time, concurrent work, and queued work.
- [ ] Check arithmetic, casts, offsets, allocation sizes, shifts, division, and
      signedness with attacker-controlled values.
- [ ] Review panics, assertions, indexing, unwrap/expect, process abort, stack
      exhaustion, and destructor panics on reachable paths.
- [ ] Review deserializer limits, semantic validation, unknown/duplicate fields,
      custom visitors, and untagged-enum ambiguity.
- [ ] Review regex/parser complexity, compression expansion, many-small-item cases,
      caches, and retry amplification.

## Filesystem and Processes

- [ ] Define the allowed directory/file capability and reject absolute, prefixed,
      parent, and other disallowed components.
- [ ] Address symlinks, hard links, parent replacement, TOCTOU, exclusive creation,
      initial permissions, and existing destinations.
- [ ] For archives, bound total/per-entry bytes, entries, depth, expansion ratio,
      special entries, and partial output.
- [ ] Review temporary-file naming/lifetime, cleanup, atomic publication, durability,
      and cross-filesystem behavior.
- [ ] Distinguish shell injection, executable selection, option injection, PATH/env,
      Windows batch behavior, working directory, inherited handles, output limits,
      timeout, and child cleanup.

## Web and Data

- [ ] Apply header, encoded/decoded body, multipart, connection, queue, rate, and
      timeout limits across all extractors and streaming paths.
- [ ] Verify authentication and object/action authorization on every route, tenant,
      background transition, and public exception.
- [ ] Review session rotation/revocation, cookie flags/scope, CSRF tokens, CORS, and
      trusted-proxy headers.
- [ ] Apply a destination/origin allowlist, connection-bound DNS/IP policy, redirect
      revalidation, credential stripping, proxy policy, and response limits to SSRF
      surfaces.
- [ ] Use SQL parameters for values and allowlists for identifiers/fragments; retain
      database and tenant authorization.
- [ ] Verify contextual output encoding and every raw/safe template bypass.
- [ ] Review TLS verification, trust roots, client identity, security headers,
      sensitive logging, and error disclosure.

## Cryptography and Secrets

- [ ] Use a maintained standard protocol implementation with the exact provider and
      features identified.
- [ ] Use a correctly seeded CSPRNG and account for entropy failure, fork, and VM
      snapshot behavior.
- [ ] Define nonce uniqueness, per-key limits, concurrency, persistence, rollback,
      and rekeying.
- [ ] Verify signatures/MACs over canonical domain-separated data and validate all
      token claims and replay requirements.
- [ ] Compare fixed-length authenticators through a library verification API or
      constant-time operation.
- [ ] Use current password-hashing guidance, bounded input, unique salts, parameter
      migration, rate limits, and deliberate pepper storage.
- [ ] Prevent secret logging/serialization and document zeroization, memory-locking,
      crash-dump, rotation, backup, and revocation limitations.
- [ ] Treat FIPS/compliance as a verified module, platform, configuration, security
      policy, and operational claim—not a feature flag.

## Async and Concurrency

- [ ] Review locks across awaits, lock ordering, poison recovery, blocking runtime
      work, and bounded blocking pools.
- [ ] Check cancellation safety and partial state at every await in privileged or
      durable operations.
- [ ] Bound tasks, channels, pools, retries, downstream calls, and total deadlines.
- [ ] Eliminate check-then-act authorization/state races across suspension points.
- [ ] Observe task failures and define structured cancellation and secure shutdown.

## Dependencies, Build, and Release

- [ ] Query live advisories for the exact lockfile and assess version, target,
      feature, dependency kind, and reachability.
- [ ] Review build scripts, proc macros, generated/native code, source replacement,
      registries, git/path dependencies, and compiler/linker wrappers.
- [ ] Review default and production feature matrices on each supported target.
- [ ] Use lockfile/source policy, immutable CI action pins, least permissions,
      untrusted-PR separation, protected release jobs, and scoped publishing
      credentials.
- [ ] Verify package contents, provenance, ownership, and recovery/rotation paths.

## Finding Format

For every confirmed or suspected issue, provide:

```text
Title: concise vulnerability or hardening statement
Severity: critical/high/medium/low or defense-in-depth
Confidence: high/medium/low
Location: file:line, symbol, package, feature, target
Evidence: attacker-controlled source -> transformations -> sensitive operation
Violated invariant/control: exact rule that fails
Conditions: configuration, privileges, reachability, deployment assumptions
Impact: concrete confidentiality, integrity, availability, soundness, or compliance result
Remediation: smallest safe change, compatibility cost, migration notes
Verification: regression test, assertion, tool, or manual proof
Sources: primary documentation/advisory and date checked
```

Do not inflate severity based solely on the presence of unsafe code or an advisory.
Do not lower severity merely because exploitation requires malformed input when the
input is explicitly attacker-controlled.

## Completion Summary

End the review with:

- reviewed commit and configurations;
- confirmed findings grouped by severity;
- defense-in-depth recommendations kept separate;
- commands executed and whether they ran target code;
- files, targets, features, generated/native code, and environments not reviewed;
- unresolved assumptions and the next verification action for each;
- an explicit statement when no material issue was found rather than a claim that
  the software is secure.
