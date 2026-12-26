#!/usr/bin/env python3
"""Exercise the collector with a synthetic offline Cargo graph."""
import contextlib
import io
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch


class NoticeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def collect(self, license_id="MIT"):
        package = dict(id="fixture", name="fixture", version="1", license=license_id,
                       manifest_path=str(self.root / "Cargo.toml"), repository=None)
        metadata = dict(packages=[package], workspace_members=[])
        output = io.StringIO()
        with patch("subprocess.check_output", side_effect=["fixture v1", json.dumps(metadata)]), \
                contextlib.redirect_stdout(output):
            runpy.run_path(str(Path(__file__).with_name("collect-notices.py")))
        return output.getvalue()

    def test_missing_license_even_with_notice(self):
        (self.root / "NOTICE").write_text("Credits")
        with self.assertRaisesRegex(SystemExit, "missing license text for fixture"):
            self.collect()

    def test_empty_license(self):
        (self.root / "LICENSE").write_text("  ")
        with self.assertRaisesRegex(SystemExit, "Empty license file for fixture"):
            self.collect()

    def test_unreviewed_terms(self):
        (self.root / "LICENSE").write_text("Custom terms")
        with self.assertRaisesRegex(SystemExit, "Review license for fixture"):
            self.collect("LicenseRef-Custom")

    def test_includes_text_and_reference(self):
        (self.root / "LICENSE").write_text("Fixture terms")
        output = self.collect()
        self.assertIn("fixture 1 | MIT | https://crates.io/crates/fixture/1 | 1", output)
        self.assertIn("--- 1 ---\nFixture terms", output)


if __name__ == "__main__":
    unittest.main()
