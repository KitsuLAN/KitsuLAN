"""Проверки А4 без запуска Docker. python3 -B deploy/test_recovery.py"""
import unittest
from unittest.mock import patch

import recovery
import release


def snapshot(identifier, time, host="kitsulan", tag="kitsulan"):
    return {"id": identifier, "time": time, "hostname": host, "tags": [tag]}


class RecoveryTest(unittest.TestCase):
    @patch.object(recovery, "ensure_empty")
    @patch.object(recovery, "run")
    @patch.object(recovery, "docker", side_effect=RuntimeError("stop before creating containers"))
    def test_restore_with_host_ca_is_opt_in(self, docker, run, ensure_empty):
        for enabled in (False, True):
            with self.subTest(enabled=enabled), self.assertRaisesRegex(RuntimeError, "stop before"):
                recovery.restore({"name": "test"}, "sha", "latest", edge_host_ca=enabled)
            extra = ("-f", "deploy/compose.host-ca.yaml") if enabled else ()
            docker.assert_called_with("compose", "-f", "deploy/compose.yaml", "--profile", "backup",
                                      *extra, "create", "--no-build", *sorted(recovery.REQUIRED))

    @patch.object(recovery, "docker")
    def test_swarm_restore_requires_confirmation(self, docker):
        for result in ("", "OK", "SWARM_OK 8\nfailed"):
            docker.return_value = result
            with self.assertRaises(RuntimeError):
                recovery.verify_swarm("core")
        docker.return_value = "SWARM_OK 102"
        recovery.verify_swarm("core")

    def test_select_tagged_latest_by_instant(self):
        newest = snapshot("abc", "2026-12-15T12:00:00.01Z")
        rows = [snapshot("aaa", "2026-12-15T13:00:00+02:00"), newest,
                snapshot("bbb", "2026-12-15T14:00:00Z", host="other"),
                snapshot("ccc", "2026-12-15T15:00:00Z", tag="other")]
        self.assertEqual(recovery.select_snapshot(rows, "latest"), newest)
        self.assertEqual(recovery.select_snapshot(rows, "aa"), rows[0])
        for prefix in ("a", "bbb", "ccc", "missing"):
            with self.assertRaises(RuntimeError):
                recovery.select_snapshot(rows, prefix)

    @patch.object(recovery, "containers", return_value={})
    @patch.object(recovery, "docker", return_value="existing\n")
    def test_orphan_or_external_volume_blocks_restore(self, docker, containers):
        for volume in ({"name": "existing"}, {"name": "new", "external": True}):
            with self.assertRaises(RuntimeError):
                recovery.ensure_empty({"name": "test", "volumes": {"core": volume}})

    @patch.object(recovery, "containers", return_value={"postgres": {}})
    @patch.object(recovery, "run")
    def test_existing_install_not_touched(self, run, containers):
        with self.assertRaises(RuntimeError):
            recovery.restore({"name": "test"}, "sha", "latest")
        run.assert_not_called()

    @patch.object(release, "docker")
    def test_only_ignore_unused_backup_postgres_mount(self, docker):
        def mount(name):
            return {"Type": "volume", "Name": name, "Destination": "/var/lib/postgresql"}

        items = {"postgres": {"Mounts": [mount("db")]}, "backup": {"Mounts": [mount("unused")]}}
        docker.return_value = ('[{"Name":"db","Driver":"local","Options":null,'
                               '"Labels":{"com.docker.compose.volume":"postgres"}}]')
        self.assertEqual(release.volumes(items), {"postgres": "db"})
        docker.assert_called_once_with("volume", "inspect", "db", capture=True)

    def test_explicit_password_external_repository_and_daily_schedule(self):
        settings = dict(RESTIC_REPOSITORY="s3:https://storage.example.org/bucket/alpha",
                        RESTIC_PASSWORD="test", BACKUP_CLIENT_DIR="./web/sha",
                        BACKUP_INTERVAL_HOURS="24", BACKUP_FIRST_DELAY_MINUTES="5")
        config = {"services": {"backup": {"environment": settings}}}
        recovery.validate(config, "sha")
        for key, value in (("RESTIC_PASSWORD", ""), ("RESTIC_REPOSITORY", "/tmp/local"),
                           ("BACKUP_CLIENT_DIR", "./web/other"), ("BACKUP_INTERVAL_HOURS", "25"),
                           ("BACKUP_FIRST_DELAY_MINUTES", "-1")):
            with patch.dict(settings, {key: value}), self.assertRaises(RuntimeError):
                recovery.validate(config, "sha")


if __name__ == "__main__":
    unittest.main()
