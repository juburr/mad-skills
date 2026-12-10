# I/O, Formatting, and Serialization

Use when a profile shows time in `write`/`read` syscalls, formatting, parsing, or (de)serialization. Unbuffered I/O is the most common source of order-of-magnitude slowdowns in otherwise reasonable Rust programs.

## Contents

- Buffered I/O
- Formatting and number conversion
- Parsing and text scanning
- serde
- Zero-copy deserialization with serde
- rkyv
- Shared byte buffers
- Memory-mapped files

## Buffered I/O

`File`, `TcpStream`, `Stdin`, and `Stdout` perform one syscall per `read`/`write` call. Rust adds no buffering unless asked.

| Slow | Fast | Measured |
|---|---|---|
| `println!` in a loop | `let mut out = BufWriter::new(io::stdout().lock());` then `writeln!(out, ...)` | 300k lines to a pipe: 377 ms vs 19 ms |
| `serde_json::to_writer(File, ..)` | Wrap the file in `BufWriter`, then `flush()` | 200k records: 1.27 s vs 16 ms |
| `serde_json::from_reader(File)` | `BufReader`, or better `fs::read` + `from_slice` | 1.70 s vs 101 ms vs 79 ms |
| `for line in reader.lines()` | `read_line` into one reused `String` | 1.6x faster; one allocation total |

```rust
use std::io::{self, BufRead, BufWriter, Write};

let mut out = BufWriter::new(io::stdout().lock());
let mut line = String::new();
let mut input = io::stdin().lock();            // StdinLock is already buffered
while input.read_line(&mut line)? != 0 {
    writeln!(out, "{}", line.trim_end().len())?;
    line.clear();                               // keep the capacity
}
out.flush()?;                                   // errors on implicit drop-flush are discarded
```

- `Stdout` is line-buffered even when redirected to a file or pipe, and `println!` takes the lock on every call. Both costs disappear with `lock()` + `BufWriter`.
- Always `flush()` a `BufWriter` explicitly before it drops; a failed flush in `Drop` is silently ignored. Keep the writer in a variable and lend it (`&mut writer`) to anything that takes a writer by value, so it is still there to flush.
- `fs::read` / `fs::read_to_string` size the buffer from file metadata and are the fastest way to load a whole file. They hold the entire file in memory: when peak RSS is the metric or the file may be huge, stream through a `BufReader` instead.
- `BufReader::with_capacity` / `BufWriter::with_capacity` (default 8 KiB): larger buffers help for large sequential transfers.
- Do not wrap an in-memory reader (`&[u8]`, `Cursor`) in `BufReader`; it only adds a copy.
- For bytes that need no UTF-8 validation, `read_until(b'\n', &mut Vec<u8>)` skips the validation `read_line` performs.
- `io::copy` uses kernel fast paths (`copy_file_range`, `sendfile`, `splice`) on Linux for file/socket pairs; prefer it over a manual read/write loop.

## Formatting and number conversion

| Pattern | Replacement |
|---|---|
| `format!` / `to_string()` per item in a hot loop | `use std::fmt::Write; buf.clear(); write!(buf, ...)` into a reused `String` |
| `s += &format!(...)` | `write!(s, ...)` (Clippy `format_push_string`) |
| `format!("{a}{b}")` just to concatenate strings | `String::with_capacity` + `push_str`, or `[a, b].concat()` |
| Integer to text | `itoa::Buffer`, or std `NumBuffer` + `format_into` (Rust 1.98+): no allocation, no `fmt` machinery |
| Float to shortest round-trip text | `zmij::Buffer` (what `serde_json` uses; successor to `ryu` with the same API) |
| Logging arguments computed eagerly | Guard with `log::log_enabled!` / `tracing::enabled!`, or pass values and let the macro format lazily |

```rust
let mut buf = itoa::Buffer::new();
out.write_all(buf.format(12345u64).as_bytes())?;

let mut fbuf = zmij::Buffer::new();
out.write_all(fbuf.format(3.14159f64).as_bytes())?;
```

## Parsing and text scanning

Compile a `Regex` once, never per call or per iteration (construction costs far more than a match):

```rust
use std::sync::LazyLock;   // Rust 1.80+
static WORD: LazyLock<regex::Regex> = LazyLock::new(|| regex::Regex::new(r"\w+").unwrap());
```

- `str::parse::<f64>()` and integer parsing in std are already fast (Eisel-Lemire for floats). Replace them only when a profile says so; `lexical-core` (1.0+) parses directly from bytes.
- Validate UTF-8 once at the boundary (`str::from_utf8`), then work on `&str`. Repeated `String::from_utf8_lossy` or `chars().count()` in loops re-scan the data.
- `memchr` / `memchr::memmem` for byte and substring search; `bstr` for line/field splitting on bytes that are not guaranteed UTF-8.
- Prefer `split`/`split_once`/`bytes()` over `chars().nth(i)` (O(i)) and over collecting into `Vec<char>`.

## serde

- Deserialize from a slice when the input is already in memory: `from_slice`/`from_str` are faster than `from_reader` and enable borrowing.
- Serialize through a `BufWriter` that is kept and flushed, or with `to_vec` followed by one `write_all`. Passing `BufWriter::new(file)` by value lets `to_writer` return `Ok` while bytes are still buffered; the flush then happens in `Drop`, where a full disk or other write error is discarded and the output is silently truncated:

```rust
let mut writer = BufWriter::new(File::create(path)?);
serde_json::to_writer(&mut writer, &value)?;
writer.flush()?;                               // surfaces the write error
```
- Skip work entirely: `#[serde(skip)]` unused fields, deserialize into a struct with only the needed fields (unknown fields are skipped cheaply), keep untouched subtrees as `&RawValue` (`serde_json` feature `raw_value`).
- `serde_json::Value` allocates a tree of maps and strings. Deserialize into typed structs on hot paths.
- When parsing itself dominates, avoid materializing what is only aggregated: iterate records with `serde_json::Deserializer::from_slice(bytes).into_iter::<T>()` (concatenated or line-delimited values), or implement `Visitor`/`DeserializeSeed` to fold values as they are parsed instead of collecting a `Vec`.
- Binary formats for internal data: `postcard`, `bitcode`, `wincode`, or `rkyv`. `bincode` is discontinued; do not add it to new code.

## Zero-copy deserialization with serde

Borrowing string data from the input avoids one allocation per string. The rules are stricter than they look:

```rust
use serde::Deserialize;
use std::borrow::Cow;

#[derive(Deserialize)]
struct Record<'a> {
    // Fails at runtime if the JSON string contains an escape (\n, \", \u....):
    id: &'a str,

    // Borrows when possible, allocates only when unescaping is needed:
    #[serde(borrow)]
    name: Cow<'a, str>,

    // Compiles, but every element is Cow::Owned (allocates):
    #[serde(borrow)]
    tags_owned: Vec<Cow<'a, str>>,

    // Actually borrows:
    #[serde(borrow)]
    #[serde_as(as = "Vec<serde_with::BorrowCow>")]
    tags: Vec<Cow<'a, str>>,
}
```

(`#[serde_with::serde_as]` must be placed above `#[derive(Deserialize)]` for the last field to work.)

- `#[serde(borrow)]` makes a `Cow` borrow only when the field's type is literally `Cow<'a, str>` or `Cow<'a, [u8]>`. Nested inside `Vec`, `Option`, `HashMap`, or a tuple, the blanket `Cow` impl runs and always produces `Owned`. Use `serde_with::BorrowCow` for nested positions.
- `&'a str` is only safe for inputs known to contain no escapes. With `serde_json` an escaped string yields `invalid type: string ..., expected a borrowed string`.
- Borrowing requires a deserializer that hands out slices of its input: `serde_json::from_str`/`from_slice`, `postcard::from_bytes`, `rmp_serde::from_slice`, `toml::from_str` (toml 1.0+). `from_reader` APIs require `DeserializeOwned` and cannot borrow.
- The input buffer must outlive the deserialized value, which usually means holding both in the same scope or struct.
- The gain is one allocation per borrowed string. It matters when the data is string-heavy; for numeric-heavy records it is usually within noise and not worth the lifetime parameter.

## rkyv

`rkyv` reads structured data straight out of a byte buffer with no deserialization pass. Use when load time or per-access parse cost dominates and both writer and reader are under the project's control.

```rust
use rkyv::{rancor::Error, util::AlignedVec, Archive, Deserialize, Serialize};

#[derive(Archive, Serialize, Deserialize)]
struct Config {
    name: String,
    values: Vec<u64>,
}

let bytes: AlignedVec = rkyv::to_bytes::<Error>(&config)?;
let archived = rkyv::access::<ArchivedConfig, Error>(&bytes)?;   // validates, then borrows
assert_eq!(archived.values.len(), config.values.len());
```

- The buffer must be aligned. Bytes read into a plain `Vec<u8>` or taken at an arbitrary offset can fail `access` (in release builds the error carries no detail, so suspect alignment first): read into an `AlignedVec` (`extend_from_slice`), or map a file (page-aligned).
- `access` validates the whole archive (feature `bytecheck`, on by default). For trusted data the `unsafe` `access_unchecked` skips validation.
- Archived types (`ArchivedConfig`, `ArchivedString`, `ArchivedVec`) are distinct from the originals; code that consumes them is written against the archived form.
- The format is not self-describing and depends on the `rkyv` version and its format features (endianness, pointer width, alignment). Store a version tag alongside archived data.

## Shared byte buffers

`bytes::Bytes` is a reference-counted byte buffer: `clone()` and `slice(a..b)` are O(1) and share the allocation. Use it to hand parts of one received buffer to several owners (protocol frames, HTTP bodies) instead of copying into `Vec<u8>`s. Build with `BytesMut`, then `freeze()`.

One live `Bytes` slice keeps the entire original allocation alive. Copy small long-lived pieces out (`Bytes::copy_from_slice`) rather than pinning a large buffer.

## Memory-mapped files

```rust
let file = std::fs::File::open(path)?;
// SAFETY: the file is not modified or truncated while the map is alive.
let map = unsafe { memmap2::Mmap::map(&file)? };
let data: &[u8] = &map;
```

- Helps for random access into large files, for files larger than memory, and when several processes share the same data through the page cache.
- Does not reliably help for a single sequential pass; `fs::read` or a `BufReader` is often as fast and has no hazards.
- Every first touch of a page is a page fault that blocks the thread. Inside an async runtime that stalls the executor like any other blocking call.
- `unsafe` is real: another process modifying the file is undefined behavior, and truncation makes reads raise `SIGBUS`. Do not map files that other software may rewrite.
