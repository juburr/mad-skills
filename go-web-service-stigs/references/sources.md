# Sources and Version-Verification Policy

Compliance and cryptographic guidance changes over time. Verify version-sensitive claims before using them in a finding or remediation plan.

## Authority Order

Use sources in this order when they disagree:

1. The exact official DISA benchmark package and approved tailored checklist for the assessed system.
2. Applicable DoD and organization-specific policy, including organization-defined parameters and Authorizing Official decisions.
3. NIST publications and CMVP certificate/Security Policy records for cryptographic claims.
4. Official Go documentation and source for toolchain behavior.
5. Normative protocol specifications such as IETF RFCs.
6. Third-party mirrors and scanners for discovery only.

Do not change a finding based only on a third-party mirror. Confirm it in the official benchmark package.

## Benchmark Snapshot Used for This Bundle

The crosswalk was revalidated on **2026-12-10** against these publicly listed releases:

| Benchmark | Release observed | Release date observed |
|---|---|---|
| Application Programming Interface (API) Security Requirements Guide | V1R1 | 2025-09-24 |
| Web Server Security Requirements Guide | V4R5 | 2026-05-23 |
| Application Security and Development STIG | V6R5 | 2026-08-25 |

Release metadata was cross-checked against the public STIG Viewer mirror because the current DISA downloads page is dynamically rendered. The official DISA package remains authoritative:

- DISA STIG downloads: <https://public.cyber.mil/stigs/downloads/>
- Public mirror used for discovery: <https://www.stigviewer.com/>

The API SRG `V1R1` label remained current at the verification date. Web Server and ASD `V-` IDs cited in the crosswalk were checked against the releases above; many older group IDs remain present in newer releases, so age alone does not prove an ID is obsolete.

## Go FIPS 140-3 Sources

Primary sources:

- Go FIPS 140-3 documentation: <https://go.dev/doc/security/fips140>
- NIST CMVP validated modules search: <https://csrc.nist.gov/projects/cryptographic-module-validation-program/validated-modules/search>
- Go Cryptographic Module v1.26.0, CMVP Certificate #5581: <https://csrc.nist.gov/projects/cryptographic-module-validation-program/certificate/5581>
- Go Cryptographic Module v1.0.0, CMVP Certificate #5247: <https://csrc.nist.gov/projects/cryptographic-module-validation-program/certificate/5247>

Facts verified on 2026-12-10:

- Native FIPS 140-3 support starts with Go 1.24.
- Go documents `GOFIPS140=certified` as the alias for the latest module known to that major toolchain with a CMVP validation certificate.
- Go Cryptographic Module v1.26.0 is covered by CMVP Certificate #5581 and CAVP Certificate A8028.
- Go Cryptographic Module v1.0.0 is covered by CMVP Certificate #5247 and CAVP Certificate A6650.
- The NIST pages listed both CMVP certificates as Active on the verification date.
- `GODEBUG=fips140=only` is described by Go as a best-effort testing, assessment, and debugging mode that is not intended for production.
- `GODEBUG=fips140=on` enables approved mode but does not replace build-time selection of a frozen validated module.
- A CAVP algorithm certificate is not a CMVP module validation certificate.

Always recheck certificate status, sunset date, caveats, Security Policy, and covered operating environments. A module certificate does not establish compliance of the whole application or deployment.

## TLS Sources

- NIST SP 800-52 Rev. 2: <https://doi.org/10.6028/NIST.SP.800-52r2>
- Go `crypto/tls`: <https://pkg.go.dev/crypto/tls>
- Go `net/http`: <https://pkg.go.dev/net/http>

NIST SP 800-52 Rev. 2 requires TLS 1.2 with NIST-approved algorithms and required federal support for TLS 1.3 by January 1, 2024. It states that there are no longer mandatory individual TLS 1.2 cipher-suite requirements; acceptable suites depend on approved algorithms and certificate type. This is why the skill does not present a four-suite list as the only compliant configuration.

## JWT and OAuth Sources

- RFC 8725, JSON Web Token Best Current Practices: <https://www.rfc-editor.org/rfc/rfc8725>
- RFC 7519, JSON Web Token: <https://www.rfc-editor.org/rfc/rfc7519>
- RFC 8414, OAuth 2.0 Authorization Server Metadata: <https://www.rfc-editor.org/rfc/rfc8414>
- `golang-jwt/jwt/v5` parser options: <https://github.com/golang-jwt/jwt/blob/main/parser_option.go>
- `golang-jwt/jwt/v5` validator behavior: <https://github.com/golang-jwt/jwt/blob/main/validator.go>

RFC 8725 requires algorithm verification, issuer/key binding, audience validation where tokens can be used by multiple recipients, and protection against token-kind substitution. It also warns against following untrusted `jku`/`x5u` URLs and against using received claims as unsanitized lookup input.

The `golang-jwt/jwt/v5` `WithIssuedAt` option validates `iat` when present but does not require the claim. A policy that uses maximum token age must separately require `iat`.

## Supporting Go Security Tools

- gosec: <https://github.com/securego/gosec>
- govulncheck: <https://go.dev/doc/tutorial/govulncheck>
- Go vulnerability database: <https://vuln.go.dev/>

Tool output supports discovery and evidence collection. It does not inherit a STIG status or control ID automatically.

## Refresh Procedure

Before publishing or relying on an updated crosswalk:

1. Download the exact official DISA packages in scope.
2. Record filenames, versions/releases, dates, and SHA-256 digests.
3. Compare every cited identifier and title against the package's XCCDF.
4. Review changed check text, fix text, severity, CCI mappings, and applicability language.
5. Recheck the Go FIPS page and relevant CMVP certificate/Security Policy.
6. Recheck NIST and IETF sources for superseding revisions.
7. Run the repository skill validator and test the skill in a fresh assistant session.
8. Update the verification date and snapshot above.
