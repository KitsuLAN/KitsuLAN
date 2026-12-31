import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from contextlib import redirect_stdout
import io
import sys

import regression as run


class RegressionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.template = run.plan("HEAD")

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.report = copy.deepcopy(self.template)
        target = self.report["target"]
        node = target["kitsunebi"]
        common = dict(version=target["version"], build_number=target["build"])
        sdk = target["kitsunebi-core"]["version"]
        commit = target["revision"][:12]
        self.web = dict(common, build=commit, core_version=sdk)
        files = dict(node_version=node["version"], node_build=str(node["build"]),
                     node_commit=node["revision"][:12], core_version=sdk)
        self.cores = [dict(common, commit=commit, status="ready", dirty=False, cluster="ok",
                           database="ok", files="ok", voice="ok", health=dict(files=files.copy()))
                      for _ in range(3)]

    def validate(self):
        return run.results(self.report, self.template, self.folder)

    def test_matrix(self):
        self.assertEqual(self.validate(), {"pending": 52})
        self.report["cases"].pop("1.11в")
        with self.assertRaises(ValueError):
            self.validate()

    def test_stand(self):
        target = self.template["target"]
        run.check_stand(target, self.web, self.cores)
        for web, cores in [(dict(self.web, build="old"), self.cores), (self.web, self.cores[:2])]:
            with self.assertRaises(ValueError):
                run.check_stand(target, web, cores)
        self.cores[1].update(commit="old", voice="unavailable")
        self.cores[2]["health"]["files"]["node_commit"] = "old"
        with self.assertRaises(ValueError) as err:
            run.check_stand(target, self.web, self.cores)
        for field in ("core2.commit", "core2.voice", "core3.files.node_commit"):
            self.assertIn(field, str(err.exception))

    def test_fresh_recreated_replicas(self):
        names = [f"kitsulan-fresh-core-{n}" for n in (151, 149, 150)]
        replies = ["\n".join(names), json.dumps(self.web), *map(json.dumps, self.cores)]
        with patch.object(run.subprocess, "check_output", side_effect=replies) as docker:
            run.check_stand(self.template["target"], *run.fresh())
            self.assertEqual([call.args[0][2] for call in docker.call_args_list[2:]], sorted(names))
        for invalid in [names[:2], names + names[:1], names[:2] + ["kitsulan-lan-core-1"]]:
            with patch.object(run.subprocess, "check_output", return_value="\n".join(invalid)):
                with self.assertRaises(ValueError):
                    run.fresh()

    def test_evidence(self):
        row = self.report["cases"]["1.1"]
        row.update(status="blocked")
        with self.assertRaises(ValueError):
            self.validate()
        row.update(observed="DNS")
        self.assertEqual(self.validate()["blocked"], 1)
        evidence = self.folder / "result.md"
        evidence.write_text(" ")
        for state in ("passed", "failed", "accepted_difference", "skip"):
            row.update(status=state, evidence=evidence.name)
            with self.assertRaises(ValueError):
                self.validate()
        evidence.write_text("test")
        nested = self.folder / "run"
        nested.mkdir()
        (nested / "link.md").symlink_to(evidence)
        row.update(status="passed", evidence="link.md")
        with self.assertRaises(ValueError):
            run.results(self.report, self.template, nested)

    def test_cli(self):
        report = self.folder / "report.json"
        args = []
        for i, data in enumerate([self.web, *self.cores]):
            path = self.folder / f"{i}.json"
            path.write_text(json.dumps(data))
            args.extend(["--ready" if i else "--web", str(path)])

        def invoke(action):
            with patch.object(sys, "argv", ["regression", action, str(report), *args]), redirect_stdout(io.StringIO()):
                run.main()

        invoke("init")
        with self.assertRaises(FileExistsError):
            invoke("init")
        invoke("stand")
        with self.assertRaisesRegex(ValueError, "не завершён"):
            invoke("check")
        (self.folder / "test.md").write_text("test")
        for row in self.report["cases"].values():
            row.update(status="passed", observed="ok", evidence="test.md")
        report.write_text(json.dumps(self.report))
        invoke("check")
