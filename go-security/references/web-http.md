# HTTP Servers, Proxies, Uploads, and SSRF

Load this reference for inbound HTTP, reverse proxies, forwarded headers, browser-origin controls, uploads, outbound HTTP, and debug endpoints.

## Server Boundary

Use an explicit `http.Server`; avoid package-level serve functions for production listeners because they do not expose a timeout configuration.

```go
srv := &http.Server{
    Addr:                publicAddress,
    Handler:             handler,
    ReadHeaderTimeout:   publicReadHeaderTimeout,
    IdleTimeout:         publicIdleTimeout,
    MaxHeaderBytes:      publicMaxHeaderBytes,
    MaxHeaderValueCount: publicMaxHeaderValues, // Go 1.27+
}
```

Derive each named limit from expected traffic and deployment behavior:

- Bind to the intended interface, but evaluate it with network policy and container or orchestrator port publication. `0.0.0.0` is not independently proof of public exposure.
- Always bound header-read time.
- Bound header bytes and, on Go 1.27+, header-value count.
- Use `ReadTimeout` or per-request read deadlines when slow request bodies are not a supported feature.
- Set `WriteTimeout` for ordinary request/response handlers. Streaming, SSE, WebSockets, and long polling need a separately reviewed deadline strategy.
- Limit concurrent work at the ingress, listener, middleware, worker-pool, or downstream boundary.
- Handle `Serve`, `ListenAndServe`, and `Shutdown` errors. Distinguish `http.ErrServerClosed` from an unexpected listener failure.

Gosec G112 and G114 identify common missing-timeout patterns. Verify whether a trusted upstream already terminates slow clients, but do not assume that it does.

## Request Bodies and Multipart Forms

Apply a hard body limit before any parser:

```go
r.Body = http.MaxBytesReader(w, r.Body, maxRequestBytes)
if err := r.ParseMultipartForm(maxInMemoryFormBytes); err != nil {
    var tooLarge *http.MaxBytesError
    if errors.As(err, &tooLarge) {
        http.Error(w, "request body too large", http.StatusRequestEntityTooLarge)
        return
    }
    http.Error(w, "invalid multipart form", http.StatusBadRequest)
    return
}
```

- `ParseMultipartForm`'s `maxMemory` is not a total body or disk limit; excess file data can spill to temporary storage.
- Bound the complete request with `MaxBytesReader`, and choose separate limits for part count, header count, individual files, and total accepted files.
- When calling `multipart.Reader.ReadForm` directly, call `RemoveAll` on the returned form.
- Generate server-side storage names. Do not use an uploaded filename as a path.
- Validate required content semantics using a bounded sample or parser. Client-provided media type and filename extension are not authoritative.
- Keep the Go toolchain patched. Multipart and media-type parsers have repeatedly received resource-exhaustion fixes.
- Treat gosec G120 as a prompt to inspect the actual middleware and parser order.

For streaming uploads, count bytes while streaming and clean up partial output on every error or cancellation path.

## Browser-Origin and CSRF Controls

For supported Go releases, `http.CrossOriginProtection` is a useful default for endpoints authenticated by cookies or other ambient browser credentials:

```go
cop := http.NewCrossOriginProtection()
cop.AddTrustedOrigin("https://app.example.com")
handler := cop.Handler(mux)
```

- Keep the toolchain above known fixed versions before using bypass patterns. CVE-2025-47910 affected Go 1.25.0 and was fixed in Go 1.25.1.
- Avoid `AddInsecureBypassPattern` when a separate public mux or explicit handler composition can express the boundary.
- Never use safe methods (`GET`, `HEAD`, `OPTIONS`) for state changes.
- Treat CORS and CSRF as different controls. Permissive CORS does not authorize state changes, and CSRF protection does not grant cross-origin reads.
- `CrossOriginProtection` allows requests that lack both browser-origin signals. For high-risk operations or legacy-client requirements, add a product-appropriate CSRF token or equivalent explicit proof.
- `SameSite` cookies are defense in depth, not the sole CSRF boundary.

Gosec G121 identifies unsafe bypass-pattern flows.

## Debug and Operational Endpoints

Importing `net/http/pprof` can register handlers on `http.DefaultServeMux`. Scan imports and listener composition, not just explicit `/debug/pprof` strings.

- Use a dedicated mux and listener for pprof, metrics, expvar, health detail, and admin endpoints.
- Apply timeouts to internal listeners too.
- Restrict the listener at a trustworthy network boundary and require authentication when other tenants or workloads can reach it.
- Do not expose stack traces, heap data, environment-derived configuration, or build metadata publicly.
- Verify production build tags and startup flags; a route that appears internal in code may be published by ingress configuration.

Gosec G108 detects automatic pprof exposure.

## Request-Parsing Differentials

Keep every proxy and backend on patched HTTP, URL, MIME, and text-protocol implementations. Request smuggling and authorization bypasses often arise when two layers parse the same bytes differently.

- Reject conflicting or malformed `Content-Length` and `Transfer-Encoding` semantics rather than normalizing them differently across layers.
- Define which component validates `Host`, absolute-form request targets, escaped paths, raw queries, cookies, and forwarding headers.
- Avoid security decisions based on one parsed representation when a downstream component receives a different raw or reconstructed representation.
- Test malformed line endings, duplicate headers, ambiguous escaping, invalid cookies, and path normalization through the real ingress/backend pair.
- Treat compatibility switches that restore older parser behavior as security-sensitive deployment configuration.

Gosec G113 detects specific conflicting-header and bare-line-feed request-smuggling patterns. It cannot model every intermediary or protocol translation.

## Reverse Proxies

Use `ReverseProxy.Rewrite`, not deprecated `Director`:

```go
proxy := &httputil.ReverseProxy{
    Rewrite: func(pr *httputil.ProxyRequest) {
        pr.SetURL(backendURL)
        pr.SetXForwarded()
        pr.Out.Header.Set("X-Internal-Auth", backendToken)
    },
}
```

`Rewrite` receives separate inbound and outbound requests after hop-by-hop and inbound forwarding headers are removed.

- Do not copy inbound `X-Forwarded-*`, `Forwarded`, or internal routing headers unless the immediate peer is a trusted proxy and the values are parsed under an explicit policy.
- Protect `Authorization`, `Cookie`, `Host`, and backend-only headers from client control.
- Prefer `ProxyRequest.SetURL` and assign `Out.Host` deliberately when backend virtual hosting requires it.
- Do not copy `RawQuery` merely to preserve malformed parameters. A proxy and backend that parse queries differently can create an authorization bypass.
- Parse cookies with APIs that return errors when proxy behavior depends on a cookie. Silently discarded invalid cookies can create frontend/backend disagreement.
- Bound response headers, trailers, body bytes, and backend time. Keep current with `net/http/httputil` security releases.
- Verify whether HSTS, CSP, and other response headers are set by the application or a trusted ingress before reporting their absence.

## Forwarded Client Identity

Derive client IP, scheme, and host from forwarding headers only when the direct peer is in an explicit trusted-proxy set.

1. Parse `RemoteAddr`.
2. Confirm the direct peer is trusted.
3. Parse the configured forwarding format.
4. Apply a documented hop-count or trusted-chain policy.
5. Reject malformed or overlong chains.

Do not take the first or last comma-separated value without defining which proxies append, overwrite, or sanitize the header.

## Redirect Responses

Prefer application-generated relative destinations. If a destination is user-influenced:

- allow only a local path or an exact approved scheme, host, and port;
- reject scheme-relative destinations such as `//example.net`, credentials, control characters, and ambiguous backslash or escaping forms;
- do not derive the trusted origin from an unvalidated `Host` or forwarding header;
- preserve only intended query fields and never copy credentials into a destination;
- return immediately after writing the redirect.

Gosec G710 traces common open-redirect flows. Test the destination as interpreted by supported browsers and any upstream proxy.

## Outbound HTTP and SSRF

A timeout-only custom client does not prevent SSRF. Enforce destination policy at every redirect and at the IP actually dialed.

Use an application-specific policy:

- Allow only required schemes, normally `https`.
- Match hostnames exactly or on a label boundary; never use a raw suffix such as `HasSuffix(host, "example.com")`.
- Allow only required ports.
- Resolve the approved hostname and dial one of the approved resolved addresses directly.
- Prefer explicit destination IP prefixes. If the product intentionally accepts arbitrary public URLs, maintain and test a comprehensive special-purpose address policy rather than copying a short private-range denylist.
- Reapply URL, host, port, and dialed-address policy to every redirect.
- Canonicalize internationalized hostnames consistently before allowlist comparison, and reject user information unless the protocol explicitly requires it.
- Disable environment-derived proxies unless they are part of the reviewed design.
- Bound connection time, TLS handshake time, response-header time, response bytes, redirects, and per-host concurrency.

The core dial pattern is:

```go
func restrictedDialer(
    resolver *net.Resolver,
    dialer *net.Dialer,
    allowHost func(string) bool,
    allowPort func(string) bool,
    allowAddr func(netip.Addr) bool,
) func(context.Context, string, string) (net.Conn, error) {
    return func(ctx context.Context, network, address string) (net.Conn, error) {
        host, port, err := net.SplitHostPort(address)
        if err != nil {
            return nil, err
        }

        normalizedHost := strings.ToLower(strings.TrimSuffix(host, "."))
        if !allowHost(normalizedHost) {
            return nil, fmt.Errorf("destination host is not allowed")
        }
        if !allowPort(port) {
            return nil, fmt.Errorf("destination port is not allowed")
        }

        addrs, err := resolver.LookupNetIP(ctx, "ip", normalizedHost)
        if err != nil {
            return nil, err
        }

        var dialErrors []error
        for _, addr := range addrs {
            addr = addr.Unmap()
            if !allowAddr(addr) {
                continue
            }
            conn, err := dialer.DialContext(
                ctx,
                network,
                net.JoinHostPort(addr.String(), port),
            )
            if err == nil {
                return conn, nil
            }
            dialErrors = append(dialErrors, err)
        }
        if len(dialErrors) == 0 {
            return nil, fmt.Errorf("destination resolved only to disallowed addresses")
        }
        return nil, errors.Join(dialErrors...)
    }
}
```

Configure it on a dedicated transport:

```go
transport := &http.Transport{
    Proxy:                 nil,
    DialContext:           restrictedDial,
    TLSHandshakeTimeout:   outboundTLSHandshakeTimeout,
    ResponseHeaderTimeout: outboundResponseHeaderTimeout,
    MaxConnsPerHost:       outboundMaxConnsPerHost,
    IdleConnTimeout:       outboundIdleConnTimeout,
}

client := &http.Client{
    Transport: transport,
    Timeout:   outboundRequestTimeout,
    CheckRedirect: func(req *http.Request, via []*http.Request) error {
        if len(via) >= outboundMaxRedirects {
            return fmt.Errorf("redirect limit exceeded")
        }
        if err := validateOutboundURL(req.URL); err != nil {
            return err
        }
        if !sameOrigin(req.URL, via[0].URL) {
            req.Header.Del("Authorization")
            req.Header.Del("Cookie")
            req.Header.Del("Proxy-Authorization")
            req.Header.Del("X-Api-Key")
        }
        return nil
    },
}
```

The transport retains the original URL hostname for TLS SNI and certificate verification while the custom dialer connects to the already validated address.

Call `validateOutboundURL` on the initial request before `client.Do`; `CheckRedirect` covers only redirects. The dialer is the final enforcement point for host, port, and resolved address, but it cannot enforce the URL scheme or application-specific path policy.

Do not label a generic blocklist as “SSRF-safe.” Cloud metadata, internal services, egress proxies, public-to-private gateways, DNS behavior, and approved destinations differ by deployment.

Gosec G107 and G704 can surface relevant outbound-URL and taint flows, but their rule meanings depend on the installed release; verify the current rule catalog before citing an ID.

Also review G119 for redirect policies that forward sensitive headers and G125 when unescaped input is passed to `url.JoinPath`.

## HTTP Review Checklist

- Are header time, header bytes, header values, body bytes, work concurrency, and response bytes bounded?
- Are parser errors checked before handlers use partially populated values?
- Are state-changing browser endpoints protected independently of CORS?
- Can an import register debug handlers on a production mux?
- Does a reverse proxy preserve untrusted forwarding, cookie, query, or hop-by-hop semantics?
- Does outbound policy run for redirects and the address actually dialed?
- Can environment proxy variables bypass the intended egress policy?
- Are current Go patch releases used for HTTP, MIME, JSON, URL, TLS, and proxy fixes?
