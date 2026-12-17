"""Global AGENTS.md install: stubbed host run + VM copy seam."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEMPLATE = (ROOT / "opencode" / "AGENTS.md").read_bytes()


class GlobalAgentsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.home = base / "home"
        self.home.mkdir()
        self.target = base / "target"
        self.target.mkdir()
        stub = base / "bin"
        stub.mkdir()
        (stub / "curl").write_text(
            '#!/bin/sh\nmkdir -p "$HOME/.opencode/bin"\n'
            "printf '%s\\n' '#!/bin/sh' 'echo 2.0.0' > \"$HOME/.opencode/bin/opencode\"\n"
            'chmod +x "$HOME/.opencode/bin/opencode"\n'
        )
        (stub / "npx").write_text(
            '#!/bin/sh\nseen=0\nfor a in "$@"; do\n'
            '  if [ "$seen" = 1 ]; then [ "$a" = "-y" ] && continue;'
            ' mkdir -p ".agents/skills/$a"; : > ".agents/skills/$a/SKILL.md"; continue; fi\n'
            '  [ "$a" = "--skill" ] && seen=1\ndone\n'
        )
        for s in stub.iterdir():
            s.chmod(0o755)
        self.stub = stub

    def run_setup(self, xdg=True):
        env = {**os.environ, "HOME": str(self.home),
               "PATH": f"{self.stub}:{os.environ['PATH']}"}
        if xdg:
            env["XDG_CONFIG_HOME"] = str(self.home / "xdg")
        else:
            env.pop("XDG_CONFIG_HOME", None)
        return subprocess.run(
            ["bash", str(ROOT / "setup.sh"), str(self.target)],
            capture_output=True, text=True, timeout=60, env=env,
        )

    def test_installs_global_agents_under_xdg(self):
        result = self.run_setup(xdg=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        global_agents = self.home / "xdg" / "opencode" / "AGENTS.md"
        self.assertEqual(global_agents.read_bytes(), TEMPLATE)
        self.assertTrue((self.target / ".opencode" / "opencode.json").is_file())

    def test_default_global_path_and_existing_file_preserved(self):
        agents = self.home / ".config" / "opencode" / "AGENTS.md"
        agents.parent.mkdir(parents=True)
        agents.write_text("mine\n")
        result = self.run_setup(xdg=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(agents.read_text(), "mine\n")

    def test_vm_copies_agents_to_guest_setup_dir(self):
        text = (ROOT / "setup.sh").read_text()
        self.assertIn(
            'smolvm machine cp "$GLOBAL_AGENTS_TEMPLATE"'
            ' "$machine:/setup/opencode/AGENTS.md"',
            text,
        )


if __name__ == "__main__":
    unittest.main()
