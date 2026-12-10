# Tooling, Dependencies, CI, and Supply Chain

Load this reference before running Go tooling or when reviewing modules, generators, cgo, build tags, CI, releases, or dependency risk.

## Establish Trust Before Execution

Go commands can execute or trigger more than ordinary compilation:

- tests and benchmarks run repository code;
- fuzz targets and test helpers run repository code;
- `go generate` runs arbitrary commands named in source comments;
- cgo invokes a C toolchain and can compile native code;
- build systems, Makefiles, scripts, and CI helpers may run arbitrary commands;
- bidirectional Unicode controls can make reviewed source appear different from what the compiler parses;
- tools can resolve and download modules;
- a compiled application can execute init functions and embedded behavior.

Before running commands in an unfamiliar repository:

1. Inspect repository instructions, `go.mod`, `go.work`, `tool` directives, `replace` and `exclude` directives.
2. Inspect `//go:generate`, build scripts, test hooks, cgo, compiler or linker flags, build tags, and CI workflows.
3. Check for credentials, cloud metadata access, network access, mounted sockets, writable host paths, and privileged containers.
4. Run untrusted code only in an isolation boundary appropriate to its impact, or ask for explicit authorization.

Static inspection such as `rg`, `git diff`, and reading source does not execute repository code. Some analyzers load packages and may download dependencies or invoke parts of the toolchain; include them in the trust decision.

Inspect unexpected bidirectional control characters in source and generated files. Gosec G116 detects common Trojan Source patterns; confirm intent rather than deleting characters blindly from legitimate internationalized data.

## Determine the Effective Go Version

Do not infer the runtime solely from the `go` directive.

Inspect:

- `go.mod` `go` and `toolchain` directives;
- `go.work`;
- CI setup and container base images;
- `.go-version`, mise, asdf, Bazel, Nix, or other toolchain configuration;
- `go env GOVERSION` and `go version` in the actual build environment;
- `go version -m path/to/binary` for an existing Go binary.

The `go` directive defines language and module behavior. A `toolchain` directive can suggest a newer toolchain. CI or container configuration may select something else entirely. Record both the intended and observed versions.

Compare the effective version with the current supported patch releases on <https://go.dev/dl/> and security advisories on <https://go.dev/security/>. A major/minor line is not enough; standard-library security fixes ship in patch releases.

## Module and Dependency Review

Review more than direct imports:

- `require`, `replace`, `exclude`, `retract`, and workspace overrides;
- direct and transitive modules in `go.sum`;
- vendored source and whether vendor mode is actually used;
- generated code and checked-in binaries;
- packages selected only by build tags or target platform;
- cgo libraries and system packages outside the Go module graph;
- plugins, templates, migrations, and runtime-downloaded assets.

Useful commands, after the trust gate:

```sh
go list -m -json all
go list -deps -json ./...
go mod graph
go mod verify
```

`go mod verify` checks downloaded module content against the local module cache metadata; it is not a vulnerability scan, provenance proof, or review of malicious upstream behavior.

For private modules, configure `GOPRIVATE`, `GONOPROXY`, and `GONOSUMDB` narrowly. Avoid leaking private module paths or credentials to public proxies and checksum services. Review `GOPROXY` and whether fallback behavior is intended.

## Secrets in Source and Build Inputs

Scan source, configuration, generated files, test fixtures, container layers, build logs, and relevant history for credentials.

- Distinguish an obvious placeholder or public test vector from an active secret.
- Store production credentials in the deployment's secret-management mechanism, not in Go constants, default flags, images, or committed environment files.
- If a real secret entered a repository or build log, revoke or rotate it first. Deleting the current line does not remove history, forks, caches, artifacts, or logs.
- Minimize credential scope and lifetime, and prevent untrusted pull requests from receiving them.
- Review serialized structs for exported secret fields. Gosec G117 can identify common JSON, YAML, XML, and TOML exposure patterns.

Gosec G101 is a useful source scan, but entropy and name heuristics produce both false positives and false negatives. Pair it with the platform's secret scanner and incident-response process.

## Pin Security Tools

Do not use a floating latest-version selector, a floating branch, or an unreviewed action tag in reproducible security automation. Choose an exact reviewed release or immutable commit and update it deliberately.

On Go versions that support tool dependencies, record tools in `go.mod`:

```sh
go get -tool golang.org/x/vuln/cmd/govulncheck@vX.Y.Z
go get -tool github.com/securego/gosec/v2/cmd/gosec@v2.X.Y.Z
go tool govulncheck ./...
go tool gosec ./...
```

`vX.Y.Z` and `v2.X.Y.Z` are placeholders, not commands to copy unchanged. Select versions compatible with the repository's toolchain, review their release notes, and commit the resulting `go.mod` and `go.sum` changes.

If the repository cannot use tool directives, install an exact version into a controlled tools image or dedicated binary directory and pin the image by digest.

## Vulnerability Scanning

`govulncheck` uses call-graph and module information to reduce noise:

```sh
go tool govulncheck ./...
```

- Review reachable symbol findings first, then module and package findings that may become reachable under other builds.
- Scan all supported build tags, platforms, commands, and optional features; one invocation may not represent every artifact.
- Review the actual toolchain because standard-library and runtime vulnerabilities are tied to it.
- Re-run after dependency or toolchain changes.
- Treat absence of a database match as evidence from one source, not proof of safety.

Use the Go vulnerability database and advisory links in scanner output. Confirm affected and fixed ranges rather than assuming every mention of a module is exploitable.

## Static Analysis

After the trust gate:

```sh
go vet ./...
go tool gosec ./...
```

Gosec is a signal generator, not an oracle. Confirm source-to-sink flow, reachability, deployment controls, and exploit preconditions. Review suppressions as security decisions.

For gosec v2.30.0, the rule catalog includes:

- G1xx general checks such as unsafe use, unchecked errors, HTTP hardening, cookies, context leaks, and TOCTOU;
- G2xx SQL, template, and command construction;
- G3xx permissions, tainted paths, and archive traversal;
- G4xx cryptographic and TLS configuration;
- G5xx blocklisted cryptographic imports;
- G6xx language and runtime correctness;
- G7xx taint analysis for SQL, commands, paths, SSRF, XSS, logs, SMTP, templates, deserialization, and redirects.

The v2.30.0 snapshot is documented at <https://github.com/securego/gosec/blob/v2.30.0/RULES.md>. Consult the corresponding tag for the installed version. Rule IDs can be retired or reassigned; do not preserve a stale description merely because the ID is familiar.

Require narrow, reviewed suppressions with a rule ID and justification:

```sh
go tool gosec \
  -nosec-require-rules \
  -nosec-require-justification \
  -track-suppressions \
  -fmt sarif \
  -out results.sarif \
  ./...
```

Store reports under the repository's artifact-retention and access policy; they can contain paths, snippets, and sensitive design details.

## Tests, Race Detection, and Fuzzing

After the repository is trusted or isolated:

```sh
go test ./...
go test -race ./...
go test ./path/to/package -run='^$' -fuzz='^FuzzParser$' -fuzztime=30s
```

Fuzzing accepts exactly one package and one matching fuzz target per invocation. Do not combine fuzz mode with an all-packages pattern.

- Add table tests for boundary values, alternate encodings, authorization denials, and cleanup after errors.
- Run the race detector on representative integration paths, not only unit tests.
- Exercise supported platforms and build tags.
- Keep security regression inputs small, deterministic, and reviewed before committing them.
- Bound fuzzing CPU, memory, time, disk, and network access in CI.

Passing tests prove only the exercised behavior. Pair tests with direct inspection of the invariant.

## `go generate`, Code Generation, and Build Inputs

Treat generators and their inputs as part of the trusted build:

- Pin generator versions and verify their provenance.
- Inspect `//go:generate` commands before running them.
- Make generated output reproducible where practical.
- Review generated diffs rather than accepting them blindly.
- Prevent secrets and environment-specific paths from entering generated files.
- Decide whether generated files are scanned by security tools; gosec can exclude them, so check project flags.
- Verify schema, template, and API inputs fetched from external systems.

Do not run `go generate ./...` as a routine diagnostic on an unfamiliar repository.

## cgo, Unsafe, Assembly, and Linker Flags

cgo expands the trust boundary to C/C++ source, headers, libraries, the compiler, linker, and platform ABI.

- Inspect `#cgo` directives for environment-derived, relative, or attacker-controlled flags and paths.
- Prefer system or vendored libraries with an explicit patch and provenance process.
- Include native dependencies in the SBOM and vulnerability process.
- Review ownership, bounds, integer conversions, lifetime, and concurrency at every Go/C boundary.
- Treat `unsafe`, assembly, `//go:linkname`, and `reflect` pointer operations as proof obligations.
- Review `-ldflags`, `CGO_CFLAGS`, `CGO_LDFLAGS`, build tags, and target-specific files used in release builds.

Gosec G103 can locate `unsafe` usage, but cannot establish that memory invariants hold.

## CI and Release Hardening

- Pin the Go toolchain, actions, images, and security tools. Prefer immutable action commits and image digests where feasible.
- Minimize token permissions and use short-lived credentials.
- Separate untrusted pull-request jobs from trusted release or deployment jobs.
- Do not expose secrets to code from forks.
- Protect caches from cross-trust-level poisoning and avoid caching credentials.
- Run static checks before expensive execution, then tests in a constrained runner.
- Review artifact signing, provenance, release authorization, and rollback.
- Generate an SBOM for the actual artifact, including native and container dependencies.
- Record `go version -m` output for released binaries when useful.

Branch protection and a green workflow do not prove the workflow itself is trustworthy. Review reusable workflows and transitive actions too.

## Supply-Chain Checklist

- Was trust established before running repository code or downloading tools?
- What Go toolchain actually builds each release artifact?
- Are all patch releases, modules, native libraries, generators, and actions current and pinned?
- Do `replace`, workspaces, vendor mode, or build tags change the reviewed dependency graph?
- Are vulnerability findings confirmed for reachability and the deployed artifact?
- Are scanner suppressions narrow, justified, and tracked?
- Do tests cover denial paths and boundary invariants under supported configurations?
- Are forked CI jobs separated from secrets and release authority?
- Can the SBOM and provenance be tied to the shipped binary or image?
