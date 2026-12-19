# Coronet admin UI

The dashboard served by Coronet at `/_/`: superuser login, collections and records, API rules,
logs, and settings (application, mail, storage, backups, crons, import/export).

It is a **from-scratch re-implementation** of the PocketBase dashboard, not a copy of it. Screens,
flows and wording follow PocketBase's admin UI, so anyone who knows PocketBase can use it.
The code, stack and some details differ (see below). The screen-by-screen reference it was built
from is `docs/pocketbase-ref/07-admin-ui.md`; the technical spec is `docs/UI-SPEC.md`.

## How it talks to the server

* All API access goes through the official **`pocketbase` JS SDK** (`src/pb.js`), exactly as
  any client app would. The dashboard is therefore also a working compatibility test: it can run
  against a real PocketBase server too.
* The SDK base URL is relative (`'../'`, or `VITE_BACKEND_URL` in dev) and Vite builds with
  `base: './'`. That means the UI makes no assumptions about the host and works behind a reverse
  proxy or a path prefix.
* Routing is hash based (`react-router-dom` `HashRouter`), for example
  `/_/#/collections?collection=posts`. The PocketBase-style deep links (`#/pbinstall/:token`,
  `#/confirm-password-reset/:token`, `#/confirm-verification/:token`,
  `#/confirm-email-change/:token`, also under `#/auth/...`) are supported.

## Development

```sh
npm install
npm run dev                                         # Vite on :5173, proxies /api to 127.0.0.1:8090
VITE_BACKEND_URL=http://127.0.0.1:8091 npm run dev  # or point at any Coronet/PocketBase server
npm run lint                                        # oxlint
npm run build                                       # outputs ../src/coronet/ui_dist/
```

The build goes to **`src/coronet/ui_dist/`, which is committed**, like PocketBase's Go module
commits its built `ui/dist`. That directory is embedded into the Coronet binary at compile time
(`src/coronet/apis/admin_ui.nim`) and installed with the nimble package, so the server binary and
library users get the dashboard without Node.js. **After changing anything in `ui/src`, run
`npm run build` (or `nimble ui` from the repo root) and commit the rebuilt `src/coronet/ui_dist/`
together with the source change.**

Build flags: `-d:coronetUiDir=/abs/path` embeds another build, and `-d:coronetNoUi` embeds nothing
(`/_/` then shows a short "not embedded" page).

## Differences from the PocketBase dashboard

### Stack

| | PocketBase dashboard | Coronet dashboard |
|---|---|---|
| Framework | Svelte | React 19 (plain JSX, no TypeScript) + Vite |
| Styling | Custom SCSS, IBM Plex fonts, Remixicon icons | Bootstrap 5.3 + Bootstrap Icons; a small `src/styles.css` |
| Rich text (`editor` fields) | TinyMCE | An HTML `<textarea>` with a preview in a sandboxed `<iframe>`. No WYSIWYG toolbar, media picker or paste cleanup. |
| Geo point fields | Leaflet map with OSM tiles and Nominatim address search | Plain longitude/latitude number inputs. No map, and no requests to third-party tile or geocoding services. |
| Logs chart | uPlot | Hand-written SVG chart (stats buckets are UTC hours) |
| Color scheme | Light / dark / auto, stored in `localStorage.pbColorScheme` | Light / dark / auto (Bootstrap `data-bs-theme`), stored in `localStorage.nbColorScheme` |
| Accent color (`meta.accentColor`) | Applied to the dashboard theme | Editable and saved in Settings → Application, but **not applied** to the dashboard's own theme (it keeps Bootstrap's primary color) |

### Missing compared to PocketBase

* **SQL console**: the page exists (`Settings → SQL`), but the server has no `POST /api/sql`
  endpoint yet, so it shows "not available on this server (404)".
* **API preview modal** (PocketBase's per-collection API docs): not implemented.
* **Auth providers tab** in the record editor (listing or unlinking a user's OAuth2 identities):
  not implemented.
* **Impersonation snippet**: JS SDK only, no Dart tab.
* **Apple client-secret generator** in the OAuth2 provider settings: the server lacks
  `POST /api/settings/apple/generate-client-secret`, so the modal asks you to paste a secret
  generated elsewhere.

### Coronet-only additions

* **Settings → Application → "LLM documentation (/llm.txt)"** toggles the server's
  `/llm.txt` docs routes (a Coronet-only `llms.enabled` settings key).

### Other details

* Browser storage keys differ from PocketBase's: `nbColorScheme`, `pbLastActiveCollection`,
  `pbPinnedCollections`, `pbColumns_<collectionId>`, `pbRecordsSearchHistory_<collectionId>`,
  `draft_<collectionId>_<recordId>`, `pbLogSuperuserRequests`, `pbLastTestEmail`,
  `pbSQLConsoleHistory`, and the SDK's own `pocketbase_auth`. Settings saved by the PocketBase
  dashboard in the same browser are not carried over.
* `meta.hideControls` is honoured as in PocketBase: collection controls are hidden and the
  record editor is locked.

The full list of server-side differences is in `docs/wiki/internals/compatibility.md`.
