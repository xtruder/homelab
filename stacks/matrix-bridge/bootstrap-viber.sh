#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
umask 077

image=ghcr.io/xtruder/mautrix-viber:v0.1.4
allowlist=${1:-.state/viber-allowed-contacts.yaml}
if [[ ! -s .state/compose.env || ! -s .state/synapse/homeserver.yaml || ! -s "$allowlist" ]]; then
    echo "Existing Matrix setup and a protected, nonempty YAML contact allowlist are required." >&2
    exit 1
fi
# This is the existing private, generated Matrix environment, not homelab/.env.
source .state/compose.env
if [[ $MATRIX_UID != "$(id -u)" || $MATRIX_GID != "$(id -g)" ]]; then
    echo "Run as the original Matrix deployment user." >&2
    exit 1
fi
export MATRIX_LOCALPART
mkdir -p .state/viber/device .state/viber/diagnostics
chmod 700 .state/viber .state/viber/device .state/viber/diagnostics

if [[ ! -s .state/viber/config.yaml || ! -s .state/viber/registration.yaml ]]; then
    if [[ -e .state/viber/config.yaml || -e .state/viber/registration.yaml ||
          -n $(find .state/viber/device -mindepth 1 -maxdepth 1 -print -quit) ]]; then
        echo "Partial Viber configuration or retained device state: inspect without regenerating." >&2
        exit 1
    fi
    # Informational operations are network-isolated; bootstrap never enrolls Viber.
    podman run --rm --network none "$image" --generate-example-config -c - > .state/viber/example.yaml
    python3 - "$allowlist" <<'PY'
import os
from pathlib import Path
import sys

import yaml
from viber_double_puppet import with_owner_double_puppet

contacts = yaml.safe_load(Path(sys.argv[1]).read_text())
if not isinstance(contacts, list) or not contacts or not all(isinstance(c, str) and c.strip() for c in contacts):
    raise SystemExit("Require a nonempty list of exact saved contact names.")
path = Path(".state/viber")
config = yaml.safe_load((path / "example.yaml").read_text())
config["network"]["allowed_contacts"] = contacts
config["network"]["displayname_template"] = "{{.Name}} (VA)"
config["homeserver"].update(address="http://synapse:8008", domain="matrix.x-truder.net")
config["appservice"].update(address="http://viber:29321", hostname="0.0.0.0", port=29321, public_address="")
config["bridge"]["permissions"] = {f'@{os.environ["MATRIX_LOCALPART"]}:matrix.x-truder.net': "admin"}
config["database"].update(type="sqlite3-fk-wal-fullsync", uri="file:/data/bridge.db?_txlock=immediate")
config["encryption"].update(allow=True, default=True, require=True)
config["matrix"]["federate_rooms"] = False
config["double_puppet"].update(servers={}, secrets={})
try:
    config = with_owner_double_puppet(
        config,
        yaml.safe_load(Path(".state/registrations/doublepuppet.yaml").read_text()),
        yaml.safe_load(Path(".state/synapse/homeserver.yaml").read_text()),
    )
except (ValueError, KeyError, TypeError, AttributeError, OSError, yaml.YAMLError):
    raise SystemExit("Owner double-puppet validation failed; private configuration was not printed.") from None
config["provisioning"]["shared_secret"] = "disable"
config["logging"].update(min_level="info", writers=[{"type": "stdout", "format": "json"}])
(path / "config.yaml").write_text(yaml.safe_dump(config, sort_keys=False))
PY
    podman run --rm --network none --userns keep-id --user "$MATRIX_UID:$MATRIX_GID" \
        --volume "$PWD/.state/viber:/config:Z" "$image" \
        -c /config/config.yaml -g -r /config/registration.yaml
    chmod 600 .state/viber/config.yaml .state/viber/registration.yaml
fi

install -m 600 .state/viber/registration.yaml .state/registrations/viber.yaml
python3 - <<'PY'
from pathlib import Path

import yaml

path = Path(".state/synapse/homeserver.yaml")
config = yaml.safe_load(path.read_text())
if config.get("server_name") != "matrix.x-truder.net":
    raise SystemExit("Refusing to modify a different homeserver.")
registrations = config.setdefault("app_service_config_files", [])
registration = "/registrations/viber.yaml"
if registration not in registrations:
    registrations.append(registration)
    temp = path.with_suffix(".viber-new")
    temp.write_text(yaml.safe_dump(config, sort_keys=False))
    temp.replace(path)

# An explicit profile prevents ordinary bootstrap/rollouts starting an unconfigured bridge.
path = Path(".state/compose.env")
lines = path.read_text().splitlines()
for index, line in enumerate(lines):
    if line.startswith("COMPOSE_PROFILES="):
        profiles = line.split("=", 1)[1].split(",")
        if "viber" not in profiles:
            lines[index] = "COMPOSE_PROFILES=" + ",".join(profiles + ["viber"])
        break
else:
    lines.append("COMPOSE_PROFILES=viber")
temp = path.with_suffix(".viber-new")
temp.write_text("\n".join(lines) + "\n")
temp.replace(path)
PY
echo "Viber prepared, not started. Restart Synapse to load its registration, then reload matrix-bridge.service."
