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

# rustup picks the toolchain from the working directory (rust-toolchain.toml,
# `rustup override`), so every toolchain probe must run inside the project.
# RUSTUP_AUTO_INSTALL=0 keeps this script read-only: without it, probing a
# project pinned to a toolchain that is not installed would download it.
in_project() { (cd "$project_dir" && RUSTUP_AUTO_INSTALL=0 "$@"); }

echo "== Toolchain (as resolved in $project_dir)"
if ! command -v rustc >/dev/null 2>&1; then
  row "rustc" "missing (install via https://rustup.rs)"
elif rustc_version="$(in_project rustc --version 2>/dev/null)"; then
  row "rustc" "$rustc_version"
  row "host" "$(in_project rustc -vV | awk '/^host:/ {print $2}')"
else
  row "rustc" "not runnable here: the toolchain this project pins is probably not installed"
fi
if ! command -v cargo >/dev/null 2>&1; then
  row "cargo" "missing"
elif cargo_version="$(in_project cargo --version 2>/dev/null)"; then
  row "cargo" "$cargo_version"
else
  row "cargo" "not runnable here (see rustc)"
fi
if command -v rustup >/dev/null 2>&1; then
  # Shows which toolchain is active and why (default, override, or toolchain file).
  row "active toolchain" "$(in_project rustup show active-toolchain 2>&1 | head -n 1)"
  # llvm-tools provides llvm-profdata, which cargo-pgo requires.
  if components="$(in_project rustup component list --installed 2>/dev/null)"; then
    if grep -q '^llvm-tools' <<<"$components"; then
      row "llvm-tools" "installed"
    else
      row "llvm-tools" "missing (rustup component add llvm-tools-preview; needed for PGO)"
    fi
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
  manifest="$(in_project cargo locate-project --workspace --message-format plain 2>/dev/null || true)"
fi
if [[ -z "$manifest" && -f "$project_dir/Cargo.toml" ]]; then
  # cargo could not resolve the workspace (for example the pinned toolchain is
  # not installed). Fall back to the manifest in the given directory.
  manifest="$project_dir/Cargo.toml"
  echo "note: cargo could not resolve the workspace root; reading $manifest directly"
  echo "      (if this is a workspace member, its [profile.*] sections are ignored by Cargo)"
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
