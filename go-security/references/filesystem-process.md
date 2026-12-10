# Filesystem, Archives, Processes, unsafe, and cgo

Load this reference when paths, archives, subprocesses, native code, or filesystem permissions cross a trust boundary.

## `unsafe` and cgo

- Treat each `unsafe` operation as a proof obligation. Verify pointer provenance, alignment, object lifetime, aliasing, bounds, and whether a Go pointer can outlive or cross into C.
- Inspect `unsafe.Pointer`/`uintptr` round trips, `unsafe.String`, `unsafe.Slice`, `reflect` header construction, `//go:linkname`, and manual `Send`-like ownership conventions.
- Audit cgo declarations, `#cgo` compiler and linker flags, search paths, loaded shared libraries, callbacks, signal handling, and ownership of C allocations.
- Analyze linked native libraries separately. Go's race detector and memory-safety guarantees do not cover arbitrary C code.
- Use `-asan`, `-msan`, or native-library tooling only on supported platforms and only after the execution trust gate.

Relevant gosec signals include G103, G115, G601, and G602. Confirm reachability and toolchain applicability before reporting them.

## Rooted Filesystem Access

`filepath.Clean`, `filepath.Join`, and prefix checks provide lexical reasoning only. They do not prevent symlink substitution, mount-point changes, or filesystem TOCTOU races.

For supported patched Go releases, prefer `os.Root`:

```go
root, err := os.OpenRoot(baseDir)
if err != nil {
    return err
}
defer root.Close()

f, err := root.Open(userPath)
if err != nil {
    return err
}
defer f.Close()
```

Check the current Go vulnerability database before relying on a minimum patch. CVE-2025-22873 affected early Go 1.24 releases and was fixed in Go 1.24.3.

### Lexical Checks

Use `filepath.IsLocal` to reject absolute paths, `..` traversal, empty paths, and reserved Windows names when a lexical predicate is needed:

```go
if !filepath.IsLocal(userPath) {
    return fmt.Errorf("path must be local")
}
```

Do not present `IsLocal`, `Clean`, `Rel`, or a prefix check as a symlink-safe security boundary. For an unsupported pre-`os.Root` toolchain, prefer upgrading. If that is impossible, use a reviewed platform-specific `openat`/capability implementation or operate in a freshly created directory that untrusted actors cannot modify.

### Static Files

- `http.Dir` can follow symlinks and serves dotfiles unless wrapped.
- On Go versions with `Root.FS`, serve through a rooted filesystem and independently reject dot-prefixed path segments if they are not intentionally public.
- Verify whether a trusted ingress, container mount, or immutable image already enforces part of the boundary.
- Do not serve upload directories or repository roots directly.

Gosec G111 identifies especially broad `http.Dir("/")` use. G304 and G703 surface tainted path flows; verify the actual filesystem boundary and attacker control.

## Archive Extraction

An extraction boundary must enforce all of these independently:

1. Accept only local entry names.
2. Prevent symlink and TOCTOU escape at the filesystem operation.
3. Reject symbolic links, hard links, devices, FIFOs, and unknown entry types unless explicitly supported.
4. Refuse overwrites unless the product requires a separately reviewed replacement policy.
5. Bound entry count, path length, per-file bytes, total expanded bytes, and processing time.
6. Treat permission bits, ownership, timestamps, and extended attributes as untrusted metadata.
7. Return an error on oversize input; never silently truncate.
8. Extract into a freshly created private directory and publish atomically only after full validation when possible.

The following Go 1.26+ pattern uses `os.Root` for the filesystem boundary. The budgets are examples; replace them with named limits derived from the product's accepted archive profile.

```go
const (
    maxArchiveEntries = 10_000   // Product limit on files plus directories.
    maxPathBytes      = 4 << 10  // Product limit on one normalized entry name.
    maxFileBytes      = 100 << 20 // Product limit on one expanded file.
    maxTotalBytes     = 1 << 30   // Product limit on all expanded regular files.
)

func extractTar(r io.Reader, destDir string) error {
    // destDir must be a newly created private directory.
    root, err := os.OpenRoot(destDir)
    if err != nil {
        return err
    }
    defer root.Close()

    tr := tar.NewReader(r)
    var entries int
    var totalBytes int64

    for {
        hdr, err := tr.Next()
        if errors.Is(err, io.EOF) {
            return nil
        }
        if err != nil {
            return fmt.Errorf("read tar header: %w", err)
        }

        entries++
        if entries > maxArchiveEntries {
            return fmt.Errorf("archive contains too many entries")
        }

        name := filepath.Clean(filepath.FromSlash(hdr.Name))
        if !filepath.IsLocal(name) || len(name) > maxPathBytes {
            return fmt.Errorf("invalid archive path %q", hdr.Name)
        }
        if name == "." {
            continue
        }

        switch hdr.Typeflag {
        case tar.TypeDir:
            if err := root.MkdirAll(name, 0o750); err != nil {
                return fmt.Errorf("create directory %q: %w", name, err)
            }

        case tar.TypeReg, tar.TypeRegA:
            if hdr.Size < 0 || hdr.Size > maxFileBytes ||
                hdr.Size > maxTotalBytes-totalBytes {
                return fmt.Errorf("archive size budget exceeded at %q", name)
            }

            parent := filepath.Dir(name)
            if parent != "." {
                if err := root.MkdirAll(parent, 0o750); err != nil {
                    return fmt.Errorf("create parent for %q: %w", name, err)
                }
            }

            f, err := root.OpenFile(
                name,
                os.O_CREATE|os.O_EXCL|os.O_WRONLY,
                0o640,
            )
            if err != nil {
                return fmt.Errorf("create %q: %w", name, err)
            }

            _, copyErr := io.CopyN(f, tr, hdr.Size)
            closeErr := f.Close()
            if copyErr != nil {
                removeErr := root.Remove(name)
                return errors.Join(
                    fmt.Errorf("write %q: %w", name, copyErr),
                    removeErr,
                )
            }
            if closeErr != nil {
                removeErr := root.Remove(name)
                return errors.Join(
                    fmt.Errorf("close %q: %w", name, closeErr),
                    removeErr,
                )
            }
            totalBytes += hdr.Size

        default:
            return fmt.Errorf(
                "unsupported archive entry type %d for %q",
                hdr.Typeflag,
                name,
            )
        }
    }
}
```

Ensure the underlying reader can be interrupted by a deadline or cancellation, and discard the entire private destination after any error.

For ZIP archives, apply the same policy using `UncompressedSize64`, entry-count and total-size budgets, and rooted writes. Do not trust `FileHeader.Mode`, and do not use `zip.File.Open` without bounding the bytes actually read.

Gosec G305 detects common ZIP traversal patterns, but does not prove that every archive format, symlink race, overwrite, or resource limit is safe.

## File Permissions and Temporary Data

- Create secret files with a restrictive mode such as `0o600`; choose directory modes intentionally.
- Remember that Unix umask can make a requested mode more restrictive and that Windows permission semantics differ.
- Use `os.CreateTemp` and `os.MkdirTemp`, then set ownership and permissions required by the deployment.
- Avoid check-then-open sequences such as `Stat` followed by `Open`. Open once with the required flags and validate the returned object.
- Treat `filepath.Walk` and `WalkDir` results as racy if an attacker can mutate the tree; gosec G122 identifies common cases.
- Zero temporary secret buffers before reuse, but do not assume this erases copies made elsewhere.

## Command Execution

`exec.Command` does not invoke a shell by default, but the selected program can still interpret arguments, option prefixes, configuration files, environment variables, and working-directory content.

- Keep the executable fixed or resolve it once using a trusted parent-process `PATH`.
- Prefer an absolute executable path for a security boundary.
- Do not assume `Cmd.Env` controls executable lookup. `exec.Command("name", ...)` resolves `name` before the child environment is applied.
- Avoid `sh -c`, `cmd.exe /C`, PowerShell command strings, and interpreter `-c` flags with untrusted text.
- Validate arguments by meaning. Use `--` before positional values when the program supports it, and reject option-like values otherwise.
- Set a trusted `Cmd.Dir`; an attacker-controlled working directory can influence config discovery and relative file access.
- Construct a minimal child environment when environment variables affect plugins, proxies, loaders, credentials, or configuration.
- Use `exec.CommandContext` with an operation-specific deadline and bound captured stdout/stderr.
- Review process-tree semantics. Canceling the direct child may not terminate grandchildren or containerized work.
- Check the exit error and output. Do not treat process start as successful completion.

Gosec G204 is a triage signal, not proof of command injection. Establish what the invoked program does with each attacker-controlled argument.

## Review Checklist

- Does any path validation occur separately from the file descriptor used for the operation?
- Can an attacker create or replace a symlink, mount point, or directory between checks and use?
- Can an archive overwrite configuration, executable, or credential files?
- Are expanded bytes and entry counts bounded in addition to compressed input bytes?
- Does command lookup depend on an attacker-influenced parent `PATH`?
- Can an argument be reinterpreted as an option, response file, config path, or plugin?
- Do cgo flags or native loaders search attacker-writable directories?
- Are close, flush, rename, chmod, and ownership-change errors handled where they affect integrity?
