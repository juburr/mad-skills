#!/usr/bin/env bash
# Reports the Rust toolchain, installed performance tools, profiling
# permissions, and the Cargo profile settings of a project.
# Read-only diagnostics: safe to execute, makes no changes to the system.
#
# Usage: bash scripts/check-env.sh [project-dir]   (default: current directory)
set -euo pipefail

project_dir="${1:-.}"
if [[ ! -d "$project_dir" ]]; then
  echo "error: not a directory: $project_dir" >&2
  echo "usage: bash scripts/check-env.sh [project-dir]" >&2
  exit 1
fi

row() { printf '%-22s %s\n' "$1" "$2"; }

echo "== Toolchain"
if command -v rustc >/dev/null 2>&1; then
  row "rustc" "$(rustc --version)"
  row "host" "$(rustc -vV | awk '/^host:/ {print $2}')"
else
  row "rustc" "missing (install via https://rustup.rs)"
fi
if command -v cargo >/dev/null 2>&1; then
  row "cargo" "$(cargo --version)"
else
  row "cargo" "missing"
fi
if command -v rustup >/dev/null 2>&1; then
  # llvm-tools provides llvm-profdata, which cargo-pgo requires.
  if rustup component list --installed 2>/dev/null | grep -q '^llvm-tools'; then
    row "llvm-tools" "installed"
  else
    row "llvm-tools" "missing (rustup component add llvm-tools-preview; needed for PGO)"
  fi
fi

echo
echo "== Tools"
# perf needs a functional probe, not just `command -v`: on Debian/Ubuntu,
# /usr/bin/perf is a wrapper that fails when linux-tools for the running
# kernel is not installed.
if perf_version="$(perf --version 2>/dev/null)"; then
  row "perf" "found: ${perf_version}"
else
  row "perf" "missing or non-functional"
fi
# Binary names differ from crate names: cargo-show-asm installs cargo-asm,
# and the flamegraph crate installs cargo-flamegraph.
tools=(
  samply cargo-flamegraph hotspot
  valgrind heaptrack coz
  hyperfine cargo-asm cargo-pgo llvm-bolt
  gungraun-runner tokio-console
)
for tool in "${tools[@]}"; do
  if command -v "$tool" >/dev/null 2>&1; then
    row "$tool" "found: $(command -v "$tool")"
  else
    row "$tool" "missing"
  fi
done

echo
echo "== System"
row "kernel" "$(uname -sr)"
if command -v nproc >/dev/null 2>&1; then
  row "logical CPUs" "$(nproc)"
fi
if [[ -r /proc/sys/kernel/perf_event_paranoid ]]; then
  row "perf_event_paranoid" "$(cat /proc/sys/kernel/perf_event_paranoid)"
  echo "  (<=1 lets samply/perf sample without root; 2 allows user-space only via perf;"
  echo "   >2 denies unprivileged profiling. Lowering it is a system-wide security change:"
  echo "   ask the user, or use the Callgrind fallback instead)"
fi
if [[ -r /sys/kernel/mm/transparent_hugepage/enabled ]]; then
  row "transparent hugepages" "$(cat /sys/kernel/mm/transparent_hugepage/enabled)"
fi

echo
echo "== Project: $project_dir"
manifest=""
if command -v cargo >/dev/null 2>&1; then
  # Profiles are only honored in the workspace root manifest, so resolve it.
  manifest="$(cd "$project_dir" && cargo locate-project --workspace --message-format plain 2>/dev/null || true)"
fi
if [[ -z "$manifest" || ! -f "$manifest" ]]; then
  echo "no Cargo workspace found here; skipping project checks"
  exit 0
fi
root="$(dirname "$manifest")"
row "workspace manifest" "$manifest"
grep -E '^[[:space:]]*(edition|rust-version)[[:space:]]*=' "$manifest" | sed 's/^[[:space:]]*/  /' \
  || echo "  (no edition / rust-version declared in the root manifest)"

echo "-- [profile.*] sections (absent = Cargo defaults: release has opt-level 3,"
echo "   thin-local LTO, 16 codegen units, no debug info)"
awk '
  /^\[/ { in_profile = ($0 ~ /^\[profile\./) }
  in_profile && NF { print "  " $0 }
' "$manifest"

echo "-- rustflags / linker config"
found_config=0
for cfg in "$root/.cargo/config.toml" "$root/.cargo/config"; do
  if [[ -f "$cfg" ]]; then
    found_config=1
    echo "  $cfg:"
    grep -nE 'rustflags|linker|target-cpu' "$cfg" | sed 's/^/    /' || echo "    (no rustflags/linker entries)"
  fi
done
if [[ "$found_config" -eq 0 ]]; then
  echo "  (no .cargo/config.toml in the workspace root)"
fi
if [[ -n "${RUSTFLAGS:-}" ]]; then
  echo "  RUSTFLAGS env (overrides config rustflags): $RUSTFLAGS"
fi
