# Targeted DISA Control Crosswalk for Go Web Services

Use this crosswalk to locate likely controls, not as an exhaustive checklist. It intentionally covers high-value controls that commonly have Go application, gateway, or platform evidence. The ASD STIG and Web Server SRG contain many additional operational and process requirements.

The pinned official benchmark is authoritative. Before reporting a finding:

1. Confirm that the benchmark is in scope.
2. Confirm the identifier, title, severity, check text, and fix text in that exact release.
3. Apply any approved tailoring or organization-defined parameters.
4. Cite the complete identifier from the benchmark. Do not turn an abbreviated ID in this file into a guessed `SV-` or CCI value.

Refresh the benchmark metadata and identifier/title pairs before relying on this crosswalk.

## Identifier Discipline

| Identifier | Meaning |
|---|---|
| `V-######` | STIG Viewer group/finding ID; it is not the same as the rule ID |
| `SV-..._rule` | Versioned STIG rule ID from the benchmark |
| `SRG-APP-...-API-...` | API SRG rule identifier |
| `CCI-######` | Control Correlation Identifier |

Record the title with every identifier. Similar wording does not establish that two controls are interchangeable.

## Responsibility Key

| Code | Meaning |
|---|---|
| **APP** | Go service code and service-owned configuration |
| **EDGE** | API gateway, ingress, WAF, or load balancer |
| **PLATFORM** | Runtime, network policy, SIEM, KMS/HSM, secret store, or time service |
| **IDP** | Identity provider or token issuer |
| **SHARED** | Evidence and enforcement span multiple components |

## Applicability Tags

| Tag | Meaning |
|---|---|
| **Always** | Applies whenever the named benchmark is already in scope |
| **TLS-App** | The Go process terminates TLS |
| **TLS-Edge** | TLS terminates upstream; downstream protection still needs assessment |
| **PKI** | Client or workload certificates are used |
| **Tokens** | Stateless bearer tokens are accepted |
| **Issuer** | The service or its component issues assertions or access tokens |
| **Cookies** | Cookie-based browser sessions are used |
| **APIKeys** | API key authentication is supported |
| **LocalAuth** | The service or a bundled component authenticates passwords locally |
| **DB** | The service queries a database |
| **CORS** | Browser cross-origin requests are supported |
| **Cache** | Sensitive data or policy decisions are cached |
| **Cmd** | The service invokes local, remote, or privileged commands |
| **Outbound** | The service calls downstream dependencies |
| **Gateway** | API SRG gateway requirements are in scope |
| **FIPS** | The applicable policy requires validated cryptography |

## Transport, Protocol, and PKI

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Protect data in transit across every assessed hop | API `SRG-APP-000014-API-000020`; ASD `V-222596`; Web `V-206439` | Always | SHARED | Trust-boundary diagram, listener config, gateway/mesh policy, runtime TLS scan |
| Use TLS 1.2 at minimum and support TLS 1.3 where required | API `SRG-APP-000439-API-001010`; Web `V-206439`; NIST SP 800-52 Rev. 2 | TLS-App/TLS-Edge | SHARED | `tls.Config` or edge policy plus negotiated-version scan; confirm TLS 1.3 was not disabled |
| Remove export and unapproved cipher suites | Web `V-206440`; applicable crypto policy | TLS-App/TLS-Edge | SHARED | Runtime cipher scan; approved-policy mapping; certificate type |
| Require HTTP/2 at minimum | Web `V-264362` | Web SRG | SHARED | Protocol scan at every exposed listener; exception/tailoring if HTTP/1.x remains |
| Disable HTTP/1.x downgrade | Web `V-264363` | Web SRG | SHARED | Edge and app protocol config; downgrade test |
| Normalize ambiguous requests or close the connection | Web `V-264364` | Web SRG | SHARED | Proxy/app parsing behavior; request-smuggling tests |
| Terminate connections on server-level request exceptions | Web `V-264365` | Web SRG | SHARED | Negative protocol tests and gateway/app logs |
| Validate client-certificate paths and revocation status | ASD `V-222550`; Web `V-206388` | PKI | SHARED | Trust anchors, path-building policy, CRL/OCSP evidence, negative tests |
| Accept only approved client-certificate issuers | Web `V-206430` | PKI | SHARED | Trust-store export, issuer policy, rejected-certificate test |

`V-206410` is the Web Server SRG character-set requirement. Do not cite it for missing Go HTTP timeouts.

## Authentication and Authorization

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Enforce approved authorization and default-deny route access | API `SRG-APP-000033-API-000070`; Web `V-206355`; ASD `V-222425` | Always | SHARED | Route inventory, middleware graph, object-level authorization tests, public-route allowlist |
| Restrict privileged features | API `SRG-APP-000340-API-000675`; ASD `V-222429`, `V-222431` | Privileged routes | APP | Role/scope checks, privileged-event logs, deny tests |
| Use approved enterprise ICAM | API `SRG-APP-000148-API-000255` | API SRG | IDP+APP | Architecture, issuer metadata, trust configuration, bypass tests |
| Require periodic or risk-triggered reauthentication | API `SRG-APP-000389-API-000820`; ASD `V-222520` | User auth | IDP+APP | `auth_time` or session-age policy, step-up flow tests |
| Limit invalid local logon attempts | ASD `V-222432` | LocalAuth | APP/IDP | Lockout or throttling policy and tests; do not apply an IdP control to an app that has no local auth |
| Fail to a secure state | ASD `V-222585` | Always | APP | Startup, shutdown, auth dependency, and policy dependency failure tests |
| Use mutual authentication where required | ASD `V-222532`, `V-222534` | PKI/policy | SHARED | mTLS configuration, endpoint identity mapping, negative tests |

`V-206356` is an audit-generation finding, not the Web Server SRG authorization finding. The authorization finding is `V-206355` in the validated baseline.

## Audit Logging

| Objective | Likely controls | Resp. | Verify and collect |
|---|---|---|---|
| Generate required minimum events | Web `V-206356` | APP | Startup/shutdown, access, and authentication event samples |
| Start session logging on startup | Web `V-206357` | APP | Startup sequence and first-event evidence |
| Record event type / what happened | Web `V-206359`; API `SRG-APP-000095-API-001745` | APP | Stable event/action field and route/operation identifier |
| Record when | Web `V-206360` | APP | Timestamp with zone/UTC mapping |
| Record where/component | Web `V-206361` | APP | Service and handler/operation fields |
| Record event source | Web `V-206362` | APP | Authenticated source identity and network source as applicable |
| Record client IP behind a proxy | Web `V-206363` | SHARED | Trusted-proxy policy plus log sample proving the original client is retained |
| Record outcome | Web `V-206364` | APP | Success/failure and status/result fields |
| Record actor identity | Web `V-206365` | APP | User, workload, or API-key identifier without credential material |
| Alert on audit-processing failure | Web `V-206366` | PLATFORM+APP | Failure injection, alert rule, recipient, and delivery evidence |
| Use the system clock | Web `V-206367` | PLATFORM+APP | Time source and time-sync evidence |
| Restrict audit access | Web `V-206368` | PLATFORM | RBAC/file/object-store policy |
| Protect audit data from modification | Web `V-206369` | PLATFORM | Append-only/immutable controls and privileged-access evidence |
| Protect audit data from deletion | Web `V-206370` | PLATFORM | Retention lock and deletion authorization evidence |
| Back up audit records separately | Web `V-206371` | PLATFORM | Backup policy and restore test |
| Integrate with organizational security infrastructure | Web `V-206423` | PLATFORM+APP | SIEM/log-pipeline configuration and receipt evidence |
| Warn at 75 percent audit storage capacity | Web `V-206424` | PLATFORM | Threshold and alert-delivery evidence |
| Monitor service health and alert on abnormal conditions | API `SRG-APP-000089-API-000120` | PLATFORM+APP | Bounded-cardinality metrics, dashboards, thresholds, and alert-delivery tests |
| Exclude sensitive data from logs | ASD `V-222444` | APP | Allowlist/redaction implementation plus adversarial log tests |
| Audit privileged access attempts | API `SRG-APP-000091-API-001730` | APP | Successful and failed privileged-action samples |
| Audit authentication and authorization | API `SRG-APP-000095-API-001765` | APP | Principal, method, decision, and reason without raw credentials |
| Audit exceptions and processing errors | API `SRG-APP-000095-API-001775` | APP | Central error-event samples correlated to safe client responses |
| Audit execution time and performance | API `SRG-APP-000095-API-001785` | APP | Bounded-cardinality route latency metrics/logs |
| Audit request and response details | API `SRG-APP-000095-API-001795` | APP | Method, route template, result, duration, source; avoid raw bodies and secrets |
| Gateway audits privileged access attempts | API `SRG-APP-000091-API-001725` | EDGE | Gateway and SIEM samples with propagated request and actor identifiers |
| Gateway records event type | API `SRG-APP-000095-API-001735` | EDGE | Gateway log schema and representative event samples |
| Gateway audits authentication and authorization | API `SRG-APP-000095-API-001760` | EDGE | Principal, mechanism, decision, and reason in gateway/SIEM samples |
| Gateway audits exceptions and processing errors | API `SRG-APP-000095-API-001770` | EDGE | Gateway error-event samples correlated by request identifier |
| Gateway audits execution time and performance | API `SRG-APP-000095-API-001780` | EDGE | Route-level gateway latency metrics/logs |
| Gateway audits request and response details | API `SRG-APP-000095-API-001790` | EDGE | Request metadata, result, and duration without bodies or secrets |
| Audit sensitive data and security-object changes | ASD `V-222453`, `V-222454`, `V-222455` | APP | Read/write/admin audit samples and authorization tests |

## Input, Command, Output, and Error Handling

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Validate type, range, length, format, and allowed characters | API `SRG-APP-000447-API-001035`; ASD `V-222609`; Web `V-206410` for its narrower character-set requirement | Always | APP | Boundary and malformed-input tests; body and collection limits |
| Use parameterized queries | API `SRG-APP-000447-API-001030`; ASD `V-222607` | DB | APP | Taint-aware code review and injection tests; include dynamic identifiers |
| Prevent command injection | ASD `V-222604` | Cmd | APP | Fixed executable, allowlisted arguments, controlled environment, negative tests |
| Authenticate remote commands | API `SRG-APP-000461-API-001075` | Cmd | APP | Caller identity, authorization, command allowlist, audit record |
| Normalize before security decisions | ASD `V-222605` | Always | APP | Canonical-path/encoding tests performed before authorization |
| Encode output for its context | API `SRG-APP-000516-API-001295`; ASD `V-222602` for XSS | HTML/browser output | APP | Contextual encoding and browser tests |
| Use a WAF where required | API `SRG-APP-000516-API-001305` | API SRG | EDGE | WAF policy, deployment path, bypass test; app still validates input |
| Do not disclose sensitive implementation details | API `SRG-APP-000266-API-000535`; ASD `V-222600`; Web `V-206412` | Always | APP | Negative responses contain no stack, SQL, paths, module/version, or secrets |
| Disable production debugging and traces | Web `V-206413`; API `SRG-APP-000645-API-001385` when unnecessary services are exposed | Always | APP | Production route inventory, imports/registration, listener and access controls |
| Do not serve directory listings | Web `V-206411` | Static content | APP | Missing-file and directory requests return controlled responses |

## Secrets, Stored Data, and Build Integrity

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Do not embed authentication data | ASD `V-222642` | Always | APP | Current tree, history, artifacts, image layers, secret scan, rotation record |
| Encrypt protected data at rest | Web `V-206407`; ASD `V-222588`, `V-222589` | Stored controlled data | PLATFORM+APP | Data classification, storage/KMS configuration, key access, restore test |
| Protect access-token cryptographic keys | API `SRG-APP-000965-API-001655` | Tokens | PLATFORM+APP | Secret-store/HSM policy, workload identity, rotation and access logs |
| Protect private assertion/token signing keys | API `SRG-APP-000970-API-001660` | Issuer | IDP/PLATFORM | Key custody, HSM/KMS evidence, rotation and recovery procedure |
| Hash application files before deployment | ASD `V-222645` | Deployment | PLATFORM | Artifact digest generated before promotion and verified at deployment |

`V-206408` requires separation of the web document directory from web-server system files; it is not the Web Server SRG data-at-rest encryption finding.

## Browser Sessions and Cookies

| Objective | Likely controls | Resp. | Verify and collect |
|---|---|---|---|
| Perform server-side session management | Web `V-206351` | APP | Server-side store or revocation state and lifecycle tests |
| Accept only system-generated session IDs | Web `V-206398` | APP | Generation path and rejection of supplied IDs |
| Generate strong, unique session IDs | Web `V-206399`, `V-206400`, `V-206401`, `V-206403` | APP/PLATFORM | CSPRNG/FIPS evidence where required, entropy/length design, collision tests |
| Set absolute timeout to eight hours or less | Web `V-206414` | APP | Server-side absolute expiry; cookie `MaxAge` alone is insufficient |
| Enforce inactivity timeout | Web `V-206415` | APP | Server-side last-activity policy and boundary tests |
| Invalidate on logout or termination | Web `V-206396`; ASD `V-222578` | APP | Server state invalidated and cookie expired; replay test |
| Do not put session IDs in URLs | ASD `V-222581` | APP | Route, redirect, HTML, and log review |
| Do not reuse session IDs | ASD `V-222582` | APP | Rotate on authentication/privilege change; tests |
| Do not expose session IDs | ASD `V-222577` | APP | Response, page, URL, referrer, and log tests |
| Protect against CSRF | ASD `V-222603` | APP | SameSite policy plus token/origin defense appropriate to the flow |
| Scope cookies to the originating application | Web `V-206397` | APP | `Domain`, `Path`, prefix, and browser behavior |
| Send session IDs only over TLS | Web `V-206435`, `V-206438` | SHARED | `Secure` cookie and HTTPS-only runtime response evidence |
| Prohibit script access to session cookies | Web `V-206437` | APP | `HttpOnly` response evidence |
| Do not compress cookies sent over TLS | Web `V-206436` | SHARED | Edge/app compression policy |
| Maintain a consistent inbound source IP if required | Web `V-264361` | SHARED | Architecture and compensating controls for mobile/NAT clients |

`V-206352` concerns remote-session encryption strength; it is not the server-side session-management finding.

## Bearer Tokens and API Keys

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Validate the stateless token security profile | API `SRG-APP-000400-API-000850` | Tokens | APP | Signature, allowed algorithm, issuer, audience, expiry, not-before, token type, key binding |
| Do not return internal authorization tokens | API `SRG-APP-000400-API-000855` | Tokens | APP | Response and error tests; header/body redaction |
| Expire access tokens | API `SRG-APP-000400-API-000860` | Tokens | IDP+APP | Issuance TTL plus rejection at/after expiry |
| Expire and rotate refresh tokens | API `SRG-APP-000400-API-000865` | Tokens | IDP+APP | TTL, rotation, reuse detection, revocation tests |
| Audience-restrict access tokens | API `SRG-APP-000441-API-001020` | Tokens | IDP+APP | Required `aud` and cross-service substitution test |
| Enforce policy-defined access-token lifetime | API `SRG-APP-001025-API-001715` | Tokens | IDP+APP | Maximum lifetime test; require issuance time when policy depends on it |
| Protect session/token identifiers in transit | API `SRG-APP-000219-API-000460` | Tokens/Cookies | SHARED | TLS and no token in URL evidence |
| Use replay-resistant privileged authentication | ASD `V-222530` | Privileged auth | APP+IDP | Nonce/channel/token policy and replay test |
| Use a validated module for token signatures | API `SRG-APP-000630-API-001375` | Issuer+FIPS | IDP/PLATFORM | Exact module/certificate, approved mode, operating environment, signing test |
| Generate API keys with an approved RNG | API `SRG-APP-000224-API-000475` | APIKeys | APP/PLATFORM | High-entropy generation path and FIPS evidence where required |
| Protect API keys using approved hashing/encryption | API `SRG-APP-000231-API-000490` | APIKeys | APP/PLATFORM | One-way verifier or encrypted store, constant-time comparison, access policy |
| Protect API-key storage | API `SRG-APP-000915-API-001610` | APIKeys | PLATFORM+APP | Secret store/encrypted DB, least privilege, backup and rotation |
| Restrict API-key use | API `SRG-APP-000141-API-000240` | APIKeys | SHARED | Scope, method, environment, client/network restrictions |
| Monitor API-key anomalies | API `SRG-APP-000095-API-001740` | APIKeys | PLATFORM+APP | Non-secret key ID metrics, thresholds, alert tests |

API `SRG-APP-000630-API-001375` is about digital signatures for tokens. Do not use it as a generic TLS cipher-suite control.

## Rate Limiting, Availability, and Resilience

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Employ throttling | API `SRG-APP-000247-API-000520` | API SRG | SHARED | Policy, gateway/app config, distributed behavior, 429 tests |
| Enforce per-client rate limits | API `SRG-APP-000247-API-000870` | API SRG | SHARED | Stable non-secret client key and multi-replica test |
| Audit app rate-limit events | API `SRG-APP-000095-API-001750` | API SRG | APP | Trigger event with actor/client ID, policy, route, result |
| Audit gateway rate-limit events | API `SRG-APP-000095-API-001755` | Gateway | EDGE | Gateway event and SIEM receipt |
| Limit simultaneous session requests | Web `V-206350` | Web SRG | SHARED | Concurrency policy, queue/worker bounds, load test |
| Use circuit breakers for downstream failures | API `SRG-APP-000945-API-001635` | Outbound | APP | Timeout, open/half-open behavior, fallback security, telemetry tests |

HTTP server timeouts, header/body limits, bounded queues, and goroutine lifetimes are important availability controls. Map them only after matching the exact benchmark check text; do not relabel `V-206410` as a timeout rule.

## Attack Surface, Caching, Documentation, and Gateway

| Objective | Likely controls | Applies | Resp. | Verify and collect |
|---|---|---|---|---|
| Expose only necessary services and functions | Web `V-206375`; API `SRG-APP-000645-API-001385` | Always | APP+EDGE | Production route/listener inventory and feature justification |
| Do not operate as an unintended proxy | Web `V-206376` | Proxy behavior | APP | Reverse-proxy routes and allowlists; architecture approval |
| Limit endpoint exposure | API `SRG-APP-000141-API-000245` | API SRG | SHARED | Public/private route split, admin/debug listener, network policy |
| Restrict response data volume | API `SRG-APP-000439-API-001005` | API SRG | APP | Pagination and field limits with boundary tests |
| Document all API elements | API `SRG-APP-000098-API-000145` | API SRG | APP | OpenAPI/protobuf spec reconciled to the live route inventory |
| Allow only explicit CORS origins | API `SRG-APP-000251-API-000525` | CORS | APP/EDGE | Exact origins, credential policy, preflight allowlists, cache variation |
| Encrypt cached sensitive data | API `SRG-APP-000231-API-000495` | Cache | SHARED | Classification, encryption/key policy, or documented decision not to cache |
| Invalidate cached policy data | API `SRG-APP-000400-API-000845` | Cache | APP | Invalidation triggers and stale-policy tests |
| Route clients through the security-attribute gateway | API `SRG-APP-000419-API-000945` | Gateway | EDGE/PLATFORM | Network path, attribute propagation/integrity, direct-access denial |
| Use an API gateway | API `SRG-APP-000435-API-000995` | API SRG | EDGE/PLATFORM | Gateway deployment and bypass test |

## Token Issuance Controls

These apply only when the assessed component issues assertions or access tokens. A resource server that only validates an external issuer's tokens normally documents them as Not Applicable with architecture evidence.

| Objective | API SRG ID | Resp. |
|---|---|---|
| Restrict assertion generation | `SRG-APP-000975-API-001665` | IDP |
| Issue assertions per policy | `SRG-APP-000980-API-001670` | IDP |
| Refresh assertions per policy | `SRG-APP-000985-API-001675` | IDP |
| Revoke assertions per policy | `SRG-APP-000990-API-001680` | IDP |
| Time-restrict assertions | `SRG-APP-000995-API-001685` | IDP |
| Audience-restrict assertions | `SRG-APP-001000-API-001690` | IDP |
| Generate access tokens per policy | `SRG-APP-001005-API-001695` | IDP |
| Issue access tokens per policy | `SRG-APP-001010-API-001700` | IDP |
| Refresh access tokens per policy | `SRG-APP-001015-API-001705` | IDP |
| Revoke access tokens per policy | `SRG-APP-001020-API-001710` | IDP |
| Time-restrict access tokens | `SRG-APP-001025-API-001715` | IDP+APP |

## Common Not-Applicable Cases

Document the actual absence and approved boundary; do not copy these rationales blindly.

| Family | Possible rationale |
|---|---|
| WS-Security timestamp controls | No SOAP/WS-Security message processing exists in the assessed component |
| SAML assertion conditions | The component neither issues nor consumes SAML assertions |
| Token issuance controls | The service is only a resource server; the named external IdP is separately assessed |
| WebDAV | WebDAV is not implemented, registered, proxied, or enabled |
| Static type system (`SRG-APP-000516-API-001300`) | The assessed implementation is compiled Go and has no dynamic extension or policy-execution layer that defeats the rationale |
| Cookie/session controls | The service accepts only non-browser bearer credentials and creates no cookie-based session |
| Local password controls | Authentication is entirely delegated to an approved external IdP and no fallback/local account path exists |
