"""Проверки doctor без сети и Docker. python3 -B deploy/test_doctor.py"""
from contextlib import redirect_stdout, redirect_stderr
from datetime import datetime, timedelta, timezone
from io import StringIO
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import doctor


def ago(hours):
    return (datetime.now(timezone.utc) - timedelta(hours=hours)).isoformat()


class DoctorTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        env = Path(tmp.name) / ".env"
        env.write_text("RESTIC_PASSWORD=DO_NOT_SHARE")
        env.chmod(0o600)
        self.ready = dict(version=doctor.versions.VERSION, build_number="681", status="ready", database="ok", files="ok", voice="ok", commit="a" * 12,
                          health=dict(clock=dict(status="off"),
                                      disk=dict(status="ok", path="/private/DO_NOT_SHARE", checked_at=ago(0)),
                                      backup=dict(status="off"), files=dict(status="unknown")))
        self.stopped = set()
        self.secret = "DO_NOT_SHARE"
        self.disk = SimpleNamespace(total=100 * doctor.GIB, free=20 * doctor.GIB)
        for mock in (patch.object(doctor, "ENV", env), patch.object(doctor, "PENDING", env.with_name("pending")),
                     patch.object(doctor.shutil, "disk_usage", return_value=self.disk),
                     patch.dict(doctor.os.environ, {}, clear=True), patch.object(doctor, "command", self.run_command)):
            mock.start()
            self.addCleanup(mock.stop)

    def run_command(self, *args, **kwargs):
        if args[0] == "git":
            return "681" if "rev-list" in args else "a" * 40
        if "info" in args:
            return self.secret
        if "config" in args:
            services = dict.fromkeys(doctor.REQUIRED, {})
            services["core"] = dict(environment=dict(DATABASE_URL=self.secret))
            services["edge"] = dict(environment=dict(KITSULAN_HOST=self.secret))
            services["backup"] = dict(environment=dict(BACKUP_CLIENT_DIR="./web/" + "a" * 40))
            return json.dumps(dict(services=services))
        if "ps" in args:
            return "\n".join(f"{name} running" for name in doctor.REQUIRED - self.stopped)
        if "exec" in args:
            if "edge" in args:
                return "valid"
            if args[-1] == "/kitsulan-build.json":
                return json.dumps(dict(build="a" * 12, version=doctor.versions.VERSION, build_number="681",
                                       core_version=doctor.versions.LIB["version"]))
            if args[-1] == "/assets/app.js":
                return "200"
            if args[-1] == "/":
                return '<script src="/assets/app.js">'
            return json.dumps(self.ready)
        return ""

    def report(self, code):
        rows = doctor.diagnose()
        for as_json in (False, True):
            output = StringIO()
            with redirect_stdout(output):
                self.assertEqual(doctor.render(rows, as_json), code)
            self.assertNotIn(self.secret, output.getvalue())
            if as_json:
                data = json.loads(output.getvalue())
                self.assertEqual(len(data["checks"]), len(doctor.LABELS))
        return rows

    def test_healthy_with_optional_checks(self):
        rows = self.report(0)
        self.assertEqual(rows["client"][0], "ok")
        for key in ("public", "schedule", "backup", "clock", "storage"):
            self.assertEqual(rows[key][0], "skip")

    def test_low_host_disk(self):
        self.disk.free = 9 * doctor.GIB
        self.assertEqual(self.report(1)["host_disk"][0], "error")

    def test_503_does_not_hide_healthy_services(self):
        self.stopped.add("livekit")
        self.ready.update(status="not_ready", voice="unavailable")
        rows = self.report(1)
        self.assertEqual(rows["voice"][0], "error")
        self.assertEqual(rows["files"][0], "ok")
        self.assertEqual(rows["database"][0], "ok")

    def test_no_core(self):
        self.stopped.add("core")
        rows = self.report(1)
        self.assertEqual(rows["tls"][0], "ok")
        self.assertNotIn("database", rows)

    def test_redact_failure_details(self):
        self.ready["health"]["backup"] = dict(status="failed", problem=self.secret)
        self.ready["health"]["clock"] = dict(status="unknown", checked_at=ago(0), sources=[self.secret])
        self.ready["commit"] = self.secret
        rows = self.report(1)
        for key in ("clock", "revision", "client", "backup"):
            self.assertEqual(rows[key][0], "error")

    def test_file_build_mismatch(self):
        service = {"build": {"context": "https://example.test/secret#" + "b" * 40}}
        for commit, expected in (("b" * 12, "ok"), ("wrong", "error"), (None, "skip")):
            status, message = doctor.file_revision_status(service, {"node_commit": commit})
            self.assertEqual(status, expected)
            self.assertNotIn("secret", message)

    def test_pinned_release(self):
        node = doctor.versions.NODE
        service = {"build": {"context": "#" + node["revision"]}}
        report = dict(node_version=node["version"], node_commit=node["revision"][:12],
                      node_build=str(node["build"]), core_version=doctor.versions.LIB["version"])
        status, message = doctor.file_revision_status(service, report)
        self.assertEqual(status, "ok")
        self.assertIn(doctor.versions.LIB["revision"][:8], message)
        report["core_version"] = "0.0.0"
        self.assertEqual(doctor.file_revision_status(service, report)[0], "error")

    def test_backup_age(self):
        for hours, expected in ((-1, "error"), (23, "ok"), (48, "error")):
            report = dict(status="ok", interval_hours=24, last_backup_at=ago(hours))
            self.assertEqual(doctor.backup_status(report)[0], expected)

    def test_disk_clock_and_stale_measurements(self):
        for key, status, hours in (("disk", "low", 0), ("disk", "ok", 1), ("clock", "skewed", 0)):
            report = dict(status=status, checked_at=ago(hours), offset_ms=2000)
            self.assertEqual(doctor.health_status(key, report)[0], "error")


class CommandTest(unittest.TestCase):
    def test_no_subprocess_output_on_error(self):
        output = StringIO()
        with redirect_stdout(output), redirect_stderr(output):
            result = doctor.command("sh", "-c", "echo SECRET; echo SECRET >&2; exit 1")
        self.assertIsNone(result)
        self.assertEqual(output.getvalue(), "")


if __name__ == "__main__":
    unittest.main()
