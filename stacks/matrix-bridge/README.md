# Matrix bridges on Jarvis

Synapse, PostgreSQL 16, and the mautrix WhatsApp, Messenger and Instagram
bridges. The homeserver URL is `https://matrix.x-truder.net`; the same hostname
is the permanent Matrix ID domain. Traefik's `websecure` entrypoint supplies
HTTPS with Cloudflare DNS-01. The DNS-only A record points to Jarvis's Tailscale
IPv4; no new WAN port forwarding is needed.

## Deploy

On Jarvis as `core`, with the existing Traefik `proxy` network and user
`podman.socket` in place:

```sh
cd ~/homelab/stacks/matrix-bridge
bash bootstrap.sh offlinehq
install -Dm644 matrix-bridge.service ~/.config/systemd/user/matrix-bridge.service
systemctl --user daemon-reload
systemctl --user enable --now matrix-bridge.service
podman compose --env-file .state/compose.env ps
```

Bootstrap generates the signing key, database credentials and appservice
registrations once. Double puppeting uses a separate Synapse appservice scoped
to the one configured MXID. The ports for Postgres and all three bridges are
container-only. Federation has no listener or proxy route, and the Synapse
admin API is only accessible directly inside the stack. Bridge portals use
end-to-bridge encryption; the bridge itself can read messages.

## First login

Run these on Jarvis for any missing accounts. Each command prompts for a
password without putting it in shell history. Use separate passwords. `admin`
manages Synapse only; `offlinehq` has admin rights on the bridges only.

```sh
cd ~/homelab/stacks/matrix-bridge
podman compose --env-file .state/compose.env exec synapse \
  register_new_matrix_user -c /data/homeserver.yaml -u admin --admin http://127.0.0.1:8008
podman compose --env-file .state/compose.env exec synapse \
  register_new_matrix_user -c /data/homeserver.yaml -u offlinehq --no-admin http://127.0.0.1:8008
```

Connect the Android phone to Tailscale, then sign in to Element X with
`@offlinehq:matrix.x-truder.net`. Start a DM with each bot:

| Bot localpart | Command |
| --- | --- |
| `@whatsappbot` | `login`, then scan the linked-device QR in WhatsApp |
| `@facebookbot` | `login messenger` and follow the prompts |
| `@instagrambot` | Enable Instagram 2FA first, then use `login android` and follow the prompts |

If a login command changes, send `help` in the bot DM. Enter login credentials
only in the Matrix client when the bot prompts; don't paste them into support
chat, scripts or logs.

Verify send/receive, media, edits, reactions and ghost profiles for all three
networks. Test an Android push with the screen off. WhatsApp calls are not
bridged; a call notice is the expected behavior.

## Operations

Keep encrypted backups of `.state` and all four PostgreSQL databases. The
database volume and `.state` must be kept together for a restore. Do not
regenerate the bridge registrations or Synapse signing key to troubleshoot a
running deployment. Compose pins the tested image digests; back up before
changing them and reload the user service after updating the files.

If switching to public HTTPS later, keep the same hostname and explicitly
configure the WAN HTTPS route. Keep signups closed, leave admin and federation
routes off the public proxy, and patch Synapse and the bridges promptly.
