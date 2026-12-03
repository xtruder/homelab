#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
compose=(podman compose --env-file .state/compose.env)

# The deployment timer must not restart an experimental native session that
# stopped on a device conflict. Even a running session could stop during reload,
# so Viber rollouts and restarts are always explicit operator actions.
"${compose[@]}" up -d postgres synapse whatsapp messenger instagram
