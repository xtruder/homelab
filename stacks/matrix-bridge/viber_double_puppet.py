#!/usr/bin/env python3
"""Use the existing, exact-owner Synapse registration for Viber owner events."""

import os
from pathlib import Path
import re
import sys
import time

import yaml


def with_owner_double_puppet(config, registration, homeserver):
    domain = config["homeserver"]["domain"]
    permissions = config["bridge"]["permissions"]
    if not isinstance(domain, str) or homeserver.get("server_name") != domain:
        raise ValueError("Viber and Synapse must use the same Matrix domain")
    if not isinstance(permissions, dict) or len(permissions) != 1:
        raise ValueError("Require one exact Matrix owner")
    owner, permission = next(iter(permissions.items()))
    if (
        not isinstance(owner, str)
        or not owner.startswith("@")
        or not owner.endswith(":" + domain)
        or permission != "admin"
    ):
        raise ValueError("Require one exact Matrix admin owner")
    expected_namespaces = {
        "users": [{"exclusive": False, "regex": "^" + re.escape(owner) + "$"}]
    }
    if (
        registration.get("id") != "doublepuppet"
        or registration.get("sender_localpart") != "doublepuppet"
        or registration.get("url") is not None
        or registration.get("namespaces") != expected_namespaces
        or "/registrations/doublepuppet.yaml"
        not in homeserver.get("app_service_config_files", [])
    ):
        raise ValueError(
            "Require the installed, exact-owner double-puppet registration"
        )
    token = registration.get("as_token")
    if (
        not isinstance(token, str)
        or not token
        or any(c.isspace() for c in token)
        or "\0" in token
    ):
        raise ValueError("Invalid double-puppet token")
    dp = config.get("double_puppet", {})
    expected_secrets = {domain: "as_token:" + token}
    if dp.get("servers") or dp.get("secrets", {}) not in ({}, expected_secrets):
        raise ValueError(
            "Refusing to overwrite a different double-puppet configuration"
        )
    return {
        **config,
        "double_puppet": {**dp, "servers": {}, "secrets": expected_secrets},
    }


def main():
    if sys.argv[1:] not in ([], ["--check"]):
        raise ValueError("Usage: python3 viber_double_puppet.py [--check]")
    root = Path(__file__).resolve().parent
    config_path = root / ".state/viber/config.yaml"
    registration_path = root / ".state/registrations/doublepuppet.yaml"
    homeserver_path = root / ".state/synapse/homeserver.yaml"
    for path in (config_path, registration_path, homeserver_path):
        if path.is_symlink() or not path.is_file() or path.stat().st_uid != os.getuid():
            raise ValueError(
                "Require deployment-owned, regular private configuration files"
            )
        if path.stat().st_mode & 0o077:
            raise ValueError("Configuration files must not be group/world accessible")
    original = config_path.read_bytes()
    config = yaml.safe_load(original)
    updated = with_owner_double_puppet(
        config,
        yaml.safe_load(registration_path.read_bytes()),
        yaml.safe_load(homeserver_path.read_bytes()),
    )
    if config == updated:
        print("Viber owner double puppeting is configured.")
        return
    if sys.argv[1:] == ["--check"]:
        raise ValueError("Viber owner double puppeting is not configured")
    if not (root.parent.parent / ".working").is_file():
        raise ValueError("Pause homelab auto-deployment with ~/homelab/.working first")
    os.umask(0o077)
    backup = config_path.with_name(
        "config.yaml.before-owner-sync-" + str(time.time_ns())
    )
    temporary = config_path.with_name("config.yaml.owner-sync-new")
    # Back up only configuration, never the device journal or its ratchets.
    with backup.open("xb") as output:
        output.write(original)
    with temporary.open("x") as output:
        output.write(yaml.safe_dump(updated, sort_keys=False))
    temporary.replace(config_path)
    print(
        "Configured Viber owner double puppeting; private config backup retained. Recreate only Viber."
    )


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, AttributeError, OSError, yaml.YAMLError):
        # Parser/IO exceptions may include private YAML or token-bearing values.
        print(
            "Owner double-puppet validation failed; private configuration was not printed.",
            file=sys.stderr,
        )
        sys.exit(1)
