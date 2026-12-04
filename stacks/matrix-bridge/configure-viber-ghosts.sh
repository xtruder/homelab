#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
umask 077

# Copy this source from mautrix-viber commit d2837a2cd8a5e80c980c8b9b06f9e7c0c72df925.
# No download, enrollment, journal access or service restart occurs here.
if [[ $# -lt 1 || $# -gt 2 || ( $# -eq 2 && $2 != --directory-search ) ]]; then
    echo "Usage: bash configure-viber-ghosts.sh /path/to/viber_directory.py [--directory-search]" >&2
    exit 1
fi
if [[ ! -e ../../.working ]]; then
    echo "Pause homelab auto-deployment with ~/homelab/.working first." >&2
    exit 1
fi

python3 - "$1" "${2:-}" <<'PY'
import hashlib
import os
from pathlib import Path
import re
import stat
import sys
import tempfile

import yaml

module = Path(sys.argv[1]).read_bytes()
expected = "7f8d7fff8e8b2be2cf4aaafc167abe136f9ef99828f8c52af6d2cf1a3781da2c"
if hashlib.sha256(module).hexdigest() != expected:
    raise SystemExit("Viber Synapse module does not match the reviewed source pin.")
compile(module, "viber_directory.py", "exec")
root = Path(".state")
bridge_path = root / "viber/config.yaml"
hs_path = root / "synapse/homeserver.yaml"
registration_path = root / "viber/registration.yaml"
for path in (bridge_path, hs_path, registration_path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o600:
        raise SystemExit("Existing private configuration must be owner-owned regular 0600 files.")
bridge = yaml.safe_load(bridge_path.read_text())
hs = yaml.safe_load(hs_path.read_text())
registration = yaml.safe_load(registration_path.read_text())
domain = bridge["homeserver"]["domain"]
if hs.get("server_name") != domain or domain != "matrix.x-truder.net":
    raise SystemExit("Refusing to modify a different homeserver.")
if hs.get("federation_domain_whitelist") != []:
    raise SystemExit("The reviewed module requires this private non-federating deployment.")
allowed = bridge["network"].get("allowed_contacts")
if not isinstance(allowed, list) or not allowed or not all(isinstance(n, str) and n.strip() for n in allowed):
    raise SystemExit("Retain a nonempty exact-contact allowlist.")
if registration["hs_token"] != bridge["appservice"]["hs_token"]:
    raise SystemExit("Existing bridge and registration HS tokens do not match.")

# sender_localpart is not necessarily the actual bridge bot's localpart.
bot = "@" + bridge["appservice"]["bot"]["username"] + ":" + domain
template = bridge["appservice"]["username_template"]
if template.count("{{.}}") != 1:
    raise SystemExit("Unsupported ghost template: inspect without guessing a namespace.")
sample = "@" + template.replace("{{.}}", "viber-73656c66-70656572") + ":" + domain
patterns = [
    entry["regex"] for entry in registration["namespaces"]["users"]
    if entry.get("exclusive") and re.fullmatch(entry["regex"], sample)
    and not re.fullmatch(entry["regex"], bot)
]
if len(patterns) != 1:
    raise SystemExit("Cannot uniquely identify the existing Viber ghost namespace.")
name = "viber_directory.ViberDirectory"
modules = hs.setdefault("modules", [])
existing = [entry for entry in modules if entry.get("module") == name]
if len(existing) > 1:
    raise SystemExit("Duplicate Viber Synapse modules: inspect before modifying.")
entry = {"module": name, "config": {
    "bridge_url": bridge["appservice"]["address"],
    "hs_token": registration["hs_token"],
    "ghost_regex": patterns[0],
    "bot": bot,
}}
if existing:
    modules[modules.index(existing[0])] = entry
else:
    modules.append(entry)
bridge["network"]["ghost_invites"] = True
if sys.argv[2] == "--directory-search":
    bridge["network"]["directory_search"] = True


def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
            output.close()
            os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)


for path in (bridge_path, hs_path):
    backup = path.with_name(path.name + ".pre-ghost-invites")
    if not backup.exists():
        with backup.open("xb") as output:
            output.write(path.read_bytes())
module_dir = root / "synapse/modules"
module_dir.mkdir(mode=0o700, exist_ok=True)
atomic_write(module_dir / "viber_directory.py", module)
atomic_write(hs_path, yaml.safe_dump(hs, sort_keys=False).encode())
atomic_write(bridge_path, yaml.safe_dump(bridge, sort_keys=False).encode())
print("Viber ghost invitations configured; allowlist, logins, credentials and journal retained.")
print("No service was restarted and no contact profile was published.")
PY
