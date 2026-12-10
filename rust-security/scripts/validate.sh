#!/usr/bin/env bash
# Validate the rust-security skill without compiling or executing a reviewed Rust
# project. This script reads only the skill's Markdown and repository validator.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SKILL_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
REPO_ROOT=$(cd "$SKILL_DIR/.." && pwd)
SKILL_FILE="$SKILL_DIR/SKILL.md"
REFERENCE_DIR="$SKILL_DIR/references"

ERRORS=0

pass() {
    echo "  [PASS] $1"
}

fail() {
    echo "  [FAIL] $1" >&2
    ERRORS=$((ERRORS + 1))
}

if [ ! -f "$SKILL_FILE" ]; then
    echo "Error: missing $SKILL_FILE" >&2
    exit 1
fi

echo "Validating rust-security"

REPOSITORY_VALIDATOR="$REPO_ROOT/writing-skills/scripts/validate.sh"
if [ -f "$REPOSITORY_VALIDATOR" ]; then
    if bash "$REPOSITORY_VALIDATOR" "$SKILL_DIR"; then
        pass "repository skill validator"
    else
        fail "repository skill validator"
    fi
else
    if head -n 1 "$SKILL_FILE" | grep -q '^---$' \
        && grep -q '^name: rust-security$' "$SKILL_FILE" \
        && grep -q '^description:' "$SKILL_FILE"; then
        pass "minimum frontmatter checks"
    else
        fail "minimum frontmatter checks"
    fi
fi

if [ ! -d "$REFERENCE_DIR" ]; then
    fail "references directory exists"
else
    pass "references directory exists"
fi

ROUTED_REFERENCES=$(
    grep -oE '`references/[a-z0-9-]+\.md`' "$SKILL_FILE" \
        | tr -d '`' \
        | sort -u \
        || true
)

if [ -z "$ROUTED_REFERENCES" ]; then
    fail "SKILL.md routes to reference files"
else
    ROUTED_COUNT=$(printf '%s\n' "$ROUTED_REFERENCES" | wc -l | tr -d ' ')
    pass "SKILL.md routes to $ROUTED_COUNT reference files"
fi

while IFS= read -r relative_path; do
    [ -n "$relative_path" ] || continue
    if [ -f "$SKILL_DIR/$relative_path" ]; then
        pass "$relative_path exists"
    else
        fail "$relative_path is missing"
    fi
done <<< "$ROUTED_REFERENCES"

for reference_file in "$REFERENCE_DIR"/*.md; do
    [ -f "$reference_file" ] || continue
    relative_path="references/$(basename "$reference_file")"
    if grep -Fq "\`$relative_path\`" "$SKILL_FILE"; then
        pass "$relative_path is routed from SKILL.md"
    else
        fail "$relative_path is not routed from SKILL.md"
    fi
done

if grep -R -nE '`references/[a-z0-9-]+\.md`' "$REFERENCE_DIR" >/dev/null; then
    fail "reference files contain nested local reference routing"
else
    pass "reference files contain no nested local reference routing"
fi

while IFS= read -r markdown_file; do
    fence_count=$(grep -c '^```' "$markdown_file" || true)
    if [ $((fence_count % 2)) -eq 0 ]; then
        pass "$(basename "$markdown_file") has balanced code fences"
    else
        fail "$(basename "$markdown_file") has unbalanced code fences"
    fi
done < <(find "$SKILL_DIR" -type f -name '*.md' -print | sort)

OBSOLETE_REFERENCE=false
while IFS= read -r markdown_file; do
    if grep -nF 'references/reference.md' "$markdown_file" >/dev/null; then
        OBSOLETE_REFERENCE=true
        break
    fi
done < <(find "$SKILL_DIR" -type f -name '*.md' -print)

if [ "$OBSOLETE_REFERENCE" = true ]; then
    fail "obsolete catch-all reference is still mentioned"
else
    pass "obsolete catch-all reference is absent"
fi

echo
if [ "$ERRORS" -ne 0 ]; then
    echo "Validation failed with $ERRORS error(s)." >&2
    exit 1
fi

echo "Validation passed."
