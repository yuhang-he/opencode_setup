#!/usr/bin/env bash
set -euo pipefail

# Per-project OpenCode scaffold. See README.md for behaviour.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="$SCRIPT_DIR/opencode/opencode.json"
SKILLS_LIST="$SCRIPT_DIR/skills.txt"
VM_TEMPLATE="$SCRIPT_DIR/vm/Smolfile"

fail() {
    echo "error: $*" >&2
    exit 1
}

MODE=host
TARGET_INPUT=""
for arg in "$@"; do
    case "$arg" in
        --vm)
            [ "$MODE" = host ] || fail "usage: setup.sh [--vm] [target-dir]"
            MODE=vm
            ;;
        --help | -h)
            echo "usage: setup.sh [--vm] [target-dir]"
            exit 0
            ;;
        -*)
            fail "usage: setup.sh [--vm] [target-dir]"
            ;;
        *)
            [ -z "$TARGET_INPUT" ] || fail "usage: setup.sh [--vm] [target-dir]"
            TARGET_INPUT="$arg"
            ;;
    esac
done
TARGET_INPUT="${TARGET_INPUT:-$PWD}"

[ -d "$TARGET_INPUT" ] || fail "target directory does not exist: $TARGET_INPUT"
TARGET="$(cd "$TARGET_INPUT" && pwd)"
CONFIG_DEST="$TARGET/.opencode/opencode.json"

run_vm_setup() {
    echo "==> Setting up $TARGET in a smolvm microVM..."

    # Preflight before mutating anything.
    for cmd in curl git python3; do
        command -v "$cmd" >/dev/null 2>&1 || fail "'$cmd' is required for --vm mode but not on PATH"
    done
    if ! command -v smolvm >/dev/null 2>&1; then
        if [ -x "$HOME/.local/bin/smolvm" ]; then
            export PATH="$HOME/.local/bin:$HOME/.smolvm:$PATH"
        else
            echo "==> Installing smolvm..."
            curl -fsSL https://smolmachines.com/install.sh | bash
            export PATH="$HOME/.local/bin:$HOME/.smolvm:$PATH"
            hash -r
        fi
    fi
    command -v smolvm >/dev/null 2>&1 || fail "smolvm is still not on PATH after install (looked in ~/.local/bin and ~/.smolvm)"
    [ -n "${SSH_AUTH_SOCK:-}" ] || fail "SSH_AUTH_SOCK is not set (the Smolfile forwards your SSH agent): run 'eval \$(ssh-agent)' and 'ssh-add' in this shell first"
    if [ -e /dev/kvm ] && [ ! -w /dev/kvm ]; then
        fail "/dev/kvm is not writable (smolvm needs KVM on Linux): run 'sudo usermod -aG kvm \$USER' and log back in"
    fi
    GH_TOKEN_VALUE="${GH_TOKEN:-}"
    if [ -z "$GH_TOKEN_VALUE" ]; then
        command -v gh >/dev/null 2>&1 || fail "gh is required for --vm mode (or export GH_TOKEN): it provides the guest gh credential"
        GH_TOKEN_VALUE="$(gh auth token 2>/dev/null || true)"
    fi
    [ -n "$GH_TOKEN_VALUE" ] || fail "could not obtain a GitHub token (export GH_TOKEN or run 'gh auth login')"
    export GH_TOKEN="$GH_TOKEN_VALUE"
    GIT_NAME="$(git config --global user.name 2>/dev/null || true)"
    GIT_EMAIL="$(git config --global user.email 2>/dev/null || true)"
    [ -n "$GIT_NAME" ] && [ -n "$GIT_EMAIL" ] || fail "git identity is unset on the host (set git config --global user.name/user.email first)"
    [ -f "$VM_TEMPLATE" ] || fail "Smolfile template missing: $VM_TEMPLATE"
    [ -f "$TEMPLATE" ] || fail "config template missing: $TEMPLATE"
    [ -f "$SKILLS_LIST" ] || fail "skills list missing: $SKILLS_LIST"

    # Smolfile in the target, only if absent.
    if [ -e "$TARGET/Smolfile" ] || [ -L "$TARGET/Smolfile" ]; then
        echo "==> $TARGET/Smolfile already exists, keeping it"
    else
        cp "$VM_TEMPLATE" "$TARGET/Smolfile"
        echo "==> Wrote $TARGET/Smolfile from $VM_TEMPLATE"
    fi

    local slug
    slug="$(basename "$TARGET" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    [ -n "$slug" ] || slug="project"
    machine="setup-$slug"

    # Look up an existing machine by name and check its target label.
    local -a lookup
    mapfile -t lookup < <(smolvm machine ls --json | MACHINE="$machine" python3 -c '
import json, os, sys
name = os.environ["MACHINE"]
for m in json.load(sys.stdin):
    if m.get("name") == name:
        print(m.get("labels", {}).get("opencode-setup-target", ""))
        print(m.get("state", ""))
        break
else:
    print("__absent__")
')
    [ "${#lookup[@]}" -ge 1 ] || fail "could not list smolvm machines to check for an existing '$machine'"
    local existing_state
    if [ "${lookup[0]}" = "__absent__" ]; then
        echo "==> Creating machine $machine..."
        (cd "$TARGET" && smolvm machine create --name "$machine" -s Smolfile --label "opencode-setup-target=$TARGET" --credential github=GH_TOKEN@api.github.com,github.com)
        existing_state="created"
    elif [ "${lookup[0]}" = "$TARGET" ]; then
        echo "==> Reusing machine $machine for $TARGET..."
        existing_state="${lookup[1]:-}"
    else
        fail "machine '$machine' already exists for a different target ('${lookup[0]}'); delete it with 'smolvm machine delete --name $machine -f' or free the other project first"
    fi

    # Always stop the machine on exit (expanded now: $machine is a sanitized slug).
    trap "smolvm machine stop --name $machine >/dev/null 2>&1 || true" EXIT
    if [ "$existing_state" != "running" ]; then
        echo "==> Starting $machine..."
        smolvm machine start --name "$machine"
    fi

    echo "==> Copying setup files into $machine:/setup..."
    smolvm machine exec --name "$machine" -- mkdir -p /setup/opencode
    smolvm machine cp "$SCRIPT_DIR/setup.sh" "$machine:/setup/setup.sh"
    smolvm machine cp "$SKILLS_LIST" "$machine:/setup/skills.txt"
    smolvm machine cp "$TEMPLATE" "$machine:/setup/opencode/opencode.json"
    smolvm machine exec --name "$machine" -- git config --global user.name "$GIT_NAME"
    smolvm machine exec --name "$machine" -- git config --global user.email "$GIT_EMAIL"

    echo "==> Running inner setup in $machine (/workspace)..."
    smolvm machine exec --name "$machine" -- bash /setup/setup.sh /workspace

    [ -f "$CONFIG_DEST" ] || fail "config missing on host mount after VM setup: $CONFIG_DEST"
    echo "Done: scaffolded $TARGET inside machine $machine (stopped on exit)"
    echo "  start:  smolvm machine start --name $machine"
    echo "  shell:  smolvm machine shell --name $machine"
    echo "  agent:  smolvm machine exec --name $machine -it -- opencode   # run 'opencode auth login' inside the guest first"
    echo "  note:   export GH_TOKEN (or re-run setup.sh --vm) before manual starts so the gh credential binding resolves"
}

if [ "$MODE" = vm ]; then
    run_vm_setup
    exit 0
fi

# Preflight: fail before mutating anything if prerequisites are missing.
for cmd in git curl node npx; do
    command -v "$cmd" >/dev/null 2>&1 || fail "'$cmd' is required but not on PATH (install it first; setup.sh does not install prerequisites)"
done
[ -f "$TEMPLATE" ] || fail "config template missing: $TEMPLATE"
[ -f "$SKILLS_LIST" ] || fail "skills list missing: $SKILLS_LIST"

mapfile -t SKILLS < <(grep -v '^[[:space:]]*$' "$SKILLS_LIST" | grep -v '^[[:space:]]*#')
[ "${#SKILLS[@]}" -gt 0 ] || fail "no skills listed in $SKILLS_LIST"

# 1. OpenCode: the bare /install URL is the v1 installer (refuses 2.x); v2 lives under /v2/.
echo "==> Installing latest OpenCode v2..."
curl -fsSL https://opencode.ai/v2/install | bash
# The installer updates shell rc files, not this process's PATH.
[ -x "$HOME/.opencode/bin/opencode" ] || fail "installer did not create $HOME/.opencode/bin/opencode"
export PATH="$HOME/.opencode/bin:$PATH"
hash -r
version_raw="$(opencode --version 2>/dev/null || true)"
version="${version_raw##* }"
version="${version#v}"
[ "${version%%.*}" = "2" ] || fail "expected OpenCode v2, got '${version_raw}'"
echo "    opencode $version"

# 2. Config: copy only if absent, never overwrite an existing target config.
echo "==> Configuring $CONFIG_DEST..."
mkdir -p "$TARGET/.opencode"
if [ -e "$CONFIG_DEST" ] || [ -L "$CONFIG_DEST" ]; then
    echo "    already exists, skipping"
else
    cp "$TEMPLATE" "$CONFIG_DEST"
    echo "    copied from $TEMPLATE"
fi

# 3. Skills: latest upstream every run; re-running updates the target's installed skills.
echo "==> Installing ${#SKILLS[@]} skills into $TARGET..."
(cd "$TARGET" && npx -y skills@latest add mattpocock/skills --agent opencode --skill "${SKILLS[@]}" -y)

# Verify end state.
[ -f "$CONFIG_DEST" ] || fail "config missing after setup: $CONFIG_DEST"
for skill in "${SKILLS[@]}"; do
    [ -f "$TARGET/.agents/skills/$skill/SKILL.md" ] || fail "skill not installed: $skill"
done

echo "Done: scaffolded $TARGET"
echo "  opencode: $version"
echo "  config:   $CONFIG_DEST"
echo "  skills:   ${#SKILLS[@]} installed under $TARGET/.agents/skills/"
