"""Проверки матрицы сборок и допустимых переходов без Docker."""
import unittest
from unittest.mock import patch

import versions as v


class VersionsTest(unittest.TestCase):
    def test_manifests(self):
        v.sync()

    def test_label(self):
        self.assertEqual(v.display("0.8.0-alpha.1", "681", "123456789abc"),
                         "0.8.0.0681 · Alpha 1 · 12345678")
        self.assertEqual(v.display("1.0.0", 10000, "12345678"), "1.0.0.10000 · 12345678")

    def test_upgrade(self):
        with patch.object(v, "VERSION", "0.8.0-beta.2"), patch.dict(v.SPEC, upgrade_from="0.1.0"):
            for value in ("0.1.0", "0.8.0-alpha.10", "0.8.0-beta.2"):
                self.assertTrue(v.allow_upgrade(value))
            for value in ("0.0.9", "0.8.0-beta.10", "0.8.0-rc.1", "0.8.0", "0.10.0"):
                self.assertFalse(v.allow_upgrade(value))
            for value in ("0.8.0.0681", "0.8.0-alpha.01", "v0.8.0", "0.8.0-dev"):
                with self.assertRaises(ValueError):
                    v.allow_upgrade(value)

    def test_mismatch(self):
        web = dict(version=v.VERSION, build_number="681", core_version=v.LIB["version"])
        node = dict(node_version=v.NODE["version"], core_version=v.LIB["version"],
                    node_build=str(v.NODE["build"]), node_commit=v.NODE["revision"][:12])
        ready = dict(version=v.VERSION, build_number="681", health=dict(files=node))
        self.assertTrue(v.compatible(ready, web, "681"))
        for part in (web, node, ready):
            for key in part.keys() - {"health"}:
                with patch.dict(part, {key: "wrong"}):
                    self.assertFalse(v.compatible(ready, web, "681"))

    def test_no_fake_number(self):
        with patch.object(v, "git", return_value="true"), self.assertRaises(ValueError):
            v.number()


if __name__ == "__main__":
    unittest.main()
