# Coronet

A backend in a single file, written in Nim and compatible with [PocketBase](https://pocketbase.io)'s
REST and realtime API: the official `pocketbase` JS SDK works with it unchanged.

- **SQLite** built into the binary (amalgamation vendored, no system library needed)
- **Collections** (base, auth, view) with 14 field types, API rules, indexes, and the PocketBase filter language
- **Auth**: password, OTP, MFA, OAuth2, email verification, password reset, email change, impersonation
- **Realtime** subscriptions over Server-Sent Events, with the same rule checks as the REST API
- **Files**: uploads, protected files with file tokens
- **Batch** transactional requests, **backups** and restore, **cron** jobs, request **logs**
- **Admin dashboard** (Vite + React + Bootstrap 5) built into the binary at `/_/`
- Usable as a **standalone server** or as a **Nim library** with your own routes, hooks and jobs

## Quick start

Requirements: Nim 2.4+. Node 20+ only if you change the dashboard (the built UI is committed).

```sh
nimble install -d          # nimcrypto, regex
nimble release             # ./coronet with the dashboard (rebuilds the UI first if npm is installed)

./coronet superuser upsert admin@example.com 'a-strong-password'
./coronet serve            # http://127.0.0.1:8090/_/  and  /api/
```

Data lives in `./data` (`data.db`, `auxiliary.db`, `storage/`, `backups/`). Change it with `--dir`.

### CLI

```
coronet serve [--http=127.0.0.1:8090] [--dir=data] [--origins=*] [--publicDir=public]
              [--indexFallback] [--dev] [--encryptionEnv=VAR]
coronet superuser upsert|create|update EMAIL PASSWORD
coronet superuser delete EMAIL
coronet migrate up | down [N] | history
coronet version
```

With no superuser yet, `serve` prints a one-time installer URL for creating the first one in the browser.

## Using it from JavaScript

```js
import PocketBase from 'pocketbase'

const pb = new PocketBase('http://127.0.0.1:8090')
await pb.collection('users').authWithPassword('alice@example.com', 'secret123')
const posts = await pb.collection('posts').getList(1, 20, { filter: 'published = true', expand: 'author' })
pb.collection('posts').subscribe('*', (e) => console.log(e.action, e.record))
```

## Using it as a Nim library

### Installing

Coronet is not in the nimble package registry yet. Install it straight from the git
repository, choosing one of:

- **Nimble from the git URL.** In your `.nimble` file:

  ```nim
  requires "https://github.com/nimcoronet/coronet#v0.1.1"
  ```

  or install it once with `nimble install "https://github.com/nimcoronet/coronet@#v0.1.1"`.
- **[Atlas](https://github.com/nim-lang/atlas)**: `atlas use https://github.com/nimcoronet/coronet`
  clones the repository into your workspace and puts its `src/` on the path.
- **Git submodule**: `git submodule add https://github.com/nimcoronet/coronet deps/coronet`, then
  add `switch("path", "deps/coronet/src")` to your `config.nims`.

SQLite and the stb image libraries are vendored under `src/coronet/vendor/` and compiled in, so
no system libraries are needed. Requires Nim 2.4+ (tested with 2.4.2). Compile your project
with `-d:ssl` if you need SMTP over TLS or HTTPS S3 endpoints (the repository's own `config.nims`
sets it; yours must too).

**The admin dashboard comes with it**, as with PocketBase's Go module: the built UI is committed
in `src/coronet/ui_dist/` and embedded at compile time, so `import coronet` serves the full
dashboard at `/_/` with no Node.js and no extra steps. Use `-d:coronetNoUi` to leave it out, or
`-d:coronetUiDir=/abs/path` to embed your own build.

### Usage

Import `coronet` and add your own code before calling `runCli` (or `serve`):

```nim
import std/[json, strutils]
import coronet

let app = newApp(AppConfig(dataDir: "data"))

# Custom route
app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/hello/{name}", proc (r: RequestEvent) =
    r.json(200, %*{"message": "Hello " & r.pathParam("name")}))
  e.next())

# Record hook, only for the "posts" collection
app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("slug").len == 0:
    e.record.set("slug", %e.record.getString("title").toLowerAscii.replace(" ", "-"))
  e.next())

# Cron job
app.cron.add("hello", "*/5 * * * *", proc () = echo "five minutes passed")

app.runCli()   # same commands as the coronet binary
```

The full program is in [`examples/custom`](https://github.com/nimcoronet/coronet/blob/main/examples/custom/main.nim)
(`nim c -r examples/custom/main.nim serve`).

Hooks follow PocketBase's model: every handler must call `e.next()` to continue the chain,
and can change the event or raise an `ApiError` to stop it. Record hooks run in this order:
`onRecordCreate` → validation → `onRecordCreateExecute` → `onRecordAfterCreateSuccess` (or
`...Error`). Inside a transaction, the after-success hooks run only once the outermost
transaction commits.

## Typed collections (DSL)

The optional `coronet/dsl` module lets library code declare collections in Nim and gets typed
records and helpers, with the same validation, hooks and normalization as untyped records:

```nim
import coronet, coronet/dsl

collection posts, base:
  title:     text(required = true, max = 200)
  tags:      select(["news", "tech", "life"], maxSelect = 2)
  author:    relation(users, maxSelect = 1)
  cover:     file(maxSelect = 1, thumbs = ["100x100"])
  published: bool
  created:   autodate(onCreate = true)
  listRule = ""
  viewRule = ""

var post = Post(title: "Hello", tags: @["news"], published: true)
app.save(post)
let found = app.findPost(post.id)                 # Option[Post]
let latest = app.findPosts(filter = "published = true", sort = "-created", limit = 10)
app.delete(post)
```

See the [DSL spec](DSL-SPEC.md) for the full syntax, field options and limits
(base/auth collections only; view collections stay untyped).

## Documentation for LLMs (`/llm.txt`)

Every server serves the complete documentation (the wiki plus the specs) as one nested Markdown
document at `/llm.txt` (also `/llms.txt` and `/llms-full.txt`), so coding agents can learn the
API from the running instance. It is built into the binary at compile time and contains no app
data. Turn it off or on at runtime in the admin UI under Settings > Application > "LLM
documentation" (the `llms.enabled` setting, on by default); when off, the paths answer 404.
Build with `-d:coronetNoDocs` to leave the docs out of the binary entirely.

## Not implemented yet

The JS hooks VM (`pb_hooks`; use Nim hooks instead). S3 storage is implemented but has only been tested against a fake S3 server, not a real bucket. See [DECISIONS.md](DECISIONS.md) and [Compatibility with PocketBase](wiki/internals/compatibility.md) for every known gap and divergence.

## Explore the documentation

- **User guide:** [Coronet wiki](wiki/Home.md) — the full guide, organized into the sections below.
- **Getting started:** [Quickstart](wiki/getting-started/quickstart.md), [installation](wiki/getting-started/installation.md), [command line](wiki/getting-started/cli.md), [configuration](wiki/getting-started/configuration.md), [deployment](wiki/getting-started/deployment.md).
- **Concepts:** [collections](wiki/concepts/collections.md), [fields](wiki/concepts/fields.md), [records](wiki/concepts/records.md), [API rules](wiki/concepts/api-rules.md), [filter syntax](wiki/concepts/filter-syntax.md), [authentication](wiki/concepts/authentication.md), [files](wiki/concepts/files-and-thumbnails.md), [realtime](wiki/concepts/realtime.md), [settings](wiki/concepts/settings.md), and more.
- **Web API:** [overview](wiki/api/overview.md), [records](wiki/api/records.md), [record auth](wiki/api/auth.md), [collections](wiki/api/collections.md), [files](wiki/api/files.md), [realtime](wiki/api/realtime.md), [batch](wiki/api/batch.md), [settings](wiki/api/settings.md), [logs](wiki/api/logs.md), [backups](wiki/api/backups.md), [crons](wiki/api/crons.md), [health](wiki/api/health.md), [SQL console](wiki/api/sql.md).
- **Admin dashboard:** [overview](wiki/admin-ui/overview.md), [collections](wiki/admin-ui/collections.md), [records](wiki/admin-ui/records.md), [settings](wiki/admin-ui/settings.md), [logs](wiki/admin-ui/logs.md), [development](wiki/admin-ui/development.md).
- **Nim library:** [embedding](wiki/library/embedding.md), [app lifecycle](wiki/library/app-lifecycle.md), [hooks](wiki/library/hooks.md), [routing](wiki/library/routing.md), [records](wiki/library/records.md), [collections](wiki/library/collections.md), [migrations](wiki/library/migrations.md), [DSL](wiki/library/dsl.md), [mailer](wiki/library/mailer.md), [filesystem](wiki/library/filesystem.md), [tools](wiki/library/tools.md).
- **Internals:** [architecture](wiki/internals/architecture.md), [database](wiki/internals/database.md), [request pipeline](wiki/internals/request-pipeline.md), [hooks](wiki/internals/hook-system.md), [testing](wiki/internals/testing.md), [PocketBase compatibility](wiki/internals/compatibility.md), [contributing](wiki/contributing.md).
- **Design & specs:** [architecture](ARCHITECTURE.md), [API spec](API-SPEC.md), [core spec](CORE-SPEC.md), [DSL spec](DSL-SPEC.md), [S3 spec](S3-SPEC.md), [UI spec](UI-SPEC.md), [decisions](DECISIONS.md), [feasibility audit](feasibility-audit.md).
- **PocketBase reference:** [records API](pocketbase-ref/01-records-api.md), [auth](pocketbase-ref/02-auth.md), [collections & fields](pocketbase-ref/03-collections-fields.md), [filter & search](pocketbase-ref/04-filter-search.md), [other APIs](pocketbase-ref/05-other-apis.md), [core app & CLI](pocketbase-ref/06-core-app-hooks-cli.md), [admin UI](pocketbase-ref/07-admin-ui.md).

Source code and issues: <https://github.com/nimcoronet/coronet> · Releases: <https://github.com/nimcoronet/coronet/releases>.

## Documentation site

This site is built with [MkDocs](https://www.mkdocs.org/) and the
[Material theme](https://squidfunk.github.io/mkdocs-material/) from the Markdown files under `docs/`,
and is deployed to GitHub Pages by the workflow in `.github/workflows/pages.yml`. Local preview,
navigation and deployment details are in [Documentation site](wiki/internals/docs-site.md).

## License

MIT, see [LICENSE](https://github.com/nimcoronet/coronet/blob/main/LICENSE). The vendored SQLite
amalgamation is public domain; the vendored stb libraries are public domain or MIT (dual licensed,
see the end of each header in `src/coronet/vendor/stb/`).
