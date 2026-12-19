# Coronet

[![CI](https://github.com/nimcoronet/coronet/actions/workflows/ci.yml/badge.svg)](https://github.com/nimcoronet/coronet/actions/workflows/ci.yml)

A backend in a single file, written in Nim and compatible with [PocketBase](https://pocketbase.io)'s
REST and realtime API: the official `pocketbase` JS and Dart SDKs work with it unchanged.

- **Docs:** https://nimcoronet.github.io/coronet/
- **JS/TS SDK:** [nimcoronet/js-sdk](https://github.com/nimcoronet/js-sdk)
  ([docs](https://nimcoronet.github.io/js-sdk/)), `npm install @nimcoronet/sdk`: the official PocketBase JS SDK plus
  anonymous auth, live queries, multi-tenancy helpers and retries
- **Kotlin/Android SDK:** [nimcoronet/kotlin-sdk](https://github.com/nimcoronet/kotlin-sdk)
  ([docs](https://nimcoronet.github.io/kotlin-sdk/)), works with both Coronet and PocketBase
- **PHP SDK:** [nimcoronet/php-sdk](https://github.com/nimcoronet/php-sdk)
  ([docs](https://nimcoronet.github.io/php-sdk/)), `composer require nimcoronet/php-sdk`, with a Symfony example app

- **SQLite** built into the binary (amalgamation vendored, no system library needed)
- **Collections** (base, auth, view) with 14 field types, API rules, indexes, and the PocketBase filter language
- **Auth**: password, OTP, MFA, OAuth2, email verification, password reset, email change, impersonation
- **Realtime** subscriptions over Server-Sent Events, with the same rule checks as the REST API
- **Files**: uploads, protected files with file tokens
- **Batch** transactional requests, **backups** and restore, **cron** jobs, request **logs**
- **Admin dashboard** (Vite + React + Bootstrap 5) built into the binary at `/_/`
- **JavaScript hooks** (`pb_hooks/*.pb.js`, opt-in, binary-only): PocketBase's JS hooks API subset on vendored QuickJS-ng
  (hooks, routes, middleware, `Record`/`Collection`, `$app`, `$apis`, `$security`, `$http`, cron, local `require`)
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
  requires "https://github.com/nimcoronet/coronet#v0.3.0"
  ```

  or install it once with `nimble install "https://github.com/nimcoronet/coronet@#v0.3.0"`.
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

The full program is in [`examples/custom`](examples/custom/main.nim)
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

The declaration generates:
- the object type `Post` with one typed field per declared field (`id`, plus auth fields and
  `created`/`updated` where applicable);
- `toPost(r: Record): Post`, `apply(r, p)`, `toRecord(p, app): Record`;
- `findPost(app, id): Option[Post]` (returns `none` when missing),
  `findPosts(app, filter = "", sort = "", limit = 0, offset = 0, params = nil): seq[Post]`,
  `save(app, p: var Post, uploads = ...)`, `delete(app, p)`;
- `postsCollection: DslCollection`, the declaration as data.

Autodate fields are read-only; passwords are write-only (empty means unchanged); file fields
hold stored file names and `save(..., uploads = {"cover": @[UploadedFile(...)]})` uploads new
files. Validation failures raise the normal `ValidationError`. Untyped `Record` access keeps
working for DSL collections too. Compile with `-d:coronetDslDebug` to print the generated code
for every declaration.

Each declaration registers a user migration `0000000000_dsl_<NNN>_<name>_<hash>` that calls
`syncDslCollection(app, postsCollection)` when the app bootstraps. If the collection does not
exist it is created like a new collection in the admin UI; if it exists, missing declared fields
are added while existing fields, rules and indexes are left untouched. A changed declaration
gets a new hash, so the new migration runs once; a field with a different type raises a
`ValueError`. Migrations never drop fields or data and have no down step.

See [`docs/DSL-SPEC.md`](docs/DSL-SPEC.md) for the full syntax, field options and limits
(base/auth collections only; view collections stay untyped).

## Documentation for LLMs (`/llm.txt`)

Every server serves the complete documentation (the wiki plus the specs) as one nested Markdown
document at `/llm.txt` (also `/llms.txt` and `/llms-full.txt`), so coding agents can learn the
API from the running instance. It is built into the binary at compile time and contains no app
data. Turn it off or on at runtime in the admin UI under Settings > Application > "LLM
documentation" (the `llms.enabled` setting, on by default); when off, the paths answer 404.
Build with `-d:coronetNoDocs` to leave the docs out of the binary entirely.

## Development

`make` wraps the common workflows (`make help` lists every target; the nimble tasks keep
working unchanged):

```sh
make dev                             # debug build + serve --dev on 127.0.0.1:8090 (DATA_DIR/HTTP/ARGS)
make test                            # all unit test suites (tests/test_*.nim; JOBS=N)
make test-one T=test_records         # one suite
make e2e                             # JS SDK comparison against a reference PocketBase binary
make test-all                        # unit + e2e + Dart + Kotlin smokes
make ui-dev                          # dashboard on :5173 (proxies /api to the `make dev` server)
make ui                              # rebuild the dashboard into src/coronet/ui_dist (commit it)
make release                         # optimized ./coronet
make dist                            # release binary dist/coronet-v<ver>-<os>-<cpu>
make docs                            # mkdocs build --strict
```

Docs:
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): runtime model, layout and conventions
- [`docs/CORE-SPEC.md`](docs/CORE-SPEC.md), [`docs/API-SPEC.md`](docs/API-SPEC.md), [`docs/UI-SPEC.md`](docs/UI-SPEC.md): module contracts
- [`docs/DECISIONS.md`](docs/DECISIONS.md): design decisions and known gaps
- [`docs/pocketbase-ref/`](docs/pocketbase-ref): notes on PocketBase's behaviour that Coronet follows

## Known limitations

S3 storage and S3 backups are tested against a fake S3 server in CI and passed once against a real Cloudflare R2 bucket (`tests/test_real_s3.nim`, opt-in). JavaScript hooks (`pb_hooks`) are an opt-in subset of PocketBase's API; see `docs/wiki/library/js-hooks.md`. See `docs/DECISIONS.md` and `docs/wiki/internals/compatibility.md` for every known gap and divergence.

## License

MIT, see [`LICENSE`](LICENSE). The vendored SQLite amalgamation is public domain; the vendored
stb libraries are public domain or MIT (dual licensed, see the end of each header in
`src/coronet/vendor/stb/`).
