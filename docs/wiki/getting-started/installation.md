# Installation and building

Source: `coronet.nimble`, `config.nims`, `src/coronet_main.nim`, `src/coronet/apis/admin_ui.nim`, `src/coronet/apis/llms.nim`, `src/coronet/dsl.nim`, `ui/package.json`, `ui/vite.config.js`, `tests/run_all.sh`, `tests/config.nims`

Coronet is a single Nim executable, `coronet`. It embeds SQLite (the amalgamation in
`src/coronet/vendor/sqlite/` is compiled into the binary) and, unless disabled, the built admin dashboard
(`src/coronet/ui_dist/` is read at compile time). This page covers requirements, nimble tasks, build flags and
how the dashboard is embedded.

## Requirements

| Requirement | Version / note |
|---|---|
| Nim compiler | **Nim 2.4** or newer (`coronet.nimble` declares `requires "nim >= 2.4.0"`; the vendored HTTP server is taken from the 2.4.2 stdlib). |
| Nim dependencies | `nimcrypto >= 0.7.0` and `regex >= 0.26.0` (declared in `coronet.nimble`). Install with `nimble install -d`. |
| SQLite | Not required on the system: the 3.55 amalgamation is vendored in `src/coronet/vendor/sqlite/` and compiled in. |
| Node.js / npm | Required only to build or develop the admin dashboard (`README.md` recommends Node 20+). Without Node you can build a binary without an embedded UI or embed a prebuilt directory. |
| UI dependencies | Declared in `ui/package.json`: Vite 8, React 19, Bootstrap 5.3, bootstrap-icons, react-router-dom 7, and the `pocketbase` JS SDK. |

The repository `config.nims` applies the project-wide compiler settings when building from the
repository root: `--mm:orc`, `-d:ssl`, `--path:"$projectDir/src"`, and
`--hint:XDeclaredButNotUsed:off`. `tests/config.nims` additionally points tests at `src/` and writes
test binaries to `tmp/testbin/`.

## Nimble tasks

| Task / command | What it runs | Purpose |
|---|---|---|
| `nimble install -d` | Standard nimble dependency install | Installs `nimcrypto` and `regex`. |
| `nimble test` | `bash tests/run_all.sh` | Compiles and runs every `tests/test_*.nim` suite. See [Contributing](../contributing.md). |
| `nimble ui` | `cd ui && npm install && npm run build` | Rebuilds the admin dashboard into `src/coronet/ui_dist/` (committed; commit the rebuilt files with UI changes). |
| `nimble release` | If `ui/node_modules` exists or `npm` is found: `cd ui && npm install --silent && npm run build`; then `nim c -d:release --opt:speed -o:coronet src/coronet_main.nim` | Builds the optimized single binary `./coronet` with the UI embedded. |
| `nimble dist` | Fails if `src/coronet/ui_dist/index.html` is missing; then `nim c -d:release --opt:speed -o:dist/coronet-v<version>-<os>-<cpu> src/coronet_main.nim` | GitHub release binary with the dashboard embedded. |

`ui/package.json` scripts are `dev` (Vite dev server), `build` (Vite build to `src/coronet/ui_dist/`), `lint`
(`oxlint`) and `preview`.

## Building

```sh
nimble install -d
nimble release
./coronet version      # Coronet v0.1.0
```

The equivalent manual sequence (the UI must be built *before* compiling Coronet because the UI is
embedded at compile time):

```sh
nimble install -d
cd ui && npm install && npm run build && cd ..
nim c -d:release --opt:speed -o:coronet src/coronet_main.nim
```

For a quick unoptimized build:

```sh
nim c --hints:off --warnings:off -o:tmp/coronet src/coronet_main.nim
```

`src/coronet_main.nim` is only:

```nim
## The `coronet` executable.
import coronet

when isMainModule:
  let app = newApp()
  app.runCli()
```

The nimble package sets `srcDir = "src"`, installs `coronet_main` under the binary name `coronet`
(`namedBin`), and installs files with the extensions `nim`, `c`, `h` (sources and vendored C) and
`html`, `js`, `css`, `svg`, `woff`, `woff2` (the built dashboard). Only `src/` is installed, which is
why the vendored C sources live in `src/coronet/vendor/` and the built dashboard in
`src/coronet/ui_dist/` (both since v0.1.1): library users get both with no extra steps. `docs/` is not
installed, so `/llm.txt` in library builds serves its short "not embedded" notice.

## Build flags

| Flag | Default | Effect |
|---|---|---|
| `-d:release` | off | Release mode; used by `nimble release` together with `--opt:speed`. |
| `--opt:speed` | off | Optimized code generation (used by `nimble release`). |
| `-d:coronetUiDir=/abs/path` | `../ui_dist` relative to `src/coronet/apis/admin_ui.nim`, i.e. `src/coronet/ui_dist/` | String define replacing the directory whose files are embedded as the admin UI. Use an absolute path. The directory is walked at compile time and each file is read with `staticRead`. If it does not exist, no UI is embedded. |
| `-d:coronetNoUi` | off | Skips UI embedding entirely. `GET /_/` still exists and answers `200` with a small HTML page saying the admin UI was not embedded and how to build it; `GET /_` still redirects `307` to `/_/`. |
| `-d:coronetDocsDir=/abs/path` | repo `docs/` | Directory read at compile time (`staticRead`) for `/llm.txt`, `/llms.txt`, `/llms-full.txt`; use an absolute path. Includes the wiki (Home order then unlisted pages), fixed specs (`ARCHITECTURE`, `CORE-SPEC`, `API-SPEC`, `UI-SPEC`, `S3-SPEC`, `DSL-SPEC`, `DECISIONS`) and `proposals/*.md`; excludes `pocketbase-ref/` and `queued/`. Missing/empty dir serves the short not-embedded notice. Rebuild after changing docs. |
| `-d:coronetNoDocs` | off | Embeds no docs (`buildLlmText` returns `""`); the three routes still answer `200` with a short not-embedded note when `llms.enabled` is true. |
| `-d:ssl` | on via `config.nims` | Enables TLS in the Nim standard library. Required for outbound SMTP STARTTLS/implicit TLS (the mailer otherwise raises `IOError: STARTTLS/implicit TLS requires compiling with -d:ssl`) and for HTTPS endpoints used by the S3 client (`std/httpclient`). If you compile outside the repository's `config.nims`, pass `-d:ssl` yourself. This flag does **not** make the Coronet HTTP server serve HTTPS; the server itself is plain HTTP only (see [Deployment](deployment.md)). |
| `-d:coronetDslDebug` | off | When using the optional typed-collections DSL (`import coronet/dsl`), prints the code generated for every `collection` declaration at compile time. |

The project was called NimBase before 2026-12-19. For one release the old flag names
(`-d:nimbaseUiDir`, `-d:nimbaseNoUi`, `-d:nimbaseDocsDir`, `-d:nimbaseNoDocs`, `-d:nimbaseDslDebug`)
are still accepted as deprecated aliases. `import nimbase` and `import nimbase/dsl` also still
compile, with a deprecation warning, and re-export `coronet` / `coronet/dsl`.

## Documentation embedding

`src/coronet/apis/llms.nim` serves `GET /llm.txt` (also `/llms.txt`, `/llms-full.txt`) from docs embedded at compile time with `staticRead` and assembled once on first use (relative links rewritten to `docs/...`, each page gets a `Path:` line; `pocketbase-ref/` and `queued/` excluded), controlled by `settings.llms.enabled` (default true; see [Settings](../concepts/settings.md#llms)). `-d:coronetDocsDir=/absolute/path` embeds another folder; `-d:coronetNoDocs` (or a missing dir) embeds nothing and serves a short notice `200` reply when enabled. Rebuild after editing docs. See [HTTP API overview](../api/overview.md#documentation-routes).

## Admin UI embedding

`src/coronet/apis/admin_ui.nim` computes:

```nim
const coronetUiDir {.strdefine.} = currentSourcePath().parentDir / ".." / "ui_dist"
```

At compile time `collectUiFiles` walks that directory and reads every file with `staticRead` (unless
`coronetNoUi` is defined). The files are served by `GET /_/{path...}`:

- `GET /_` redirects `307` to `/_/` so relative asset URLs resolve.
- A path ending in `/` or empty maps to `index.html`.
- Unknown non-asset paths fall back to `index.html` (SPA fallback); unknown `assets/...` paths
  return `404`.
- `assets/*` responses get `Cache-Control: max-age=1209600, stale-while-revalidate=86400`; other
  UI files get `Cache-Control: no-cache`. `X-Frame-Options: sameorigin` is set.
- HTML/JS/JSON/SVG content types get `; charset=utf-8` if missing.

Because the files are embedded with `staticRead`, rebuilding the UI does not affect an existing
binary: recompile Coronet after `npm run build`. For UI development see
[Developing the dashboard](../admin-ui/development.md).

The Vite config uses `base: './'` so the dashboard works under `/_/`, and its dev server on port
`5173` proxies `/api` to `http://127.0.0.1:8090`. The UI's SDK base URL is
`import.meta.env.VITE_BACKEND_URL || '../'` (relative to `/_/`, i.e. the same server).

## See also

- [Quickstart](quickstart.md)
- [Command line](cli.md)
- [Configuration and the data directory](configuration.md)
- [Deployment](deployment.md)
- [Developing the dashboard](../admin-ui/development.md)
- [Settings](../concepts/settings.md)
- [HTTP API overview](../api/overview.md)
- [Embedding Coronet](../library/embedding.md)
- [Contributing](../contributing.md)
