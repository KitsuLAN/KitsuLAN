"""Остановка контейнера во время миграции без настоящей базы."""
from pathlib import Path
import os
import subprocess
import tempfile
import time
import unittest


START = Path(__file__).resolve().parents[1] / "services/core/rel/overlays/bin/start-container"


class CoreStartTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.start = self.root / "start-container"
        self.start.write_bytes(START.read_bytes())
        self.start.chmod(0o755)
        self.script("server", "touch started")

    def script(self, name, body):
        path = self.root / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def test_migration_controls_start(self):
        for code in (7, 0):
            self.script("migrate", f"exit {code}")
            self.assertEqual(subprocess.call([self.start], timeout=5), code)
            self.assertEqual((self.root / "started").exists(), code == 0)

    def test_stop_during_migration(self):
        self.script("migrate", "touch running; for i in $(seq 1 200); do "
                    "if test -f resume; then touch finished; exit 0; fi; sleep .01; done; exit 1")
        with subprocess.Popen([self.start]) as proc:
            for _ in range(100):
                if (self.root / "running").exists():
                    break
                time.sleep(.01)
            self.assertTrue((self.root / "running").exists())
            proc.terminate()
            (self.root / "resume").touch()
            self.assertEqual(proc.wait(timeout=5), 0)
        self.assertTrue((self.root / "finished").exists())
        self.assertFalse((self.root / "started").exists())

    def test_stop_during_server_boot(self):
        self.script("migrate", "exit 0")
        self.script("curl", "test -f listening")
        self.script("server", "touch starting; sleep .3; "
                    "trap 'touch stopped; exit 0' TERM; touch listening; "
                    "for i in $(seq 1 200); do sleep .01; done; exit 1")
        env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"])
        with subprocess.Popen([self.start], env=env) as proc:
            for _ in range(100):
                if (self.root / "starting").exists():
                    break
                time.sleep(.01)
            self.assertTrue((self.root / "starting").exists())
            proc.terminate()
            self.assertEqual(proc.wait(timeout=5), 0)
        self.assertTrue((self.root / "stopped").exists())
