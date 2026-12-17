#!/usr/bin/env bash
set -euo pipefail

# Per-project OpenCode scaffold. See README.md for behaviour.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="$SCRIPT_DIR/opencode/opencode.json"
GLOBAL_AGENTS_TEMPLATE="$SCRIPT_DIR/opencode/AGENTS.md"
GLOBAL_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
GLOBAL_AGENTS="$GLOBAL_CONFIG_DIR/AGENTS.md"
SKILLS_LIST="$SCRIPT_DIR/skills.txt"
VM_TEMPLATE="$SCRIPT_DIR/vm/Smolfile"
CUDA_PROBE="$SCRIPT_DIR/vm/cuda_probe.py"
USAGE="usage: setup.sh [--vm [--cuda]] [target-dir]"

fail() {
    echo "error: $*" >&2
    exit 1
}

copy_if_absent() {
    # $1 = source, $2 = destination (a symlink counts as present)
    if [ -e "$2" ] || [ -L "$2" ]; then
        echo "    already exists, skipping: $2"
    else
        mkdir -p "$(dirname "$2")"
        cp "$1" "$2"
        echo "    copied: $2"
    fi
}

cleanup_vm() {
    local rc=$?
    smolvm machine stop --name "$machine" >/dev/null 2>&1 || true
    if [ "$rc" -ne 0 ]; then
        echo "Machine $machine was stopped. Inspect with 'smolvm machine logs --name $machine'," >&2
        echo "then restart it with 'smolvm machine start --name $machine' and re-enter with" >&2
        echo "'smolvm machine shell --name $machine'." >&2
    fi
}

MODE=host
CUDA=0
TARGET_INPUT=""
for arg in "$@"; do
    case "$arg" in
        --vm)
            [ "$MODE" = host ] || fail "$USAGE"
            MODE=vm
            ;;
        --cuda)
            [ "$CUDA" = 0 ] || fail "$USAGE"
            CUDA=1
            ;;
        --help | -h)
            echo "$USAGE"
            exit 0
            ;;
        -*)
            fail "$USAGE"
            ;;
        *)
            [ -z "$TARGET_INPUT" ] || fail "$USAGE"
            TARGET_INPUT="$arg"
            ;;
    esac
done
[ "$CUDA" = 0 ] || [ "$MODE" = vm ] || fail "$USAGE"
TARGET_INPUT="${TARGET_INPUT:-$PWD}"

[ -d "$TARGET_INPUT" ] || fail "target directory does not exist: $TARGET_INPUT"
TARGET="$(cd "$TARGET_INPUT" && pwd -P)"
CONFIG_DEST="$TARGET/.opencode/opencode.json"
[ -f "$TEMPLATE" ] || fail "config template missing: $TEMPLATE"
[ -f "$GLOBAL_AGENTS_TEMPLATE" ] || fail "global AGENTS.md template missing: $GLOBAL_AGENTS_TEMPLATE"
[ -f "$SKILLS_LIST" ] || fail "skills list missing: $SKILLS_LIST"

run_vm_setup() {
    echo "==> Setting up $TARGET in a smolvm microVM..."

    # Preflight before mutating anything (including the smolvm install below).
    for cmd in curl git python3; do
        command -v "$cmd" >/dev/null 2>&1 || fail "'$cmd' is required for --vm mode but not on PATH"
    done
    [ -n "${SSH_AUTH_SOCK:-}" ] || fail "SSH_AUTH_SOCK is not set (the Smolfile forwards your SSH agent): run 'eval \$(ssh-agent)' and 'ssh-add' in this shell first"
    ssh-add -l >/dev/null 2>&1 || fail "no SSH identities are loaded in the agent at SSH_AUTH_SOCK (run 'ssh-add' in this shell first)"
    if [ -e /dev/kvm ] && [ ! -w /dev/kvm ]; then
        fail "/dev/kvm is not writable (smolvm needs KVM on Linux): run 'sudo usermod -aG kvm \$USER' and log back in"
    fi
    GH_TOKEN_VALUE="${GH_TOKEN:-}"
    if [ -z "$GH_TOKEN_VALUE" ]; then
        command -v gh >/dev/null 2>&1 || fail "gh is required for --vm mode (or export GH_TOKEN): it provides the guest gh credential"
        GH_TOKEN_VALUE="$(gh auth token 2>/dev/null || true)"
    fi
    [ -n "$GH_TOKEN_VALUE" ] || fail "could not obtain a GitHub token (export GH_TOKEN or run 'gh auth login')"
    GIT_NAME="$(git config --global user.name 2>/dev/null || true)"
    GIT_EMAIL="$(git config --global user.email 2>/dev/null || true)"
    if [ -z "$GIT_NAME" ] || [ -z "$GIT_EMAIL" ]; then
        GIT_NAME="${GIT_NAME:-$(git -C "$TARGET" config user.name 2>/dev/null || true)}"
        GIT_EMAIL="${GIT_EMAIL:-$(git -C "$TARGET" config user.email 2>/dev/null || true)}"
    fi
    [ -n "$GIT_NAME" ] && [ -n "$GIT_EMAIL" ] || fail "git identity is unset on the host (set git config --global user.name/user.email first)"
    [ -f "$VM_TEMPLATE" ] || fail "Smolfile template missing: $VM_TEMPLATE"
    if [ "$CUDA" = 1 ]; then
        # Strict CUDA host preflight (upstream criteria), before the smolvm
        # install below mutates anything. Without host libcuda, smolvm
        # silently serves a CPU emulation device, so never proceed blind.
        # /dev/nvidia* is deliberately not checked: absent under WSL2 and
        # inside --cuda guests by design.
        [ "$(uname -s)" = Linux ] || fail "--cuda requires a Linux host (this setup's VM mode is Linux-oriented; macOS has no CUDA driver for smolvm to reach)"
        [ -r /dev/kvm ] && [ -w /dev/kvm ] || fail "--cuda requires Linux with an accessible /dev/kvm (enable nested virtualization if absent; if present but not writable: 'sudo usermod -aG kvm \$USER' and log back in)"
        command -v nvidia-smi >/dev/null 2>&1 || fail "--cuda requires an NVIDIA GPU with a working driver, but nvidia-smi is not on PATH (install the NVIDIA driver first)"
        nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | grep -q . || fail "nvidia-smi reported no NVIDIA device on this host (check 'nvidia-smi -L' and that the NVIDIA driver is loaded for this OS/session); --cuda has no GPU to reach"
        local ldconfig_path=""
        ldconfig_path="$(command -v ldconfig 2>/dev/null || true)"
        for candidate in /sbin/ldconfig /usr/sbin/ldconfig; do [ -n "$ldconfig_path" ] || { [ -x "$candidate" ] && ldconfig_path="$candidate"; }; done
        [ -n "$ldconfig_path" ] && "$ldconfig_path" -p 2>/dev/null | grep -q 'libcuda\.so\.1' || fail "libcuda.so.1 is not in this host's loader cache (ldconfig -p); --cuda loads the host NVIDIA driver library and without it reaches a CPU emulation device: install/fix the NVIDIA driver first"
        [ -f "$CUDA_PROBE" ] || fail "CUDA probe missing: $CUDA_PROBE"
    fi
    if ! command -v smolvm >/dev/null 2>&1; then
        if [ ! -x "$HOME/.local/bin/smolvm" ] && [ ! -x "$HOME/.smolvm/smolvm" ]; then
            echo "==> Installing smolvm..."
            curl -fsSL https://smolmachines.com/install.sh | bash
        fi
        export PATH="$HOME/.local/bin:$HOME/.smolvm:$PATH"
        hash -r
    fi
    command -v smolvm >/dev/null 2>&1 || fail "smolvm is still not on PATH after install (looked in ~/.local/bin and ~/.smolvm)"
    # Exported only now so the smolvm installer subprocess above never inherits it.
    export GH_TOKEN="$GH_TOKEN_VALUE"

    local slug
    slug="$(basename "$TARGET" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    [ -n "$slug" ] || slug="project"
    machine="setup-$slug"

    # Decide create vs reuse from the existing machine's target label, before
    # writing anything into the target (a collision must leave no trace).
    local -a lookup
    mapfile -t lookup < <(smolvm machine ls --json | MACHINE="$machine" python3 -c '
import json, os, sys
name = os.environ["MACHINE"]
for m in json.load(sys.stdin):
    if m.get("name") == name:
        print(m.get("labels", {}).get("opencode-setup-target", ""))
        print(m.get("labels", {}).get("opencode-setup-cuda", ""))
        print(m.get("state", ""))
        print(1 if m.get("credentials") else 0)
        break
else:
    print("__absent__")
')
    [ "${#lookup[@]}" -ge 1 ] || fail "could not list smolvm machines to check for an existing '$machine'"
    local existing_label="${lookup[0]}" existing_state="${lookup[2]:-}" has_credentials="${lookup[3]:-0}" existing_cuda="${lookup[1]:-}" action
    if [ "$existing_label" = "__absent__" ]; then
        action="create"
    elif [ "$existing_label" = "$TARGET" ]; then
        action="reuse"
        echo "==> Reusing machine $machine for $TARGET..."
    else
        fail "machine '$machine' already exists for a different target ('$existing_label'); delete it with 'smolvm machine delete --name $machine -f' or free the other project first"
    fi

    # Always stop the machine on exit (success or failure). Set before any
    # mutation below so failures stop even a reused, already-running machine;
    # the collision case above exits before this is set.
    trap cleanup_vm EXIT

    # CUDA mismatch on a reused machine: fail before any mutation (the trap
    # above still stops a running machine, per the guarantee). Absent label
    # predates --cuda support and means false. The flag is the source of
    # truth; a hand-edited Smolfile cuda=true is for manual
    # `machine create -s Smolfile` only, do not mix (see README).
    local cuda_label=false
    [ "$CUDA" = 1 ] && cuda_label=true
    if [ "$action" = reuse ]; then
        [ "$existing_cuda" = true ] || existing_cuda=false
        if [ "$existing_cuda" != "$cuda_label" ]; then
            fail "machine '$machine' was created with opencode-setup-cuda=$existing_cuda but this run requested --cuda=$cuda_label; machine configuration is create-time immutable: delete it with 'smolvm machine delete --name $machine -f' and re-run with the matching flag combination"
        fi
    fi

    # Smolfile in the target, only if absent.
    copy_if_absent "$VM_TEMPLATE" "$TARGET/Smolfile"

    if [ "$action" = "create" ]; then
        echo "==> Creating machine $machine..."
        local -a create_cuda=()
        [ "$CUDA" = 1 ] && create_cuda=(--cuda)
        (cd "$TARGET" && smolvm machine create --name "$machine" -s Smolfile "${create_cuda[@]}" --label "opencode-setup-target=$TARGET" --label "opencode-setup-cuda=$cuda_label" --credential github=GH_TOKEN@api.github.com,github.com)
        existing_state="created"
    fi

    if [ "$action" = "reuse" ] && [ "$has_credentials" != "1" ]; then
        # Labelled machine predates credential bindings: add the gh binding.
        smolvm machine credentials add --name "$machine" --credential github=GH_TOKEN@api.github.com,github.com
    fi
    if [ "$existing_state" != "running" ]; then
        echo "==> Starting $machine..."
        smolvm machine start --name "$machine"
    fi
    if [ "$action" = "reuse" ] && [ "$has_credentials" = "1" ]; then
        # A machine left running by an earlier start still resolves bindings
        # from that process's environment; refresh from this shell's GH_TOKEN.
        smolvm machine credentials refresh --name "$machine"
    fi

    echo "==> Copying setup files into $machine:/setup..."
    smolvm machine exec --name "$machine" -- mkdir -p /setup/opencode
    smolvm machine cp "$SCRIPT_DIR/setup.sh" "$machine:/setup/setup.sh"
    smolvm machine cp "$SKILLS_LIST" "$machine:/setup/skills.txt"
    smolvm machine cp "$TEMPLATE" "$machine:/setup/opencode/opencode.json"
    smolvm machine cp "$GLOBAL_AGENTS_TEMPLATE" "$machine:/setup/opencode/AGENTS.md"
    if [ "$CUDA" = 1 ]; then
        smolvm machine cp "$CUDA_PROBE" "$machine:/setup/cuda_probe.py"
    fi
    smolvm machine exec --name "$machine" -- git config --global user.name "$GIT_NAME"
    smolvm machine exec --name "$machine" -- git config --global user.email "$GIT_EMAIL"

    echo "==> Running inner setup in $machine (/workspace)..."
    smolvm machine exec --name "$machine" -- bash /setup/setup.sh /workspace
    # The installer puts opencode in ~/.opencode/bin (on PATH only via shell rc);
    # symlink into /usr/local/bin so plain `machine exec -- opencode` works too.
    smolvm machine exec --name "$machine" -- ln -sf /root/.opencode/bin/opencode /usr/local/bin/opencode

    if [ "$CUDA" = 1 ]; then
        # Guest image ships no python3; apt lists are already updated by the
        # Smolfile init. Probe failure exits non-zero and fails setup (the
        # trap stops the machine; it is not deleted).
        echo "==> Verifying CUDA in $machine..."
        smolvm machine exec --name "$machine" -- apt-get install -yqq python3 >/dev/null
        smolvm machine exec --name "$machine" -- python3 /setup/cuda_probe.py
    fi

    [ -f "$CONFIG_DEST" ] || fail "config missing on host mount after VM setup: $CONFIG_DEST"
    echo "Done: scaffolded $TARGET inside machine $machine (stopped on exit)"
    [ "$CUDA" = 0 ] || echo "  cuda: probe passed in guest (CUDA remoting; no nvidia-smi or /dev/nvidia* inside the guest by design)"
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
copy_if_absent "$TEMPLATE" "$CONFIG_DEST"
echo "==> Configuring global $GLOBAL_AGENTS..."
copy_if_absent "$GLOBAL_AGENTS_TEMPLATE" "$GLOBAL_AGENTS"

# 3. Skills: latest upstream every run; re-running updates the target's installed skills.
echo "==> Installing ${#SKILLS[@]} skills into $TARGET..."
(cd "$TARGET" && npx -y skills@latest add mattpocock/skills --agent opencode --skill "${SKILLS[@]}" -y)

# Verify end state.
[ -f "$CONFIG_DEST" ] || fail "config missing after setup: $CONFIG_DEST"
[ -f "$GLOBAL_AGENTS" ] || fail "global AGENTS.md missing after setup: $GLOBAL_AGENTS"
for skill in "${SKILLS[@]}"; do
    [ -f "$TARGET/.agents/skills/$skill/SKILL.md" ] || fail "skill not installed: $skill"
done

echo "Done: scaffolded $TARGET"
echo "  opencode: $version"
echo "  config:   $CONFIG_DEST"
echo "  agents:   $GLOBAL_AGENTS"
echo "  skills:   ${#SKILLS[@]} installed under $TARGET/.agents/skills/"
