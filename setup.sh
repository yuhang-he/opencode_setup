#!/usr/bin/env bash
set -euo pipefail

# Per-project OpenCode scaffold:
#   1. install the newest OpenCode v2 and verify the major version
#   2. copy the canonical config into <target>/.opencode/ (only if absent)
#   3. install the skills listed in skills.txt into <target> (latest upstream)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_INPUT="${1:-$PWD}"
TEMPLATE="$SCRIPT_DIR/opencode/opencode.json"
SKILLS_LIST="$SCRIPT_DIR/skills.txt"

fail() {
    echo "error: $*" >&2
    exit 1
}

# Preflight: fail before mutating anything if prerequisites are missing.
for cmd in git curl node npx; do
    command -v "$cmd" >/dev/null 2>&1 || fail "'$cmd' is required but not on PATH (install it first; setup.sh does not install prerequisites)"
done
[ -d "$TARGET_INPUT" ] || fail "target directory does not exist: $TARGET_INPUT"
TARGET="$(cd "$TARGET_INPUT" && pwd)"
[ -f "$TEMPLATE" ] || fail "config template missing: $TEMPLATE"
[ -f "$SKILLS_LIST" ] || fail "skills list missing: $SKILLS_LIST"

mapfile -t SKILLS < <(grep -v '^[[:space:]]*$' "$SKILLS_LIST" | grep -v '^[[:space:]]*#')
[ "${#SKILLS[@]}" -gt 0 ] || fail "no skills listed in $SKILLS_LIST"

# 1. OpenCode: the bare /install URL is the v1 installer (refuses 2.x); v2 lives under /v2/.
echo "==> Installing latest OpenCode v2..."
curl -fsSL https://opencode.ai/v2/install | bash
# The installer updates shell rc files, not this process's PATH.
export PATH="$HOME/.opencode/bin:$PATH"
hash -r
version_raw="$(opencode --version 2>/dev/null || true)"
version="${version_raw##* }"
version="${version#v}"
[ "${version%%.*}" = "2" ] || fail "expected OpenCode v2, got '${version_raw}'"
echo "    opencode $version"

# 2. Config: copy only if absent, never overwrite an existing target config.
echo "==> Configuring $TARGET/.opencode/opencode.json..."
mkdir -p "$TARGET/.opencode"
if [ -e "$TARGET/.opencode/opencode.json" ]; then
    echo "    already exists, skipping"
else
    cp "$TEMPLATE" "$TARGET/.opencode/opencode.json"
    echo "    copied from $TEMPLATE"
fi

# 3. Skills: latest upstream every run; re-running updates the target's installed skills.
echo "==> Installing ${#SKILLS[@]} skills into $TARGET..."
(cd "$TARGET" && npx -y skills@latest add mattpocock/skills --agent opencode --skill "${SKILLS[@]}" -y)

# Verify end state.
[ -f "$TARGET/.opencode/opencode.json" ] || fail "config missing after setup: $TARGET/.opencode/opencode.json"
[ -f "$TARGET/skills-lock.json" ] || fail "skills-lock.json missing after setup: $TARGET/skills-lock.json"
for skill in "${SKILLS[@]}"; do
    [ -f "$TARGET/.agents/skills/$skill/SKILL.md" ] || fail "skill not installed: $skill"
done

echo "Done: scaffolded $TARGET"
echo "  opencode: $version"
echo "  config:   $TARGET/.opencode/opencode.json"
echo "  skills:   ${#SKILLS[@]} installed under $TARGET/.agents/skills/"
