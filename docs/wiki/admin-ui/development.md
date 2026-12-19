# Developing the dashboard

Source: `ui/package.json`, `ui/vite.config.js`, `ui/index.html`, `ui/src/main.jsx`, `ui/src/pb.js`, `ui/.oxlintrc.json`, `ui/src/pages/auth/ConfirmPasswordReset.jsx`, `src/coronet/apis/admin_ui.nim`, `src/coronet/apis/base.nim`, `src/coronet/cli.nim`, `coronet.nimble`, `README.md`

The admin dashboard is a Vite + React 19 single-page app written in plain JSX (no TypeScript) using Bootstrap 5.3 CSS/JS and `bootstrap-icons`, `react-router-dom` v7 with `HashRouter`, and the official `pocketbase` JS SDK (`^0.29.0`). `npm run build` produces `src/coronet/ui_dist/`, which the Nim compiler embeds into the binary at compile time and the server serves under `/_/`.

## Prerequisites and scripts

Requirements: Node 20+ and npm (per `README.md`). From `ui/`:

| Command | Behavior |
|---|---|
| `npm install` | Install dependencies. |
| `npm run dev` | Start the Vite dev server. |
| `npm run build` | Production build into `src/coronet/ui_dist/` (empties the directory first). |
| `npm run lint` | Run `oxlint`. The configuration enables `react/rules-of-hooks` as an error and `react/only-export-components` as a warning (allows constant exports). |
| `npm run preview` | Preview the built bundle with Vite. |

`npm run build` writes to `src/coronet/ui_dist/` (Vite `outDir: '../src/coronet/ui_dist'`), which is **committed**, like PocketBase's built `ui/dist`, so binaries and library users get the dashboard without Node.js. `ui/node_modules` is git-ignored by `ui/.gitignore` and the root `.gitignore`; Vite's `*.local` env files (for example `.env.local`) are ignored by `ui/.gitignore`.

## Development server and VITE_BACKEND_URL

`ui/vite.config.js`:

```js
export default defineConfig({
  base: './',
  plugins: [react()],
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    chunkSizeWarningLimit: 2000,
  },
  server: {
    port: 5173,
    proxy: {
      '/api': 'http://127.0.0.1:8090',
    },
  },
})
```

- Vite listens on port **5173**.
- Requests whose path starts with `/api` are proxied to `http://127.0.0.1:8090`. That is the backend a plain `npm run dev` expects unless you override the SDK base URL or change the proxy.
- `base: './'` makes all built asset URLs relative so the same bundle works when served under `/_/`.

The SDK client in `ui/src/pb.js` is constructed as:

```js
new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')
```

`ConfirmPasswordReset.jsx` also creates its own separate unauthenticated `PocketBase(import.meta.env.VITE_BACKEND_URL || '../')` client. `VITE_BACKEND_URL` is a Vite environment variable read at dev-server start/build time (normally via `ui/.env.local` or the shell environment); it is not read at runtime by the served app. Examples:

```sh
# Backend on default Coronet port 8090, using the Vite /api proxy:
cd ui && npm run dev

# Point the SDK at another server directly (e.g. 8091):
cd ui && VITE_BACKEND_URL=http://127.0.0.1:8091 npm run dev

# Production build with a fixed backend URL baked in:
cd ui && VITE_BACKEND_URL=http://127.0.0.1:8091 npm run build
```

When `VITE_BACKEND_URL` is an absolute URL, the browser makes cross-origin requests; the Coronet server's CORS middleware defaults to allowing `*` (configurable via `--origins`). When unset, `../` resolves relative to the app's location. Under `/_/` that is the Coronet server root; on the Vite dev server (`http://localhost:5173/`) it resolves to the Vite origin, so `/api/...` calls go through the Vite proxy. Remember that the dashboard uses hash routes (`http://localhost:5173/#/login`), not path routes.

The backend server can be built/run separately during UI development, for example:

```sh
nim c --hints:off -o:tmp/coronet-dev src/coronet_main.nim
./tmp/coronet-dev serve --http=127.0.0.1:8090 --dir=tmp/dev_data
```

## Building and embedding the UI

`coronet.nimble` tasks:

- `nimble ui`: `cd ui && npm install && npm run build`.
- `nimble release`: if `ui/node_modules` exists or `npm` is on `PATH`, runs `cd ui && npm install --silent && npm run build`, then builds the optimized single binary `./coronet` with `nim c -d:release --opt:speed -o:coronet src/coronet_main.nim`.

`src/coronet/apis/admin_ui.nim` embeds the built files at compile time:

- `const coronetUiDir {.strdefine.} = currentSourcePath().parentDir / ".." / "ui_dist"` — by default the repository's `src/coronet/ui_dist/`.
- `collectUiFiles` runs at compile time (`{.compileTime.}`): unless `-d:coronetNoUi` is defined, it walks `src/coronet/ui_dist/` recursively (`walkDirRec(relative = true)`), normalizes `\` to `/`, and embeds each file with `staticRead`. The resulting `(relativePath, content)` pairs are loaded into a runtime `Table[string, string]`. If the directory does not exist or is empty, the table is empty.
- Override the embedded directory with `-d:coronetUiDir=/abs/path/to/dist`.
- Skip embedding entirely with `-d:coronetNoUi`. The binary then serves a built-in HTML page explaining how to build the UI instead.
- Because files are read during compilation, **rebuild the Nim binary after every `npm run build`** for the embedded assets to change.

Build examples:

```sh
cd ui && npm run build
cd .. && nim c -d:release --opt:speed -o:coronet src/coronet_main.nim

# Alternative embed directory or no UI:
nim c -d:coronetUiDir=/abs/path/to/dist -o:tmp/coronet-custom src/coronet_main.nim
nim c -d:coronetNoUi -o:tmp/coronet-headless src/coronet_main.nim
```

## How the server serves the UI

`bindAdminUi(app)` (`src/coronet/apis/admin_ui.nim`) registers `GET /_/{path...}`. `registerApiRoutes` calls it after binding the API groups. The handler (`serveAdminUi`) behaves as follows:

1. Exact path `/_` (no trailing slash) answers **307 Temporary Redirect** to `/_/`, so relative asset URLs resolve correctly.
2. Reads path parameter `path` (URL-decoded by the router). If it is empty or ends with `/`, appends `index.html`.
3. If no UI files are embedded, responds `200` with the built-in `missingUiPage` HTML: "The admin UI was not embedded in this build. Run `cd ui && npm install && npm run build` and recompile."
4. If the exact relative path exists in the embedded table, serves it. If it starts with `assets/` but is missing, raises the standard 404 JSON error (`"The requested resource wasn't found."`).
5. Otherwise (SPA fallback) serves the embedded `index.html` with status 200 (useful for deep links; hash routing normally stays within `/_/`).
6. Content-Type is `mimeFromExt(extension)`; if that is empty or `application/octet-stream`, falls back to magic-byte `detectMime(content, name)`. For `text/*`, `application/javascript`, `application/json` and `image/svg+xml`, `; charset=utf-8` is appended when not already present.
7. Cache headers: files under `assets/` get `Cache-Control: max-age=1209600, stale-while-revalidate=86400` (14 days); everything else gets `Cache-Control: no-cache`.
8. Sets `X-Frame-Options: sameorigin` on the UI response (the global `securityHeaders` middleware also adds `X-XSS-Protection: 1; mode=block`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN`, and `Cross-Origin-Opener-Policy: same-origin` to all requests).
9. Writes the body with `e.blob(200, contentType, content)`.

The admin UI route itself requires no authentication, so the login screen and installer are reachable. All API endpoints used by the dashboard enforce their own authentication (most superuser-only).

The server prints the dashboard URL in the startup banner (`Dashboard: http://<addr>/_/`). With no real superuser, `serve` also prints an installer URL of the form `http://<addr>/_/#/pbinstall/<token>`; the installer token is a 30-minute non-refreshable auth token for the temporary `__pbinstaller@example.com` superuser (see [Architecture](../internals/architecture.md)).

## Notes for UI changes

- API calls go through the shared `pb` client and helpers in `ui/src/pb.js`; use `requestKey: null` or explicit unique request keys where obsolete-response cancellation is not desired (the pages generally pass explicit keys or `null`).
- Most API calls ignore aborts (`isAbort`) and use `handleApiError` so HTTP 401 clears the auth store and returns to `#/login`.
- Global preferences are stored in the `localStorage` keys listed in [Overview](overview.md#client-side-storage-keys). Clear them in the browser to reset dashboard state.
- The UI has no TypeScript types; run `npm run build` (and optionally `npm run lint`) before committing UI changes. A successful build writes the new bundle to `src/coronet/ui_dist/`; commit it together with the source change.
- For differences between the implemented dashboard and the earlier design notes in `docs/UI-SPEC.md` (for example unregistered confirmation routes and the limited use of `meta.hideControls`), see [Compatibility](../internals/compatibility.md).

## See also

- [Overview](overview.md)
- [Collections and the collection editor](collections.md)
- [Records](records.md)
- [Settings pages](settings.md)
- [Logs](logs.md)
- [Installation and building](../getting-started/installation.md)
- [Architecture](../internals/architecture.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
