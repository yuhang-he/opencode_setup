"""Seam tests for --vm --cuda: probe verdict logic and setup.sh CLI parsing.

Probe expectations are independent literals from upstream smolvm docs
(device names, result strings), not recomputed from the implementation.
"""
import importlib.util
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_probe():
    spec = importlib.util.spec_from_file_location(
        "cuda_probe", ROOT / "vm" / "cuda_probe.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ProbeVerdictTest(unittest.TestCase):
    def test_real_gpu_classifies_as_gpu(self):
        probe = load_probe()
        self.assertEqual(probe.classify_device("NVIDIA GeForce RTX 3060"), "gpu")

    def test_cpu_emulation_device_is_named(self):
        probe = load_probe()
        self.assertEqual(
            probe.classify_device("smolvm CPU emulation device"), "cpu_emulation"
        )

    def test_empty_name_is_none(self):
        probe = load_probe()
        self.assertEqual(probe.classify_device(""), "none")

    def test_gpu_with_roundtrip_passes(self):
        probe = load_probe()
        self.assertEqual(probe.verdict("NVIDIA A10", True), "cuda_ok")

    def test_cpu_emulation_never_passes_even_with_roundtrip(self):
        # Upstream trap: the emulation backend returns matching bytes too.
        probe = load_probe()
        self.assertEqual(
            probe.verdict("smolvm CPU emulation device", True),
            "cpu_emulation_not_gpu",
        )

    def test_gpu_without_roundtrip_fails(self):
        probe = load_probe()
        self.assertEqual(probe.verdict("NVIDIA A10", False), "FAILED")


class CliParsingTest(unittest.TestCase):
    def run_setup(self, *args):
        return subprocess.run(
            ["bash", str(ROOT / "setup.sh"), *args],
            capture_output=True,
            text=True,
            timeout=30,
        )

    def test_cuda_without_vm_is_usage_error(self):
        result = self.run_setup("--cuda", "/tmp")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("usage:", result.stderr)

    def test_duplicate_cuda_is_usage_error(self):
        result = self.run_setup("--vm", "--cuda", "--cuda", "/tmp")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("usage:", result.stderr)


if __name__ == "__main__":
    unittest.main()
