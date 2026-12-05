import copy
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

import yaml

from viber_double_puppet import with_owner_double_puppet


def configuration_fixture():
    owner = "@owner:matrix.example.test"
    config = {
        "homeserver": {"domain": "matrix.example.test"},
        "bridge": {"permissions": {owner: "admin"}},
        "double_puppet": {"servers": {}, "secrets": {}},
        "network": {"allowed_contacts": ["Synthetic Contact"]},
        "database": {"uri": "file:/data/bridge.db"},
    }
    registration = {
        "id": "doublepuppet",
        "sender_localpart": "doublepuppet",
        "url": None,
        "as_token": "synthetic-token",
        "namespaces": {
            "users": [{"exclusive": False, "regex": "^" + re.escape(owner) + "$"}]
        },
    }
    homeserver = {
        "server_name": "matrix.example.test",
        "app_service_config_files": ["/registrations/doublepuppet.yaml"],
    }
    return config, registration, homeserver


class OwnerDoublePuppetTest(unittest.TestCase):
    def setUp(self):
        self.owner = "@owner:matrix.example.test"
        self.config, self.registration, self.homeserver = configuration_fixture()

    def test_exact_owner_token_only_and_idempotent(self):
        before = copy.deepcopy(self.config)
        result = with_owner_double_puppet(
            self.config, self.registration, self.homeserver
        )
        self.assertEqual(self.config, before)
        self.assertEqual(result["network"], before["network"])
        self.assertEqual(result["database"], before["database"])
        self.assertEqual(
            result["double_puppet"]["secrets"],
            {"matrix.example.test": "as_token:synthetic-token"},
        )
        self.assertEqual(
            result, with_owner_double_puppet(result, self.registration, self.homeserver)
        )

    def test_rejects_broad_or_different_registration(self):
        for namespace in (
            {"users": [{"exclusive": False, "regex": ".*"}]},
            {"users": [{"exclusive": False, "regex": "^@other:matrix.example.test$"}]},
            {"users": [], "rooms": [{"exclusive": False, "regex": ".*"}]},
        ):
            with self.subTest(namespace=namespace), self.assertRaises(ValueError):
                with_owner_double_puppet(
                    self.config,
                    {**self.registration, "namespaces": namespace},
                    self.homeserver,
                )

    def test_rejects_uninstalled_or_different_homeserver(self):
        for homeserver in (
            {**self.homeserver, "app_service_config_files": []},
            {**self.homeserver, "server_name": "other.example.test"},
        ):
            with self.subTest(homeserver=homeserver), self.assertRaises(ValueError):
                with_owner_double_puppet(self.config, self.registration, homeserver)

    def test_rejects_wildcard_owner_and_conflicting_secrets(self):
        for permissions in (
            {"*": "admin"},
            {self.owner: "admin", "@other:matrix.example.test": "admin"},
        ):
            with self.subTest(permissions=permissions), self.assertRaises(ValueError):
                with_owner_double_puppet(
                    {**self.config, "bridge": {"permissions": permissions}},
                    self.registration,
                    self.homeserver,
                )
        with self.assertRaises(ValueError):
            with_owner_double_puppet(
                {
                    **self.config,
                    "double_puppet": {
                        "secrets": {"matrix.example.test": "different-token"}
                    },
                },
                self.registration,
                self.homeserver,
            )


class OwnerDoublePuppetCLITest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "homelab/stacks/matrix-bridge"
        self.root.mkdir(parents=True)
        self.script = self.root / "viber_double_puppet.py"
        self.script.write_bytes(
            Path(__file__).with_name("viber_double_puppet.py").read_bytes()
        )
        self.config, registration, homeserver = configuration_fixture()
        self.config_path = self.root / ".state/viber/config.yaml"
        self.registration_path = self.root / ".state/registrations/doublepuppet.yaml"
        self.homeserver_path = self.root / ".state/synapse/homeserver.yaml"
        for path, data in (
            (self.config_path, self.config),
            (self.registration_path, registration),
            (self.homeserver_path, homeserver),
        ):
            path.parent.mkdir(parents=True, mode=0o700)
            path.write_text(yaml.safe_dump(data))
            path.chmod(0o600)
        self.marker = self.root.parent.parent / ".working"
        self.marker.write_text("synthetic-deployment")
        self.original = self.config_path.read_bytes()

    def run_helper(self, *arguments):
        return subprocess.run(
            [sys.executable, str(self.script), *arguments],
            cwd=self.root,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_check_does_not_write(self):
        result = self.run_helper("--check")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.config_path.read_bytes(), self.original)
        self.assertEqual(list(self.config_path.parent.iterdir()), [self.config_path])
        self.assertNotIn("synthetic-token", result.stdout + result.stderr)

    def test_missing_pause_makes_no_changes(self):
        self.marker.unlink()
        result = self.run_helper()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.config_path.read_bytes(), self.original)
        self.assertEqual(list(self.config_path.parent.iterdir()), [self.config_path])

    def test_unsafe_permissions_and_symlinks_are_rejected(self):
        self.config_path.chmod(0o644)
        self.assertNotEqual(self.run_helper().returncode, 0)
        self.assertEqual(self.config_path.read_bytes(), self.original)
        alternate = self.config_path.with_name("private-config.yaml")
        alternate.write_bytes(self.original)
        alternate.chmod(0o600)
        self.config_path.unlink()
        self.config_path.symlink_to(alternate)
        self.assertNotEqual(self.run_helper().returncode, 0)
        self.assertEqual(alternate.read_bytes(), self.original)

    def test_backup_is_private_and_rerun_is_idempotent(self):
        result = self.run_helper()
        self.assertEqual(result.returncode, 0, result.stderr)
        backups = list(self.config_path.parent.glob("config.yaml.before-owner-sync-*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_bytes(), self.original)
        self.assertEqual(backups[0].stat().st_mode & 0o077, 0)
        self.assertEqual(self.config_path.stat().st_mode & 0o077, 0)
        updated = self.config_path.read_bytes()
        self.assertEqual(
            yaml.safe_load(updated)["double_puppet"]["secrets"],
            {"matrix.example.test": "as_token:synthetic-token"},
        )
        self.marker.unlink()
        self.assertEqual(self.run_helper("--check").returncode, 0)
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertEqual(self.config_path.read_bytes(), updated)
        self.assertEqual(
            list(self.config_path.parent.glob("config.yaml.before-owner-sync-*")),
            backups,
        )
        self.assertNotIn("synthetic-token", result.stdout + result.stderr)

    def test_malformed_private_yaml_does_not_leak_in_cli_or_bootstrap(self):
        self.registration_path.write_text("as_token: [synthetic-secret\n")
        result = self.run_helper()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("synthetic-secret", result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stdout + result.stderr)
        self.assertEqual(self.config_path.read_bytes(), self.original)
        example = {
            **self.config,
            **{
                key: {}
                for key in (
                    "appservice",
                    "encryption",
                    "matrix",
                    "provisioning",
                    "logging",
                )
            },
        }
        self.config_path.with_name("example.yaml").write_text(yaml.safe_dump(example))
        allowlist = self.root / ".state/contacts.yaml"
        allowlist.write_text("- Synthetic Contact\n")
        bootstrap = Path(__file__).with_name("bootstrap-viber.sh").read_text()
        embedded = bootstrap.split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
        result = subprocess.run(
            [sys.executable, "-", str(allowlist)],
            input=embedded,
            cwd=self.root,
            env={**os.environ, "MATRIX_LOCALPART": "owner"},
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("synthetic-secret", result.stdout + result.stderr)
        self.assertNotIn("as_token:", result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
