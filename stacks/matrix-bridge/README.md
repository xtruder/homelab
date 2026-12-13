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

### Experimental Viber bridge

Viber is opt-in (`COMPOSE_PROFILES=viber` in `.state/compose.env`) and pins
`ghcr.io/xtruder/mautrix-viber:v0.4.1` (experimental patch release `v0.4.1`).

The `v0.4.1` patch also admits the native receive broadcast-origin bit
(`0x20000`) on authenticated private messages. Phone broadcast copies carry this
bit in addition to the mobile JPEG metadata described below. It does not create
a group/list identity, change sender direction, select recipients, or bypass
payload authentication. The bit remains part of immutable replay identity.
Unknown flags and unsupported chat modes still fail closed.

The `v0.4.0` release accepts phone-generated JPEG metadata that omits
`fileInfo.FileSize`, including own-device copies of broadcast photos. Missing
size remains unknown rather than being guessed from `OrigSize`. Downloaded
bytes stay bounded to 2 MiB, and full media authentication/JPEG validation still
precedes Matrix publication. Saved messages and media remain in the native
database, and recipient copies remain separate private DMs. Existing rejected
messages may be recovered on normal native redelivery; no history is requested
and no message is resent.

There is no schema change from `v0.3.0`: the journal remains schema **12**.
Generic broadcast composer rooms are a separate Matrix-level project, not a
new Viber group or native broadcast-list synchronization feature in this image.

The `v0.3.0` release adds Matrix-to-Viber text edits and receives authenticated
private text/JPEG messages carrying secret-chat/timer metadata. Existing owner,
private-DM, ratchet and no-uncertain-retry checks remain in force.

Timed messages retain their complete native duration. Under `network` in the
private Viber configuration, `disappearing_messages: redact` (default when absent)
redacts only the Matrix event after a Matrix read; `keep` leaves the Matrix copy
without a new expiry timer. **Both modes retain saved messages and media in the
bridge database.** Existing timers survive restarts and are not cancelled by
changing the setting to `keep`. Failed redactions remain scheduled for retry.
This intentionally does not reconstruct the original Viber read time, so a Matrix
copy can survive longer than its Viber counterpart. Redaction does not purge
homeserver media, backups or exported/client copies. Timed text edits remain
unsupported until replacement events can share the original expiry deadline.

The automatic journal migration installs schema **12**. Stop only Viber and back
up the complete private device directory before upgrading. Keep the existing
`/data` mount and credentials; do not image-only downgrade or restore old ratchets
after migration. Deploy explicitly with `up -d --no-deps viber`, and verify both
HTTP health and the native connection before clearing your `.working` marker.

The `v0.2.3` patch fixes native control bursts filling the dispatch queue and
turning transport cancellation into a permanent account stop. Ignored controls
no longer occupy application queue slots. Admitted receive commits drain under
a 30-second bound before account shutdown; genuine storage uncertainty and the
bounded RPC-overflow guard remain fail-closed. Outgoing writes are not retried.
No new schema migration or device reset is required.

The appservice HTTP health endpoints alone do not prove native Viber health.
Verify `Viber connection state changed` reports `connected=true`; terminal stops
also emit `Viber messaging stopped` with a fixed reason. `queue_overflows` is a
cumulative session counter retained across reconnects. Back up the stopped device
journal before upgrades, preserve the same `/data` mount, and never restore old
ratchets or clear uncertain send markers to recover.

The `v0.2.2` patch synchronizes authenticated Viber text edits as replacements
of the original Matrix event, including edits sent from linked Viber apps.
Native peer-read notifications now reach Matrix, with durable token aliases
for receipts that target an edit rather than its original message. Publication
requires matching original authorship, a text-only target and private-DM checks;
owner edits additionally require the exact owner's double puppet. No outbound
Matrix edits, group support, guessed read targets or uncertain-send retries are
added. The automatic journal migration installs schema 11: keep a private
pre-upgrade backup, but do not image-only downgrade or restore old ratchets after
the upgraded bridge has connected.

The `v0.2.0` release added own-device JPEG mirroring, retained by this patch.
New authenticated JPEG photos sent from linked Viber apps now synchronize into
Matrix as the owner after durable download, media MAC verification and bounded
JPEG validation. Captions and native timestamps are preserved. Status/device
copies are deduplicated and exact claimed Matrix-origin photo echoes are
suppressed. Failed downloads remain pending across restart; publication still
requires the exact owner's double puppet and private-room checks. Token-less
photos remain display-only without invented native action targets. Unsupported
media and historical backfill are not added. Do not image-only downgrade after
own-photo inbox entries are stored; older binaries reject these combinations.
Offline and tag CI passed; live own-JPEG delivery needs a controlled new-photo
check after rollout.

The `v0.1.5` patch added authenticated texts sent from linked Viber apps into Matrix
as the owner. Native status/device copies are deduplicated and exact
Matrix-origin ciphertext echoes are suppressed. Publication requires the
owner's double puppet; unavailable ownership leaves messages pending instead
of falling back to a ghost. At that release, own-device photos remained ratchet-only, and
previously consumed texts are not automatically backfilled. Token-less copies
can be displayed but cannot acquire invented native reaction/read targets.
Own-text inbox entries add direction metadata: do not image-only downgrade
after these entries are stored.

The `v0.1.4` patch accepts Matrix emoji-presentation selectors (including `👍️`) and maps
❤️/❤ to Viber's native 💜 heart. Authenticated own-device Viber reactions now
synchronize to Matrix as the owner, with replacement/removal and suppression of
Matrix-origin echoes. Old failed or discarded reactions are not replayed.
Existing Viber installations also need the already-installed, exact-owner
double-puppet registration connected to their private bridge configuration:

```sh
touch ~/homelab/.working
python3 viber_double_puppet.py
podman compose --env-file .state/compose.env up -d --no-deps viber
```

The helper validates the owner namespace and installed Synapse registration,
backs up only the private configuration, and never opens device state or prints
tokens. Fresh bootstrap uses the same validation. Verify health/native connection,
then remove only the `.working` marker you created. No Synapse restart is needed.
Own-reaction journal entries carry new direction metadata: do not image-only
rollback to an older binary after these entries are written, and never restore
or reset device journals to attempt a rollback.

The `v0.1.3` patch implemented Matrix-to-Viber native quick reactions (💜, 😆, 😮, 🙁,
😡, 👍) and removals on mapped text/JPEG messages. Target author, token and type
come from the native journal. Sends use the durable outbox and never retry
uncertain writes automatically. Previously failed Matrix reactions are not
replayed. Live rendering in the Viber app still needs an explicit manual check;
the release is covered by encrypted offline integration tests. No enrollment,
device journal reset or schema migration is required.

The `v0.1.2` patch fixed false replay conflicts when photo status redeliveries omit
thumbnails, and keeps incoming messages pending while their Matrix owner is
invited but has not yet joined. Publication still requires joined ownership and
fresh privacy verification. Existing thumbnail-bearing replay hashes may need an
explicit offline exact-original-envelope fingerprint upgrade; never reset them.

The `v0.1.1` patch added `network.displayname_template`, configured here as
`'{{.Name}} (VA)'`, matching the other bridges' network suffixes.
Existing published profiles and DM names refresh on reconnect; saved contact
names and the exact-contact allowlist remain unchanged. Set the same template
in an existing installation's `.state/viber/config.yaml` before recreating
only Viber. Device journals must not be reset and uncertain outgoing messages
must not be retried.
Authenticate private pulls as `core` with
`podman login --authfile ~/.config/containers/ghcr-viber-auth.json ghcr.io`.
Use that authfile explicitly for future `podman pull` operations; the initial
deployment must have the pinned image cached before starting the service.

For a **fresh** installation, put the approved exact-contact allowlist in
`.state/viber-allowed-contacts.yaml` (a protected YAML list; never empty), then:

```sh
bash bootstrap-viber.sh
podman compose --env-file .state/compose.env restart synapse
install -Dm644 matrix-bridge.service ~/.config/systemd/user/matrix-bridge.service
systemctl --user daemon-reload
systemctl --user reload matrix-bridge.service
podman compose --env-file .state/compose.env up -d --no-deps viber
```

Pause homelab auto-deployment with `~/homelab/.working` during preparation;
remove the marker afterward. Bootstrap generates a new registration and private
SQLite journal location; it never enrolls Viber or imports/rebinds a lab journal.
Do not use it to migrate an existing device. Config/registration live under
`.state/viber/`; the authoritative journal directory is `.state/viber/device`,
mounted at `/data`. Preserve its full contents, WAL and `session.lock`; never
copy it to run a second owner or restore old ratchets as a rollback.

In Element, open a private invite-only DM with
`@viberbot:matrix.x-truder.net`, enable encryption, and send `login`. Scan the QR
with the phone only when ready for a new independent enrollment and initial
contact sync. This is not a migration or reauthentication of the lab device.
Replacement/reauthentication of an existing bridge login is not implemented.
The experimental bridge supports restricted DM text/JPEG, not groups.

The service deliberately has no automatic restart policy. After a host reboot,
Matrix's systemd unit starts it; periodic reloads never roll out or start Viber.
Use an explicit Viber `up` operation for image/config updates. After a crash,
inspect private logs and restart it explicitly only after
resolving any conflict. It has no container healthcheck
because the distroless image has no shell/curl. Check the bridge's live/ready HTTP
endpoints from Synapse, and verify native connection health separately after login.

```sh
podman compose --env-file .state/compose.env logs --tail 50 viber
podman compose --env-file .state/compose.env stop viber
podman compose --env-file .state/compose.env up -d --no-deps viber
```

The existing local lab is independent and is not stopped or modified by this
fresh deployment. Do not copy its journal or initiate test sends. Before manual
enrollment, account for the existing linked device and resolve any Viber device
replacement requirement explicitly.

#### Experimental diagnostics

The private `.state/viber/diagnostics` directory is mounted separately at
`/diagnostics`; the authoritative journal remains under `/data`. Full decoded
native frames are opt-in:

```yaml
network:
    frame_capture_directory: /diagnostics/frames
```

Only enable this with explicit approval: captures can contain personal native
protocol bodies. Directory mode is `0700`, files `0600`; four 8 MiB files rotate
within a 32 MiB cap. They are never ordinary container-log payloads, and capture
failure cannot retry sends or alter their disposition. Retention is best-effort,
not a recovery journal; do not replay captures or restore device state from them.
Authentication/enrollment frames and HTTP credentials/media bodies are excluded.
The capture directory has its own persistent `session.lock`; do not remove it
while running. Disabling capture requires a config change and approved restart;
it does not delete retained files.

On 2026-12-03, the operator approved this separate full-body capture for the
experimental Jarvis bridge. Regular structured logs cover Matrix media
download/decryption, native media allocation/upload, and transport frame
write/receive outcomes without logging payloads. Outgoing photo downloads use
actual bounded, integrity-checked bytes rather than the sender's advisory
`info.size`. A successful socket write or media upload is not recipient delivery.

### Guarded Viber ghost invitations and directory search

This image is built from mautrix-viber commit
`d2837a2cd8a5e80c980c8b9b06f9e7c0c72df925`. `search <name>` in the private bot
room returns registered, clickable full ghost Matrix IDs. Paste an ID into
Element's **New chat**; `start-chat`/`pm` no longer create rooms.

The Synapse 1.166.0 guard must be installed before enabling invitations.
Copy `tools/synapse/viber_directory.py` from that exact bridge commit to a
private local source file on Jarvis. Then, with auto-deploy paused:

```sh
touch ~/homelab/.working
bash configure-viber-ghosts.sh /path/to/viber_directory.py --directory-search
```

The script checks the pinned module hash and existing private configs, retains
the exact-contact allowlist and account/device binding, installs the module
under `.state/synapse/modules/`, and atomically updates only Synapse/bridge
configuration. Config-only backups stay private. It does not open or copy the
device journal, enroll, publish contact labels or restart services.

`--directory-search` also enables ordinary Element new-chat name search. The
Compose labels rewrite only the exact v3/r0 user-directory search paths to the
owner-filtered module. Synapse's global user-directory visibility is unchanged.
Do not install these labels without the module: search would return an error.

For an approved rollout, pull/cache the pinned image with the existing private
authfile, stop **only Viber**, recreate Synapse to apply its module path/labels,
wait for health, and recreate Viber with `--no-deps`. Retain the same `/data`
mount and `session.lock`; never copy/restore the journal as a rollback. A
Synapse restart briefly interrupts the other Matrix bridges, which reconnect.
Remove only the `.working` marker you created after verification.

Discovery uses saved permitted contacts and creates no portals or Viber sends.
Labels are returned only to the requesting owner; this does not make previously
published Matrix profiles secret. New ghost invitations into arbitrary
pre-existing unmarked rooms are rejected. Use New chat with the ghost in the
creation invite list. Existing portal IDs remain reusable.

### Existing bridges

Keep encrypted backups of `.state` and all four PostgreSQL databases. The
database volume and `.state` must be kept together for a restore. Do not
regenerate the bridge registrations or Synapse signing key to troubleshoot a
running deployment. Compose pins the tested image digests; back up before
changing them and reload the user service after updating the files.

If switching to public HTTPS later, keep the same hostname and explicitly
configure the WAN HTTPS route. Keep signups closed, leave admin and federation
routes off the public proxy, and patch Synapse and the bridges promptly.

## Optional broadcast composer

The `broadcast` profile uses a private, host-loaded `localhost/matrix-broadcast`
image (`pull_policy: never`). It needs its own protected `.state/matrix-broadcast/`
and the matching private `broadcast.Broadcast` module in Synapse before startup.
Install both via the private matrix-broadcast project's runbook. Preserve all
other profiles when adding `broadcast` to `COMPOSE_PROFILES`. Never mount
another client's state or expose the internal port.

Version 0.3 requires the private `/registrations/broadcast.yaml` registration,
the updated Synapse module, and a separate `bot/` device store. The management
DM is between the owner and `@broadcastbot:matrix.x-truder.net`. Send
`!create Family` there. As of 0.3.1, management and composers require
encryption and contain only the owner and bot. The existing management DM
is upgraded in place; earlier messages remain plaintext.
Install the matching 0.3 guard before starting. The bot encrypts, and the
owner-scoped double puppet posts into DMs without joining the bot or creating
an owner device. Migrated populated lists require `!members` then `!resume`.

From this directory:

```sh
podman compose --env-file .state/compose.env up -d --no-deps matrix-broadcast
```

Allow initial sync to finish and retry until the check returns 200:

```sh
podman exec matrix-bridge-synapse-1 python -c 'from urllib.request import urlopen; print(urlopen("http://matrix-broadcast:8080/health",timeout=5).status)'
```

To stop delivery:

```sh
podman compose --env-file .state/compose.env stop matrix-broadcast
```

Keep the Synapse module installed even with the client stopped: it prevents
real invitations into broadcast rooms. Test its authenticated invite handler
and membership guard before upgrading Synapse. Do not roll back live device
or crypto files. Ordinary deployment reloads intentionally skip this client.
