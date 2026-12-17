# opencode_setup

Per-project OpenCode scaffold: install the newest OpenCode v2, copy a
canonical config into a target project, and install Matt Pocock skills there.

## Prerequisites

Linux with `git`, `curl`, and `node`/`npx` already on PATH. `setup.sh`
checks for them and fails before changing anything if they are missing;
installing prerequisites is out of scope (the one exception is `smolvm`
in `--vm` mode, installed via its official installer — see VM mode).

## Usage

```bash
./setup.sh [target-dir]        # target-dir defaults to the current directory
./setup.sh --vm [target-dir]   # same steps inside a smolvm microVM (see below)
./setup.sh --vm --cuda [target-dir]  # VM mode plus CUDA remoting (see below)
```

The target directory must already exist. `setup.sh`:

1. Installs the latest OpenCode **v2** via the official v2 installer
   (`https://opencode.ai/v2/install`) on every run, then verifies
   `opencode --version` reports a 2.x release. The installer also adds
   `~/.opencode/bin` to your shell rc PATH — open a new terminal (or
   `exec $SHELL`) to pick it up; an older `opencode` earlier on PATH may
   still win in existing shells.
2. Copies `opencode/opencode.json` (the canonical config template in this
   repo) to `<target>/.opencode/opencode.json` — only if that file does not
   already exist. Existing target configs are never overwritten. Likewise
   copies `opencode/AGENTS.md` to the global config
   (`${XDG_CONFIG_HOME:-~/.config}/opencode/AGENTS.md`) only if absent;
   in `--vm` mode the same file is copied into the guest, where the inner
   setup installs it into the guest's global config.
3. Installs the skills named in `skills.txt` from `mattpocock/skills`
   (latest upstream each run) into `<target>/.agents/skills/` via
   `npx skills`. Re-running updates the installed skills but still never
   overwrites an existing target config.

The script fails fast on any error and verifies the end state (v2 binary,
config present, every listed skill installed).

Out of scope: provider authentication (`opencode auth login`), `git init`
in the target, and the per-repo `/setup-matt-pocock-skills` workflow
(AGENTS.md, `docs/agents/`, GitHub triage labels).

## VM mode (`--vm`)

```bash
./setup.sh --vm [target-dir]
```

Runs the same three steps **inside a persistent smolvm microVM** declared
by `<target>/Smolfile` (generated from `vm/Smolfile` in this repo, only if
absent — never overwritten; note an already-created machine keeps its
create-time configuration, so Smolfile edits need a machine delete to apply).
The target is mounted at `/workspace` in the guest, so the config and skills
land in the target directory on the host, while OpenCode itself installs
inside the VM. The machine always ends stopped (even on failure); the script
prints the `start` / `shell` / `exec … opencode` commands for next time.

Extra host prerequisites for `--vm` (checked before anything is created;
missing pieces fail fast with the remedy):

- `smolvm` — installed via the official installer
  (`https://smolmachines.com/install.sh`) if not found on PATH or in
  `~/.local/bin` / `~/.smolvm` (all other `--vm` prerequisites are checked
  before this install runs).
- On Linux, a writable `/dev/kvm` when present (e.g.
  `sudo usermod -aG kvm $USER`, then log back in).
- `SSH_AUTH_SOCK` set with keys loaded (`eval $(ssh-agent) && ssh-add`) —
  the SSH agent is forwarded into the guest.
- A GitHub token for the guest `gh` credential: from `GH_TOKEN` or
  `gh auth token` on the host (`gh` must be installed for the latter).
- Git identity (`user.name`/`user.email`) — propagated into the guest.
- `python3` — used to read machine labels from `smolvm machine ls --json`.

Machine identity: named `setup-<slugified-basename>` (lowercased,
non-alphanumerics become `-`) and labelled with the canonical target path. Re-running `--vm` on the same target reuses and
updates that machine; a same-named machine belonging to a *different*
project (same folder basename) is a collision and fails with instructions.

Credentials: real values never enter the guest. `gh` gets a smolvm
credential binding (`GH_TOKEN` placeholder swapped only for
`api.github.com`/`github.com` HTTPS requests) — values resolve from the
environment of whatever process runs `machine start`, so export
`GH_TOKEN` (or re-run `setup.sh --vm`) before manual starts. Git uses the
forwarded SSH agent plus the propagated identity. OpenCode provider auth
is **not** passed: run `opencode auth login` inside the guest on first use;
it persists in the machine.

### CUDA mode (`--vm --cuda`)

```bash
./setup.sh --vm --cuda [target-dir]
```

Enables smolvm **CUDA API remoting** for the guest: CUDA Driver/Runtime
calls are forwarded over vsock to a host daemon that owns the real NVIDIA
GPU. This is not GPU passthrough and not the Vulkan `--gpu` path (graphics
via virtio-gpu/Venus, a separate smolvm feature this setup does not offer).
`--cuda` requires `--vm`, may not be repeated, and installs no CUDA toolkit
or ML frameworks — expose-and-verify only; install what your project needs
inside the guest yourself. GPU access is mediated by host processes, so
isolation is process-level, not a hardware boundary, and VMs sharing one
host GPU contend for VRAM.

Stricter host prerequisites, checked before anything is created or even
before `smolvm` itself is installed (missing pieces fail fast with the
remedy): Linux with a readable/writable `/dev/kvm` (on WSL2 this needs
nested virtualization working plus the `kvm` group — see the `/dev/kvm`
bullet above), `nvidia-smi` reporting an NVIDIA device, and `libcuda.so.1`
in the host loader cache (`ldconfig -p`). `/dev/nvidia*` is deliberately
*not* checked: it is legitimately absent under WSL2. Without host
`libcuda`, smolvm would silently serve a fake **CPU emulation device**
(1024 MiB, round trip also "passing", exit code 0) — that is why the
preflight exists and why success is never inferred from exit codes.

Inside the guest there is likewise **no NVIDIA driver, no `nvidia-smi`,
and no `/dev/nvidia*` — by design**. A glibc compatibility shim is injected
at `/opt/smolvm-cuda`. After the inner setup, `setup.sh` apt-installs
`python3` in the guest and runs `vm/cuda_probe.py`, which loads the shim
by absolute path and asserts a real device name (not the CPU emulation
device) *and* a 1 MiB device-memory round trip. Probe failure fails the
run; the machine is stopped (not deleted) for inspection.

Machine state: the `opencode-setup-cuda=true|false` label recorded at
create time is the source of truth (machines created before this feature
have no label and count as `false`). Re-running with the wrong `--cuda`
combination for an existing machine fails before changing anything —
delete the machine (`smolvm machine delete --name <machine> -f`) and
re-run; machine configuration is create-time immutable. A hand-edited
`cuda = true` in a target `Smolfile` works for manual
`smolvm machine create -s Smolfile` runs only — do not mix it with
`setup.sh --vm` runs, which label machines from the flag. Machines created
with `--cuda` keep CUDA across later manual `machine start`s.

## Customizing

- **Config template:** edit `opencode/opencode.json` in this repo. It is
  copied into each new target that lacks `.opencode/opencode.json`.
- **Global AGENTS template:** edit `opencode/AGENTS.md` in this repo. It is
  copied to the global config dir only if that file does not already exist
  (existing global files are never overwritten).
- **Skills:** edit `skills.txt` (one skill name per line). The upstream
  "General" group from `mattpocock/skills` is intentionally excluded;
  add names there manually if wanted.
- **VM template:** edit `vm/Smolfile` in this repo (guest image, network,
  mounts, provisioning). Copied into each new target that lacks a
  `Smolfile`.

Generated per-target artifacts (`.agents/skills/`, `skills-lock.json`) are
gitignored in this repo; when used on other projects they belong to those
projects.
