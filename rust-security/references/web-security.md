# Web and Network Security

Use this checklist for Rust HTTP servers and clients, authentication,
authorization, sessions, databases, templates, proxies, and outbound requests.
Framework defaults and APIs change; verify behavior for the exact resolved version.

## Map the Request Path

Trace the request through every component: load balancer, reverse proxy, framework,
middleware, extractor, handler, database, template, outbound client, and response.
Record which component authenticates, normalizes, limits, decodes, and authorizes.
Do not assume a control in one layer covers alternate routes or streaming bodies.

## Server Resource Limits

Set independent limits for:

- request line and header count/bytes;
- encoded and decoded body bytes;
- multipart fields, file bytes, field count, and nesting;
- connection count, per-client concurrency, and queued work;
- header, body-idle, handler, database, outbound-call, and total deadlines;
- response and error-body size;
- WebSocket/message size and connection lifetime.

Framework body defaults are usually extractor-specific. Confirm which extractors
honor a configured limit and add a transport-level limit for other consumption
paths. Streaming avoids one large allocation but still needs total-byte, rate, and
time limits.

Rate limiting is not authorization and must account for trusted proxy boundaries,
distributed instances, authenticated identity, and attacker-controlled IP headers.

## Authentication and Authorization

- Apply authentication and authorization by default, with an explicit allowlist of
  public routes.
- Authorize the requested object and action after canonical identifier parsing.
- Recheck authorization after redirects, tenant changes, background-queue pickup,
  and other asynchronous boundaries.
- Do not use existence errors that expose cross-tenant object identifiers unless
  that disclosure is intended.
- Keep service-to-service credentials scoped to the minimum resource and action.
- Test route aliases, nested routers, fallback handlers, static-file handlers, and
  method overrides for middleware bypass.

## Cookies and Sessions

- Use `Secure`, `HttpOnly`, and an intentional `SameSite` policy.
- Scope `Domain` and `Path` narrowly. Do not share a session cookie with untrusted
  sibling subdomains.
- Rotate the session identifier after authentication or privilege changes.
- Enforce server-side expiry and revocation where required; cookie expiry alone is
  client-controlled state.
- Bind signed/encrypted session data to a versioned key and rotation policy.
- Do not put bearer tokens in URLs, logs, or browser-readable storage without a
  threat-model justification.

## CSRF

Cookie-authenticated state-changing requests require a CSRF design:

- For stateful sessions, prefer a synchronizer token bound to the session.
- For stateless designs, use a cryptographically signed double-submit token bound
  to session-specific data; naive cookie/header equality is insufficient.
- Validate tokens with constant-time comparison on fixed-length values.
- Treat `SameSite`, `Origin`, `Referer`, and Fetch Metadata headers as defense in
  depth. Define behavior for clients that legitimately omit those headers.
- Reject state changes over safe methods such as GET.

CORS does not prevent CSRF, and security-header middleware does not generate or
validate CSRF tokens.

## CORS and Proxy Trust

- Allowlist origins; never combine a reflected arbitrary origin with credentials.
- Vary cache entries by `Origin` when responses differ.
- Restrict allowed methods and headers to those required.
- Trust forwarded host, scheme, and client-IP headers only from known proxies that
  overwrite attacker-supplied values.
- Configure all proxy hops consistently to avoid request-smuggling and path-
  normalization disagreements.

## SSRF

The safest design is an allowlist of destinations enforced both in the application
and at the network egress boundary. When accepting a URL:

1. Parse it with one URL parser; reject credentials, fragments, unsupported schemes,
   and unexpected ports.
2. Match an allowlist of complete origins where possible.
3. Resolve the hostname and reject every address that is not globally reachable
   under the deployment policy. Cover loopback, private, link-local, unspecified,
   multicast, documentation, benchmarking, carrier-grade NAT, reserved ranges,
   cloud metadata endpoints, and IPv4-mapped IPv6.
4. Bind the validated addresses to the actual connection. A separate validation
   lookup is vulnerable to DNS rebinding.
5. Preserve hostname verification and SNI while connecting to a validated address.
6. Disable redirects or repeat the complete scheme/origin/DNS policy on every hop.
7. Apply the same policy to retries, proxy tunnels, and alternate address families.
8. Bound response bytes, time, and redirect count.

Do not call a custom DNS resolver “safe” unless it covers the complete deployment
policy and the HTTP client actually connects only to the approved result. Resolver
traits and client internals change; verify against the exact reqwest/hyper version.

## Redirects, Headers, and Proxies

- Compare complete origins—scheme, normalized host, and effective port—not only
  hostnames.
- Remove bearer credentials and all application-specific secret headers before a
  cross-origin redirect. Do not assume the client recognizes custom headers.
- Decide whether HTTPS-to-HTTP redirects are ever acceptable.
- Disable environment-derived proxies for clients that must not inherit host
  configuration, or explicitly configure a trusted proxy.
- Prevent sensitive headers and URLs from entering tracing spans, debug output, or
  error responses.

## SQL and Data Access

- Use bound parameters or a query builder for data. Never interpolate data into SQL
  text with `format!` or concatenation.
- Identifiers, sort direction, table names, and SQL fragments generally cannot be
  parameterized; map them from an allowlist instead.
- Review raw-query escape hatches such as unprepared execution separately.
- Apply database authorization and tenant predicates even when input is safely
  parameterized.
- Bound result size and query time. Pagination without a maximum page size remains
  a resource-exhaustion surface.
- Check live advisories for the exact driver version and protocol/features in use.

## Templates and Browser Output

Auto-escaping is context-specific. Verify the engine, template extension, and
output context for HTML text, attributes, URLs, JavaScript, CSS, and JSON.

- Treat `safe`, raw, pre-escaped, or equivalent APIs as security boundaries.
- Never insert untrusted data into executable JavaScript or CSS using HTML escaping
  alone.
- Validate URL schemes before placing values in links or redirects.
- Prefer structured JSON serialization over string construction.
- Use a restrictive Content Security Policy as defense in depth, not as a reason to
  disable escaping.

## TLS and Security Headers

- Keep certificate and hostname validation enabled. Add a specific private CA
  rather than disabling verification.
- Define minimum protocol/provider requirements through the chosen TLS library and
  verify them against the resolved version.
- Set HSTS only when the domain is ready for persistent HTTPS behavior.
- Use `nosniff`, frame-ancestor protection, an intentional referrer policy, and a
  deployment-specific CSP. Header middleware does not replace application controls.

## Security Tests

Test missing and malformed auth, cross-tenant identifiers, every public-route
exception, CSRF token failure, alternate methods and content types, oversized and
slow bodies, forwarded-header spoofing, redirect credential stripping, DNS
rebinding assumptions, IPv4-mapped IPv6, database identifier allowlists, raw
template bypasses, and cancellation during outbound calls.
