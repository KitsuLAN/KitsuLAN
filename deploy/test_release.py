"""Проверки границы отката без Docker. Запуск python3 deploy/test_release.py."""
import argparse
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import release


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        paths = patch.multiple(release, PENDING=root / "pending.json", LAST=root / "last.json",
                               STORE=root, ENV=root / ".env")
        paths.start()
        self.addCleanup(paths.stop)
        self.args = argparse.Namespace(status=False, accept_data_loss=False)
        self.state = dict(previous="old", candidate="new", before="a", after="b",
                          old={"core": "first"}, new={"core": "second"},
                          env=str(root / "old.env"))

    def test_update_checks_versions_before_preparing_candidate(self):
        release.ENV.write_text("KITSULAN_CLIENT_DIR=./web/" + "a" * 40 + "\n")
        with patch.object(release, "run", return_value="b" * 40), \
                patch.object(release.versions, "sync", side_effect=ValueError("incompatible")) as sync, \
                patch.object(release, "docker") as docker:
            with self.assertRaisesRegex(ValueError, "incompatible"):
                release.update(self.args)
        sync.assert_called_once_with()
        docker.assert_not_called()
        self.assertFalse(release.PENDING.exists())

    def test_edge_preserves_only_existing_read_only_host_ca(self):
        mounts = [{"Destination": "/srv/client", "Type": "bind"}]
        self.assertEqual(release.edge_overlays({"Mounts": mounts}), ())
        ca = dict(Destination=release.HOST_CA, Source=release.HOST_CA, Type="bind", RW=False)
        self.assertEqual(release.edge_overlays({"Mounts": mounts + [ca]}),
                         ("-f", "deploy/compose.host-ca.yaml"))
        for change in (dict(RW=True), dict(Source="/tmp/other"), dict(Type="volume")):
            with self.subTest(change=change), self.assertRaisesRegex(RuntimeError, "сертификатов"):
                release.edge_overlays({"Mounts": [dict(ca, **change)]})

    def test_warning_interrupted(self):
        release.phase(dict(self.state, notice="1:2:"), "warning")
        with patch.object(release, "restore_notice") as notice:
            release.rollback(self.args)
        notice.assert_called_once_with("first", "1:2:")
        self.assertFalse(release.PENDING.exists())

    def test_interrupted_migration_uses_pending_not_last(self):
        release.LAST.write_text("unchanged")
        release.phase(self.state, "migrating")
        with patch.object(release, "restore") as restore:
            release.rollback(self.args)
        restore.assert_called_once_with(self.state)
        self.assertEqual(release.LAST.read_text(), "unchanged")

    def test_opening_and_open_require_consent(self):
        release.phase(self.state, "opening")
        with patch.object(release, "restore") as restore:
            for path in (release.PENDING, release.LAST):
                if path == release.LAST:
                    release.PENDING.replace(path)
                with self.assertRaisesRegex(RuntimeError, "--accept-data-loss"):
                    release.rollback(self.args)
                self.assertEqual(json.loads(path.read_text()), self.state)
            restore.assert_not_called()

    def test_changed_env_blocks_even_explicit_rollback(self):
        release.phase(self.state, "opening")
        release.PENDING.replace(release.LAST)
        release.ENV.write_text("changed")
        (release.STORE / "new.env").write_text("expected")
        self.args.accept_data_loss = True
        with patch.object(release, "project", return_value="new"), \
             patch.object(release, "containers", return_value={"core": {"Id": "second"}}), \
             patch.object(release, "restore") as restore:
            with self.assertRaisesRegex(RuntimeError, "изменилась"):
                release.rollback(self.args)
            restore.assert_not_called()

    def test_no_shared_or_missing_volume(self):
        old = {"postgres": "db", "edge": "tls"}
        for new in ({"postgres": "db", "edge": "tls2"}, {"postgres": "other"}):
            with patch.object(release, "volumes", side_effect=[old, new]):
                with self.assertRaises(RuntimeError):
                    release.volume_pairs({}, {})


if __name__ == "__main__":
    unittest.main()
