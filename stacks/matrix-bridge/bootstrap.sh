#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
umask 077

host=matrix.x-truder.net
localpart=${1:-offlinehq}
if [[ ! $localpart =~ ^[a-z0-9][a-z0-9._=-]*$ || $localpart =~ ^(whatsapp|facebook|instagram|viber)_ || $localpart =~ ^(admin|whatsappbot|facebookbot|instagrambot|viberbot|doublepuppet)$ ]]; then
    echo "Choose a valid Matrix localpart outside the appservice namespaces." >&2
    exit 1
fi
mkdir -p .state/{synapse,registrations,whatsapp,messenger,instagram}
if [[ ! -f .state/compose.env ]]; then
    {
        printf 'MATRIX_UID=%s\nMATRIX_GID=%s\nMATRIX_LOCALPART=%s\n' "$(id -u)" "$(id -g)" "$localpart"
        for name in POSTGRES SYNAPSE WHATSAPP MESSENGER INSTAGRAM; do
            printf '%s_PASSWORD=%s\n' "$name" "$(openssl rand -hex 32)"
        done
    } > .state/compose.env.new
    mv .state/compose.env.new .state/compose.env
fi
# Contains only values generated above; never source the shared homelab .env.
source .state/compose.env
if [[ $MATRIX_LOCALPART != "$localpart" || $MATRIX_UID != "$(id -u)" || $MATRIX_GID != "$(id -g)" ]]; then
    echo "Keep the original deployment user and Matrix localpart." >&2
    exit 1
fi
compose=(podman compose --env-file .state/compose.env)
mxid="@$localpart:$host"

if [[ ! -f .state/registrations/doublepuppet.yaml ]]; then
    MXID="$mxid" python3 - <<'PY' > .state/registrations/doublepuppet.new
import json, os, re, secrets

# JSON is valid YAML. Limit impersonation to the one account configured here.
print(json.dumps({
    "id": "doublepuppet", "url": None,
    "as_token": secrets.token_hex(32), "hs_token": secrets.token_hex(32),
    "sender_localpart": "doublepuppet", "rate_limited": False,
    "namespaces": {"users": [{"exclusive": False, "regex": "^" + re.escape(os.environ["MXID"]) + "$"}]},
}, indent=2))
PY
    mv .state/registrations/doublepuppet.new .state/registrations/doublepuppet.yaml
fi
dp_token="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["as_token"])' < .state/registrations/doublepuppet.yaml)"

for service in whatsapp messenger instagram; do
    if [[ ! -s .state/$service/config.yaml || ! -s .state/$service/registration.yaml ]]; then
        case "$service" in
            whatsapp) binary=mautrix-whatsapp; db=mautrix_whatsapp; password=$WHATSAPP_PASSWORD ;;
            messenger) binary=mautrix-meta; db=mautrix_meta_messenger; password=$MESSENGER_PASSWORD ;;
            instagram) binary=mautrix-meta; db=mautrix_meta_instagram; password=$INSTAGRAM_PASSWORD ;;
        esac
        # Pass secrets by inherited environment, not CLI arguments.
        BRIDGE_NAME="$service" BRIDGE_BINARY="$binary" MATRIX_HOST="$host" MATRIX_USER="$mxid" \
        DB_URI="postgres://$db:$password@postgres/$db?sslmode=disable" DP_SECRET="as_token:$dp_token" \
            "${compose[@]}" run -T --rm --no-deps --entrypoint sh \
            -e BRIDGE_NAME -e BRIDGE_BINARY -e MATRIX_HOST -e MATRIX_USER -e DB_URI -e DP_SECRET "$service" -es <<'SH'
umask 077
if [ -e config.yaml ] || [ -e registration.yaml ]; then
    echo "Partial bridge configuration in /data; restore the missing file from backup." >&2
    exit 1
fi
rm -f config.new registration.new
"$BRIDGE_BINARY" -c config.new -e
yq -i '
    .homeserver.address = "http://synapse:8008" |
    .homeserver.domain = strenv(MATRIX_HOST) |
    .appservice.address = ("http://" + strenv(BRIDGE_NAME) + ":" + strenv(BRIDGE_PORT)) |
    .appservice.hostname = "0.0.0.0" |
    .appservice.port = env(BRIDGE_PORT) |
    .appservice.public_address = "" |
    .bridge.permissions = {(strenv(MATRIX_USER)): "admin"} |
    .database.type = "postgres" |
    .database.uri = strenv(DB_URI) |
    .encryption.allow = true |
    .encryption.default = true |
    .encryption.require = true |
    .matrix.federate_rooms = false |
    .double_puppet.servers = {} |
    .double_puppet.secrets = {(strenv(MATRIX_HOST)): strenv(DP_SECRET)} |
    .provisioning.shared_secret = "disable" |
    .logging.min_level = "info" |
    .logging.writers = [{"type": "stdout", "format": "json"}]
' config.new
case "$BRIDGE_NAME" in
    whatsapp)
        # Saved names are appropriate here because only one account can use the bridge.
        template='{{or .FullName .BusinessName .PushName .Phone .RedactedPhone "Unknown user"}} (WA)'
        ;;
    messenger) template='{{or .DisplayName .Username "Unknown user"}} (FB)' ;;
    instagram) template='{{or .DisplayName .Username "Unknown user"}} (IG)' ;;
esac
DISPLAYNAME_TEMPLATE="$template" yq -i '.network.displayname_template = strenv(DISPLAYNAME_TEMPLATE)' config.new
# mautrix-meta stops retrying after repeated unknown errors such as a DNS
# outage, leaving the bridge stuck disconnected until it is restarted.
case "$BRIDGE_NAME" in
    messenger|instagram) yq -i '.network.unknown_error_auto_reconnect = "5m"' config.new ;;
esac
"$BRIDGE_BINARY" -g -c config.new -r registration.new
mv config.new config.yaml
mv registration.new registration.yaml
SH
    fi
    install -m 600 ".state/$service/registration.yaml" ".state/registrations/$service.yaml"
done

if [[ ! -s .state/synapse/homeserver.yaml ]]; then
    "${compose[@]}" run -T --rm --no-deps synapse generate
fi
if [[ ! -f .state/synapse/.configured ]]; then
    SYNAPSE_PASSWORD="$SYNAPSE_PASSWORD" "${compose[@]}" run -T --rm --no-deps \
        --entrypoint python -e SYNAPSE_PASSWORD synapse - <<'PY'
import os
from pathlib import Path

import yaml

os.umask(0o077)
path = Path("/data/homeserver.yaml")
config = yaml.safe_load(path.read_text())
config.update(
    public_baseurl="https://" + config["server_name"] + "/",
    listeners=[{
        "port": 8008, "type": "http", "tls": False, "x_forwarded": True,
        "resources": [{"names": ["client"], "compress": False}],
    }],
    database={"name": "psycopg2", "args": {
        "host": "postgres", "database": "synapse", "user": "synapse",
        "password": os.environ["SYNAPSE_PASSWORD"], "cp_min": 2, "cp_max": 8,
    }},
    enable_registration=False,
    federation_domain_whitelist=[],
    allow_public_rooms_over_federation=False,
    allow_public_rooms_without_auth=False,
    app_service_config_files=[
        f"/registrations/{name}.yaml"
        for name in ("doublepuppet", "whatsapp", "messenger", "instagram")
    ],
)
temp = path.with_suffix(".new")
temp.write_text(yaml.safe_dump(config, sort_keys=False))
temp.replace(path)
path.with_name(".configured").touch()
PY
fi

printf 'Configured Matrix account: %s\n' "$mxid"
