"""Exercise the failure paths of the release checks without registry access."""
import shutil
import tempfile
import unittest
from pathlib import Path

from verify_package import ROOT, documented_examples, extract, validate_results


class GatesTest(unittest.TestCase):
    def test_partial_or_skipped_suite(self):
        for report in ("", "Result: 1 passed", "87 tests, 0 failures, 1 skipped"):
            with self.assertRaises(ValueError):
                validate_results(report)

    def test_missing_contract(self):
        with self.assertRaises(ValueError):
            validate_results("Result: 90 passed")

    def test_safety_groups_are_named(self):
        with self.assertRaisesRegex(ValueError, "cache evidence cannot contradict registration"):
            validate_results("Result: 99 passed")

    def test_tampered_package(self):
        with tempfile.TemporaryDirectory() as folder:
            artifact = Path(folder) / "broken.tar"
            artifact.write_bytes(bytes(10240))
            with self.assertRaises(ValueError):
                extract(artifact, Path(folder) / "consumer")

    def test_unverified_documentation(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            shutil.copytree(ROOT / "examples", root / "examples")
            (root / "README.md").write_text((ROOT / "README.md").read_text().replace("FirstRequest", "StaleRequest"))
            with self.assertRaises(ValueError):
                documented_examples(root)


if __name__ == "__main__":
    unittest.main()
