# Deployment

Source: `src/nimbase/apis/base.nim`, `src/nimbase/apis/server.nim`, `src/nimbase/apis/admin_ui.nim`, `src/nimbase/apis/backups.nim`, `src/nimbase/apis/middlewares.nim`, `src/nimbase/core/app.nim`, `src/nimbase/cli.nim`

NimBase is deployed as a single binary that embeds SQLite and (unless built without it) the admin
dashboard. Uploaded files/backups are local by default and can be switched to S3 through settings.
This page covers HTTPS termination behind a reverse proxy, a systemd unit, backups/restore and the
upgrade procedure.

## What the binary serves

- REST API under `/api/` and dashboard under `/_/` (embedded `ui/dist`).
- Optional static files at `/` with `--publicDir` (see
  [Configuration](configuration.md#public-directory)).
- The HTTP listener is **plain HTTP only**. There are no TLS, HTTPS, certificate or ACME/autocert
  options; the `.autocert_cache` name appears only as a directory excluded from backups. Do not
  expose the NimBase port directly to the internet with plain HTTP; terminate TLS in a reverse
  proxy (or a TLS tunnel) in front of it.
- All responses receive the security headers `X-XSS-Protection: 1; mode=block`,
  `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN` and
  `Cross-Origin-Opener-Policy: same-origin` (the admin UI handler sets `X-Frame-Options: sameorigin`).
- Global middlewares include CORS (`--origins`, default `*`), rate limiting (configured in
  `settings.rateLimits`, disabled by default), activity logging, authentication loading, superuser
  IP whitelist (`settings.superuserIPs`), and a 32 MiB request body limit
  (`413 "Request entity too large."`). Exceptions: `POST /api/backups/upload` removes the 32 MiB
  middleware limit, and `POST /api/batch` enforces its own limit
  (`settings.batch.maxBodySize`, default 128 MiB when `0`). The socket-level cap is
  `DefaultMaxBody = 256 MiB`.
- See [HTTP API overview](../api/overview.md) for error format, rate limits and headers, and
  [Settings](../concepts/settings.md) for all setting keys.

## Reverse proxy and TLS

Run NimBase bound to loopback (`--http=127.0.0.1:8090`, the default) and proxy to it. Example
nginx server with a Let's Encrypt certificate (obtain it with `certbot --nginx -d example.com` or
your ACME client):

```nginx
server {
    listen 80;
    server_name example.com;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    server_name example.com;

    ssl_certificate     /etc/letsencrypt/live/example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/example.com/privkey.pem;

    # Socket-level NimBase cap is 256 MiB. Lower this if you want a tighter
    # upload limit, or set 0 to let NimBase enforce its own limits.
    client_max_body_size 256m;

    location / {
        proxy_pass http://127.0.0.1:8090;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        # Realtime uses Server-Sent Events on /api/realtime, and large file
        # downloads stream the response: disable buffering and keep the
        # connection open long enough.
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
    }
}
```

No WebSocket upgrade headers are required: realtime uses Server-Sent Events (see
[Realtime](../api/realtime.md)).

### Trusted proxy headers and public URLs

NimBase does not automatically trust proxy headers. `e.realIp()` uses
`settings.trustedProxy.headers` (default `[]`) in order; for each configured header it takes the
last value, splits by comma, and picks the rightmost valid IP (or the leftmost if
`settings.trustedProxy.useLeftmostIP` is true), falling back to the socket peer IP. Real IP is used
for rate-limit buckets, request-log fields and the `superuserIPs` whitelist. Configure it after the
proxy is in place, for example with a superuser token:

```sh
curl -s -X PATCH \
  -H "Authorization: $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"trustedProxy":{"headers":["X-Forwarded-For"],"useLeftmostIP":false}}' \
  http://127.0.0.1:8090/api/settings
```

Also set the public URL so links in emails use it (default is `http://localhost:8090`):

```sh
curl -s -X PATCH \
  -H "Authorization: $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"meta":{"appURL":"https://example.com"}}' \
  http://127.0.0.1:8090/api/settings
```

`PATCH /api/settings` merges the submitted JSON into the current settings and validates the result;
it requires superuser auth and returns the redacted settings. Do not configure `settings.superuserIPs`
until `trustedProxy` is set, otherwise the whitelist will see the proxy's IP for every request.

## systemd example

Build or copy the release binary (`nimble release` produces `./nimbase`) to `/opt/nimbase/nimbase`
and create a service user and data directory:

```sh
sudo useradd --system --home /var/lib/nimbase --shell /usr/sbin/nologin nimbase
sudo install -d -o nimbase -g nimbase /var/lib/nimbase
sudo install -d /opt/nimbase
sudo install -m 0755 nimbase /opt/nimbase/nimbase
```

`/etc/systemd/system/nimbase.service`:

```ini
[Unit]
Description=NimBase backend
After=network.target

[Service]
Type=simple
User=nimbase
Group=nimbase
WorkingDirectory=/opt/nimbase
EnvironmentFile=/etc/nimbase/env
ExecStart=/opt/nimbase/nimbase serve \
  --http=127.0.0.1:8090 \
  --dir=/var/lib/nimbase \
  --publicDir=/opt/nimbase/public \
  --encryptionEnv=NIMBASE_KEY
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
```

If you do not use settings encryption, remove `--encryptionEnv=...` and `EnvironmentFile` (or leave
the file with an empty value; an empty key disables encryption on save). With encryption, create
`/etc/nimbase/env` containing the 32-byte key variable and protect it:

```sh
# /etc/nimbase/env
NIMBASE_KEY=<32-character key>
```

```sh
sudo chmod 600 /etc/nimbase/env
sudo systemctl daemon-reload
sudo systemctl enable --now nimbase
sudo journalctl -u nimbase -f
```

Notes for the unit:

- `/opt/nimbase/public` is optional. If it does not exist, NimBase disables the static file handler
  and answers unmatched `GET` paths with `404` instead of failing to start. Adjust or remove
  `--publicDir`.
- Without `--dev`, the startup banner and errors go to stderr/journal, while request/application
  logs are written to `auxiliary.db` (`/api/logs` in the dashboard). Adding `--dev` also mirrors
  accepted log entries and unhandled exception stack traces to stderr/journald.
- NimBase does not install a SIGTERM/SIGINT handler that calls `App.terminate()`/`close()`. Stopping
  the unit kills the process; SQLite WAL mode makes the databases recoverable, and buffered logs are
  flushed by a 2-second timer (and every 200 entries). The backup-restore flow explicitly closes the
  databases and re-executes the binary (below).
- Use `/api/health` as a readiness probe:

  ```sh
  curl -fsS http://127.0.0.1:8090/api/health
  ```

  It returns `{"message":"API is healthy.","code":200,"data":{}}` (superusers get extra diagnostic
  fields). See [Health](../api/health.md).
- Use a single service process per data directory. Do not run two NimBase processes against the
  same SQLite/local storage directory.
- `nimble test`, Node and the UI toolchain are not needed on the production host; the embedded UI is
  part of the binary.

## Backups and restore

Backups are created through the superuser API (`POST /api/backups`, optional `{"name": "x.zip"}`;
empty name autogenerates `pb_backup_<snakecase(meta.appName)>_<UTC yyyyMMddHHmmss>.zip`) or from the
dashboard. The backup zip contains consistent snapshots of `data.db` and `auxiliary.db` plus the
rest of the data directory except `backups/`, `.pb_temp_to_delete/`, `.pb_notify/`,
`.autocert_cache/`, `lost+found/` and raw database/WAL/SHM files. Local backups are stored in
`<dataDir>/backups/`; if `settings.backups.s3.enabled` is true they are stored in S3 instead. See
[Backups](../concepts/backups.md) and [Backups API](../api/backups.md).

Important operational details:

- **No automatic scheduled backups are implemented.** `settings.backups.cron` and
  `settings.backups.cronMaxKeep` exist and are validated, but NimBase registers only four system
  cron jobs: `__pbMFACleanup__` (`0 * * * *`), `__pbOTPCleanup__` (`0 * * * *`),
  `__pbLogsCleanup__` (`0 */6 * * *`) and `__pbDBOptimize__` (`0 0 * * *`, WAL checkpoint truncate +
  `PRAGMA optimize` on both DBs). No backup cron is scheduled. Trigger backups
  from an external scheduler (for example a systemd timer calling the API or a small library
  program) and prune old files yourself; the `backups` directory is never pruned by NimBase. See
  [Cron jobs](../concepts/crons.md).
- Only one backup/restore operation can run at a time; while one is active, other create/restore
  requests are rejected with HTTP 400 and message `"Try again later - another backup/restore process
  has already been started"` (the restore endpoint appends a period to that sentence; the library
  `createBackup`/`restoreBackup` procs raise a `ValueError` with the lowercase wording
  `"try again later - another backup/restore operation has already been started"`). The health
  endpoint's `data.canBackup` is `false` during an active operation.
- **Restore** (`POST /api/backups/{key}/restore`) validates the backup exists, answers `204`
  immediately, then extracts the zip, swaps the data directory contents (keeping `backups/` and the
  special temp directories in place), closes the databases and triggers termination with
  `isRestart = true`. In `serve`, an `onTerminate` handler waits 500 ms and, under `when
  defined(posix)`, calls `execv` on the current executable with the same command-line arguments, so
  the process restarts in place (same PID); non-POSIX builds exit with code 1 and must be restarted
  by the service manager. If the restore fails after the `204` response, the error is only written
  to stderr (`[nimbase] failed to restore backup "<key>": <message>`). In library embeddings,
  `restoreBackup` sets `app.store["__restartRequested"] = true` and calls `app.terminate(isRestart =
  true)`; the host is responsible for restarting/rebootstrapping the app.
- Downloading a backup (`GET /api/backups/{key}?token=...`) requires a superuser **file token**, not
  the auth header; all other backup endpoints require superuser auth. See
  [Backups API](../api/backups.md).
- When settings encryption is enabled, the backup holds the encrypted settings blob. Keep the
  encryption key separately; a backup cannot be read without it.

## Upgrades

There is no built-in self-update/`ghupdate`; deploy a new binary yourself. The data directory is
kept across upgrades.

Typical procedure:

1. Take a backup first (dashboard or `POST /api/backups`) and copy it off the host.
2. Build the new binary (`nimble release`; consider `npm ci && npm run build` in `ui/` and rebuild
   so the embedded dashboard matches the server) or obtain the release binary.
3. Stop the service (`sudo systemctl stop nimbase`).
4. Replace the binary at `/opt/nimbase/nimbase` (keep permissions executable).
5. Start the service (`sudo systemctl start nimbase`) and verify:
   `curl -fsS http://127.0.0.1:8090/api/health` and log in at `/_/`.

On every bootstrap (including `serve` and the CLI commands), NimBase opens `data.db` and
`auxiliary.db`, creates the system schema if the database is fresh (`runSystemMigrations` marks
`1640988000_init.go` in `_migrations`), loads settings and collections, and applies any pending
registered user migrations (`runMigrations`, recorded in `_migrations`). `nimbase migrate history`
shows applied migrations in `data.db`; `nimbase migrate down [N]` calls the `down` procs of the last
`N` applied registered user migrations (see [Command line](cli.md#migrate)). Because every command
bootstraps first, a reverted migration that is still registered and pending is re-applied by the
next bootstrap; the stock `nimbase` binary registers no user migrations of its own.

The only config that must survive an upgrade is the data directory and (if used) the encryption
environment variable/key and any flags used in the service unit. Settings (SMTP, S3, app URL, etc.)
live in `data.db`. If a new version cannot run against the existing data, roll back by stopping the
service, restoring the pre-upgrade backup (via the API with the old binary or by extracting the zip
into an empty data directory while stopped) and starting the previous binary. Do not point multiple
server versions at the same data directory simultaneously.

## See also

- [Configuration and the data directory](configuration.md)
- [Command line](cli.md)
- [Installation and building](installation.md)
- [Backups](../concepts/backups.md)
- [Backups API](../api/backups.md)
- [Health](../api/health.md)
- [Realtime](../api/realtime.md)
- [Settings](../concepts/settings.md)
- [Cron jobs](../concepts/crons.md)
- [Logs](../concepts/logs.md)
- [App lifecycle](../library/app-lifecycle.md)
