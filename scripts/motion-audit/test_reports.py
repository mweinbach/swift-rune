"""Exercise report and trace failure handling without launching a build."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_analyze import scene


class ReportChecks(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="motion reports ")
        self.addCleanup(folder.cleanup)
        self.reports = Path(folder.name)

    def check_reports(self, expected):
        command = Path(__file__).with_name("run.sh")
        result = subprocess.run(
            ["sh", str(command), "--reports-only", str(self.reports)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_gate_reports(self):
        self.check_reports(2)
        (self.reports / "one.gate.txt").touch()
        self.check_reports(0)
        (self.reports / "two.gate.txt").write_text("unexpected motion\n")
        self.assertIn("unexpected motion", self.check_reports(1))

    def test_all_traces_are_checked(self):
        still = {"root": (0, 0, 400, 400, 1.0)}
        shutil.move(scene([still.copy() for _ in range(40)]), self.reports / "still scene.jsonl")
        self.check_reports(0)
        positions = [20] * 60 + [26, 35, 44, 55, 34, 20, 80, 95, 160] + [160] * 60
        frames = [{**still, "root/piece": (x, 10, 10, 10, 1)} for x in positions]
        shutil.move(scene(frames), self.reports / "jump.jsonl")
        self.assertIn("jump", self.check_reports(1))


if __name__ == "__main__":
    unittest.main()
