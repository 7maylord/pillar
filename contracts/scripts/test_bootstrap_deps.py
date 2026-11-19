"""Check that restoring dependencies never silently accepts or overwrites changed sources."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class BootstrapTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "contracts" / "scripts").mkdir(parents=True)
        shutil.copy(Path(__file__).with_name("bootstrap-deps.sh"), self.root / "contracts" / "scripts")
        self.source = self.root / "lib/example/src/A.sol"
        self.source.parent.mkdir(parents=True)
        self.source.write_bytes(b"original source")
        lock = {"dependencies": [{
            "name": "example", "repository": "example/repository", "revision": "a" * 40,
            "path": "lib/example", "sourceDirectories": ["src"],
            "sourceSha256": hashlib.sha256(b"src/A.sol\0original source\0").hexdigest(),
        }]}
        (self.root / "dependencies.lock.json").write_text(json.dumps(lock))

    def run_bootstrap(self, *args):
        return subprocess.run(["/bin/bash", str(self.root / "contracts/scripts/bootstrap-deps.sh"), *args],
                              capture_output=True, text=True)

    def test_valid_existing_install_is_reusable_without_network(self):
        result = self.run_bootstrap()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Verified", result.stdout)

    def test_changed_source_is_rejected_and_preserved(self):
        self.source.write_bytes(b"local changes")
        result = self.run_bootstrap()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("hash mismatch", result.stderr)
        self.assertEqual(self.source.read_bytes(), b"local changes")

    def test_check_does_not_install_missing_dependencies(self):
        shutil.rmtree(self.source.parents[1])
        result = self.run_bootstrap("--check")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Missing dependencies", result.stderr)
        self.assertFalse(self.source.exists())


if __name__ == "__main__":
    unittest.main()
