# Deployment

Source: `src/coronet/apis/base.nim`, `src/coronet/apis/server.nim`, `src/coronet/apis/admin_ui.nim`, `src/coronet/apis/backups.nim`, `src/coronet/apis/middlewares.nim`, `src/coronet/core/app.nim`, `src/coronet/cli.nim`

Coronet is deployed as a single binary that embeds SQLite and (unless built without it) the admin
dashboard. Uploaded files/backups are local by default and can be switched to S3 through settings.
This page covers HTTPS termination behind a reverse proxy, a systemd unit, backups/restore and the
upgrade procedure.

## What the binary serves

- REST API under `/api/` and dashboard under `/_/` (embedded `src/coronet/ui_dist/`).
- Optional static files at `/` with `--publicDir` (see
  [Configuration](configuration.md#public-directory)).
- The HTTP listener is **plain HTTP only**. There are no TLS, HTTPS, certificate or ACME/autocert
  options; the `.autocert_cache` name appears only as a directory excluded from backups. Do not
  expose the Coronet port directly to the internet with plain HTTP; terminate TLS in a reverse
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

Run Coronet bound to loopback (`--http=127.0.0.1:8090`, the default) and proxy to it. Example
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

    # Socket-level Coronet cap is 256 MiB. Lower this if you want a tighter
    # upload limit, or set 0 to let Coronet enforce its own limits.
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

Coronet does not automatically trust proxy headers. `e.realIp()` uses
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

Build or copy the release binary (`nimble release` produces `./coronet`) to `/opt/coronet/coronet`
and create a service user and data directory:

```sh
sudo useradd --system --home /var/lib/coronet --shell /usr/sbin/nologin coronet
sudo install -d -o coronet -g coronet /var/lib/coronet
sudo install -d /opt/coronet
sudo install -m 0755 coronet /opt/coronet/coronet
```

`/etc/systemd/system/coronet.service`:

```ini
[Unit]
Description=Coronet backend
After=network.target

[Service]
Type=simple
User=coronet
Group=coronet
WorkingDirectory=/opt/coronet
EnvironmentFile=/etc/coronet/env
ExecStart=/opt/coronet/coronet serve \
  --http=127.0.0.1:8090 \
  --dir=/var/lib/coronet \
  --publicDir=/opt/coronet/public \
  --encryptionEnv=CORONET_KEY
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
```

If you do not use settings encryption, remove `--encryptionEnv=...` and `EnvironmentFile` (or leave
the file with an empty value; an empty key disables encryption on save). With encryption, create
`/etc/coronet/env` containing the 32-byte key variable and protect it:

```sh
# /etc/coronet/env
CORONET_KEY=<32-character key>
```

```sh
sudo chmod 600 /etc/coronet/env
sudo systemctl daemon-reload
sudo systemctl enable --now coronet
sudo journalctl -u coronet -f
```

Notes for the unit:

- `/opt/coronet/public` is optional. If it does not exist, Coronet disables the static file handler
  and answers unmatched `GET` paths with `404` instead of failing to start. Adjust or remove
  `--publicDir`.
- Without `--dev`, the startup banner and errors go to stderr/journal, while request/application
  logs are written to `auxiliary.db` (`/api/logs` in the dashboard). Adding `--dev` also mirrors
  accepted log entries and unhandled exception stack traces to stderr/journald.
- Coronet does not install a SIGTERM/SIGINT handler that calls `App.terminate()`/`close()`. Stopping
  the unit kills the process; SQLite WAL mode makes the databases recoverable, and buffered logs are
  flushed by a 2-second timer (and every 200 entries). The backup-restore flow explicitly closes the
  databases and re-executes the binary (below).
- Use `/api/health` as a readiness probe:

  ```sh
  curl -fsS http://127.0.0.1:8090/api/health
  ```

  It returns `{"message":"API is healthy.","code":200,"data":{}}` (superusers get extra diagnostic
  fields). See [Health](../api/health.md).
- Use a single service process per data directory. Do not run two Coronet processes against the
  same SQLite/local storage directory.
- `nimble test`, Node and the UI toolchain are not needed on the production host; the embedded UI is
  part of the binary.

## Multi-tenant deployment

One Coronet process can serve many tenants as independent PocketBase-compatible apps; see
[Multi-tenancy](../concepts/multi-tenancy.md) and [Command line](cli.md#tenants). Example unit
command (HTTP on `127.0.0.1:8090`, control plane on a separate private loopback port):

```sh
CORONET_CONTROL_TOKEN=<long-random-token> \
/opt/coronet/coronet tenants serve \
  --root=/var/lib/coronet/tenants \
  --domain=example.com --mode=subdomain \
  --http=127.0.0.1:8090 --control=127.0.0.1:8099 \
  --publicUrl='https://{slug}.example.com' \
  --maxOpen=50 --maintenance=3600
```

- **Reverse proxy**: forward the original `Host` header unchanged (`Host: acme.example.com`),
  otherwise the tenant resolver cannot tell tenants apart. Subdomain mode needs a wildcard
  certificate for `*.example.com` (or on-demand TLS); prefix mode (`--mode=prefix`) uses
  `/t/<slug>/...` on one hostname.
- **Control listener stays private**: `--control=127.0.0.1:8099` is an operator API authenticated
  with `Authorization: Bearer $CORONET_CONTROL_TOKEN` (except `GET /health`). Bind it to loopback
  or a private network and never add a proxy route for it. Do not put the token in public config.

### Caddy (wildcard subdomains)

Caddy forwards the original `Host` by default. A wildcard certificate via DNS-01 (or an existing
wildcard cert) avoids needing an on-demand TLS approval endpoint:

```caddyfile
*.example.com {
    tls {
        dns cloudflare {env.CLOUDFLARE_API_TOKEN}
    }
    reverse_proxy 127.0.0.1:8090 {
        # Host is preserved by default; keep SSE/file streams unbuffered
        header_up Host {host}
        flush_interval -1
    }
}
```

For **on-demand TLS** instead of DNS-01, add a global `on_demand_tls { ask ... }` block pointing at
an endpoint you control that verifies the requested slug exists (do not expose the control token
there). Without a wildcard certificate every tenant subdomain needs its own certificate and DNS
record; on-demand TLS gets one only after that check.

### nginx (regex subdomains)

```nginx
server {
    listen 443 ssl;
    # Captures the slug from the host (e.g. acme.example.com -> $slug = acme)
    server_name ~^(?<slug>.+)\.example\.com$;

    ssl_certificate     /etc/letsencrypt/live/example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/example.com/privkey.pem;

    client_max_body_size 256m;

    location / {
        proxy_pass http://127.0.0.1:8090;
        proxy_http_version 1.1;
        # Preserve the tenant subdomain as the Host header
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
    }
}
```

For prefix mode use a normal `server_name example.com;` block and proxy `/` (including
`/t/<slug>/`) to the same backend; the Host header is required as usual. Keep the control listener
out of the proxy: never add `proxy_pass http://127.0.0.1:8099`.

## Backups and restore

Backups are created through the superuser API (`POST /api/backups`, optional `{"name": "x.zip"}`;
empty name autogenerates `pb_backup_<snakecase(meta.appName)>_<UTC yyyyMMddHHmmss>.zip`) or from the
dashboard. The backup zip contains consistent snapshots of `data.db` and `auxiliary.db` plus the
rest of the data directory except `backups/`, `.pb_temp_to_delete/`, `.pb_notify/`,
`.autocert_cache/`, `lost+found/` and raw database/WAL/SHM files. Local backups are stored in
`<dataDir>/backups/`; if `settings.backups.s3.enabled` is true they are stored in S3 instead. See
[Backups](../concepts/backups.md) and [Backups API](../api/backups.md).

Important operational details:

- **Automatic backups use `backups.cron` / `backups.cronMaxKeep`.** Non-empty
  `backups.cron` registers/replaces `__pbAutoBackup__` on bootstrap and settings reload
  (empty removes it); each run creates `@auto_pb_backup_<snakecase(appName≤50)>_<UTC
  yyyyMMddHHmmss>.zip` (local or S3) and prunes older auto backups to `cronMaxKeep`
  (default 3; `0` disables; manual `pb_backup_*` never pruned). Failures log
  `[Backup cron] ...`; no alert email. Other system jobs: `__pbMFACleanup__` and
  `__pbOTPCleanup__` (`0 * * * *`), `__pbLogsCleanup__` (`0 */6 * * *`),
  `__pbDBOptimize__` (`0 0 * * *`). See [Backups](../concepts/backups.md#automatic-backups)
  and [Cron jobs](../concepts/crons.md).
- Only one backup/restore runs at a time; other create/restore requests get HTTP 400
  `"Try again later - another backup/restore process has already been started."`
  (`sentenize` adds the period; library calls raise lowercase `ValueError("try again
  later - another backup/restore operation has already been started")`). Health
  `data.canBackup` is `false` during an active operation.
- **Restore** (`POST /api/backups/{key}/restore`) validates the backup exists, answers `204`
  immediately, then extracts the zip, swaps the data directory contents (keeping `backups/` and the
  special temp directories in place), closes the databases and triggers termination with
  `isRestart = true`. In `serve`, an `onTerminate` handler waits 500 ms and, under `when
  defined(posix)`, calls `execv` on the current executable with the same command-line arguments, so
  the process restarts in place (same PID); non-POSIX builds exit with code 1 and must be restarted
  by the service manager. If the restore fails after the `204` response, the error is only written
  to stderr (`[coronet] failed to restore backup "<key>": <message>`). In library embeddings,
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
3. Stop the service (`sudo systemctl stop coronet`).
4. Replace the binary at `/opt/coronet/coronet` (keep permissions executable).
5. Start the service (`sudo systemctl start coronet`) and verify:
   `curl -fsS http://127.0.0.1:8090/api/health` and log in at `/_/`.

On every bootstrap (including `serve` and the CLI commands), Coronet opens `data.db` and
`auxiliary.db`, creates the system schema if the database is fresh (`runSystemMigrations` marks
`1640988000_init.go` in `_migrations`), loads settings and collections, and applies any pending
registered user migrations (`runMigrations`, recorded in `_migrations`). `coronet migrate history`
shows applied migrations in `data.db`; `coronet migrate down [N]` calls the `down` procs of the last
`N` applied registered user migrations (see [Command line](cli.md#migrate)). Because every command
bootstraps first, a reverted migration that is still registered and pending is re-applied by the
next bootstrap; the stock `coronet` binary registers no user migrations of its own.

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
