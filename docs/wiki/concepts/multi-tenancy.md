# Multi-tenancy

Source: `src/coronet/tenants.nim`, `src/coronet/tenants_control.nim`, `src/coronet/cli.nim`, `src/coronet/apis/server.nim` (resolver split), `src/coronet/apis/base.nim`, `src/coronet/apis/admin_ui.nim`, `src/coronet/core/types.nim` (`AppConfig.sqliteCacheKb`, `Request.basePath`), `src/coronet/core/app.nim`, `src/coronet/db/sqlite.nim`, tests: `tests/test_tenants.nim`, `tests/test_tenants_cli.nim`, `tests/test_tenants_control.nim`, smoke: `tmp/nc/mt-cli/smoke.sh`

**This is a Coronet extension — it does not exist in PocketBase.** A single Coronet
process can serve **many independent tenants**: every tenant is, to an SDK, a complete
PocketBase server with its own superusers, settings, collections, records, files, logs,
realtime subscriptions and cron jobs. Each tenant's data lives in its own normal Coronet
data directory (`rootDir/<slug>/`), so backups, file storage and the two SQLite databases
(`data.db`, `auxiliary.db`) are per tenant.

Multi-tenancy is **opt-in**: plain `coronet serve` (single-tenant) is unchanged.
Use the `coronet tenants ...` CLI command group, the operator control plane
(optional separate listener) or the library API below.

## How a request finds its tenant

The mapping happens **before** a `RequestEvent` exists, from operator configuration only
(never from any tenant's `trustedProxy` settings — those only exist once the tenant is
open). Two modes, selected by `TenantHostConfig.mode`:

| Mode | Match | Example |
|---|---|---|
| `tmSubdomain` (default, recommended) | lower-cased `Host` header, port stripped, must be exactly `<slug>.<baseDomain>` (one label for the slug) | `acme.example.com` → tenant `acme` |
| `tmPrefix` | path prefix `prefix` (default `/t/`): `/t/<slug>/rest` dispatches `/rest` in that tenant; the query string is kept | `example.com/t/acme/api/health` → tenant `acme`, path `/api/health` |
| `tmBoth` | subdomain first, then prefix | either of the above |

Edge cases:

- `/t/<slug>` without the trailing slash (or anything after it) answers **301** to
  `/t/<slug>/`, keeping the query string.
- No tenant in the request (bare base domain, unknown or invalid host or slug, reserved
  slug): **404** in PocketBase's error shape
  `{"data":{},"message":"The requested resource wasn't found.","status":404}`.
  Tenants are **never auto-created** by a request.
- A tenant whose data fails to open (corrupt `data.db`, failing migration, DSL type
  conflict) answers **503**
  `{"data":{},"message":"Tenant temporarily unavailable.","status":503}`; the error is
  logged to stderr, the process and all other tenants keep serving, and the open is
  retried on a later request at most every 30 s.
- When `maxOpen` tenants are open and all are pinned (see below):
  **503** `{"data":{},"message":"Too many active tenants, try again later.","status":503}`.
- A **suspended** tenant (`.suspended` marker) answers **503**
  `{"data":{},"message":"Tenant suspended.","status":503}` on all its public URLs
  without opening it; this survives restarts until resumed.

Under a prefix, the tenant sees the stripped path (`/api/health`) plus `request.basePath`
(`/t/acme`), so server-side URL building stays correct:

- `apis/admin_ui.nim` redirects `/_` with a **relative** `Location: _/` (resolves to
  `/t/acme/_/` under a prefix, `/_/` otherwise).
- The OAuth2 confirm-redirect form posts to `<basePath>/api/oauth2-redirect/confirm`.
- `settings.meta.appURL` is set from `publicUrl` when the tenant is created (see below).

## Library API

Everything lives on a `TenantHost` (no module-level globals; several hosts can coexist in
one process):

```nim
import std/json
import coronet

var cfg = defaultTenantHostConfig()
cfg.rootDir     = "tenants"                     # each tenant is a normal data dir: rootDir/<slug>/
cfg.baseDomain  = "example.com"                  # subdomain mode: <slug>.<baseDomain>
cfg.mode        = tmSubdomain                   # tmSubdomain | tmPrefix | tmBoth
cfg.prefix      = "/t/"                         # prefix mode
cfg.publicUrl   = "https://{slug}.example.com"  # {slug} substituted; used for appURL + installer
cfg.maxOpen     = 50                           # open-tenant cap (LRU eviction beyond it)
cfg.idleTimeoutSec = 600                        # idle close; <= 0 disables it
cfg.queryTimeoutMs = 5000                       # per-tenant statement timeout (vs 30000 default)
cfg.sqliteCacheKb  = 8000                       # per-connection SQLite page cache (vs 32000)
cfg.isDev       = false
cfg.encryptionEnv = ""                          # one encryption key shared by all tenants is fine
cfg.serve       = defaultServeConfig()          # passed to registerApiRoutes for every tenant
cfg.maintenanceIntervalSec = 3600               # closed-tenant maintenance; 0 disables it

let host = newTenantHost(cfg, proc (app: App) =
  # runs for EVERY tenant app, right after newApp and before bootstrap:
  # bind hooks, onServe routes and DSL typed hooks exactly like on a single app
  app.onServe.bindFn(proc (e: ServeEvent) =
    e.router.get("/api/hello", proc (r: RequestEvent) =
      r.json(200, %*{"tenant": r.app.config.dataDir}))
    e.next())
  app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
    if e.record.getString("slug").len == 0:
      e.record.set("slug", %e.record.getString("title").toLowerAscii)
    e.next()))

let app = createTenant(host, "acme")   # mkdir rootDir/acme, bootstrap, open
echo installerUrlFor(host, "acme")     # one-time superuser setup link
echo $host.listTenants()               # slug / isOpen / lastUsed / dir

serveTenants(host, "127.0.0.1:8090")    # serves forever, like serve()
```

Opening a tenant is exactly what `serve()` does for one app: `newApp(AppConfig(...))` with
`hideStartBanner: true` and the per-tenant `queryTimeoutMs`/`sqliteCacheKb`, the
`configure` callback, `bootstrap()` (which runs the same migrations and creates **fresh
random collection secrets**), `registerApiRoutes(app, cfg.serve)`, a trigger of `onServe`
(so routes registered there exist) and `app.cron.start()`.

Main procs:

| Proc | Behaviour |
|---|---|
| `defaultTenantHostConfig()` | the defaults shown above (`rootDir "tenants"`, `baseDomain "localhost"`, `tmSubdomain`, `maxOpen 50`, `idleTimeoutSec 600`, `queryTimeoutMs 5000`, `sqliteCacheKb 8000`, `maintenanceIntervalSec 3600`) |
| `newTenantHost(cfg, configure = nil)` | creates a host; `configure` runs per tenant open |
| `isValidTenantSlug(slug)` | `^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$`, and not reserved (`www`, `api`, `admin`, `control`, `t`, `_`) |
| `createTenant(host, slug)` | creates and opens the tenant; sets `settings.meta.appURL` from `publicUrl` when non-empty and saves settings; `ValueError` on an invalid/existing slug |
| `getOrOpen(host, slug)` | LRU-cached open; `TenantNotFoundError` / `TenantUnavailableError` / `TenantTooManyActiveError` |
| `evict(host, slug)`, `closeAll(host)` | close one / all open tenants |
| `deleteTenant(host, slug)` | evict, then remove the directory |
| `listTenants(host)` | every tenant dir with open state, last use and suspended flag |
| `tenantUrl(host, slug)` | `publicUrl` with `{slug}` substituted ("" when unset) |
| `tenantPublicUrl(host, slug)` | `tenantUrl`, else the base derived from the serve address |
| `installerUrlFor(host, slug)` | admin UI installer link for a tenant without a superuser (built from `publicUrl`, else from the serve address) |
| `suspendTenant(host, slug)` / `resumeTenant(host, slug)` | persist/remove the `.suspended` marker; suspend also evicts the tenant |
| `migrateAllTenants(host)` | open every tenant once (runs pending migrations), close those previously closed, return `(ok, failed)` |
| `maintenancePass(host, nowUnix)` | one closed-tenant maintenance pass (awaitable; see below) |
| `resolveTenant(host, hostHeader, path)` | pure subdomain/prefix mapping (for tests and custom servers) |
| `startTenants(host, address)` | starts the background loops and the HTTP listener, returning immediately (for hosts that start extra listeners) |
| `serveTenants(host, address)` | HTTP loop + one log-flush loop (2 s) + one idle sweep (30 s) + the maintenance loop for the whole host; runs forever |
| `testRequest(host, method, url, ...)` | in-process request through the resolver (like `server.testRequest`), for tests |

### Slug rules

Lower-case letters, digits and `-`; 1–63 chars; must start and end with a letter/digit;
`www`, `api`, `admin`, `control`, `t` and `_` are reserved so that subdomain/prefix URLs
never collide with conventional host names. Invalid and reserved slugs answer the same 404
as unknown ones.

## CLI (`coronet tenants ...`)

```
coronet tenants serve   --root=tenants --domain=localhost --mode=subdomain|prefix|both
                        [--http=127.0.0.1:8090] [--publicUrl=https://{slug}.example.com]
                        [--maxOpen=50] [--idleTimeout=600] [--queryTimeout=5000] [--cacheKb=8000]
                        [--maintenance=3600] [--control=127.0.0.1:8099] [--anonymousAuth=users]
                        [--dev] [--encryptionEnv=NAME]
coronet tenants create  <slug> [--root=..] [--publicUrl=..] [--superuser=email --password=pass]
coronet tenants list    [--root=..] [--json]
coronet tenants delete  <slug> --yes [--root=..]
coronet tenants migrate [--root=..]
```

- `serve` starts the multi-tenant host. Flags map onto `TenantHostConfig` (`--root`,
  `--domain`, `--mode`, `--http`, `--publicUrl`, `--maxOpen`, `--idleTimeout`,
  `--queryTimeout`, `--cacheKb`, `--maintenance`, `--dev`, `--encryptionEnv`; `--prefix`
  defaults to `/t/`). `--anonymousAuth` parses like `coronet serve`'s flag and calls
  `enableAnonymousAuth` inside the per-tenant configure chain, so it applies to every
  tenant. The start banner lists the mode, root, HTTP address, control address (or
  `disabled`) and an example tenant URL (`publicUrl` with `acme`, else the address-derived
  base).
- `--control=ADDR` starts the separate [control plane](#control-plane) on that address.
  It requires the `CORONET_CONTROL_TOKEN` environment variable; without it the process
  refuses to start (exit 1).
- `create <slug>` creates/bootstraps a tenant in `<root>/<slug>/` and prints its URL. With
  `--superuser` + `--password` it creates that superuser and prints `superuser created`;
  otherwise it creates an installer token and prints the installer URL. Invalid/existing
  slugs, missing passwords or validation failures exit 1.
- `list` prints `<slug>\t<open|closed|suspended>\t<url>` per tenant; `--json` prints
  `{"items":[{slug,open,lastUsed,url,suspended}]}` (same shape as `GET /tenants`).
- `delete <slug> --yes` evicts and deletes `<root>/<slug>/`; without `--yes` it refuses.
- `migrate` opens every tenant once (pending migrations run during bootstrap), closes the
  ones that were closed before, prints `OK <slug>` / `Failed <slug>: <error>` and exits 1
  if any failed.
- Library entry point mirroring `runCli`: `runTenantsCli*(cfg: TenantHostConfig,
  configure: TenantConfigure, cmdline = commandLineParams())` (and `execTenantsCli`, which
  returns the exit code instead of calling `quit`) so library users get the same commands
  with their per-tenant hooks. Plain `app.runCli()` only adds a hint to the main help text
  and delegates a leading `tenants` command to `runTenantsCli`; single-tenant commands are
  unchanged.

## Control plane

`src/coronet/tenants_control.nim` serves an operator JSON API on its **own listener**
(`coronet tenants serve --control=127.0.0.1:8099`), never on a tenant host or prefix.
Every endpoint except `GET /health` requires `Authorization: Bearer <token>` where the
token is read from `CORONET_CONTROL_TOKEN` and compared in constant time (`tools/security`
`equal`). Missing/wrong tokens answer `401` in PocketBase's error shape
`{data,message,status}`.

```sh
export CORONET_CONTROL_TOKEN=change-me
coronet tenants serve --root=/var/lib/coronet/tenants --domain=example.com \
  --mode=subdomain --http=127.0.0.1:8090 --control=127.0.0.1:8099 \
  --publicUrl='https://{slug}.example.com'

# no auth: liveness/counters
curl -s http://127.0.0.1:8099/health
# {"status":"ok","open":0,"total":0}

# list tenants
curl -s -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  http://127.0.0.1:8099/tenants
# {"items":[{"slug":"acme","open":true,"lastUsed":1767...,"url":"https://acme.example.com","suspended":false}]}

# create a tenant (201). Omit superuserEmail/Password to get an installerUrl
curl -s -X POST -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"slug":"acme","superuserEmail":"admin@acme.test","superuserPassword":"1234567890"}' \
  http://127.0.0.1:8099/tenants
# 201 {"slug":"acme","url":"https://acme.example.com"}
# without superuser fields: {"slug":"acme","url":"...","installerUrl":".../_/#/pbinstall/..."}

curl -s -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  http://127.0.0.1:8099/tenants/acme        # one item, 404 if missing
curl -s -X DELETE -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  http://127.0.0.1:8099/tenants/acme        # 204 (evict + remove dir)

curl -s -X POST -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  http://127.0.0.1:8099/tenants/acme/suspend   # 204
curl -s -X POST -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  http://127.0.0.1:8099/tenants/acme/resume    # 204

curl -s -X POST -H "Authorization: Bearer $CORONET_CONTROL_TOKEN" \
  http://127.0.0.1:8099/migrate
# {"ok":["acme","other"],"failed":[{"slug":"broken","error":"failed to open tenant ..."}]}
```

| Endpoint | Auth | Behaviour |
|---|---|---|
| `GET /health` | none | `{"status":"ok","open":N,"total":M}` (bootstrapped open tenants / tenant dirs) |
| `GET /tenants` | Bearer | `{"items":[{slug,open,lastUsed,url,suspended}]}` sorted by slug |
| `POST /tenants` | Bearer | body `{slug, superuserEmail?, superuserPassword?}` → `201 {slug, url, installerUrl?}`; `400` on invalid/existing slug, missing password/email pairing or superuser validation failure (rolls the new tenant back) |
| `GET /tenants/{slug}` | Bearer | one item; `404` if invalid/missing |
| `DELETE /tenants/{slug}` | Bearer | `204`, evicts and removes `rootDir/<slug>/`; `404` if missing |
| `POST /tenants/{slug}/suspend` | Bearer | `204`, evicts and writes `rootDir/<slug>/.suspended`; public URLs then answer 503 |
| `POST /tenants/{slug}/resume` | Bearer | `204`, removes the marker (idempotent); does not open the tenant |
| `POST /migrate` | Bearer | opens every tenant once (runs pending migrations), closes previously closed ones; `{"ok":[slug...],"failed":[{slug,error}]}` |

Errors use the same `{data,message,status}` JSON shape (unknown paths answer PocketBase's
404 shape). A suspended tenant's public requests answer `503 {"data":{},"message":"Tenant suspended.","status":503}` immediately, without opening it, on both subdomain and prefix URLs. The marker is a file, so suspension survives restarts;
`migrate` still opens suspended tenants (schema upgrades apply). The control listener must
stay private (loopback/VPN) and must never be exposed through the public reverse proxy.

## Closed-tenant maintenance

Cron jobs only tick while a tenant is open, so `TenantHostConfig.maintenanceIntervalSec`
(default `3600`, CLI `--maintenance=N`, `0` disables) runs a host-level maintenance loop
(checking at most once a minute) for closed tenants. On each pass, one tenant at a time
and only while fewer than `maxOpen` tenants are open:

1. Every closed, non-suspended tenant whose last maintenance is older than the interval
   (or that was never maintained) is opened once (`getOrOpen`). A suspended tenant is
   skipped entirely.
2. The system cleanup jobs run once: the same work as `__pbMFACleanup__`,
   `__pbOTPCleanup__` (`cleanupExpiredMFA` / `cleanupExpiredOTP`), `__pbLogsCleanup__`
   (`logsCleanup`) and `__coronetAnonymousCleanup__` (`runAnonymousCleanup`). If the
   tenant's `settings.backups.cron` expression (`__pbAutoBackup__`) matched at least one
   minute since the last maintenance, `runAutoBackup` runs too.
3. The pass writes the current Unix seconds to `rootDir/<slug>/.maintenance` and evicts
   the tenant. A missing marker counts as `0` (never maintained), so a new tenant's first
   pass runs the cleanups and, if auto-backup is configured, one auto-backup.
4. `await sleepAsync(0)` yields between tenants (requests are still handled between
   tenants; each tenant's jobs run synchronously). Failed opens are logged to stderr and
   skipped; the existing 30 s open backoff applies.

Open tenants keep using their normal cron scheduler; the maintenance loop only touches
closed tenants. `maintenancePass(host, nowUnix = -1)` is exported so tests and custom hosts
can invoke a pass directly.

## Limits and resource use

- **`maxOpen`** (default 50): when opening one more would exceed it, the least recently
  used **unpinned** tenant is evicted first; if all are pinned the request gets the 503
  "Too many active tenants" response. A tenant is **pinned** while it has realtime (SSE)
  clients, while any of its requests is in flight (stream responses count until the stream
  finishes) or while a backup/restore is running.
- **Idle close**: the 30 s sweep closes tenants idle longer than `idleTimeoutSec`
  (default 600; `<= 0` disables) that are not pinned. Data survives: the next request
  reopens the tenant transparently.
- **File descriptors**: each open tenant holds two WAL databases (~3 fds each plus
  mmaps) — about **6 fds per open tenant**, plus sockets. With the default
  `ulimit -n 1024`, keep `maxOpen` well below 150; the default 50 has comfortable margin.
- **Memory**: the per-tenant `sqliteCacheKb` default (8000 KiB ≈ 8 MB per connection,
  ~16 MB per tenant worst case) is a quarter of the single-tenant default; with the
  statement cache, collection caches and router, plan a few tens of MB per hot tenant.
- **Noisy neighbours**: handlers, hooks and DB calls run on one thread. One tenant's slow
  query blocks every tenant for that long — hence the much lower per-tenant
  `queryTimeoutMs` (5 s default instead of 30 s). A tenant with pending migrations also
  delays others while it opens. If you need real CPU isolation, run
  **process-per-tenant behind a reverse proxy** instead; both modes present the same API,
  so a tenant can move without SDK changes.
- **Rate-limit state** is per tenant but lost on eviction: an attacker can reset a
  tenant's limiters by making it idle-close. Set `idleTimeoutSec` above your strictest
  rate-limit window, or keep abusable tenants pinned (a realtime client does that).

## Token and data isolation

The per-database signing secrets make tokens non-portable between tenants: an auth token's
signature is `record.tokenKey || collection.authOptions.<tokenName>.secret`, and both the
collection secret (random at collection creation) and `tokenKey` live in that tenant's
`data.db`. Collection **ids are deterministic** (`pbc_<crc32(type+name)>`, so both tenants
resolve the same `collectionId` claim), and records can even share the same `id` — the
signature check still fails, so auth-refresh answers 401 and a file token from tenant A
does not open tenant B's protected files. This is covered by tests using two tenants with
identical superuser/user ids and emails (`tests/test_tenants.nim`).

**Never provision tenants by copying a template `data.db`** — a copy shares every
collection secret and every seeded `tokenKey`, making tokens valid across tenants. Always
create tenants with `createTenant` (bootstrap an empty dir), which is exactly why it never
copies anything.

Records, collections, settings, uploaded files, logs and realtime subscriptions are all
stored per data dir / per App, so the same tests verify they never leak between tenants.

## Per-tenant settings

Each tenant's admin can edit its own settings like on a standalone server. Notable
per-tenant cases:

- **S3**: a tenant can bring its own bucket (`settings.s3` / `settings.backups.s3` are
  per tenant). A shared operator bucket with per-tenant key prefixes is **not** possible
  with PocketBase's S3 settings (no prefix field); give each tenant its own bucket.
- **`appURL`**: set from `publicUrl` at creation time. Tenants created before
  `publicUrl` was configured keep the default — update them via their own settings API.
- **Email**: SMTP settings and templates are per tenant, but all tenants share one
  background mail worker thread: one tenant's slow SMTP server delays every tenant's mail.
- **Cron jobs** (auto-backups, OTP/MFA cleanup, log cleanup, DB optimize, DSL/anonymous
  crons) run **only while the tenant is open**. Closed-tenant maintenance (above) opens
  closed non-suspended tenants on an interval to run the cleanup jobs and due auto-backups;
  other crons (DB optimize, DSL crons) still wait for the next open.

## Restores

A backup restore (`POST /api/backups/{key}/restore`, done by a tenant superuser) swaps that
tenant's data directory and asks for a restart. In tenant mode the host **never re-exec
the process** (that would restart every tenant): instead it evicts just that tenant about
500 ms later — after the 204 response has been delivered — and the tenant's next request
reopens it, with `bootstrap()` completing the restore (opening the swapped-in `data.db`,
running pending migrations, reloading settings and collections). Other tenants keep
serving throughout; tests verify the restored data is what the next request sees.

## Prefix mode caveat: browser storage is per origin

localStorage is keyed by **origin**, not by path. In prefix mode two tenants on the same
origin share every storage key: the dashboard's `pocketbase_auth` (SDK auth store) and UI
keys (`nbColorScheme`, `pbLastActiveCollection`, ...) of tenant B overwrite tenant A's.
Tokens are still rejected cross-tenant, so it is not a security hole, but the UX breaks:
A's dashboard would send B's token and get 401. The same applies to end-user apps using the
JS SDK's default `LocalAuthStore` for two tenants on one origin — use separate auth-store
keys or separate origins.

**Subdomain mode avoids all of this** (separate origins, separate storage, absolute URLs
fine) and is the recommended mode. If you must use prefixes, prefer one browser session
per tenant, or wrap `new PocketBase(url, new LocalAuthStore("key_" + tenant))`-style
stores in your app.

## See also

- [Embedding Coronet](../library/embedding.md) — the single-app library API this builds on
- [Architecture](../internals/architecture.md) — the request resolver step
- [Backups](backups.md) — restore mechanics
- [Anonymous auth](anonymous-auth.md) — another Coronet extension, usable per tenant
