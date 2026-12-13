# opencode_setup

Per-project OpenCode scaffold: install the newest OpenCode v2, copy a
canonical config into a target project, and install Matt Pocock skills there.

## Prerequisites

Linux with `git`, `curl`, and `node`/`npx` already on PATH. `setup.sh`
checks for them and fails before changing anything if they are missing;
installing prerequisites is out of scope.

## Usage

```bash
./setup.sh [target-dir]   # target-dir defaults to the current directory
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
   already exist. Existing target configs are never overwritten.
3. Installs the skills named in `skills.txt` from `mattpocock/skills`
   (latest upstream each run) into `<target>/.agents/skills/` via
   `npx skills`. Re-running updates the installed skills but still never
   overwrites an existing target config.

The script fails fast on any error and verifies the end state (v2 binary,
config present, every listed skill installed).

Out of scope: provider authentication (`opencode auth login`), `git init`
in the target, and the per-repo `/setup-matt-pocock-skills` workflow
(AGENTS.md, `docs/agents/`, GitHub triage labels).

## Customizing

- **Config template:** edit `opencode/opencode.json` in this repo. It is
  copied into each new target that lacks `.opencode/opencode.json`.
- **Skills:** edit `skills.txt` (one skill name per line). The upstream
  "General" group from `mattpocock/skills` is intentionally excluded;
  add names there manually if wanted.

Generated per-target artifacts (`.agents/skills/`, `skills-lock.json`) are
gitignored in this repo; when used on other projects they belong to those
projects.
