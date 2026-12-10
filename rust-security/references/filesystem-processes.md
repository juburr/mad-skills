# Filesystem, Archive, and Process Safety

Use this checklist when paths, archives, temporary files, permissions, child
processes, or operating-system resources depend on less-trusted input.

## Start With the Capability

Define which directory tree, files, executable, environment variables, and
credentials the operation is allowed to access. Enforce that capability at the
OS boundary rather than relying only on string normalization.

Path checks must use the target platform's path semantics. Windows prefixes,
alternate separators, reserved names, case folding, and device paths differ from
Unix behavior.

## Path Traversal

`Path::join` does not confine its argument: an absolute argument can replace the
base. Lexical cleanup alone does not stop symlinks or filesystem races.

For a strictly relative logical name:

- reject absolute paths, roots, prefixes, `.`, and `..` components;
- accept only `Component::Normal` components;
- apply application-specific filename and depth limits;
- preserve `OsStr` values instead of assuming valid UTF-8;
- open relative to an already-held directory capability when possible.

```rust
use std::path::{Component, Path, PathBuf};

fn confined_relative(input: &Path) -> Option<PathBuf> {
    let mut output = PathBuf::new();
    for component in input.components() {
        match component {
            Component::Normal(name) => output.push(name),
            _ => return None,
        }
    }
    (!output.as_os_str().is_empty()).then_some(output)
}
# fn main() {}
```

Canonicalizing a candidate and checking `starts_with(canonical_base)` is only a
best-effort check for a stable filesystem. An attacker may replace a component
between canonicalization and use. Prefer capability-based APIs such as `cap-std`
or platform `openat`/no-follow operations that resolve and open relative to a
trusted directory handle.

## Symlinks, Hard Links, and Races

- Do not perform `exists()` followed by `open()` for a security decision. Open the
  object once and inspect the resulting handle or metadata.
- Decide whether symlinks and hard links are allowed. Reject or open without
  following them when confinement matters.
- Remember that an attacker may change a parent directory, not only the final
  component.
- Avoid checking metadata by path and later acting on the path. Use handle-relative
  operations and verify metadata on the opened handle.
- Do not assume `rename` is atomic across filesystems. Check platform and
  destination semantics.

## Creation and Permissions

Create sensitive files with restrictive permissions from the first open. A later
`set_permissions` call leaves a window in which the file may be accessible.

On Unix, a typical exclusive creation pattern is:

```rust
use std::fs::OpenOptions;
use std::io;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

fn create_secret(path: &Path) -> io::Result<std::fs::File> {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
}
# fn main() {}
```

The process umask can remove permissions but should not be relied on to add
restriction. Use platform-appropriate ACL handling where modes are insufficient.
Avoid predictable temporary names; use a maintained temporary-file API and keep
the handle open.

For durable writes, consider a private temporary file, flush/sync requirements,
an atomic same-filesystem rename, and safe handling of an existing destination.
Crash consistency and confidentiality are separate properties.

## Archive Extraction

Treat every archive entry as attacker-controlled metadata and every decompressor
as an expansion boundary.

Before publishing extracted content:

1. Create a new private staging directory that the attacker cannot modify.
2. Bound compressed bytes, total decompressed bytes, per-entry bytes, entry count,
   path depth, and expansion ratio.
3. Reject absolute, prefixed, empty, `.`, and `..` paths.
4. Reject symlinks, hard links, devices, FIFOs, sockets, and other special entries
   unless the application has a specific safe policy for them.
5. Create parents and files relative to the staging directory without following
   links. Use exclusive creation.
6. Detect overflow by reading beyond the permitted limit; do not treat a truncated
   `take(limit)` stream as success.
7. Remove partial output on any error.
8. Publish only after the complete tree passes validation, using an operation with
   understood atomicity and overwrite behavior.

Use the archive library's safe enclosed-path helper where available, but review
what it checks. Lexically safe names do not address pre-existing links, races,
resource exhaustion, or malicious metadata.

## Child Processes

`std::process::Command` does not invoke a shell by default, so a user-controlled
argument is not automatically shell injection. Review these distinct risks:

- **Program selection:** attacker influence over `Command::new`, `PATH`, current
  directory, executable search rules, or platform file associations.
- **Shell interpretation:** `sh -c`, `cmd /C`, PowerShell command strings, or any
  API that constructs one command line for a shell.
- **Option injection:** an argument beginning with `-` or `/` may change the child
  program's behavior. Use `--` when supported or validate against an allowlist.
- **Windows batch handling:** batch files are interpreted by `cmd.exe`; quoting
  rules differ from direct executable invocation. Avoid invoking untrusted batch
  paths or arguments.
- **Environment inheritance:** proxies, loaders, language runtimes, credentials,
  and configuration variables can redirect behavior. Use `env_clear` and add only
  required variables where practical.
- **Working directory and files:** relative paths, output redirection implemented
  by the child, inherited handles, and writable configuration can alter execution.
- **Availability:** bound runtime, output bytes, process count, and descendant
  processes; kill and reap reliably on timeout or cancellation.

Prefer an allowlisted executable at a known absolute path and structured
arguments. Never concatenate untrusted input into a shell command.

## File Content and Metadata

- Bound reads; `read_to_end` and `fs::read` allocate based on input size.
- Do not trust extensions, MIME types, or magic bytes alone. Parse with the same
  limits applied to the eventual consumer.
- Review sparse files, alternate data streams, extended attributes, executable
  bits, ownership, and timestamps when artifacts cross trust boundaries.
- Avoid logging full attacker-controlled paths when they may contain secrets or
  terminal-control characters.
- Treat cleanup failures as security-relevant when temporary data contains
  credentials or when stale files can affect the next operation.

## Validation Cases

Test absolute paths, both separator styles, parent traversal, empty components,
very deep names, Unicode edge cases, Windows prefixes, pre-existing symlinks,
link swaps, existing destinations, many tiny archive entries, oversized expanded
data, special entries, cancellation, and partial writes on each supported target.
