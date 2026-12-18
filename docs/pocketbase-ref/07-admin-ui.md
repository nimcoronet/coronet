# 07 — PocketBase Superuser Dashboard (Admin UI) Reference

Source: `tmp/pocketbase/ui/src` + `tmp/pocketbase/ui/index.html`, PocketBase `v0.43.1` (`ui/.env:16`), JS SDK `pocketbase ^0.29.0` (`ui/package.json:14`).
Goal: rebuild the same dashboard in Vite + React + Bootstrap 5 with the same routes, screens, forms, modals, API calls, storage keys and edge-case behavior.

Conventions in this document:
- `UI` = `tmp/pocketbase/ui`.
- Citable paths are relative to the repo (e.g. `ui/src/router.js:155`).
- REST routes are from the JS SDK calls in the UI and cross-checked against `apis/*.go` route registrations.
- JSON snippets are realistic examples, not literal dumps.
- "UNVERIFIED" means behavior could not be confirmed from `ui/src`.

---

## 1. Runtime bootstrap, API client, global state

### 1.1 HTML shell

`ui/index.html:1-21`
- `<html lang="en">`, `<title>PocketBase</title>`, viewport meta.
- Loads global scripts in order:
  1. `/libs/shablon/shablon.iife.js` (`id="shablon-script"`) — reactive DOM templating library (`t`, `store`, `watch`).
  2. `/libs/uplot/uplot.css` + `/libs/uplot/uplot.iife.js` — logs chart.
  3. `/libs/prism/prism.js` with `data-manual` — syntax highlighting.
- `<noscript>PocketBase UI requires JavaScript to work.</noscript>`
- `<script type="module" src="/src/main.js">`.
- Assets: fonts IBM Plex Sans/Mono, Remixicon, images logo/favicon/oauth2 provider SVGs, libs TinyMCE/Leaflet/bootstrap-less CSS (`ui/public/**`, `ui/src/css/**`).

### 1.2 Module boot order and extensions

`ui/src/main.js:1-147`
1. Imports global CSS plus all modules that self-register on `window.app` (utils, mimeTypes, store, pb, base components, records, fields, collections, logs).
2. Wraps the global `t` proxy to emit `mount:<pbEvent>` / `unmount:<pbEvent>` DOM CustomEvents for elements with `pbEvent: "..."` (`main.js:82-109`).
3. Mounts `<main class="app [hide-controls]">` containing `appHeader()` and the reactive `app.store.page` (`main.js:111-125`).
4. Once `app.store._ready === true`, calls `initRouter()` (`main.js:127-134`).
5. Loads extension script `GET /_/extensions.js` (resolved via `app.pb.buildURL("/_/extensions.js")`) as module; on load or error sets `app.store._ready = true` (`main.js:136-147`). Extensions may mutate `app.routes`, `app.fieldTypes`, `app.collectionTypes`, `app.store.*`.

Bootstrap loader: `store.page` defaults to `<span class="loader lg m-auto" title="Loading plugins...">` until ready (`ui/src/store.js:17-21`).

### 1.3 PocketBase SDK client

`ui/src/pb.js:1-233`
- Client: `new PocketBase(import.meta.env.PB_BACKEND_URL, new LocalAuthStore("__pb_superusers__" + pathnameWithoutTrailingSlash))`.
  - Dev backend URL `http://127.0.0.1:8090`; prod relative `../` (`ui/.env:3`, `ui/.env.development:1`).
  - Auth persisted in localStorage under key `__pb_superusers__<currentPath>` (path without trailing slash; prevents collision when app hosted under subpath).
- Every request adds header `x-request-source: pbui` via `app.pb.beforeSend` (`pb.js:17-20`).
- On startup: if authStore valid, call `<collection>.authRefresh()` in background; on `401`/`403` cancel all requests and clear authStore. If token exists but invalid → clear (`pb.js:23-38`).
- `app.store.superuser = app.pb.authStore.record`; `authStore.onChange` updates store:
  - when record has id: triggers `loadCollections()`, `loadSettings()`, `loadOAuth2Providers()`.
  - when logged out: force-closes modals (`app.modals.close(null, true)`) and redirects hash to `#/login` unless already there (`pb.js:40-56`).
- Records service monkey-patch: every `pb.collection(idOrName)` instance wraps `create/update/delete` and asynchronously dispatches DOM events:
  - create → `record:create` (detail=record) + `record:save` (detail=record)
  - update → `record:update` + `record:save`
  - delete → `record:delete` with minimal `{id, collectionId, collectionName}` where `collectionId`/`collectionName` is the identifier passed to `collection()` (`pb.js:58-115`).
- File token helper `app.getFileToken(optCollectionIdOrName)` (`pb.js:117-182`):
  - returns `undefined` when given collection has no `file` field with `protected=true`.
  - Cached in `localStorage["pbLastFileToken"]`; refreshes when missing or `isTokenExpired(token, 60)`; deduplicates concurrent fetches; calls `POST /api/files/token` (`pb.files.getToken()`).
  - Cleared on logout. Used to append `?token=` to file URLs and backup download URLs.
- `app.checkApiError(err, showToast=true)` (`pb.js:203-233`):
  - ignores non-Error / aborted (`isAbort`).
  - shows error toast with `err.response.message || err.message || "Something went wrong!"` (if `showToast`).
  - if `response.data` non-empty → assigns `app.store.errors = response.data`.
  - on HTTP 401 → `cancelAllRequests()` + `authStore.clear()`.
  - status 0 logged to console.

### 1.4 Global reactive stores (`window.app.store`)

`ui/src/store.js:1-478`

| Field / method | Default | Purpose |
|---|---|---|
| `_ready` | false | bootstrap complete → router init |
| `superuser` | null | authStore record |
| `showHeader` | true | header visibility; settable by route layout |
| `page` | loader div | current rendered page |
| `mainLogo` / `headerLogo` | `images/logo.svg` / `images/logo_white.svg` | auth pages vs header |
| `favicon` | `""` | empty falls back to `favicon_prod.png` on https else `favicon.png` |
| `title` | `""` | page title; document.title = `[titleParts..., meta.appName].join(" - ")` |
| `_mediaColorScheme` | matchMedia | browser pref |
| `userColorScheme` | `localStorage.pbColorScheme || ""` | `"light"`, `"dark"`, or `""` = Auto |
| `activeColorScheme` getter | user override else media else light | sets `<html data-color-scheme>` |
| `errors` | null | API validation error map (used by global error watcher) |
| `creditLinks` | Docs, `PocketBase v0.43.1` | footer links |
| `headerLinks` | Collections, Logs, Settings | top nav |
| `settingsNavGroups` | System / Sync / Debug | settings sidebar |
| `predefinedAccentColors` | 6 colors | accent picker presets |
| `settings` | `localStorage.pbSettings` JSON | app settings cache |
| `isLoadingSettings` / `loadSettings()` | | `GET /api/settings` (`pb.settings.getAll`) with requestKey `appStore.loadSettings` |
| `collections` / `collectionScaffolds` | `[]` / `{}` | sorted by type then name |
| `isLoadingCollections` / `loadCollections(activeIdOrName)` | | parallel `pb.collections.getScaffolds()` (`GET /api/collections/meta/scaffolds`) + `pb.collections.getFullList()` (`GET /api/collections?perPage=...`); updates `_activeCollectionIdOrName` |
| `silentlyReloadCollections()` | | background `getFullList`, no error toast, updates only if JSON changed |
| `activeCollection` getter/setter | by id or name, falls back to first | string setter stores id-or-name |
| `addOrUpdateCollection(collection)` | | replace-by-id or push, re-sort |
| `oauth2Providers` / `loadOAuth2Providers()` | `[]` | `pb.collections.getAllOAuth2Providers()` (`GET /api/collections/meta/oauth2-providers`) |

Behaviors:
- On `hashchange`: clears `app.store.title` and `app.store.errors` (`store.js:244-248`).
- Title watch appends appName (`store.js:250-260`).
- Theme-color meta tag + CSS var `--accentColor` sync to `settings.meta.accentColor` (`store.js:262-277`).
- Favicon fallback (`store.js:279-294`).
- Color scheme saved to localStorage; broadcasts `{colorScheme}`; sets `data-color-scheme` attr; temporarily sets `--animationSpeed: 0` for 100ms to reduce flicker (`store.js:296-324`).
- Global validation-error renderer (`store.js:326-429`):
  - For every `[name]` element not `.no-error`, finds enclosing `.field-list`, `.fields`, or `.field`.
  - Looks up `getByPath(errors, name)`; if missing message but nested object, merges one level as `key: message` lines joined `\n`.
  - Adds `.error` on container, sets `data-error`, attaches input/change listener that clears validity/error and deletes path from `app.store.errors`.
  - `.inline-error` inputs use `setCustomValidity` + `reportValidity`; others append `<div class="field-help error generated-error" data-input-name=...>`.
- Cross-tab sync via `BroadcastChannel("tabsSync")`: propagates `collections`, `settings`, `colorScheme`; only broadcasts after non-empty initial values and only when JSON actually changes (`store.js:431-478`).
- `pbSettings` persisted to localStorage on change, including redacted `"******"` placeholders.

### 1.5 Utilities relevant to UI behavior

`ui/src/utils.js:1-1851`
- Prism grammar `pbrule` for rule/filter input highlighting (`utils.js:12-24`).
- Search normalization `normalizeSearchFilter(term, fallbackFields)` (`utils.js:1105-1137`):
  - trims; empty or no fallback → returns term.
  - if term contains `=`, `~`, `>`, `<` → treated as raw filter expression.
  - strips leading/trailing `"`, `'`, `` ` `` unless numeric/boolean.
  - otherwise builds `field1?~{:searchTerm}||field2?~{:searchTerm}...` using `app.pb.filter`.
- `displayValue`, `truncate`, `plainText`, `splitNonEmpty(',' )` / `joinNonEmpty(', ')`, `slugify` (special Cyrillic/Latin transliteration + non-word removal, spaces→delimiter), `sentenize`, `randomString(8)`, `randomSecret(30)` (crypto alphabet `-_0-9A-Za-z`), date helpers:
  - `toRFC3339Datetime` → `YYYY-MM-DD HH:mm:ss.nnnZ` in UTC (`replace("T"," ")` from `toISOString`).
  - `toLocalDatetime` → `YYYY-MM-DD HH:mm:ss.nnn` local.
  - `toDatetimeLocalInputValue` → `YYYY-MM-DDTHH:mm:ss` local for `<input type=datetime-local>`.
- `filterRedactedProps(obj, "******")` strips props whose value equals mask (`utils.js:201-213`), used before settings PATCH.
- `parseIndex` / `buildIndex` / `replaceIndexFields` / `replaceIndexColumn` (`utils.js:1659-1847`): parse/create SQLite `CREATE [UNIQUE] INDEX [IF NOT EXISTS] schema.idx ON table (col [COLLATE x] [ASC|DESC], ...) [WHERE expr]`; builder quotes identifiers, backticks schema/index/table, preserves expressions with `(` or space, default index name `idx_` + randomString(10), multi-column formatting with newlines.
- `hasCollectionChanges(old, new, withDeleteMissing)` (`utils.js:1486-1527`): compares all root props except `fields` JSON; then compares field ids: added/changed, and removed only when `withDeleteMissing`.
- `getAllCollectionIdentifiers(collection, prefix)` (`utils.js:1569-1602`): `id`, view query columns (rudimentary parser), all non-password/non-auth-tokenKey fields; geoPoint yields `.lon`, `.lat`; field `identifierExtractor` hook supported.
- `extractColumnsFromQuery` (`utils.js:1537-1560`): strips parenthesized groups, finds `select ... from`, splits commas, takes last token as alias, removes quotes/brackets.
- `sortedCollections` orders `_`-prefixed and system last; `sortedCollectionsByType` groups `auth`, `base`, `view` (`utils.js:1424-1476`).
- File type detection arrays: image `.png .svg .jpg .jpeg .jfif .jxl .gif .webp .avif`; video `.mp4 .avi .mov .3gp .wmv .webm`; audio `.aa .aac .m4v .mp3 .ogg .oga .mogg .amr`; document `.pdf .doc .docx .xls .xlsx .ppt .pptx .odp .odt .ods .txt`; archive `.zip .gz .tar .rar .7z`; icons map `ri-image-line`, `ri-movie-line`, `ri-music-2-line`, `ri-file-line`, `ri-file-zip-line` (`utils.js:1297-1390`).
- Fallback presentable field names in order: title,name,slug,email,username,nickname,displayName,label,subject,topic,message,heading,headline,header,caption,key,identifier,id (`utils.js:1397-1416`).
- `getApiExampleURL()` (`utils.js:879-903`): uses absolute SDK baseURL, else strips from `/_/` in current URL or `location.origin`; replaces `//localhost` with `//127.0.0.1`.
- Hash query helpers `getHashQueryParams` / `replaceHashQueryParams` (empty values remove param; `updateHistory` true=pushState, false=none, default replaceState) (`utils.js:928-1013`).
- localStorage history helpers `getLocalHistory(key, default)` JSON parse; `saveLocalHistory` removes on empty, string raw, objects JSON (`utils.js:1022-1056`).
- `bulkSelectRange(models, bulkSelected, currentModel, checked)` implements Shift+click contiguous selection using the last key in `bulkSelected` object (`utils.js:1267-1293`).
- Log levels map: `-4 DEBUG`, `0 INFO`, `4 WARN`, `8 ERROR`; `logDataFormatters.execTime` → `<n>ms` (`utils.js:1139-1164`).

---

## 2. Routing and layouts

`ui/src/router.js:1-164`
- Hash router; default `fallbackPath = "#/collections"` (`router.js:16`).
- Route registrations use `routeDefs[path]` where path contains router params like `{token}`; `route.query` values are arrays (`route.query.x?.[0]`), `route.params.token`; `route.regex`, `route.pattern`, `route.path` passed by router implementation (UNVERIFIED implementation is external/runtime).
- Layout wrappers:
  - `guestOnly`: if authStore valid and record.id → redirect hash `#/`; else `showHeader=false`, render page (`router.js:44-58`).
  - `superuserOnly`: if not valid/record.id → hash `#/login`; else `showHeader=true`, render page (`router.js:75-89`).
  - `blank`: no auth check, `showHeader=false` (`router.js:106-115`).

| Hash route | Guard/layout | Page module | Notes |
|---|---|---|---|
| `#/pbinstall/{token}` | guestOnly | `auth/pageInstaller` (lazy import) | first superuser / backup restore installer |
| `#/login` | guestOnly | `auth/pageSuperuserLogin` | identity/password or OTP/MFA |
| `#/request-password-reset` | guestOnly | `auth/pageRequestSuperuserPasswordReset` | |
| `#/auth/confirm-password-reset/{token}` | blank | `auth/pageConfirmPasswordReset` | |
| `#/auth/confirm-verification/{token}` | blank | `auth/pageConfirmVerification` | |
| `#/auth/confirm-email-change/{token}` | blank | `auth/pageConfirmEmailChange` | |
| `#/collections` | superuserOnly | `collections/pageCollections` | query: `collection`, `filter`, `sort`, `record` |
| `#/logs` | superuserOnly | `logs/pageLogs` | query: `logId`, `filter`, `superuserRequests` |
| `#/settings` | superuserOnly | `settings/application/pageApplicationSettings` | |
| `#/settings/mail` | superuserOnly | `settings/mail/pageMailSettings` | |
| `#/settings/storage` | superuserOnly | `settings/storage/pageStorageSettings` | |
| `#/settings/backups` | superuserOnly | `settings/backups/pageBackupsSettings` | |
| `#/settings/crons` | superuserOnly | `settings/crons/pageCronsSettings` | |
| `#/settings/export-collections` | superuserOnly | `settings/sync/pageExportCollections` | |
| `#/settings/import-collections` | superuserOnly | `settings/sync/pageImportCollections` | |
| `#/settings/sql` | superuserOnly | `settings/sql/pageSQLConsole` | |
| unknown / `#/` | — | fallback `#/collections` | guest-only redirects authenticated users to `#/` |

Router is re-initialized after extensions load (`main.js:127-134`, `router.js:119-125`).

---

## 3. Global shell, header, navigation, theme

### 3.1 App header

`ui/src/base/appHeader.js:1-150`
- Visible only when `_ready && showHeader && superuser.id` (`appHeader.js:3-5`).
- Left: logo link `#/` (`headerLogo`).
- Center nav from `store.headerLinks`:
  - Collections `#/collections` icon `ri-database-2-line`
  - Logs `#/logs` icon `ri-bar-chart-box-line`
  - Settings `#/settings` icon `ri-settings-3-line`
  - Active if `isActivePath(href)` (subpath match). External links open `_blank` with `noopener noreferrer`.
- Right:
  - Color scheme button (`title="Color scheme"`) opens popover `#color-scheme-dropdown` with Light (`light`, `ri-sun-line`), Dark (`dark`, `ri-moon-line`), Auto (`""`, `ri-subtract-line`); active item highlighted from `userColorScheme`.
  - User button shows `superuser.email` + caret, opens `#logged-user-dropdown`:
    - "Manage superusers" → `#/collections?collection=_superusers`
    - separator
    - "Logout" → `app.pb.authStore.clear()`.
- Active nav item scrolled into view on mount/hashchange (`appHeader.js:15-23`).

### 3.2 Settings sidebar

`ui/src/settings/settingsSidebar.js:1-54` + `store.js:77-125`
- Resizable `pageSidebar` (`aside.page-sidebar.settings-sidebar`, width persisted `pbPageSidebarWidth`), groups collapsible `<details open>`:
  - **System**: Application (`#/settings`, `ri-home-gear-line`), Mail settings (`#/settings/mail`, `ri-send-plane-2-line`), Files storage (`#/settings/storage`, `ri-archive-drawer-line`), Backups (`#/settings/backups`, `ri-archive-line`), Crons (`#/settings/crons`, `ri-time-line`).
  - **Sync**: Export collections (`#/settings/export-collections`, `ri-uninstall-line`), Import collections (`#/settings/import-collections`, `ri-install-line`).
  - **Debug**: SQL console (`#/settings/sql`, `ri-terminal-box-line`).
- Active matching uses exact path (`isActivePath(href, false)`).
- When `meta.hideControls=true`, CSS hides settings sidebar `Sync` group, collections sidebar "New collection", collection settings button (`ui/src/css/hideControls.css:1-7`).

### 3.3 Collections sidebar

`ui/src/collections/collectionsSidebar.js:1-273`
- Search input "Search collections..." filters case/space-insensitively over `name + id + type`; clear button; overview button (`ri-organization-chart`, tooltip "Collections overview") opens collections overview modal.
- Pinned collections persisted in `localStorage["pbPinnedCollections"]` as array of ids. Sections:
  - **Pinned** (if any);
  - **Collections** / "Others" (if pinned exist) — non-system;
  - **System** — collapsed unless search non-empty;
  - Each item button: type icon (`ri-folder-2-line` base, `ri-group-line` auth, `ri-table-line` view), name, warning icon when auth + `oauth2.enabled` + no providers; pin/unpin button (`ri-pushpin-line` / `ri-unpin-line`).
  - Click sets active collection by name; middle-click (`onauxclick`) opens `#/collections?collection=<name>` in new tab.
  - If ≥12 total visible items, list gets `.compact` class.
  - Auto-opens containing `<details>` and scrolls active item into view.
- Bottom: "New collection" button (`outline`, icon `ri-add-line`) opens collection editor with `{}` and onsave sets active collection by new id.
- Empty search result: "No collections found." + "Clear search".
- Sidebar responsive behavior in `pageSidebar` (`ui/src/base/pageSidebar.js:1-170`):
  - width from `localStorage["pbPageSidebarWidth"]`, dragline updates width & saves.
  - viewport ≤1000px: `.responsive-sidebar-btn` (menu icon) inserted before `.page-header .breadcrumbs`; toggles `.active`; outside click closes (if not inside `.page-sidebar`, `.app-header`, `.modal`).

### 3.4 Page footer & credits

`ui/src/base/credits.js:1-36`
- `<div class="credits">` with links Docs (`https://pocketbase.io/docs`) and `PocketBase v0.43.1` release page; external links open new tab.
- Collections page footer shows `Total: <n>` (loading class `faded`) + credits (`pageCollections.js:336-346`).
- Logs footer `Total: <n|...>` + credits (`pageLogs.js:164-177`); SQL footer time/rows + credits; settings pages show credits footer.

---

## 4. Shared UI primitives / behaviors

### 4.1 Modal system

`ui/src/base/modal.js:1-269`
- `app.modals.open(el)`: el must be in DOM; awaits `el.onbeforeopen(el)` (return `false` aborts); triggers `onafteropen` when ResizeObserver sees height > 0; remembers active element; initializes once; forces close on `popstate`; z-index = max(open modal z, 1000)+1; sets `data-modal-state="open"`.
- `app.modals.close(el=null, force=false)`: finds topmost open modal by z-index if el omitted; awaits `onbeforeclose(el, forceClosed)` unless force; returns if callback returns `false`; triggers `onafterclose` when height ≤0; sets `data-modal-state="close"`; restores focus then blurs after tick.
- Dismiss: Escape (unless `.manual` or event came from inside content? keydown on modal root), backdrop click when mousedown+touchstart and mouseup+touchend did not start inside, not `.manual`. `modalManualClass="manual"`, e.g. confirm dialog (`ui/src/base/confirm.js:60`).
- `app.modals.getTop()` returns topmost open modal.
- Focus: first `[autofocus]` inside modal else modal itself; `tabindex=-1`.

`ui/src/base/confirm.js:1-157`
- `app.modals.confirm(textOrElem, yesCallback, noCallback, settings={className, yesButton, noButton})`.
- Default width `sm`; buttons "No" (secondary, `btn lg block secondary`, col-sm-6) and "Yes" (warning, `btn lg block warning`).
- Both callbacks awaited; loading spinner on selected button; disabled both while busy; return `false` from callback keeps modal open; errors only console.log.
- `textOrElem`: string → centered `<h6>`; function(el) or node supported.
- Modal is manual (no backdrop/Escape close).

### 4.2 Toasts

`ui/src/base/toast.js:1-159`
- Container appended to body; new toasts prepended; auto-remove: info/success 3000ms, error 3500ms, custom `options.duration`; hover pauses timer, mouseout restarts; remove button (`ri-close-line`, title "Clear"); removal animation 300ms `.removing`.
- API: `app.toasts.info/success/error(textOrNode, {duration,key,type})`, `remove(key|node, animate=true)`, `removeAll()`.
- Deduplicated by `options.key || textOrElem` (replaces existing same key).

### 4.3 Dropdowns (native popover), keyboard nav, tooltips

- Dropdowns are `div.dropdown[popover="auto"|"hint"|"manual"]` toggled with `popovertarget`/`popoverTargetElement` attributes (`ui/src/base/select.js:179-231`, CSS `ui/src/css/dropdown.css`).
- `ui/src/base/dropdownKeyboardNav.js:1-104`: on popover open, registers keydown: ArrowUp/Down moves focus among `.dropdown-item:not([hidden]):not(.disabled)`, typing alphanumeric focuses the only input/textarea/select. Tracks source `data-popover-state`.
- Tooltips (`ui/src/base/tooltip.js:1-163`): single body-level `.pb-tooltip` popover manual; API helper `app.attrs.tooltip(textOrFunc, position="top", styleClass="")` attached to `aria-description`/description-like attr; positions `top|left|right|top-left|top-right|bottom|bottom-left|bottom-right`, clamps viewport, tolerance 5px.
- `autoAccordionOpenOnError` (`ui/src/base/autoAccordionOpenOnError.js:1-14`): capture `invalid` event opens containing `<details>` and re-calls reportValidity.
- `slide` (`ui/src/base/slide.js:1-38`): collapsible wrapper `.slide-block` toggling `.hidden`; adds `data-slide=1` after 200ms to avoid flicker.
- `sortable` (`ui/src/base/sortable.js:1-200`): HTML5 drag/drop single-level list; optional `handle` selector (e.g. `.sort-handle`); on drop calls `onchange(sortedList, fromIndex, toIndex)`; sets `data-sortable-child`, `data-dragstart`, `data-dragover`.
- `dragline` (`ui/src/base/dragline.js:1-123`): vertical resizer, mouse/touch, tolerance, callbacks `ondragstart/ondragging(e,diffX,diffY)/ondragstop`.

### 4.4 Select component

`ui/src/base/select.js:1-349`
- Props: `options [{value,label?,selected?}]`, `value`, `max` (selection count; default 1; ≤0 normalized to 1), `required`, `disabled`, `placeholder "- Select -"`, `noItemsFoundText`, `searchThreshold=6`, `before/after` elements, `onchange(selectedOpts)`.
- Single/multiple display pills with remove icon (hidden when disabled or single+required); clicking option toggles; when max reached selecting another drops oldest; single closes dropdown; dispatches bubbling native `change` CustomEvent for error clearing.
- Search box appears when options.length ≥6; filters option text case/space-insensitively after 100ms debounce; clear button; "No items found".
- `value` can be array or single; capped to max, warns and writes truncation back.

### 4.5 Searchbar + search history

`ui/src/base/searchbar.js:1-128`
- Form `.fields.searchbar`; optional history button (left addon); single-line code editor with language `pbrule`; placeholder; autocomplete.
- Submit button "Search" appears only when `local.value !== props.value` (i.e., dirty); "Clear" button clears and submits.
- Enter triggers submit (single-line hidden submit).
- `searchHistoryButton` (`ui/src/base/searchHistoryButton.js:1-155`): localStorage key `historyKey`, max 15 items, newest first, deduped, removes empties; dropdown "Search history" with recent searches; empty hint "Your recent searches will show up here."; per-item x removes; click selects & submits; middle-click opens new tab with `?filter=<query>` (param configurable via `openInNewTabParam`). History persisted via `saveLocalHistory`.

### 4.6 Code editor / rule field / code blocks

`ui/src/base/codeEditor.js:1-541`
- contenteditable plaintext-only div + Prism highlight overlay (overlay disabled if content >850 chars or unknown language → `plain`), placeholder via `data-placeholder`.
- Props: `language` default js, `singleLine`, `required`, `disabled`, `name`, `autocomplete` array or function(prefix), `oninput/onfocus/onblur`.
- Autocomplete after 50ms input debounce: word characters `[\p{Alphabetic}\p{Number}_@:."'{}]`; suggestions filtered unless array of objects `{value,label}`; skips if no suggestions or only exact match; dropdown rendered in body positioned under caret, flips above if overflow, closes on scroll/resize/Escape/outside blur; Enter/Tab accept active; ArrowUp/Down navigate.
- Shortcuts: Ctrl/Cmd+L select line, Ctrl/Cmd+D select word; Tab inserts `\t` (Shift+Tab dedents one char) when multiline; Escape blurs multiline; singleLine Enter clicks hidden submit button.
- `codeBlock` (`ui/src/base/codeBlock.js:1-78`): readonly Prism highlighted `<code>`, normalizes whitespace, Ctrl/Cmd+A selects content, optional footnote; fallback language js.
- `codeBlockTabs` (`ui/src/base/codeBlockTabs.js:1-96`): tab buttons + code block; `historyKey` persists active index in localStorage (read on mount, written on change). Used for SDK/curl tabs with `historyKey="pbLastSDK"` and response status tabs.
- `ruleField` (`ui/src/base/ruleField.js:1-165`):
  - value `null` = locked ("Superusers only" label shown next to label; placeholder overlay "Unlock and set custom rule" button with `ri-lock-unlock-line`).
  - unlocked editor language `pbrule`; right toggle "Set superusers only" (`ri-lock-line`) only when `nullable` (default true, MFA rule sets false). Locking stores previous value; unlocking restores prev or `""`.
  - default placeholder "Leave empty to grant everyone access..."; dispatches custom `change` with detail new value; wrapper `name` attr for error mapping.

### 4.7 Other base helpers

- `refreshButton` (`base/refreshButton.js:1-71`): button `btn transparent secondary circle rotate-btn`, tooltip "Refresh", rotates via `data-rotate` on click; optional custom tooltip/class.
- `colorPicker` (`base/colorPicker.js:1-143`): native `<input type=color>` + preview output (text color via CSS `lch` contrast) + predefined colors dropdown; value lowercased; 50ms debounce on input; optional required/disabled.
- `copyButton` (base/copyButton.js:1-61): copies value (string or function), icon changes to `ri-check-double-line` for 500ms, tooltip "Copy"/"Copied", prevents click propagation.
- `formattedDate` (base/formattedDate.js:1-54): full mode shows local datetime primary + raw UTC string secondary; short mode shows `YYYY-MM-DD` + time; tooltip full local datetime + IANA timezone; empty renders `.missing-value`.
- `filePreviewModal` (base/filePreviewModal.js:1-120): resolves URL (string/promise/fn) on open; image → `<img>`, other → `<object data=...>` with fallback "Cannot preview the file."; footer filename button opens new tab (re-resolves URL; norel), Close. Extensions determine `<img>` vs `<object>`.
- `uploadedFileThumb` (base/uploadedFileThumb.js:1-86): for local File, generates 100×100 JPEG/dataURL thumbnail via canvas for image extensions else type icon.
- `recordFileThumb` (records/recordFileThumb.js:1-150): image thumbs loaded with concurrency semaphore max 10 (pending/processing), request token via `app.getFileToken(collectionId)`, URL `pb.files.getURL(record, filename, {thumb:"100x100", token})`; clicking: previewable types (image/audio/video/pdf) open file preview modal; else download. Tooltip "Preview <name>" or "Download <name>".

---

## 5. Auth / guest screens

### 5.1 Superuser login — `#/login`

`ui/src/auth/pageSuperuserLogin.js:1-424`
- Page title "Superuser login". Centered wrapper `.wrapper.sm`, logo, title with optional step counter `(current/total)`.
- On mount `loadAuthMethods()` → `pb.collection("_superusers").listAuthMethods()` (`GET /api/collections/_superusers/auth-methods`).
  - On 401 with existing token: clears authStore and retries once.
  - `totalSteps = 1`; if `mfa.enabled && otp.enabled` then `+2` (OTP request + auth), so password step shows Next.
- Form selection:
  - loading → loader lg.
  - `authMethods.password.enabled && !mfaId` → password form.
  - else if `authMethods.otp.enabled`: `!otpId` → request OTP form; else auth with OTP form.

Password form:
- Identity field: label sentenized `identityFields.join(" or ")` (without trailing dot), input `name=identity`, type `email` only when sole identity field is `email` else `text`, `required`, autofocus; prefilled from hash query `demoEmail`.
- Password field `name=password`, type toggles password/text with eye button (tooltip Show/Hide password), prefilled from `demoPassword`.
- "Forgotten password" link → `#/request-password-reset`.
- Submit button text "Next" if totalSteps>1 else "Login", loading state, disabled while submitting.
- Submit: `pb.collection("_superusers").authWithPassword(identity, password)` (`POST /api/collections/_superusers/auth-with-password` with `{identity,password}`).
  - success: remove all toasts, clear errors, set hash `#/`.
  - 401: set `mfaId = err.response.mfaId`; if sole identity field email → prefill otpEmail and auto `requestOTP`; else if identity regex email `/^[^@\s]+@[^@\s]+$/` prefill otpEmail only.
  - 400: toast error "Invalid login credentials.".
  - other: global error handler.
- Note MFA flow: after 401 with mfaId, selects OTP forms; `authWithOTP` sends `mfaId`.

OTP request form:
- Email input `name=email` type email required autofocus.
- Button "Send OTP" (`ri-mail-send-line`).
- Submit: `pb.collection("_superusers").requestOTP(email)` (`POST .../request-otp`): sets `otpId` and `lastOTPId`; clears toasts/errors. On HTTP 429 resets `otpId = lastOTPId` then global error handler (429 message from server likely "You've send too many OTP requests, please try again later.").

OTP auth form:
- Info text "Check your `<email>` inbox and enter below the received One-time password (OTP)."
- OTP Id input `name=otpId`, required, placeholder lastOTPId, bound to otpId; on change empty → lastOTPId.
- One-time password input `name=password`, password toggle, required.
- Button "Login" (`ri-arrow-right-line`), link button "Request another OTP" resets otpId+password (returns to request OTP form).
- Submit: `authWithOTP(otpId || lastOTPId, password, { mfaId })` (`POST .../auth-with-otp`), success clears toasts/errors and hash `#/`.

### 5.2 Forgotten superuser password — `#/request-password-reset`

`ui/src/auth/pageRequestSuperuserPasswordReset.js:1-92`
- Title "Forgotten superuser password"; logo; text "Enter the email associated with your account and we'll send you a recovery link:".
- Email input `name=email`, type email, required, autofocus; button "Send recovery link" (`ri-mail-send-line`), loading state.
- Calls `pb.collection("_superusers").requestPasswordReset(email)` → `POST /api/collections/_superusers/request-password-reset` body `{email}`.
- Success replaces form with green alert `.alert.success`: `Check <strong>email</strong> for the recovery link!`; always shows "Back to login" → `#/login`.

### 5.3 Installer/first superuser — `#/pbinstall/{token}`

`ui/src/auth/pageInstaller.js:1-268`
- Reads token param; `getTokenPayload(token)` must have `type == "auth"` and not expired, otherwise toast error "The installer token is invalid or has expired." and hash `#/`.
- Title "Setup your PocketBase instance"; logo.
- Intro: "Create your first superuser account in order to continue:".
- Form fields:
  - Email (`name=email`, type email, required, autofocus, autocomplete off)
  - Password (`name=password`, min HTML 10, required, toggle) + help "Recommended at least 10 characters."
  - Password confirm (`name=passwordConfirm`, required, toggle)
- Submit button "Create superuser and login" disabled while busy (`isSubmitting || isUploading`).
- Submit sequence:
  1. `pb.collection("_superusers").create({email,password,passwordConfirm}, {headers:{Authorization: token}})` — `POST /api/collections/_superusers/records` with installer JWT in Authorization.
  2. `pb.collection("_superusers").authWithPassword(email,password)`.
  3. hash `#/`.
- Alternate: "Or initialize from backup" label button (`ri-upload-cloud-line`) + hidden file input accept `.zip`.
  - On file select confirm modal: "Note that we don't perform validations for the uploaded backup files. Proceed with caution and only if you trust the file source.\n\nDo you really want to upload and initialize \"<file>\"?".
  - Confirm: `pb.backups.upload({file}, {headers:{Authorization: token}})` (`POST /api/backups/upload`, multipart `file`) then `pb.backups.restore(file.name, {headers:{Authorization: token}})` (`POST /api/backups/{key}/restore`), toast info "Please wait while extracting the uploaded archive!", wait 3s, redirect `window.location.href="#/"`. Errors handled by checkApiError. Cancel resets file input.

### 5.4 Confirm password reset — `#/auth/confirm-password-reset/{token}`

`ui/src/auth/pageConfirmPasswordReset.js:1-169`
- Token payload must have `email` and `collectionId`, else toast error "Invalid or expired password reset token." and redirect `#/`.
- Title "Confirm password reset"; logo.
- Uses separate `new PocketBase(app.pb.baseURL)` client (no auth store interference) for `collection(tokenPayload.collectionId).confirmPasswordReset(token,newPassword,newPasswordConfirm)` → `POST /api/collections/{collectionId}/confirm-password-reset` `{token,password,passwordConfirm}`.
- Form: text "Type your new password for **email**:"; New password (`name=password`, required, autofocus, autocomplete new-password, toggle); New password confirm (`name=passwordConfirm`, same); submit "Set new password". Success shows success alert: "The password was successfully changed." / "You can go back to sign in with your new password.".

### 5.5 Confirm verification — `#/auth/confirm-verification/{token}`

`ui/src/auth/pageConfirmVerification.js:1-112`
- Token validation requires `email` + `collectionId`; else toast "Invalid or expired verification token." and redirect `#/`.
- On mount auto-confirm with new client: `confirmVerification(token)` → `POST /api/collections/{collectionId}/confirm-verification` `{token}`.
- States: loader "Please wait..."; success alert "Successfully verified **email**."; resend success alert "Please check your email for the new verification link."; failure alert danger "Invalid or expired verification token." + "Resend" button.
- Resend calls new client `requestVerification(tokenPayload.email)` → `POST /api/collections/{collectionId}/request-verification` `{email}`; errors via toast/global and resendSuccess false.

### 5.6 Confirm email change — `#/auth/confirm-email-change/{token}`

`ui/src/auth/pageConfirmEmailChange.js:1-130`
- Token validation requires `newEmail` + `collectionId`; else toast "Invalid or expired email change token." and redirect `#/`.
- Title "Confirm email change".
- Text "Type your password to confirm changing your email address to **newEmail**:".
- Password input `name=password` required autofocus toggle; button "Confirm new email".
- Calls new client `confirmEmailChange(token,password)` → `POST /api/collections/{collectionId}/confirm-email-change` `{token,password}`. Success alert: "The email was successfully changed." / "You can go back and sign in with your new email address.".

---

## 6. Collections & records screen — `#/collections`

`ui/src/collections/pageCollections.js:1-349`

### 6.1 URL state and lifecycle

- Initial active collection: `route.query.collection[0]` || `localStorage["pbLastActiveCollection"]`; setter stores id.
- Page data: `reset` (refresh key), `suggestReset`, `activeRecordIdOrModel` from `route.query.record[0]`, `sort` from `route.query.sort[0]`, `filter` from `route.query.filter[0]`, `totalCount`, `isTotalCountLoading`.
- Sync hash query (`replaceHashQueryParams`):
  - on active collection change: sets `collection=<name>`, clears filter/sort and pushes history when changed;
  - on filter/sort change: updates `filter`/`sort` (empty removed), replaceState;
  - on active record modal: sets `record=<id>`; clears when modal closes/empty; force-closes previous modal before opening record preview (view collections) or record upsert (others).
- Persist active collection id in `localStorage["pbLastActiveCollection"]`.
- Document title = active collection name or "Collections".
- On mount, if collections not loading, `silentlyReloadCollections()`; listens `record:create` (+1 total) and `record:delete` (−1 total) for active collection; unmount cancels unique request key and removes listeners.
- Total count: `pb.collection(activeCollection.name).getList(1,1,{requestKey: uniqueId, filter: normalizedFilter, fields:"id"})` with normalized search over non-hidden fields; result.totalItems; errors only console.warn; abort-safe.
- Header:
  - breadcrumbs "Collections" / active collection name.
  - Secondary buttons (if active): "Collection settings" circle button (`ri-settings-3-line`) opens collection editor with callbacks (`ontruncate` refresh list, `onsave` set active for new or refresh list); refresh button (warning-colored when `suggestReset`, tooltip adds "(list changed)").
  - Primary buttons: "API preview" (`ri-code-s-slash-line`) opens API preview modal; "New record" (`ri-add-line`) hidden for view collections, opens record upsert modal.
- Empty states: loader if loading collections and no active; "Select collection from the sidebar." if collections exist else "No collections found.".
- Search bar: `recordsSearchbar` placeholder "Search term or filter...", disabled until collection; history key `pbRecordsSearchHistory_<collectionId>`; autocomplete only current collection identifiers (`requestKeys:false, collectionJoinKeys:false`); submits new filter (pageData.filter).

### 6.2 Records table/list

`ui/src/records/recordsList.js:1-840`
- Page size **40** (`perPage=40`, line 6).
- Load request (`recordsList.js:146-153`):
  - page = 1 on reset else lastPage+1.
  - `pb.collection(collection.name).getList(page, 40, {requestKey: uniqueId, skipTotal:1, filter: normalizedFilter, sort: normalizedSort, expand: relExpands.join(",")||undefined, fields: undefined})`.
  - `normalizedFilter` = normalizeSearchFilter(filter, non-hidden field names).
  - `relExpands` = names of all non-hidden `relation` fields (eager first-level expand).
  - Sort normalization:
    - only single field sort matching `/^([\+\-])?(\w+)$/`.
    - if no valid visible field: default `-@rowid` for non-view, undefined for view.
    - if relation field: expand sort to relation's presentable fields joined by comma, keeping prefix sign; file presentable fields deprioritized (sorted last); if no explicit presentable, first match in fallbackPresentableProps.
- Append/replace records by id (`pushOrReplaceObject`), yielding every 15 items for 20ms. On `result.page==1` clears list and bulk selection; clears `suggestReset`.
- `canLoadMore` = last page item count ≥ 40; "Load more" button at bottom calls loadRecords(false); disabled/loading.
- Table columns:
  - Bulk select checkbox (disabled while loading, header selects/deselects all current records; row checkbox with Shift+click range selection using `utils.bulkSelectRange`; clicking checkbox cell stops row select).
  - One column per field that has a `view` renderer; skip `verified` column for `_superusers` collection.
  - Column header: icon (`ri-key-line` if primaryKey else field icon), field name, clickable sort: default toggles `-field`, if already `-field` switches to `+field`; classes `sort-handle asc|desc`; calls `onchange(filter,sort)` (page updates hash).
  - Hidden columns controlled by `columnsPreferences` (localStorage `pbColumns_<collectionId>` JSON map fieldId→bool; absent = `!field.hidden`); columns dropdown (`ri-more-2-line`, title "Toggle columns"), hidden when ≤1 field; lists every field with `view` excluding primaryKey and auth `tokenKey`; checkbox switch per field.
  - Last meta arrow cell (`ri-arrow-right-line`).
- Rows: focusable `tr` (`tabIndex=0`, Enter/Space selects), row key `recordRid` recomputes when first onUpdate autodate field/collection.updated/field keys/reset changes.
- Row `view` receives `{short:true, record, field}`.
- Empty state: "No records found." skeleton while loading; button "New record" hidden when filter or view collection; "Clear search" visible when filter set.
- Bulk bar appears when selected >0: "Selected **N** record(s)", "Reset" (deselect all), "Delete" (not for view; confirm "Do you really want to delete the selected records?"), "JSON" download.
  - Delete selected: sequential batches of **100** `pb.collection(name).delete(id)` concurrently per batch (`DELETE /api/collections/{name}/records/{id}`); error → checkApiError, clear selection, reload page 1; on success success toast "Successfully deleted N record(s).".
  - Download selected: JSON array (or single object when 1) without `expand`; filename `<collection>_<id>.json` or `<n>_<collection>_records.json`.
- Realtime-ish local event handling (`record:save` / `record:delete`):
  - save for same collection: if record absent reload page 1; if active filter or sort field value changed set `suggestReset=true`; merge new data into local record.
  - delete: remove from selection and rows; after 100ms reload page1 if no records left or collection has cascadeDelete self-relation.
- Columns preferences persisted via `saveLocalHistory` only after initialization and when collection id present.
- On unmount cancel request, clear delete timer, unwatch, remove document listeners.

### 6.3 Record editor modal (create/update) — `app.modals.openRecordUpsert`

`ui/src/records/recordUpsertModal.js:1-1470`

Open signature: `openRecordUpsert(collection, record=null, modalSettings)`; resets `app.store.errors`; returns early if collection has no id; callbacks `onbeforeopen/onafteropen/onbeforeclose/onafterclose/onsave(record,isNew)/ondelete/onduplicate/ontokensreset/onpasswordresetsend/onverificationsend`.

State/derived:
- `originalRecord`, `record`, `isLoading`, `isSaving`, `isLocked` (set from `settings.meta.hideControls` for existing records), `activeTab` = `main` | `authProviders`, `initialDraft`.
- `isNew` = empty origin id; `isAuthCollection` = type auth; `isSuperusersCollection` = name `_superusers`; `showTabs` = existing auth collection and not `_superusers` (tabs "Account"/"Main" + "Auth providers").
- `excludedFields` = `["id"]` + for auth: `email,emailVisibility,verified,password,tokenKey` (handled separately).
- Record hashing ignores `expand`, and ignores `password/passwordConfirm/tokenKey` for auth; `hasChanges` also true if auth password/passwordConfirm non-empty.
- Draft autosave: key `draft_<collectionId>_<recordId||"">` in localStorage, value serialized record hash; watches `recordHash` after load and saves when `hasChanges`, deletes when clean; quota errors logged and draft deleted. Draft alert shown when previous draft exists, differs from current, no current changes: "The record has previous unsaved changes." + "Restore draft" + discard x.
- On open: load record (`getOne(recordId)` → `GET /api/collections/{name}/records/{id}` with requestKey `upsert_load_<id>`), merging into existing record obj; on error toast/global errors + close. New record uses passed object (e.g. `{}` or prefilled from relation picker).
- Close: blocked while loading/saving; if changes → confirm "You have unsaved changes. Do you really want to discard them?" (Yes, discard → delete draft & close; No keeps open).
- Header: title "Create/Edit **collection** record"; for existing record "More options" dropdown:
  - Auth-only before separator: if not verified & has email & not superusers → "Send verification email" (`POST .../request-verification` {email} after confirm "Do you really want to send verification email to <email>?"; success toast, callback); if has email → "Send password reset email" (`requestPasswordReset(email)` after confirm; success toast, callback); "Impersonate" opens impersonate modal; "Reset issued tokens" (confirm "Do you really want to reset all issued tokens for the selected auth record?", yesButton "Reset all tokens"; PATCH record with `tokenKey:autogenerate` `""` if tokenKey field has autogeneratePattern else random secret length max or 2*min/50; refreshes autodate fields locally; toast "Successfully reset all tokens for the selected record.").
  - "Copy JSON" (redacts expand & auth sensitive fields; toast "Record copied to clipboard!").
  - non-view: "Duplicate" (if changes confirm discard; clones original, id="", applies field `onrecordduplicate`, clears draft, re-inits modal), separator, "Delete" (confirm "Do you really want to delete the selected record?" yesButton "Delete record"; `DELETE .../records/{id}`; success toast; closes modal).
- Auth-provider tab (existing non-superuser auth only):
  - On mount `pb.collection("_externalAuths").getFullList({filter: 'collectionRef="<collectionId>" && recordRef="<recordId>"'})`.
  - Loading skeleton; empty "No external auth providers found."; items show provider logo/display name, "ID: <providerId>", unlink x button → confirm "Do you really want to unlink the <name> provider?" yesButton "Unlink" → `DELETE /api/collections/_externalAuths/records/{id}` + toast + reload.
- Main form grid (inert while loading/saving):
  - Primary key field input rendered by pk field type (id text, disabled on existing records).
  - Auth fields block:
    - **Email**: type email `name=email`, required per field; addon toggle button `Public: On|Off` toggling `record.emailVisibility`; help text.
    - **Password** (custom, not the password field type): on existing record switch "change password" (hidden for new); if toggled off deletes `password`/`passwordConfirm` and clears errors. Password + Confirm inputs (`type=password`, `name=password`/`passwordConfirm`, autocomplete new-password, required when new or change enabled); inputs omitted from record when blank. Help from password field `help`. Link "Generate and set random password" creates randomSecret(20), fills both, copies to clipboard, info toast "Generated and copied random password to clipboard.". Toggle auto-enables if password fields or errors present.
    - **Verified** (not superusers): uses bool field input; on change when differs from original shows confirm `Do you really want to manually change the verified account state from "X" to "Y"?` with yesButton `Yes, verify|unverify` and No reverts record value.
  - Divider `<hr>` before regular fields for auth collections.
  - Regular fields: every field type with `input` except excluded names, rendered in `collection.fields` order; hidden fields get class `hidden-field-blur` unless the listing columns preference enabled that field. Field input receives `{collection, originalRecord, record, field}`.
- Footer: "Close"; if locked show "Unlock to save" (`ri-lock-unlock-line`, sets isLocked false); otherwise Save button (`Create`/`Save changes`) loading state, disabled while form disabled/no changes; save-options chevron dropdown: "Save and continue (Ctrl+S)" and "Reset form".
- Ctrl/Cmd+S while modal is topmost triggers `save(false)`; TinyMCE forwards Ctrl/Cmd+S keydown to target.
- Save:
  - Builds payload from record keys except `expand` and `@@`-prefixed, unwraps `__raw`, undefined→null; runs each field's `onrecordsave` hook (json validates stringified JSON; file strips `@@filesToDelete`).
  - `POST /api/collections/{name}/records` for new or `PATCH /api/collections/{name}/records/{id}` existing (multipart if File present).
  - On success: delete draft; update original+record (replace for new, object-assign for update and strip internal keys/password on auth); call `onsave(record,isNew)`; clear errors; success toast `Successfully created/updated <collection> "<id>".` key `recordSave`; close unless save-and-continue.
  - On error (not abort): checkApiError(err,false) populates field errors + error toast `err.message || "Failed to save record."` key `recordSave`.

### 6.4 Auth record impersonate modal

`ui/src/records/recordImpersonateModal.js:1-203`
- Title "Generate nonrenewable auth token for **email or id**". Form field "Token duration (in seconds)" number min 0 placeholder `Default to the collection settings (<authToken.duration>s)`.
- Generate: `pb.collection(collection.name).impersonate(record.id, duration)` → `POST /api/collections/{name}/impersonate/{id}` `{duration}` returns `{token, record}`; stores token.
- On success shows green alert with token + copy button and SDK code tabs (JS SDK `pb.authStore.save(token, null)`, Dart SDK `pb.authStore.save(token, null)` — literal code templates in `recordImpersonateModal.js:120-169`), footer buttons "Generate token" hidden, "Generate new one" resets token/duration. Close disabled while loading; onbeforeclose returns !isLoading.

### 6.5 Record preview modal (view collections)

`ui/src/records/recordPreviewModal.js:1-235`
- Requires record.id and collectionId or collectionName else toast error "Failed to load record.".
- On open preloads passed record, expands non-hidden relation fields, calls `getOne(recordId, {requestKey: "record_preview_<id>", expand: rels})` on `collectionName || collectionId`; error closes modal after toast/global error.
- Header "`<collection> record preview`", More options dropdown "Copy JSON" (strips expand; toast "Record copied to clipboard!").
- Content table rows for every field except `password`: th field name, td rendered by field view (short:false) or `displayValue(value,1000)`.
- Footer "Close" and "Download JSON" (`<collectionName>_<id>.json`, expand stripped), loading state.

### 6.6 Relation records picker modal

`ui/src/records/recordsPickerModal.js:1-485`
- Defaults: `collection`, `selectedIds`, `maxSelect=1`, `btnText="Set selection"`, `onselect(records)`.
- State records per page **50**; request key `listRelationPickerRecords`.
- On load selectedIds: batch of 100 OR filter `id="id1"||id="id2"...` via `getFullList({filter})`; preserve selected order; prepend selected records to list when no search; `data.selected` = ordered records.
- List load: `getList(page,50,{filter: normalizeSearchFilter(search, allCollectionIdentifiers), skipTotal:1, sort: collection.type!="view" ? "-@rowid" : ""})`; infinite scroll within modal (on scroll/resize: when distance to bottom ≤100 and canLoadMore (last page size==50), load next page); dedupe by id; if no search prepend selected.
- Header: collection name; searchbar (history key standard per collection, autocomplete identifiers); "+" button opens new record modal for same collection.
- Row: click toggles selection; selected icon `ri-checkbox-circle-fill txt-success` vs `ri-checkbox-blank-circle-line`; recordSummary; edit pencil button opens record upsert modal. On maxSelect reached newly selected pushes and drops oldest.
- Selected panel: "Selected (N of max M)"; draggable sortable list of labels with remove x (order matters and is returned by onselect). Note `data.selected` starts from selectedIds order.
- Footer: Close; hidden copy-pasted file thumb selector referencing undefined variables (`data.selectedFile`, `data.activeCollectionFileFields`) — effectively always hidden (`recordsPickerModal.js:429-462`, dead code); primary button `btnText` disabled only while loading collection, invokes `onselect(selected)`; if callback returns false keep open else close.
- Reacts to `record:save` (updates selected/records and reload) and `record:delete` (toggles selection off, removes, reload).

### 6.7 Record file picker modal

`ui/src/records/recordFilePickerModal.js:1-443`
- Used by TinyMCE media picker; defaults `btnText="Insert"`, `fileTypes: []`, `onselect(selectedFile)` where selectedFile = `{record, name, thumb}`.
- Collections selectable: non-view collections having ≥1 non-protected `file` field, sorted by name; last selected persisted in `pbLastRecordFilePickerCollection`; fallback first.
- Request key `listFilePickerRecords`; page size **100**.
- Search filter: normalized search (fallback all collection identifiers) AND `(<fileField1>:length>0||<fileField2>:length>0)`; `getList(page,100,{skipTotal:1, sort: collection.type!="view" ? "-@rowid":""})`; load more.
- Grid/list of every file from active file fields filtered by `settings.fileTypes` (matching `getFileType`); images show `<img>` with lazy `files.getURL(record,name,{thumb:"100x100"})` (no token — only public files); others show file type icon. Selection `.success`; tooltip file name.
- Header: collection dropdown button (loading state), searchbar, "+" add record button opens record upsert.
- Empty: loader while loading; "No records with selectable files found." or `No "<type>", ... files found.`; Clear search if filter.
- Footer: Close; if selected file is image show thumb select options: Original size (""), `100x100 thumb`, plus each field `thumbs` entry labelled `<thumb> thumb` (dropdown select); Insert button disabled if loading or no selection, calls onselect(selected); if false keeps open, else closes.
- Reacts to record:create/delete reload and selection update.

### 6.8 Record summary hover/popover

`ui/src/records/recordSummary.js:1-219`
- Renders `.label.record-summary` with presentable fields (collection fields with `presentable=true`, sorted by field `summaryPriority` ascending; file has -1; if none uses first fallbackPresentableProps match). Each value uses field view `short:true` with same `meta`; up to 3 values in fallback.
- Eye icon `ri-eye-line` hover (100ms delay) shows manual popover `.record-summary-dropdown` appended to icon:
  - header link "Edit relation record" (opens `#/collections?collection=<collectionName>&record=<id>` new tab) + close x.
  - `<pre class="record-json">` JSON of ordered props (`collectionId`, `collectionName`, then field names), values truncated at 27 chars recursively.
- Leaves hide after 150ms.

---

## 7. Collection editor modal — `app.modals.openCollectionUpsert`

`ui/src/collections/collectionUpsertModal.js:1-996`
- Signature `openCollectionUpsert(collection={}, modalSettings)` with callbacks `onsave(collection,isNew)`, `ondelete`, `onduplicate`, `ontruncate` plus modal hooks. Resets `app.store.errors`.
- `app.collectionTypes` (`collectionUpsertModal.js:32-55`):
  - `base`: icon `ri-folder-2-line`, tabs `Fields`, `API rules`.
  - `view`: icon `ri-table-line`, tabs `Query`, `API rules`.
  - `auth`: icon `ri-group-line`, tabs `Fields`, `API rules`, `Options`.
- New collection: clones `collectionScaffolds.base` (from `GET /api/collections/meta/scaffolds`), adds default fields `created` (autodate onCreate) and `updated` (autodate onCreate+onUpdate) (`collectionUpsertModal.js:108-131`).
- State: originalCollection/collection deep copies; `hasChanges` JSON compare; `canSave = !isSaving && (isNew || hasChanges)`; error tab indicators scan `.modal-content [data-tab] .error`.
- Header:
  - Title "Create collection" or "Edit **name** collection".
  - Existing collection More options: "Copy JSON" (copies pretty JSON, toast "Collection copied to clipboard!"); "Duplicate" (discard confirm if changes; clones with id="", system=false, name+`_duplicate`, clears created/updated, deletes field ids, index names get 3 random chars suffix and tableName=new name; invokes onduplicate, re-init form); separator; Truncate (hidden for view; confirm requires typing collection name, UI copy button; `pb.collections.truncate(name)` → `DELETE /api/collections/{name}/truncate`, callback ontruncate, toast, returns; confirm closes); Delete (hidden for system; confirm requires typing collection name; `pb.collections.delete(name)` → `DELETE /api/collections/{name}`; remove from store.collections, callback, toast; closes modal).
  - Name input `name=name`, required, placeholder `e.g. posts`, slugified on input/watcher, autofocus for new; disabled for existing system collection; label appends `(system)`.
  - Type dropdown button `Type: Base/Auth/View collection`; disabled unless new. Changing type merges target scaffold with existing collection (`Object.assign(scaffold, current)`), deletes field errors, syncs fields/indexes with scaffold: keeps scaffold system fields merged with old system fields, appends non-system fields, drops scaffold indexes & indexes referencing missing fields, merges new scaffold indexes, rewrites index tableName (`collectionUpsertModal.js:727-795`).
  - Tabs header with error icon.
- Tab body content lazy/conditional by tab; footer:
  - "Close"; raw errors warning icon with tooltip "Raw errors:\n<JSON>" when errors; "Create"/"Save changes" button loading; save options dropdown "Save and continue (Ctrl+S)" + "Reset form" (restore original, clear errors).
- Close: if saving return false; if no changes close; else confirm "You have unsaved changes. Do you really want to discard them?".
- Ctrl/Cmd+S saves-and-continues (blurs active input first to trigger onchange).
- Save flow:
  1. `confirmSave(close=true)` checks canSave, opens collection changes confirmation (below).
  2. `save`: payload = deep copy collection with fields marked `@toDelete` removed; `pb.collections.create(payload)` (`POST /api/collections`) if new or `pb.collections.update(originalId,payload)` (`PATCH /api/collections/{id}`); then reload scaffolds via `getScaffolds`; update original/collection/store; call onsave; toast success `Successfully created/updated collection "<name>".` key `collectionSave`; clear errors; close if close=true. Errors: checkApiError(err,false) no toast + error toast `err.message || "Failed to save collection."` key collectionSave (field errors populate form).
- Collection changes confirmation modal (`ui/src/collections/collectionChangesConfirmationModal.js:1-350`):
  - Detects: collection rename, renamed fields (same id, different name), deleted fields (`@toDelete`), multiple→single conversion (old maxSelect>1, new maxSelect==1, for select/relation/file), changed API rules only when protocol is `https:` (listRule/viewRule; + create/update/delete non-view; + manageRule/authRule auth), and conflicting OIDC hosts (`oidc`,`oidc2`,`oidc3` authURL host changed and existing `_externalAuths` records found via `getFirstListItem(filter collectionRef=<id> && provider=<name>)`).
  - If existing collection and any need confirmation: centered modal "Do you really want to save the collection changes?" with warning alert about references/data deletion and list of each change:
    - renamed collection/fields old→new labels; deleted fields; multiple→single note "(will keep only the last array item)"; API rules old/new (`null (superusers only)` or `""`); conflicting OIDC host warning + link to `#/collections?collection=_externalAuths&filter=collectionRef="<id>" && provider="<name>"`. Buttons "Yes, save changes" / default No. Otherwise directly calls yesCallback.

### 7.1 Fields tab

`ui/src/collections/collectionFieldsTab.js:1-82`
- Sortable list of fields with a registered `settings` renderer (excludes primaryKey? includes all with settings; password excluded from add menu but existing auth password field has settings).
- Each field rendered by `app.fieldTypes[field.type].settings({field, originalCollection, collection, originalField, fieldIndex})` with drag handle `.sort-handle`; reorder updates `collection.fields`.
- "New field" button (`addCollectionFieldButton.js:1-104`): dropdown lists all `app.fieldTypes` except `password` (and only those with settings): Plain text (`ri-text`), Rich editor (`ri-edit-2-line`), Number (`ri-hashtag`), Bool (`ri-toggle-line`), Email (`ri-mail-line`), URL (`ri-link`), Datetime (`ri-calendar-line`), Autodate (`ri-calendar-check-line`), File (`ri-image-line`), Relation (`ri-mind-map`), Select (`ri-list-check`), JSON (`ri-braces-line`), Geo point (`ri-map-pin-2-line`).
  - Adds `{id:"", name:<unique(type or type2...)>, type, system:false, hidden:false, presentable:false, required:false, __focus:true}`. Inserts before trailing autodate fields (i.e., after last non-autodate field) when non-autodate, else append. Focuses/selects name input.
- Field card via `fieldSettings` (`ui/src/base/fieldSettings.js:1-440`):
  - `<details class="accordion record-field-settings field-type-<type> [deleted]">`; summary has drag handle `ri-draggable`, type icon (tooltip `<type> (system)` if system), name input `fields.<index>.name` required, slugified live (non-ASCII transliterated, invalid chars removed, spaces→`_`); disabled if marked deleted or system; labels: Required (success), Hidden (danger) or Presentable (info).
  - Settings gear button (`ri-settings-3-line`, tooltip "Field options", red if field has error) toggles open; deleted fields hide gear and show Restore button (`ri-restart-line`, removes `@toDelete`).
  - Duplicate/Remove via "More options" (`ri-more-line`) popover: Duplicate clones JSON with id="", system=false, name=`<name>_copy` uniquified (numeric suffix counter), primaryKey=false, removes `@toDelete`, opens details, inserts after current field. Remove: existing field (has id) marked `@toDelete=true` (name restored to original name when deleted); new unsaved field removed immediately. System fields cannot be removed/duplicated? (showDuplicate hidden if settings.showDuplicate false; system hides Remove).
  - Watchers: renaming field updates matched index columns via `replaceIndexColumn` (only if no other non-deleted field has old name) and auth `passwordAuth.identityFields`; toggling hidden turns off presentable (info toast "The field cannot be presentable if hidden."); immutable `required` for `id` and auth `password`/`tokenKey` (info toast); immutable `hidden` for `id` and auth `password`/`tokenKey`/`email` (info toast).
  - Footer always shows Presentable checkbox (disabled if hidden; tooltip "Whether the field should be preferred in the Superuser UI relation listings (default to auto)."); Hidden checkbox (`Hide from the JSON API response and filters.`); More options button.
  - All form inputs named `fields.<index>.<prop>` to match server validation errors.
- Indexes under fields tab:
  - Header "Unique constraints and indexes (N)"; sortable list of SQL index strings.
  - Each index chip button (`label.handle success` or `danger error` with error tooltip) shows `Unique:` prefix if parsed unique then comma-joined column names; click opens index modal.
  - "New index" chip (`ri-add-line`) opens index modal with empty index.
  - `indexUpsertModal.js:1-273`: popup "Create index"/"Update index". Unique switch; SQL code editor required `name=indexes.<originalIndexPos>` with placeholder ``e.g. CREATE INDEX idx_test on <collection> (created)``; preset column chips (all non-deleted non-id collection fields) toggle columns in parsed index (preserving unique/table/where); Save "Set index" disabled unless ≥1 parsed column; replaces existing index or appends; clears index error path; Delete icon (existing only) confirms "Do you really want to remove the selected index from the collection?" and splices index. Closing removes modal.

### 7.2 Rules tab

`ui/src/collections/collectionRulesTab.js:1-275`
- Info line "All rules follow the PocketBase filter syntax and operators." with external link and toggle "Show available fields"/"Hide available fields".
- Available fields alert shows:
  - record identifiers from `getAllCollectionIdentifiers(collection)`
  - `@request.headers.*`, `@request.query.*`, `@request.body.*`, `@request.auth.*`
  - `@collection.ANY_COLLECTION_NAME.*`
  - example rule: `@request.auth.id != "" && <dateField> > "2022-01-01 00:00:00.000Z"` if date/autodate field exists, else `@request.auth.id != ""`.
- Rule fields (all `ruleField` with autocomplete `collectionAutocompleteKeys(collection, word)`, disabled if original collection system, tooltip "System collection rule cannot be changed."):
  - `listRule` label "List/Search rule"
  - `viewRule` label "View rule"
  - For non-view: `createRule` (with info icon when non-null: "The main record fields hold the values that are going to be inserted in the database."), `updateRule` (info tooltip explains main record = old values, `@request.body.*` = new), `deleteRule`.
- Auth-only extra section:
  - Toggle button "Additional auth collection rules" (expanded initially if `manageRule !== null || authRule !== ""`).
  - `authRule` label "Authentication rule" placeholder empty, `ruleField` with `nullable=true`; help explains pre-auth rule, `verified = true` example, empty = allow any account, "Set superusers only" disables auth entirely.
  - `manageRule` label "Manage rule"; help explains additional to create/update rules granting superuser-like management (password without old, verified/email edits).

### 7.3 View Query tab

`ui/src/collections/collectionViewQueryTab.js:1-194`
- "Query caveats" dropdown list: no `*` columns; must have unique `id` column or `(ROW_NUMBER() OVER()) as id`; aliases valid field names e.g. `MAX(balance) as maxBalance`; combined/multi-spaced expressions wrapped in parentheses e.g. `(MAX(balance) + 1) as maxBalance`; UNION supported if entire query wrapped as subquery.
- Field "Select query" with validity state icons (`ri-error-warning-fill` invalid / `ri-checkbox-circle-fill` valid) and code editor language `sql`, required, `name=viewQuery`, autocomplete keyword list: SELECT, FROM, WHERE, LEFT JOIN, INNER JOIN, ON, AS, GROUP BY, HAVING, ORDER BY, ASC, DESC, LIMIT, OFFSET, WITH, NOT, IN, AND, OR, EXISTS, LIKE, CAST, REAL, DECIMAL, NUMERIC, INT, TEXT, BOOL.
- Debounced 200ms `pb.collections.dryRunViewQuery(query, {requestKey:"test_view_query"})` → `POST /api/collections/meta/dry-run-view` body `{query}` returning `{sample:[...]}`; sample records get collectionId/name injected if existing collection; errors show `err.message || "Invalid query."` and clear `errors.viewQuery`/`errors.fields`.
- "Sample output:" codeBlock: JSON of sample records or error/none; loader while testing. Cancels request on unmount.

### 7.4 Auth collection Options tab

`ui/src/collections/collectionAuthOptionsTab.js:1-89` + accordions
- Top switch `authAlert.enabled` "Send email alert for new logins" (writes `collection.authAlert = collection.authAlert || {}`).
- **Identity/Password accordion** (`passwordAuthAccordion.js:1-112`):
  - Summary `ri-lock-password-line`, Enabled/Disabled label, error icon if `errors.passwordAuth`.
  - Switch `passwordAuth.enabled` "Enable".
  - Multi-select `passwordAuth.identityFields` (max 99, required) options: always `email`, plus any non-hidden field with single-column UNIQUE index (excluding email). Changing `fields` name updates identityFields via fieldSettings. Help: "Only non-hidden fields with UNIQUE index constraint can be selected."
- **OAuth2 accordion** (hidden for `_superusers`) (`oauth2Accordion.js:1-328`):
  - Summary `ri-profile-line`, enabled label, error icon if `errors.oauth2`.
  - Sortable providers list of cards (`oauth2.providers`); each card shows provider logo (base64 SVG from provider info; fetched `getAllOAuth2Providers()`), displayName/name, error class on card if provider error, More options popover: "Settings" opens provider settings modal (`namePrefix = "oauth2.providers.<i>"`, replaces config on submit, clears provider error); "Remove" confirm `Do you really want to remove provider "<name>"?`, splices and auto-disables when empty.
  - Header switch `oauth2.enabled` "Enable".
  - "Add provider" button (col-sm-6, `ri-add-line`): provider picker modal with `exclude` existing provider names; selecting opens provider settings; when first provider added auto-enables OAuth2.
  - Toggle "Optional users create fields mapping": selects:
    - `oauth2.mappedFields.name` label "OAuth2 full name" — regular field options (types text/editor/url/email/json excluding id,email,emailVisibility,verified,tokenKey,password)
    - `oauth2.mappedFields.avatarURL` label "OAuth2 avatar" — regular + file fields
    - `oauth2.mappedFields.id` label "OAuth2 id"
    - `oauth2.mappedFields.username` label "OAuth2 username".
  - Provider defaults: if missing `oauth2` initializes `{enabled:false,mappedFields:{},providers:[]}`.
- **OTP accordion** (`otpAccordion.js:1-126`):
  - Summary `ri-time-line` "One-time password (OTP)" enabled label/error.
  - Defaults if missing `{enabled:false,duration:300,length:8}`.
  - Switch `otp.enabled`; for `_superusers` enabling OTP also sets `mfa.enabled`, with info tooltip "Superusers can have OTP only as part of Two-factor authentication."
  - Number `otp.duration` min 1 required label "Duration (in seconds)".
  - Number `otp.length` min 1 required label "Generated password length".
- **MFA accordion** (`mfaAccordion.js:1-140`):
  - Summary `ri-shield-check-line` "Multi-factor authentication (MFA)" enabled label/error; defaults `{enabled:false,duration:600,rule:""}`.
  - Info alert explaining MFA requires any 2 different auth methods, link to docs.
  - Switch `mfa.enabled`; for `_superusers` toggles `otp.enabled` in sync.
  - Number `mfa.duration` min 1 required "Max duration between 2 authentications (in seconds)".
  - Rule `mfa.rule` (`nullable:false`, so no lock toggle) placeholder "Leave empty to require MFA for everyone"; autocomplete collection keys; help includes `email != ''`.
- **Mail templates** section:
  - Header "Mail templates" + "Send test email" link opens mail test modal preselected collection name (`app.modals.openMailTest(collection.name)`).
  - Accordions via `emailTemplateAccordion.js:1-113` for keys:
    - `verificationTemplate` "Default Verification email template" placeholders `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`, `{TOKEN}`
    - `resetPasswordTemplate` "Default Password reset email template" same placeholders
    - `confirmEmailChangeTemplate` "Default Confirm email change email template" same
    - `otp.emailTemplate` "Default OTP email template" placeholders + `{OTP}`, `{OTP_ID}`
    - `authAlert.emailTemplate` "Default Login alert email template" placeholders `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`, `{ALERT_INFO}`
  - Each: accordion `ri-draft-line`, error icon if `errors.<key>`; "Subject" single-line code editor required `name=<key>.subject`; "Body (HTML)" multiline code editor language html required `name=<key>.body`; placeholders list with copy buttons; initializes `{subject:"",body:""}` if missing.
- **Other** section: Token options accordion (`tokenOptionsAccordion.js:1-78`):
  - For `_superusers`: authToken "Auth", passwordResetToken "Password reset", fileToken "Protected file".
  - Others: authToken "Auth", verificationToken "Email verification", passwordResetToken "Password reset", emailChangeToken "Email change", fileToken "Protected file".
  - For each token: number required min 1 `name=<token>.duration` label `<label> duration (in seconds)` value `collection[token].duration`; link "Invalidate all previously issued tokens" toggles `collection[token].secret`: if set → delete prop; else randomSecret(50); link styled green if secret set.
- **OAuth2 provider picker modal** (`providerPickerModal.js:1-175`):
  - Title "Select OAuth2 provider"; search filters `name+displayName` case/space-insensitive excluding already-added; grid cards with logo/displayName/name; loading spinner; no results "No providers found." + "Clear search"; click selects and closes; Close footer.
- **Provider settings modal** (`providerSettingsModal.js:1-200`):
  - Requires providerInfo exists in `app.store.oauth2Providers`; `isNew = !providerConfig.clientId`; title provider display name + `(name)`; form fields:
    - `Client ID` text required `name=<prefix>.clientId`, trimmed.
    - `Client secret` password `name=<prefix>.clientSecret`, required when new or property exists; placeholder `* * * * * *` when redacted/unset; Backspace when undefined sets `""`; trimmed.
    - Provider-specific extra fields via `app.oauth2[providerName](providerInfo,namePrefix,data)`:
      - `gitlab`, `gitea`: optional self-hosted endpoints `authURL`, `tokenURL`, `userInfoURL` (all URL inputs, `required:false`, title "Self-hosted endpoints (optional)").
      - `mailcow`: same endpoints required (`Provider endpoints`).
      - `oidc`, `oidc2`, `oidc3` (`oidcOptions.js:1-234`): defaults displayName "OIDC", pkce true on mount; fields Display name required, Auth URL required, Token URL required; select "Fetch user info from" options "User info URL"(true)/"ID Token"(false); if userInfoURL mode: User info URL required, `extra=null`; if ID Token mode: `extra = extra||{}`, optional `extra.jwksURL` URL, `extra.issuers` comma-separated list (split/join trimmed); switch checkbox Support PKCE.
      - `microsoft` (`microsoftOptions.js:1-167`): Auth URL required + help example, Token URL required + help example, select "Extract email from" with `extra.idTokenEmailClaim` options `""` (Graph API mail field default), `email`, `email_and_xms_edov`, `verified_primary_email`, `any_verified` (labels/details defined lines 8-90); help lists minimal scopes `User.Read` (+ `openid` when claim selected).
      - `apple` (`appleOptions.js:1-236`): button "Generate secret" opens Apple secret generator modal (fields Client ID, Team ID, Key ID, Duration seconds min 0 max 15777000 default 15777000 (~6 months), Private key textarea rows 8 placeholder PEM; calls `pb.settings.generateAppleClientSecret(clientId,teamId,keyId,privateKey.trim(),duration)` → `POST /api/settings/apple/generate-client-secret` body `{clientId,teamId,keyId,privateKey,duration}` returns `{secret}`; success toast "Successfully generated client secret.", sets `data.config.clientSecret=secret`, closes).
      - `lark` (`larkOptions.js:1-74`): select Site Feishu (China) `feishu.cn` / Lark (International) `larksuite.com`; sets authURL=`https://accounts.<domain>/open-apis/authen/v1/authorize`, tokenURL=`https://open.<domain>/open-apis/authen/v2/oauth/token`, userInfoURL=`https://open.<domain>/open-apis/authen/v1/user_info`; info alert about Lark Union ID.
  - Submit "Set provider config" disabled until changes (`JSON.stringify` diff), calls `onsubmit(providerInfo,newConfig)` and closes.
  - On afteropen refreshes `app.store.errors.oauth2` to re-trigger errors.

### 7.5 Collections overview modal

`ui/src/collections/collectionsOverviewModal.js:1-284` + `base/erd.js:1-468`
- Popup modal "Collections overview"; switch "System collections" (default off: filters `!system`); close x.
- Tabs "Fields and relations" (ERD) | "Rules":
  - **ERD**: `app.components.erd({collections})` sorts system/underscore last. Canvas `.erd` with wheel zoom 0.4–2 (default scale 0.8, increments button ±0.05), Ctrl/Cmd+0 reset scale, pointer drag pan (button 1), layout in up to 5 columns with 90×70 margins, 40 padding; table cards show collection name header (`type-base/auth/view`, `.system`), rows per field: icon, name, Hidden label if hidden, meta `single|multiple` if field has `maxSelect` property. Relation edges from each relation field to target `id` row via SVG orthogonal paths with arrow marker; hovering collection highlights itself and directly connected collections and moves related paths to front layer. Zoom controls +/− bottom nav.
  - **Rules**: rule selector buttons: `listRule`, `viewRule`, `createRule` (non-view), `updateRule` (non-view), `deleteRule` (non-view), `authRule` (auth), `manageRule` (auth), `mfaRule` (auth + mfa.enabled, displays `collection.mfa.rule`, empty label "Enabled for everyone"). Table per active collection row: type icon + name, rule display:
    - `null` → green label "Superusers only"
    - `""` → blue label "Public"
    - otherwise `codeBlock` pbrule. Empty results message "No collections with the selected rule."

---

## 8. Field type catalog (settings, inputs, views, hooks, API preview data)

Every field type defines `{icon,label,settings,input?,view,filterModifiers?,identifierExtractor?,summaryPriority?,onrecordsave?,onrecordduplicate?,dummyData(f,forSubmit)}` in `ui/src/fields/<type>/init.js`. Field settings share `fieldSettings` base (name, presentable, hidden, required in footer, duplicate/remove, error naming). All input widgets show label with type icon + field name and optional help text below.

| Type | Label/icon | Settings-specific options (`settings.js`) | Record input (`input.js`) | Table/view rendering (`view.js`) | Hooks / extras |
|---|---|---|---|---|---|
| `text` | Plain text `ri-text` | `min`, `max`, `pattern`, `autogeneratePattern`, `help`, footer `required` + hints; primaryKey tooltip notes id has forbidden chars & unique case-insensitive validations | textarea autoexpand rows=1, `name=field.name`, placeholder "Leave empty to autogenerate..." when autogeneratePattern set & new; required only if required & no autogenerate & not disabled; primaryKey disabled on existing record; primaryKey shows info tooltip listing autodate field values | missing-value if empty; primaryKey as `.label` with copy button + truncated value + ` (you)` for own superuser; short truncates 150 chars; full raw text | filterModifiers `["lower"]`; dummyData: primaryKey randomString(15) else "example text" |
| `editor` | Rich editor `ri-edit-2-line` | `maxSize` (bytes, placeholder ~5MB), `help`, footer `required`, `convertURLs` ("Strip URLs domain") | Lazy TinyMCE mounted next tick; required, convertURLs, value record[field]|`""`, onchange sets record | short: truncated plain text 200 (truncate default 150? code calls `truncate(plainText,200)`); full: readonly TinyMCE | TinyMCE config `base/tinymce.js`: min/height 265, max 600, no menubar/branding/promotion, autoresize, plugins autolink,autoresize,code,codesample,directionality,image,link,lists,media,table,wordcount,fullscreen; toolbar styles/align/bold/italic/fore/backcolor/lists/link/media_picker/table/codesample/direction/code/fullscreen; codesample languages list; paste cleanup allowlist tags/attributes removes style+class; local file image uploads as base64 blob; media_picker menu: Inline image (Base64), Media from collection (opens record file picker fileTypes image/audio/video, inserts img/audio/video HTML with escaped URL), Manual embed; direction menu LTR/RTL persisted `pbTinymceLastDirection`; debounce change 150ms; forwards Ctrl+S; readonly toolbar hidden height 30; preloads script when active collection has editor field | filterModifiers lower; dummy "Lorem ipsum dolor sit amet..." |
| `number` | Number `ri-hashtag` | `min`, `max` (nullable number), `help`; footer `required` hint `(!=0)`, `onlyInt` ("No decimals") | `<input type=number step=any>`, required, min/max, value `record[field] || 0`; input skips leading-zero typing transient; parses Number; onchange resets null then Number | span text raw value | dummy 123.456 |
| `bool` | Bool `ri-toggle-line` | `help`; footer `required` hint `(=true)` | switch checkbox checked record[field]||false; change sets bool||false | label True (success)/False | dummy random true/false |
| `email` | Email `ri-mail-line` | `exceptDomains`, `onlyDomains` (comma-separated inputs; each disabled when the other non-empty), `help`; footer required `(!='')` | `<input type=email>` spellcheck false autocomplete false, required | empty missing-value; short truncated else raw | filterModifiers lower; dummy `test_<3 digits>@example.com` |
| `url` | URL `ri-link` | `exceptDomains`, `onlyDomains` (same mutual disable), `help`; required `(!='')` | `<input type=url>` | empty missing-value; link `href=value` target _blank rel noopener noreferrer tooltip "Open in new tab"; short truncated; click stopPropagation | dummy `https://example.com` |
| `date` | Datetime `ri-calendar-line` | `min` and `max` using `<input type=datetime-local step=1>` labelled "(Local)", converted to UTC RFC3339 strings on change; `help`; required | `<input type=datetime-local step=1>`, label `<name> (<local tz>)`; value formatted local; onchange sets UTC RFC3339 except empty value ignored until blur; onblur resets to force reactive update and sets RFC3339/empty | `formattedDate` | dummy current UTC string with space separator |
| `autodate` | Autodate `ri-calendar-check-line` | Header select "Auto set on" options Create(1)/Update(2)/Create/Update(3) mapping onCreate/onUpdate; disabled if original system collection; no content; `showPresentable` etc inherited (system-created fields) | NO input (excluded from record modal) | `formattedDate` | onrecordduplicate deletes clone[field]; dummy undefined when forSubmit else now; not shown in record form |
| `file` | File `ri-image-line` | Header Single/Multiple select (`maxSelect`: multiple default 10, single 1); content: Allowed mime types multi-select max 99 placeholder "No restriction" options from `app.utils.mimeTypes` (~many MIME/ext pairs) + presets dropdown Images(jpeg,png,svg,gif,webp), Documents(pdf,msword,docx,ms-excel,xlsx), Videos(mp4,mpeg,x-msvideo,quicktime,3gpp), Archives(zip,7z,rar); Thumb sizes text comma-separated (placeholder `50x50, 480x720`) + supported formats help (WxH center crop, t top, b bottom, f fit, 0xH, Wx0); Max size number placeholder ~5MB; Max select (multiple only min 2 required); Protected switch with View rule explanation link; `help`; required hint array/single | Drop zone container + hidden file input `multiple` when multi, accept mimeTypes joined; button "Upload or drop new file" disabled at max (tooltip "Max allowed files reached"), triggers file input; drag/drop adds files. List sortable; existing strings show recordFileThumb + filename link opens new tab with file token + remove (marks `@@filesToDelete[field]` array, class `.deleted`, shows Restore button); new File/Blob items show uploadedFileThumb + "New" label + name + remove immediately; ordering forces existing files before new files; filters invalid non-string/Blob entries from old drafts and repairs record; `name=field.name` on output | list of recordFileThumb (short max 5 then `+N` chip; full max 100 then `+N`), empty missing-value | onrecordsave: removes filenames in `record["@@filesToDelete"][field]` from payload array; onrecordduplicate deletes clone[field]; filterModifiers each/length when multiple; summaryPriority -1; dummy submit returns File placeholders `new File([...], 'test1.txt')` / array, else randomized `test_<10>.txt` |
| `relation` | Relation `ri-mind-map` | Header collection select required placeholder "Select collection*" (non-view collections sorted by name, disabled for existing field id) with after block hr + "New collection" button opens collection editor and sets collectionId on save; Single/Multiple select (multiple default 10, single 1, resets minSelect=0 when maxSelect≤1); content minSelect (multiple only), maxSelect (multiple only min minSelect||2), cascadeDelete select False/True, `help`; required hint array/single | Loads selected ids: uses record.expand[field] matches first; missing ids fetched `getFullList({filter: 'id="..."||...', expand: presentable relation fields of target})`, preserving order; shows skeleton while loading; sortable list of `recordSummary(record)` with remove x; hr; "Open records picker" button opens recordsPickerModal with collectionId, selectedIds, maxSelect; on select updates `record[field]` to array if maxSelect>1 else first id or `""`; dispatches change; input `name=field.name` on output | For ids: if none missing-value; recursive cycle guard via meta.parents → "(recursive)"; short max 3 else max 1000 then `(N more)`; expanded records render recordSummary with parents meta; unexpanded show `.label.relation-id` copyButton(id)+id and lazy-expand: queue ids per collection, debounce 0ms, batches 500, request fields excerpt for editor fields (`:excerpt(200,true)`) and expanded relation editor excerpts; single getOne if 1 id else getFullList filter; dispatches `pb:lazyExpandSummaryRels` events to set `record.expand` at preferred index (for multiple) or directly for single | filterModifiers each/length when maxSelect>1; dummy `RECORD_ID` / array |
| `select` | Select `ri-list-check` | Header text input placeholder "Add choices*" showing `values.join(" • ")`, named `fields.<i>.values`, opens popover with textarea "New-line separated choices:" (`oninput` updates array replacing `\n\n`; `onchange` dedupes and drops empty); Header Single/Multiple select (multiple sets maxSelect=values.length||2, single 1); content maxSelect (only when maxSelect≥2, min 2 max values.length) & help; watcher caps maxSelect to values.length; footer required hint array/string | select component with maxSelect, required, options values, value normalized to array; onchange sets string value if single else array | missing-value or labels per value truncated 100 with title | filterModifiers each/length for multiple; dummy first value / slice(0,2) |
| `json` | JSON `ri-braces-line` | `maxSize` bytes placeholder ~1MB, `help`, collapsible "String value normalizations" info alert (documents server JSON string normalization rules: "true"/"false"/"null"/arrays/objects/numeric strings converted, double quoted preserved, other strings double quoted; avoid via `{"data":...}`), footer required tooltip "Requires the field value NOT to be null, '', [], {}." | Code editor language js; local `value` synced from record: strings not starting/ending `"` get JSON.stringify quoted and written back; already double-quoted kept; null→`null`; other JSON.stringify(value,null,2); oninput updates local only; on blur parse trimmed: empty→null, parse success string→JSON.stringify(string) else parsed object, invalid→keep raw trimmed string; validity icons invalid/valid JSON; `name=field.name`; required | short: truncate(trimQuotedValue(JSON.stringify(value))); full codeBlock JSON.stringify(value,null,2) | onrecordsave validates `typeof record[field]=="string"` via JSON.parse else throws ClientResponseError 400 message "Invalid JSON data", data `{[field]:{code:"invalid_json",message:err.toString()}}`; dummy `{"example":123}` |
| `geoPoint` | Geo Point `ri-map-pin-2-line` | `help`, required hint `(=true)` | Longitude input number step any min -180 max 180 placeholder 0, `name=field.name`, value `record[field]?.lon || ""`; Latitude min -90 max 90; map toggle button `ri-map-2-line`; when open renders Leaflet map height 250px. Leaflet component (`base/leaflet.js:1-314`): OSM tiles `https://tile.openstreetmap.org/{z}/{x}/{y}.png` attribution OpenStreetMap, default zoom 8, draggable marker, tooltip "drag or right click anywhere on the map to move", click context menu moves marker, coordinates rounded to 6 decimals and clamped lat ±90/lon ±180, address search input "Search address..." debounced 1100ms calling Nominatim `https://nominatim.openstreetmap.org/search.php?format=jsonv2&q=<encoded>` abortable, results dropdown selects coords; marker/pan debounce 200ms; panInside padding [20,40] | `.label` `"lon, lat"` default zeros | identifierExtractor lon/lat; dummy `{lon:0,lat:0}` |
| `password` | Password `ri-lock-password-line` | No hidden/presentable/duplicate (`showHidden:false, showPresentable:false, showDuplicate:false`); content `min` (0–71, placeholder "No min limit"), `max` (max 71, placeholder "Up to 71 chars"), Bcrypt cost `cost` min 4 max 31 placeholder "Default to 10", `pattern` placeholder `^\w+$`, `help`; footer required hidden for auth system password field (always required); not addable via New field menu | NO generic input: auth record modal renders special password widget (see 6.3); password fields are excluded from table columns/preview (preview filters `type != "password"`) and identifiers/autocomplete; `view` not defined | — | dummyData not defined → API preview uses `"[[DATA]]"`? getDummyFieldsData checks hook; field skipped? Actually password lacks dummyData so result[field.name]="[[DATA]]" unless hidden (`utils.js:1611-1631`); docsCreate excludes or adds auth password separately |

Autocomplete keys in rule/filter editor (`ui/src/collections/autocomplete.utils.js:1-246`):
- `collectionAutocompleteKeys(targetCollection, word, {maxKeys=30, requestKeys=true, collectionJoinKeys=true})`:
  - collection identifiers (non-password/tokenKey) filtered case-insensitively by substring.
  - filter modifiers per field `field:modifier` (`text`/`email`/`editor` → lower; select/relation/file multiple → each,length); under `@request.body.` adds `field:changed`, `field:isset`.
  - relation traversal up to depth 4 `relationField.subField...`; reverse relations `referencingCollection_via_relationField.` depth offset +2.
  - `@request.*`: context, method, query., body., headers., auth.collectionId, auth.collectionName, auth record fields for non-system auth collections (`@request.auth.*`), base collection body keys (`@request.body.*`).
  - `@collection.<CollectionName>.<field...>` for all non-system collections.
  - sorted shorter keys first, capped maxKeys.

Sortable comparator (`rateLimitAccordion.js:4-72`) sort priority: tags (`label` contains `:` or no `/`): exact tag > wildcard tag; paths: with method > without; exact > prefix; longer prefix first when same method category; descending priority order.

---

## 9. Logs — `#/logs`

`ui/src/logs/pageLogs.js:1-181`, `logsChart.js:1-509`, `logsList.js:1-511`, `logPreviewModal.js:1-277`, `logsSettingsModal.js:1-320`

### 9.1 URL/localStorage state & query
- Query params: `filter`, `superuserRequests` (1/0), `logId`.
- Default filter preset excludes superuser requests: `data.auth!='_superusers'` (string). `superuserRequests` enabled if query truthy OR `localStorage["pbLogSuperuserRequests"]` truthy; persisted both to hash query and localStorage.
- State: `logsSettings`: `reset`, `isChartLoading`, `isListLoading`, `isFirstLoadReady`, `hasListItems`, `zoom {min,max}`, `presets` (default `["data.auth!='_superusers'"]`, cleared when include superusers), `filter`, `totalFound`, `activeLogIdOrModel`.
- Page title "Logs".
- Header: breadcrumbs "Logs"; buttons "Logs settings" (`ri-settings-3-line` opens logs settings modal; on save/delete refresh list), refresh button; searchbar class `logs-searchbar`, history key `pbLogsSearchHistory`, placeholder "Search term or filter like `level > 0`", autocomplete fixed `["id","level","message","created", {value:"data.", label:"data.*"}]`; right switch "Include requests by superusers" (`#logs_checkbox`) toggles preset.
- Footer "Total: <n|...>" while `totalFound==null`.
- Active log id/sync hash `logId`; selecting log force-closes previous modal and opens log preview; closing clears hash param.

### 9.2 Chart (uPlot)
- Container `.logs-chart-container.accent-surface` with `logsChart`. On mount/filter/preset/reset change:
  - normalized filter = presets + normalizeSearchFilter(filter, ["level","message","data"]), each wrapped `(...)` joined `&&`.
  - `pb.logs.getStats({filter})` → `GET /api/logs/stats?filter=...` returns array `[{date:"YYYY-MM-DD HH:MM:SS.sssZ", total:n}]` (hourly buckets).
  - Builds timestamps (unix seconds from date replacing space with T) and totals; inserts zero at +3600s when gap between points >1h, and trailing zero point at last+3600; `totalFound` = sum totals.
  - Placeholder empty chart shown after 250ms if loaded stats empty.
  - Chart height 150 if body width >600 && height ≥720 else 100; stepped line with fill/stroke from CSS vars; x axis time incrs list 5m,10m,15m,30m,1h,2h,3h,4h,6h,12h,1d,2d; y axis width 55/65/70 based max total; tooltips on hover show `<total> request(s)` and `MMM DD <startHour>-<endHour>` (hour 12h am/pm); skip zero points.
  - Zoom by drag-select sets `logsSettings.zoom={min,max}` (unix sec); double-click reset; dragging x axis pans when zoomed (debounced 100ms); reset zoom control overlay shown when zoomed: "Reset zoom (drag the timeline to pan)".
  - Zoom added to filters as `created >= "<minDate local->UTC truncated sec 0>" && created <= "<maxDate local->UTC set sec 59 ms 999>"`; on filter/preset change zoom resets `{}`.
  - Destroy uPlot on unmount, resize listener.

### 9.3 Logs list table
- Page size **50**; request key `logs_list`.
- Load page 1 on reset/filter/preset/zoom change; scroll container top.
- Filter construction: presets + normalized search + if page>1 and logs exist `created <= "<oldest log created>"` + optional zoom range; each wrapped `(f)`, empty dropped, joined `&&`.
- `pb.logs.getList(page, 50, {skipTotal:1, sort:"-@rowid", filter})` → `GET /api/logs?page=&perPage=50&sort=-@rowid&filter=...&skipTotal=1`.
- Append/replace by id, yield every 20 items; page1 clears selection; "Load older" button when last page item count ≥50.
- Columns: bulk checkbox (with shift-range selection), Level, Message, Created, meta arrow; select all header.
- Level cell: `.label.log-level-label.level-<level>` text `<LABEL> (<level>)` (unknown → `UNKN (n)`); level tooltip header lists default levels.
- Message cell: primary truncated 1000 chars; secondary labels from preview keys:
  - request logs (`data.type=="request"`): keys in order `status, execTime, auth, authId, userIP` if defined; adds `referer` only if `data.referer` doesn't include current host; then `error` (danger) if present, `details` (warning) if present.
  - other logs: first up to 6 keys excluding error/details/`__pb_truncated__`, then error/details last.
  - label format `<key>: <value>`; `execTime` formatted `nms` else `displayValue(val,80)`.
- Created cell `formattedDate` full.
- Row click/Enter/Space opens preview modal with log model. Empty: "No logs found." skeleton while loading; "Reset zoom" if zoom active & no filter; "Clear search" if filter.
- Bulk bar: "Selected N log(s)", Reset, JSON download (no delete): single file `log_<created with T, stripped [-:. ]>.json`; multiple sorted DESC by created → `<n>_logs_<from>_to_<to>.json`.

### 9.4 Log preview modal
- If passed object uses copy, else `pb.logs.getOne(id,{requestKey:"log_preview"})` → `GET /api/logs/{id}`.
- Header "Log details" + More options "Copy JSON" (toast "Log copied to clipboard!").
- Table rows: `id`, `level` (logLevel label + copy raw), `created` (formattedDate + copy raw), `message` only for non-request logs (truncated 1000 + copy). Then every key of `data` ordered by prioritized list first (`execTime,type,auth,authId,status,method,url,referer,remoteIP,userIP,userAgent,error,details`) then remaining insertion order:
  - row label `data.<key>`; empty → N/A hint; `error` danger label; `details` warning label; JSON object pretty printed in codeBlock; formatter execTime; else truncated displayValue 1000; copy button copies formatted value.
- Footer Close + Download JSON `log_<created stripped>.json`.

### 9.5 Logs settings modal
- Popup sm title "Logs settings". Loads `pb.settings.getAll()` (`GET /api/settings`), initializes form `{logs: settings.logs||{}}`.
- Fields:
  - `logs.maxDays` number min 0 required "Max days retention"; help `Set to 0 to delete all logs and disable logs persistence.`
  - `logs.minLevel` number min -100 max 100 required "Min log level"; help "Logs with level below the minimum will be ignored." + default levels `-4:DEBUG`, `0:INFO`, `4:WARN`, `8:ERROR`.
  - `logs.maxDataSize` number min 0 placeholder "Default to ~16KB" "Max data size (bytes)" tooltip about best-effort truncation; 0 resets placeholder.
  - `logs.logIP` switch "Enable IP logging"
  - `logs.logAuthId` switch "Enable Auth Id logging"
- Save: `pb.settings.update(filterRedactedProps({logs}),)` → PATCH `/api/settings`; toast "Successfully saved logs settings."; close. Disabled unless changed.
- Delete all logs button (`ri-delete-bin-7-line`, tooltip "Delete all logs") confirms "Do you really want to delete all logs?" yesButton "Yes, delete"; `DELETE /api/logs` (`pb.logs.truncate`); toast "Successfully deleted all logs."; closes if no unsaved changes.

---

## 10. Settings pages

All settings pages share `settingsSidebar`, page header breadcrumb "Settings / <title>", centered loader `.loader.lg` while loading, and credits footer. Save pattern: partial settings object sent through `pb.settings.update(app.utils.filterRedactedProps(formSettings))` (`PATCH /api/settings`); response replaces `app.store.settings` and form baseline; success toast; field errors mapped by input `name`; `inert` form while saving.

### 10.1 Application settings — `#/settings`

`ui/src/settings/application/pageApplicationSettings.js:1-366`
- Title "Application settings". Loads `pb.settings.getAll()`; initializes form with `superuserIPs, meta, batch, trustedProxy (default {headers:[]}), rateLimits (default {excludedIPs:[],rules:[]})`; reads accentColor fallback from computed CSS var if missing.
- Detect `hideControls` via body class and lock behavior.
- Form fields:
  - `meta.appName` text required "Application name".
  - `meta.appURL` text required "Application URL" (text not url for backward compat).
  - `meta.accentColor` color picker with predefined colors; rejects too-light color for white text (YIQ <128 required; `isDarkEnoughForWhiteText`); warning icon "Invalid - color is too light" if invalid; live updates CSS var `--accentColor` with 100ms debounce; reverts on unmount to saved value.
  - Accordions:
    - **Batch Web API** (`batchAccordion.js:1-121`): summary label Enabled/Disabled, error icon if `errors.batch`; `batch.enabled` switch "Enable (experimental)"; fields disabled unless enabled: `batch.maxRequests` number min 1 required when enabled ("Max requests in a batch", tooltip rate limiting applies), `batch.timeout` number min 1 required ("Max processing time (in seconds)"), `batch.maxBodySize` number min 0 placeholder "Default to 128MB" ("Max body size (in bytes)").
    - **IP proxy headers** (`trustedProxyAccordion.js:1-245`): summary warning if proxy header detected not enabled, hint if configured doesn't match detected; label Enabled/Disabled; error icon; calls `pb.health.check()` (`GET /api/health`) on mount/settings changes for `realIP` and `possibleProxyHeader` (requests keys `loadProxyInfo`, `loadSuperuserIPsInfo`); info alert shows "Resolved user IP: <realIP or N/A>" and "Detected proxy header: <header or N/A>"; explanatory paragraphs + bold recommendations; field `trustedProxy.headers` comma-separated input placeholder "Leave empty to disable", Clear button; suggested header chips `possibleProxyHeader` (first if any) + `X-Forwarded-For`, `Fly-Client-IP`, `CF-Connecting-IP` set headers to `[header]`; select `trustedProxy.useLeftmostIP` required "IP priority": Use leftmost IP (true) / Use rightmost IP (false).
    - **Rate limiting** (`rateLimitAccordion.js:1-532`, info modal `rateLimitInfoModal.js:1-152`): summary pulse icon Enabled/Disabled, error icon; `rateLimits.enabled` switch "Enable", warning color if rules changed while disabled; "Learn more about the rate limit rules" opens info modal (explains resolution order exact tag > wildcard tag > METHOD exact path > METHOD prefix path > exact path > prefix path; same label different audience only matching audience; label formats `[METHOD ]/path`, `[METHOD ]/prefix/`, `collection:tag`, `*:tag`; lists base tags and collection tags). Rules table columns: Rate limit label (required text, datalist autocomplete of predefined tags; placeholder "tag (users:create) or path (/api/)"); Max requests (per IP) number min 1; Interval (seconds) number min 1; Targeted users select All(""), Guest only("@guest"), Auth only("@auth"); remove x. "Add rate limit rule" appends `{label:"",maxRequests:200,duration:3,audience:""}` and auto-enables if first. Removing last auto-disables. Predefined tags loaded from fresh `collections.getFullList()`: for each non-system collection `<name>:list`, `:view`, non-view `:create`,`:update`,`:delete`, auth `:listAuthMethods`,`:authRefresh`,`:auth`,`:authWithPassword`,`:authWithOAuth2`,`:authWithOTP`,`:requestOTP`,`:requestPasswordReset`,`:confirmPasswordReset`,`:requestVerification`,`:confirmVerification`,`:requestEmailChange`,`:confirmEmailChange`, plus `:file` if collection has file field; concat base tags (`*:list`,`*:view`,`*:create`,`*:update`,`*:delete`,`*:file`,`*:listAuthMethods`,`*:authRefresh`,`*:auth`,`*:authWithPassword`,`*:authWithOAuth2`,`*:authWithOTP`,`*:requestOTP`,`*:requestPasswordReset`,`*:confirmPasswordReset`,`*:requestVerification`,`*:confirmVerification`,`*:requestEmailChange`,`*:confirmEmailChange`). "More options" toggle reveals `rateLimits.excludedIPs` comma-separated input, Clear button; help: comma-separated IPs/CIDR excluded, superusers always excluded; auto-opens if `errors.rateLimits.excludedIPs`. Rules sorted before save and after load by `sortRules`.
    - **Superuser IPs** (`superuserAccordion.js:1-158`): summary Enabled/Disabled, error icon checks `errors.batch` (bug: superuser accordion reads `errors.batch`, line 55); explanation; field `superuserIPs` comma-separated input placeholder "Leave empty for no restriction" + Clear button; help includes clickable chip `<realIP> (you)` from `GET /api/health` adds current IP; fetch updates when `settings.trustedProxy.headers` changes.
  - `meta.hideControls` switch "Hide/Lock collection and record controls" + tooltip explaining hidden collection create/update buttons and record unlock step.
- Actions: Cancel (visible when changes) resets; Save changes disabled until changes/saving. Submit calls `saveWithConfirm`:
  - If superuserIPs changed and non-empty: confirm modal showing "The ONLY allowed superuser IPs will change to: ..." plus lockout/reset docs link; yesButton "Yes, save changes".
  - Save: `PATCH /api/settings` filtered redacted; if superuserIPs changed reauthenticate `pb.collection("_superusers").authRefresh()` (`POST .../auth-refresh`), on failure clear authStore; init(response), toast "Successfully saved application settings.".

### 10.2 Mail settings — `#/settings/mail`

`ui/src/settings/mail/pageMailSettings.js:1-386`, `mailTestModal.js:1-203`
- Title "Mail settings"; loads `pb.settings.getAll()`; form `{meta, smtp}`, default `smtp.authMethod="PLAIN"`.
- Intro "Configure common settings for sending emails."
- Fields: `meta.senderName` text required "Sender name"; `meta.senderAddress` email required "Sender address".
- Switch `smtp.enabled` label "Use SMTP mail server (recommended)" with tooltip default is unix `sendmail`.
- Collapsible SMTP fields (when enabled):
  - `smtp.host` text required "SMTP server host" (col 4); `smtp.port` number min 0 required "Port" (col 2); `smtp.username` text autocomplete off "Username" (col 3); `smtp.password` password autocomplete new-password "Password" (col 3, placeholder `* * * * * *` when redacted/unset, Backspace when undefined sets `""`).
  - Toggle "Show more options"/"Hide more options" reveals: `smtp.tls` select required options Auto (StartTLS)=false / Always=true; `smtp.authMethod` select required PLAIN(default)/LOGIN; `smtp.localName` text placeholder "Default to localhost" "EHLO/HELO domain" tooltip Gmail relay note.
- Footer actions: if changes → Cancel + Save changes; else "Send test email" outline button (`ri-mail-check-line`) opens mail test modal. Save → PATCH `/api/settings` filtered; toast "Successfully saved mail settings.".
- **Mail test modal**:
  - Title "Send test email"; Radio template options: Verification `verification`, Password reset `password-reset`, Confirm email change `email-change`, OTP `otp`, Login alert `login-alert` (default verification).
  - If no preselected collection: select "Auth collection" required list of auth collections sorted by name (placeholder "Loading auth collections..."/"Select auth collection"), auto-selects first once loaded.
  - "To email address" email input required; default from `localStorage["pbLastTestEmail"]` else superuser email; saved when different from superuser email.
  - Submit "Send" disabled unless email+template+collection; 15s timeout toast "Test email send timeout." and close; calls `pb.settings.testEmail(collectionIdOrName,email,template,{requestKey:"email_test_request"})` → `POST /api/settings/test/email` body `{collection,email,template}`; success toast "Successfully sent test email.", closes; errors checkApiError.

### 10.3 Files storage — `#/settings/storage`

`ui/src/settings/storage/pageStorageSettings.js:1-187`
- Title "File storage"; form `{s3: settings.s3||{}}`; copy explains local filesystem recommended vs S3.
- Uses `s3ConfigFields` (`ui/src/base/s3ConfigFields.js:1-216`):
  - Switch `configKey.enabled` ("Use S3 storage" default; backups pass "Store backups in S3 storage"); configKey default `"s3"`, trailing dot trimmed.
  - Slid-open fields when enabled: `endpoint` text required, `bucket` text required, `region` text required, `accessKey` text autocomplete off required, `secret` password autocomplete new-password placeholder `* * * * * *` when redacted/unset, Backspace on undefined sets `""`; `forcePathStyle` checkbox "Force path-style addressing" tooltip explains `https://s3.amazonaws.com/BUCKET/KEY` vs virtual-host.
  - When enabled and config unchanged since loaded: live `s3Test` (`base/s3Test.js:1-125`): debounced 150ms `pb.props.testS3(props.testFilesystem,{requestKey:"s3_test_request"})` → `POST /api/settings/test/s3` body `{filesystem:"storage"|"backups"}`; auto-cancel timeout 30s -> error "S3 test connection timeout."; status label success "S3 connected successfully" (`ri-checkbox-circle-line`) / warning "Failed to establish S3 connection" (`ri-error-warning-line`) tooltip error message / spinner.
  - `before` slot in storage settings: when `enabled` differs from original, shows info alert warning existing files must be migrated manually between local filesystem/S3 with links rclone/s5cmd.
- Save/Cancel pattern; toast "Successfully saved storage settings.".

### 10.4 Backups — `#/settings/backups`

`ui/src/settings/backups/pageBackupsSettings.js:1-62`
- Title "Backups"; heading "Backup and restore your PocketBase data" + refresh button + upload backup button (`ri-upload-cloud-line` tooltip "Upload backup", hidden file input accept application/zip; confirm "Note that we don't perform validations for the uploaded backup files. Proceed with extreme caution and only if you trust the source.\n\nDo you really want to upload \"<file>\"?" → `pb.backups.upload(formData {file}, {requestKey})` `POST /api/backups/upload`; success toast "Successfully uploaded a new backup."; if `err.response.formData.file.message` show that toast else checkApiError; input reset).
- Backups list (`backupsList.js:1-229`):
  - `pb.backups.getFullList()` (`GET /api/backups`) sorted modified DESC; rows icon `ri-folder-zip-line`, key (ellipsis + title), size formatted file size.
  - Actions: Download (`ri-download-line`) gets file token `pb.files.getToken({requestKey:null})` (`POST /api/files/token`) then `app.pb.backups.getDownloadURL(token,key)` → `GET /api/backups/{key}?token=...` download; Restore (`ri-restart-line`) opens restore modal; Delete (`ri-delete-bin-7-line`) confirm "Do you really want to delete <key>?" → `DELETE /api/backups/{key}` + reload + toast "Successfully deleted <key>.".
  - Polls `pb.health.check({requestKey:null})` every 3500ms for `data.canBackup`; when becomes true reloads list. Bottom button: enabled "Initialize new backup" (`ri-play-circle-line`) or disabled with loader "Backup/restore operation is in process".
  - Empty: skeleton; "No backups found.".
- Backup create modal (`backupCreateModal.js:1-151`): title "Initialize new backup"; warning alert performance degradation + S3 files not included; "Backup name" text input pattern `^[a-z0-9_-]+\.zip$` placeholder "Leave empty to autogenerate"; help "Must be in the format [a-z0-9_-].zip". Submit "Start backup" closes after 1.5s optimistic if still pending with info toast on close ("The backup was started but may take a while to complete. You can come back later."); calls `pb.backups.create(name,{requestKey})` → `POST /api/backups` body `{name}`; success toast "Successfully generated new backup.", callback, close.
- Backup restore modal (`backupRestoreModal.js:1-181`): title "Restore **key**"; danger alert detailed warnings (trusted backups only, UNIX only, replaces pb_data including app settings/users/superusers, revert if invalid, steps: replace pb_data → restart → migrations → init server); confirm requires typing exact backup key (label + copy button); Cancel / "Restore backup" disabled until match or submitting; calls `pb.backups.restore(keyConfirm)` → `POST /api/backups/{key}/restore`; optimistically reloads page after 2000ms; cannot close while submitting.
- Backup options form (`backupsForm.js:1-288`): collapsed button "Backup options" (disabled while loading or unsaved changes). Fields:
  - Switch "Enable auto backups" (`enableAutoBackups`, initial `!!backups.cron`); turning on sets `backups.cron` default `0 0 * * *` if empty.
  - `backups.cron` text code placeholder `e.g. 0 0 * * *`, required when enabled; Presets dropdown: "Every day at 00:00h" `0 0 * * *`, "Every sunday at 00:00h" `0 0 * * 0`, "Every Mon and Wed at 00:00h" `0 0 * * 1,3`, "Every first day of the month at 00:00h" `0 0 1 * *`; help supports numeric lists/steps/ranges or macros `@yearly @annually @monthly @weekly @daily @midnight @hourly`; default timezone UTC.
  - `backups.cronMaxKeep` number min 1 required when enabled "Max @auto backups to keep".
  - S3 block via `s3ConfigFields({toggleLabel:"Store backups in S3 storage", testFilesystem:"backups", config: backups.s3})`.
  - Cancel / Save changes → PATCH settings; toast "Successfully saved backups settings."; onsave callback resets list.

### 10.5 Crons — `#/settings/crons`

`ui/src/settings/crons/pageCronsSettings.js:1-63`, `cronsList.js:1-113`
- Title "Crons"; heading "Registered app cron jobs" + refresh button; note jobs registered programmatically with Go/JS links.
- List loads `pb.crons.getFullList()` → `GET /api/crons`; returns `[{id, expression}]`; skeleton 4 items while loading; empty "No registered crons found.".
- Row: cron id (code, ellipsis, title), expression, Run button (`ri-play-large-line`, tooltip "Run") with per-row loading; calls `pb.crons.run(id)` → `POST /api/crons/{id}`; success toast `Successfully triggered "<id>".`; catch calls `ApiClient.error(err)` (undefined legacy bug — UNVERIFIED intended behavior; in current source this throws ReferenceError, see `cronsList.js:41`).

### 10.6 Export collections — `#/settings/export-collections`

`ui/src/settings/sync/pageExportCollections.js:1-213`
- Title "Export collections"; loads `pb.collections.getFullList({requestKey})`; strips `created`, `updated`, and `oauth2.providers` from each; sorted by type.
- Two-pane export panel: left list with "Select all" checkbox and per-collection checkbox + name (Shift range select supported); all selected by default.
- Right live preview codeBlock (plain) of selected collections sorted by type JSON indent 2 + copy button.
- "Download as JSON" button downloads `pb_schema.json` (downloadJSON appends `.json`) of selected collections sorted by type. No server call.

### 10.7 Import collections — `#/settings/import-collections`

`ui/src/settings/sync/pageImportCollections.js:1-537`
- Title "Import collections"; loads old collections via `getFullList` stripping timestamps and oauth2.providers.
- Instructions + "Load from JSON file" button (hidden file input accept `.json`; reads text into textarea; invalid/empty shows error toast "Invalid collections configuration." and clears; read error toast "Failed to load the imported JSON.") + textarea `name=collections` rows 12 code font placeholder none.
- JSON parsing validation (`loadNewCollections`): must parse to array; dedupe collections by id; strip created/updated; dedupe fields by id. `isRawValid` = non-empty text, >0 collections, every collection has id+name.
- Merge switch: "Merge with the existing collections" (`mergeWithOldCollections`); when off, deleteMissing=true (default); when on, import payload is deduction? Review uses `filterDuplicatesByKey(oldCollections.concat(newCollections))` so new override old, and deleteMissing still passed as true from page data? Page passes `deleteMissing: data.deleteMissing` (hardcoded true in store line 15 and not exposed) (see pageImportCollections.js:15,271-282).
- Detected changes list when valid & hasChanges: deleted (old not in new when deleteMissing & not merge), changed (old id matches new id and `hasCollectionChanges`), added; each shows label and name/id.
- ID replace warning when imported collections share name or field name with existing but different ids: button "Replace with original IDs" rewrites collection.id/field.id from matching old name, updates all `field.collectionId` references, rewrites index names containing original id, updates textarea.
- Alert when valid and no changes: "Your collections configuration is already up-to-date!".
- Buttons Clear (if any text) and Review (disabled unless canReview): opens **Import collections review modal** (`importCollectionsReviewModal.js:1-180`, `collectionsDiffTable.js:1-320`):
  - Full popup "Side-by-side diff"; builds pairs: modified/deleted old (if deleteMissing or has changes) + new-only; each `collectionsDiffTable` shows title Added/Deleted/Changed, table Props | Old | New; top-level props excluding fields/created/updated compared JSON; rows highlighted changed; field sections: Deleted field warning "All stored data related to '<field>' will be deleted!" with each property; shared fields with Changed label if differ, all field property keys rows; Added field with each property. Values objects JSON indent 4.
  - Confirm and import: if deleteMissing and deleted field names exist shows confirm listing `<collection>.*` and `<collection>.<field> (<id>)` with warning about deleting related records data; then `pb.collections.import(newCollections, deleteMissing)` → `PUT /api/collections/import` body `{collections:[...], deleteMissing:true}`; reload `app.store.loadCollections()`; onsubmit callback clears page/reloads old; toast "Successfully imported collections configuration."; closes modal. Errors checkApiError.

### 10.8 SQL console — `#/settings/sql`

`ui/src/settings/sql/pageSQLConsole.js:1-484`
- Title "SQL console"; header secondary: history button (`ri-history-line`) opens dropdown "Recently executed queries" (stored `pbSQLConsoleHistory`, max 10, deduped ignoring whitespace/semicolon/case; click fills query + focuses editor; x removes; empty "No recently executed queries."); primary "Execute" button (`ri-play-large-line`) loading while executing.
- Code editor `language=sql`, name=query, required, placeholder `e.g. EXPLAIN QUERY PLAN SELECT * from users WHERE verified=true`; blur trims query.
- Caveats dropdown: rows limited to 1000; max timeout 3 minutes; data returned as raw byte strings; multiple queries supported but only last result returned.
- Confirmation required when query non-empty and: first execution after page load while `meta.hideControls` enabled, OR normalized uppercase query includes any of `ALTER `, `REPLACE `, `INSERT `, `CREATE `, `UPDATE `, `DELETE `, `DROP `, `DETACH `, `PRAGMA ` (whitespace/`;` replaced by spaces, trailing space added). Confirm message caution; yesButton "Execute", noButton "Cancel".
- Execute: resets maxRows=250, result={}, sort={}, errorMsg=""; calls `pb.sql.run(query,{requestKey})` → `POST /api/sql` body `{query}`; result shape: `{execTime(number ms), affectedRows, columns:[{name,type,nullable}], rows:[[...]]}`; adds query to history (stores raw `pageData.query`, not trimmed; removes duplicates normalized); errors show `err.response?.message || err.message || "Failed to execute query."` in danger pre alert.
- Result rendering:
  - If error: danger alert pre.
  - If success with no columns and result non-empty: success alert "Query executed successfully!" + "Affected rows: N" only when affectedRows truthy.
  - If columns: table sticky header, column names sortable client-side (toggle asc/desc by click, `localeCompare`, nulls first/last logic; no sort preserves order); cells show `NULL` or `truncate(val,2000)`; initial display max 250 rows with "Load remaining (N)" button expanding to all; no rows "No rows found.".
- Footer: "Time: <execTime|0>ms"; if columns: "Rows: <total rows> (Export as CSV)" link downloads CSV all displayed sorted rows with header names; filename `export_<ISO stripped of -:.>.csv`; CSV quoting doubles `"`.
- Empty query execute cancels request and no-ops. Unmount cancels request.

---

## 11. API Preview modal and generated docs

`ui/src/apiPreview/apiPreviewModal.js:1-228`
- Opened from Collections header "API preview" with active collection. Modal class `api-preview-modal`, sidebar tabs, right content header `<activeTab> (<collection.name>)` + close x, content scrolls top on tab change, faded while lazy-loading tab module.
- Base tabs:
  - List/Search, View always.
  - If `collection.type != "view"`: Create, Update, Delete, Realtime, Batch.
  - If auth: separator `<hr>`, List auth methods, Auth with password (disabled unless `passwordAuth.enabled`), Auth with OAuth2 (disabled if `!_superusers` && not `oauth2.enabled`; omitted for `_superusers`), Auth with OTP (disabled unless `otp.enabled`), Auth refresh, Verification (omitted for `_superusers`), Password reset, Email change.
  - Disabled tab tooltip "Not enabled for the collection".
- Common tab block structure: description, SDK code tabs (`JS SDK`, `Dart SDK`, `curl`) with historyKey `pbLastSDK` and links to JS/Dart docs, "API details" alert with HTTP method badge + path (colors info GET, success POST, warning PATCH, danger DELETE) + optional superuser header note, parameter tables, "Example responses" codeBlockTabs by status.

### 11.1 Endpoint documentation produced

| Preview tab | Method & path | Request body / params documented | Example responses |
|---|---|---|---|
| List/Search (`docsList.js:1-277`) | `GET /api/collections/{name}/records` | Query params: `page` Number default 1, `perPage` Number default 30, `sort` String (`-`/`+` prefix; examples `?sort=-created,id`; special `@random`, `@rowid` hidden for view), `filter` String example `?filter=(id='abc' && created>'2022-01-01')` + expandable filter syntax details (operators = != > >= < <= ~ !~ ?= ?!= ?> ?>= ?< ?<= ?~ ?!~, operands literals/fields/functions/quoted strings/numbers/null/bool, grouping `( )` `&&` `||`), `expand` String (up to 6 levels, `?expand=relField1,relField2.subRelField`, appended under `expand`, only viewable relations), `fields` String (comma fields, `*`, expand fields, modifier `:excerpt(maxLength, withEllipsis?)`, example `?fields=*,expand.relField.someField` / `?fields=*,someTextField:excerpt(200,true)`), `skipTotal` Boolean (`1/true` skips count, totalItems/totalPages = -1; SDK default for getFirstListItem/getFullList) | 200 `{page:1,perPage:30,totalPages:1,totalItems:2,items:[record,record]}` where dummy record = `{collectionId,collectionName,...getDummyFieldsData}`; 400 generic "Something went wrong while processing your request."; 403 if listRule null "Only superusers can access this action." |
| View (`docsView.js:1-180`) | `GET /api/collections/{name}/records/{id}` | Path `id` required String; Query `expand`, `fields` | 200 dummy record; 403 if viewRule null; 404 "The requested resource wasn't found." |
| Create (`docsCreate.js:1-414`) | `POST /api/collections/{name}/records` | body JSON or multipart; file upload multipart only. Auth specific fields: `email` required if field required, `emailVisibility` Boolean optional/required per field, `password` required, `passwordConfirm` required, `verified` String optional (string type label in docs) only superusers/manage; table of other non-hidden non-autodate fields excluding auth specifics (for auth excludes password,verified,email,emailVisibility) with name, `(required)` if f.required && !autogeneratePattern else `(optional)`, type label from dummyData (File/String/Number/Boolean/Array/Object/Mixed), link fields docs; Query `expand`, `fields`. Dummy JS body generated by `fullDummyPayload` (deletes id; auth adds password/passwordConfirm `123456789`, deletes verified; update variant adds oldPassword `987654321`, deletes email; file placeholders converted from `"[[new File(...)]]"` to raw). Dart body uses primitivesDummyPayload (drops objects/non-primitives/`[[` placeholders). | 200 dummy record; 400 "Failed to create record." with data sample field `validation_required` "Missing required value." (email for auth); 403 if createRule null "Only superusers can perform this action." |
| Update (`docsUpdate.js:1-242`) | `PATCH /api/collections/{name}/records/{id}` | Path id; body same with auth note that password change invalidates tokens and requires reauth; excluded table fields id/password/verified/email/emailVisibility (auth) or id; Query `expand`, `fields`; example body fullDummyPayload(forUpdate=true) | 200 dummy record; 400 note literal response message "Failed to create record." (source bug line 37) with sample validation_required; 403; 404 (adds at end) |
| Delete (`docsDelete.js:1-147`) | `DELETE /api/collections/{name}/records/{id}` | Path id | 204 `null`; 400 "Failed to delete record. Make sure that the record is not part of a required relation reference."; 403 if deleteRule null; 404 |
| Realtime (`docsRealtime.js:1-190`) | `GET/POST /api/realtime` | SSE subscribe via SDK `pb.collection(name).subscribe('*'|'RECORD_ID', cb, opts)` / unsubscribe; curl SSE `GET /api/realtime` receives `PB_CONNECT` with clientId, then `POST /api/realtime` `{clientId, subscriptions:["<collection>/*"]}`; single-record uses View rule, whole collection uses List/Search rule | Event data format `{action:"create"# create, update or delete, record:dummyRecord}` |
| Batch (`docsBatch.js:1-263`) | `POST /api/batch` | Body `{requests: Array<Request>}`; Request props `url` (may include query), `method` (GET, POST, PUT, PATCH, DELETE), `headers` (custom per-request Authorization unsupported), `body`; multipart uses `@jsonPayload` stringified JSON and files under `requests.N.field` or `requests[N].field`; supported actions: record create POST, update PATCH, upsert PUT (body has id), delete DELETE `/records/{id}`; warning must enable in App settings | 200 array `[{status:200,body:record},...]`; 400 "Batch transaction failed." data.requests.`"1"` `{code:"batch_request_failed",message:"Batch request failed.",response:{status:400,message:"Failed to create record.",data:{id:{code:"validation_min_text_constraint",message:"Must be at least 3 character(s).",params:{min:3}}}}}`; 403 "Batch requests are not allowed." |
| List auth methods (`docsListAuthMethods.js:1-144`) | `GET /api/collections/{name}/auth-methods` | Query `fields`; also executes live `pb.collection(name).listAuthMethods()` on mount and shows real JSON response | 200 live auth methods JSON (or "..." loading); 404 "Missing collection context." |
| Auth with password (`docsAuthWithPassword.js:1-225`) | `POST /api/collections/{name}/auth-with-password` | Body `identity` required String (identityFields joined " or " sentenized), `identityField` optional String (explicit field name when multiple; empty auto), `password` required String; Query `expand`,`fields`; SDK example identity placeholder `YOUR_<IDENTITY_FIELDS_UPPER_JOINED_BY__OR_>` | 200 `{token:"...JWT...",record:dummy}`; 400 "Failed to authenticate." identity validation_required |
| Auth with OAuth2 (`docsAuthWithOAuth2.js:1-261`) | `POST /api/collections/{name}/auth-with-oauth2` | Body `provider` required, `code` required, `codeVerifier` required, `redirectURL` required, `createData` optional (string label but JSON object; auth sign-up data, no files); Query `expand`,`fields`; notes register `${baseURL}/api/oauth2-redirect`; JS `authWithOAuth2({provider:'google'})` or `authWithOAuth2Code` | 200 `{token,record,meta:{id,name,username,email,avatarURL,accessToken,refreshToken,expiry:"2022-01-01 10:00:00.123Z",isNew:false,rawUser:{}}}`; 400 "An error occurred while submitting the form." provider validation_required |
| Auth with OTP (`docsAuthWithOTP.js:1-328`) | Two inner sub-tabs: OTP request `POST /api/collections/{name}/request-otp`; OTP auth `POST /api/collections/{name}/auth-with-otp` | request body `email` required String (sends if exists); auth body `otpId` required String, `password` required String; Query expand/fields on auth; description notes request returns otpId even nonexistent email for enumeration protection and successful email OTP marks user verified | request: 200 `{otpId:"..."}`; 400 "An error occurred while validating the submitted data." email validation_is_email "Must be a valid email address."; 429 "You've send too many OTP requests, please try again later."; auth: 200 token+record; 400 "Failed to authenticate." otpId validation_required |
| Auth refresh (`docsAuthRefresh.js:1-179`) | `POST /api/collections/{name}/auth-refresh` | Requires `Authorization:TOKEN` header; Query expand/fields | 200 token+record; 401 "The request requires valid record authorization token to be set."; 403 "The authorized record model is not allowed to perform this action."; 404 "Missing auth record context." |
| Verification (`docsVerification.js:1-234`) | Sub-tabs Request verification `POST .../request-verification` body `email` required; Confirm verification `POST .../confirm-verification` body `token` required | | both 204 null; both 400 validation_required sample email/token |
| Password reset (`docsPasswordReset.js:1-265`) | Sub-tabs Request password reset `POST .../request-password-reset` body `email` required; Confirm password reset `POST .../confirm-password-reset` body `token` required, `password` required, `passwordConfirm` required | Description: success invalidates all previous auth tokens and marks verified if not already | 204; 400 validation_required |
| Email change (`docsEmailChange.js:1-289`) | Sub-tabs Request email change `POST .../request-email-change` body `newEmail` required (requires Authorization header); Confirm email change `POST .../confirm-email-change` body `token` required, `password` required | Description: success invalidates previous tokens and marks verified if not already | 204; request also 400 newEmail required, 401 valid token required, 403 not allowed; confirm 400 token required |

- Example status code response format always `{status, message, data}`; error field entries `{code, message, params?}`.
- Dummy data per field type (used in examples) via `dummyData(field, forSubmit)` (toolbar above): text primaryKey random 15 else "example text"; editor "Lorem ipsum dolor sit amet..."; number 123.456; bool random; email `test_<digits>@example.com`; url `https://example.com`; date current ISO with space; autodate current ISO (omitted for submit); file names/File objects; relation IDs; select chosen values; json `{example:123}`; geoPoint `{lon:0,lat:0}`; hidden fields skipped (`getDummyFieldsData`). Missing dummyData → `"[[DATA]]"`.

---

## 12. Cross-cutting keyboard shortcuts, storage, events, limits

### 12.1 Keyboard shortcuts

| Shortcut | Scope | Action | Source |
|---|---|---|---|
| `Ctrl/Cmd+S` | Collection editor modal (topmost) | Save and continue (blurs input first, keeps modal open) | `collections/collectionUpsertModal.js:274-291` |
| `Ctrl/Cmd+S` | Record editor main tab (topmost modal) | Save and continue | `records/recordUpsertModal.js:422-439` |
| `Ctrl/Cmd+S` | TinyMCE editor | Prevent default & forward keydown to editor target so parent record modal saves | `base/tinymce.js:256-263` |
| `Ctrl/Cmd+L` | Code editor | Select line | `base/codeEditor.js:322-326` |
| `Ctrl/Cmd+D` | Code editor | Select word | `base/codeEditor.js:328-332` |
| Tab / Shift+Tab | Multiline code editor | Insert/remove one tab char (not in singleLine so tab trap avoided) | `base/codeEditor.js:334-375` |
| Escape | Multiline code editor | Blur (unless autocomplete open; then closes dropdown) | `base/codeEditor.js:69-74,334-338` |
| Enter/Tab | Code editor autocomplete open | Accept active suggestion | `base/codeEditor.js:287-291` |
| ArrowUp/Down | Code editor autocomplete / dropdown popovers | Move active item/focus | `base/codeEditor.js:293-317`, `base/dropdownKeyboardNav.js:32-49` |
| Escape | Modal (not `.manual`) | Close modal | `base/modal.js:200-210` |
| Enter/Space | Record table row / log row | Open record/log modal | `records/recordsList.js:588-593`, `logs/logsList.js:345-350` |
| Ctrl/Cmd+0 | ERD overview | Reset zoom scale to initial | `base/erd.js:218-221` |
| Ctrl/Cmd+A | Code block | Select all code block content | `base/codeBlock.js:41-46` |
| Shift+Click | Bulk checkboxes (records, logs, export collections) | Range select from last selected | `utils.js:1267-1293`; label workaround sets `__shiftKey` |
| Right-click media marker / map | Leaflet | Move marker/point | `base/leaflet.js:101-103` |
| Double-click chart / drag select / axis drag | Logs chart | Reset zoom / zoom to selection / pan | `logs/logsChart.js:306-332,338-396` |
| Middle-click collection / search history | Collections sidebar / history dropdown | Open in new tab | `collectionsSidebar.js:216-219`, `searchHistoryButton.js:99-111` |
| Middle-click file picker record? | no custom | default | — |

### 12.2 localStorage keys

| Key | Value | Written by | Read by |
|---|---|---|---|
| `__pb_superusers__<path>` | SDK LocalAuthStore auth JSON `{token,record}` (SDK internal format) | PocketBase JS SDK `LocalAuthStore` | SDK |
| `pbSettings` | JSON `app.store.settings` (including `"******"` redacted secrets) | `store.js:476` | initial store `store.js:136` |
| `pbColorScheme` | `"light"` / `"dark"` / removed for auto | `store.js:302-307` | `store.js:30` |
| `pbLastFileToken` | superuser file JWT | `pb.js:172` | `pb.js:150`; cleared logout `pb.js:127` |
| `pbPageSidebarWidth` | CSS px width of page sidebar | `base/pageSidebar.js:161` | `base/pageSidebar.js:146` |
| `pbPinnedCollections` | JSON array of collection ids (note: saved via `saveLocalHistory(..., JSON.stringify(array))`, resulting double? getLocalHistory JSON.parse restores; value written as JSON string of JSON string? `saveLocalHistory` sees string and stores raw; reading returns parsed array) | `collectionsSidebar.js:46-48` | `collectionsSidebar.js:8` |
| `pbLastActiveCollection` | active collection id | `collections/pageCollections.js:81` (removed if none) | `pageCollections.js:13` |
| `pbColumns_<collectionId>` | JSON map fieldId→boolean column visibility | `recordsList.js:397` | `recordsList.js:352`, record modal `recordUpsertModal.js:60` (for hidden-field-blur) |
| `draft_<collectionId>_<recordId|"">` | JSON serialized record draft | `recordUpsertModal.js:168` | `recordUpsertModal.js:149` |
| `pbRecordsSearchHistory_<collectionId>` | JSON array up to 15 search strings | `searchHistoryButton.js` via `searchbar` | same |
| `pbLogsSearchHistory` | JSON array search strings | `searchbar` | `pageLogs.js:127` |
| `pbLogSuperuserRequests` | `"0"`/`"1"` | `pageLogs.js:77` | `pageLogs.js:19` |
| `pbLastRecordFilePickerCollection` | collection id | `recordFilePickerModal.js:95` | same line 93 |
| `pbLastTestEmail` | email string | `mailTestModal.js:64` | line 26 |
| `pbSQLConsoleHistory` | JSON array up to 10 raw queries | `pageSQLConsole.js:199` | line 21 |
| `pbLastSDK` | active SDK docs tab index | `codeBlockTabs` with historyKey | same |
| `pbTinymceLastDirection` | `"ltr"`/`"rtl"` | `base/tinymce.js:346,355` | line 329 |

### 12.3 BroadcastChannel / DOM events

- `BroadcastChannel("tabsSync")`: messages `{collections}`, `{settings}`, `{colorScheme}`; listener updates store only if JSON changed (`store.js:431-478`). Sender excludes first load (only broadcasts when old and new non-empty/non-`[]`/non-`{}` and different).
- Custom DOM events:
  - `record:create`, `record:update`, `record:delete`, `record:save` from patched record services (`pb.js:58-115`), used by collections page total count, records list, pickers, file picker.
  - `mount:<pbEvent>`, `unmount:<pbEvent>` for `pbEvent` elements (`main.js:82-109`). Named events in source: `appHeader`, `mainNav`, `loggedUserDropdown`, `colorSchemeDropdown`, `predefinedColorsDropdown`, `pageSidebar`, `pageCollections`, `pageHeaderSecondaryBtns`, `pageHeaderPrimaryBtns`, `recordsSearchbar`? (no pbEvent), `recordsList`, `recordsListTable`, `collectionUpsertModal`, `recordUpsertModal`, `recordPreviewModal`, `recordPreviewTable`, `apiPreviewModal`, various `apiPreview*`, `logsChartContainer`, `logsChart`, `pageLogs`, `logsList`, `logsSettingsModal`, `logPreviewModal`, `logsSettingsForm`, `pageApplicationSettings`, etc. (search `pbEvent:` in files).
  - `pb:lazyExpandSummaryRels` internal relation lazy expansion (`fields/relation/view.js:3,176`).
  - `invalid` capture listener opens `<details>` (`base/autoAccordionOpenOnError.js:1-14`).

### 12.4 Limits / defaults summary

| Behavior | Value | Source |
|---|---|---|
| Records list page size | 40 | `records/recordsList.js:6` |
| Logs list page size | 50 | `logs/logsList.js:3` |
| Relation picker page size | 50 | `records/recordsPickerModal.js:4` |
| Relation picker preload batch | 100 | `records/recordsPickerModal.js:5` |
| File picker page size | 100 | `records/recordFilePickerModal.js:4` |
| Bulk record delete batch | 100 parallel deletes | `records/recordsList.js:223` |
| Modal z-index base | 1000 + highest | `base/modal.js:107-108` |
| Toast duration | info/success 3000ms, error 3500ms | `base/toast.js:46-75` |
| Search history max | 15 | `base/searchHistoryButton.js:27` |
| SQL console initial rows | 250; server returns up to 1000; timeout 3 min | `settings/sql/pageSQLConsole.js:11`, `apis/sql.go:20-21` |
| SQL history max | 10 | `settings/sql/pageSQLConsole.js:161-164` |
| Mail test timeout | 15s | `settings/mail/mailTestModal.js:53-59` |
| S3 test timeout | 30s, debounce 150ms | `base/s3Test.js:40-70` |
| Backups health poll | 3500ms | `settings/backups/backupsList.js:110-112` |
| Collection preview save delay | 1500ms timeout close optimistic | `settings/backups/backupCreateModal.js:33-36` |
| Restore reload delay | 2000ms; installer restore wait 3000ms | `backupRestoreModal.js:36-39`, `pageInstaller.js:107-110` |
| Apple secret max duration | 15777000s (~6 months) | `oauth2/appleOptions.js:52` |
| Relation lazy expand batches | 500 ids, max nested depth 10; relation autocomplete depth 4 | `fields/relation/view.js:1-2,72`, `autocomplete.utils.js:68` |
| File thumb/view truncation | table short max 5, preview max 100, `+N` chip | `fields/file/view.js:16-22` |
| Text/email/etc truncation in table | 150 chars default; editor 200; JSON via truncate 150; log message 1000; SQL cell 2000 | various |
| Sidebar responsive threshold | 1000px | `base/pageSidebar.js:4` |
| Collections compact list threshold | 12 | `collections/collectionsSidebar.js:3` |
| TinyMCE preload | async after active collection has editor field | `base/tinymce.js:562-569` |
| ERD zoom bounds | 0.4–2, default 0.8 | `base/erd.js:4-5,33` |
| Chart height | 150px large / 100px small | `logs/logsChart.js:1-3` |
| Batch defaults UI new rule | maxRequests 200, duration 3, audience "" | `settings/application/rateLimitAccordion.js:184-189` |
| Backup cron default | `0 0 * * *` | `settings/backups/backupsForm.js:8-13,143-145` |

---

## 13. Error / validation behavior specifics

- Field error paths mirror request JSON: `fields.<index>.<prop>` in collection editor, `oauth2.providers.<index>.*`, `indexes.<index>`, `rateLimits.rules.<index>.label`, `meta.*`, `smtp.*`, record field names, `password`, `passwordConfirm`, `email`, etc. The global watcher (`store.js:363-429`) only decorates `[name]` elements; collection editor renders red tab error badges for tabs containing `.error` elements.
- Generic toast on successful/failed actions uses fixed keys to replace duplicates: `collectionSave`, `recordSave`. Others use text as key.
- When API returns 401: checkApiError cancels all requests + clears authStore → `pb.js` authStore listener redirects to `#/login` and closes modals.
- When settings contain redacted secret `"******"`, UI omits them on save via `filterRedactedProps`; password inputs for secrets display placeholder `* * * * * *` when property undefined and Backspace creates empty string to allow clearing.
- Collection save errors use `checkApiError(err,false)` then a single error toast, while other pages use standard checkApiError with toast.
- Record list and total count requests ignore aborted errors; render malformed filters server-side errors as toast and clear list.
- `meta.hideControls` locks existing record modal (shows "Unlock to save") and hides create/collection controls via CSS + SQL confirmation.

---

## 14. Prioritized rebuild backlog (Vite + React + Bootstrap 5)

### MUST — core compatibility / daily admin workflows
1. Bootstrap shell: hash routing with all routes/guards/redirects, `#/` fallback, guest/superuser/blank layouts (`router.js`, `main.js`).
2. SDK client with `LocalAuthStore("__pb_superusers__"+path)`, `x-request-source: pbui`, startup authRefresh, 401 logout handling, error→field error mapping, toasts/confirm/modal stack (`pb.js`, `store.js`, `base/modal.js`, `confirm.js`, `toast.js`).
3. Header nav, user dropdown/logout/manage superusers, settings sidebar, collections sidebar search/pin/overview button/new collection (`appHeader.js`, `settingsSidebar.js`, `collectionsSidebar.js`).
4. Login (password, OTP request/auth, MFA continuation), forgotten password, installer (create + backup upload), confirm password reset/verification/email change pages (`auth/*`).
5. Collections page: record table with field columns, sorting, filter/searchbar history + autocomplete, load more (40), column visibility prefs, bulk select/delete/JSON export, total count, hash query sync, record preview modal (view collections) (`pageCollections.js`, `recordsList.js`, `recordsSearchbar.js`).
6. Record editor modal: create/update/delete/duplicate, field widgets for all types (text, editor TinyMCE or equivalent, number, bool, email, url, date, file upload/preview/delete, relation picker, select, json editor, geoPoint Leaflet, auth email/visibility/password/verified), draft persistence, Ctrl+S save-and-continue, auth actions (send verification/reset, reset tokens, impersonate) (`recordUpsertModal.js`, `fields/*`, pickers, `recordImpersonateModal.js`).
7. Collection editor modal: type switching, Fields tab (add/sort/duplicate/remove field + per-type settings panels), indexes modal, Rules tab (5 rules + authRule/manageRule + field autocomplete + available fields), View query tab with dry-run preview (`collectionUpsertModal.js`, `fieldSettings.js`, tabs, `indexUpsertModal.js`, `collectionViewQueryTab.js`, `autocomplete.utils.js`).
8. Auth collection Options tab: identity/password, OAuth2 providers (picker/settings/options per provider), OTP, MFA, mail templates, token options (`collectionAuthOptionsTab.js` and accordions).
9. Logs page: stats chart with zoom/pan/filter, log list with filters/search/include superusers, load older, bulk JSON export, log preview modal, logs settings modal + delete all (`logs/*`).
10. Application settings: meta appName/appURL/accent color/hideControls, batch, trusted proxy, rate limits CRUD, superuser IPs, confirm on IP restriction (`settings/application/*`).
11. Mail settings + test email modal; Files storage S3 settings + live S3 test; Backups list/create/restore/delete/upload/download + backup options; Crons list/run; Export/Import collections with diff review; SQL console (`settings/*`).
12. API Preview modal tabs with SDK/curl snippets, method/path, params tables, example responses (`apiPreview/*`).
13. localStorage keys/BroadcastChannel tab sync, custom record events, file token cache, `meta.hideControls` locks.

### SHOULD — parity / safety / polish
- Collection changes confirmation modal with renames, deleted fields, multi→single, HTTPS API rule changes, OIDC conflict detection (`collectionChangesConfirmationModal.js`).
- Collections overview modal (ERD with drag/zoom/pan + SVG relations; Rules matrix with null/empty labels) (`collectionsOverviewModal.js`, `base/erd.js`).
- Rich editor toolbar parity, paste sanitization, media-from-collection picker, direction preference.
- Record picker infinite scroll + drag reorder selected; file picker gallery + thumb selector.
- Log chart tooltip, drag zoom, axis pan, reset control, placeholder chart.
- Toast dedupe/keyed replacement, modal focus restoration, Escape/backdrop, unsaved-changes guards.
- Global validation error watcher behavior (inline validity + appended help errors, clear on edit).
- Search history middle-click new tab, collection pin/middle-click new tab.
- Responsive sidebar toggle ≤1000px, resizable sidebar width persisted.
- Draft recovery alert + discard, quota failure cleanup.
- Full keyboard shortcuts (Ctrl+S, code editor shortcuts, dropdown arrow nav, ERD Ctrl+0, row Enter/Space).
- Collection parse/build index utility with presets and error paths.
- Readonly markdown-free docs info blocks in API preview (filter syntax, expand, fields).
- Extensions script bootstrap + global hook points (routes/fieldTypes/collectionTypes/store) if extension compatibility required.

### NICE — edge/UX extras
- TinyMCE preload optimization, image thumbnail canvas generation, concurrency semaphore for file thumbnails, TinyMCE lazy loading.
- Cross-tab settings/collections sync in real time.
- Theme-color meta, favicon https/prod switch, accent contrast validation, animation suppression on theme switch.
- Color scheme Auto media-query listener, predefined accent colors palette.
- Leaflet address search via Nominatim with abort/debounce and marker tooltip.
- Rate limit predefined tag datalist dynamically built from live collections + info modal.
- API preview lazy dynamic imports + persisted SDK tab choice (`pbLastSDK`).
- Copy buttons everywhere (JSON, IDs, fields, placeholders, backup names/tokens), formatted date hover with timezone.
- SQL console history dropdown, client sort & CSV export, caveats popover, confirm heuristic.
- Backup upload confirm, optimistic restore timers, health polling, restore progress feel.
- Import collections "Replace with original IDs" helper and side-by-side property-level diff table.
- Soft/dead-code caveats noted during port: `cronsList.js:41` `ApiClient.error` undefined; records picker modal footer dead file-thumb block; collectionChangesConfirmation only warns rules on https; superuser accordion error icon checks `errors.batch` instead of `errors.superuserIPs`; update docs 400 message says "Failed to create record."; import page `deleteMissing` hardcoded true/merge behavior; settings `s3ConfigFields` secret/redaction logic; field `password` no view/input (handled separately in auth record modal).

---

## 15. Quick file index (key modules)

| Area | Files |
|---|---|
| Core | `ui/src/main.js`, `router.js`, `store.js`, `pb.js`, `utils.js`, `mimeTypes.js`, `ui/index.html` |
| Base components | `ui/src/base/{appHeader,modal,toast,confirm,fieldSettings,ruleField,codeEditor,codeBlock,codeBlockTabs,select,searchbar,searchHistoryButton,sortable,dragline,pageSidebar,refreshButton,copyButton,formattedDate,slide,tooltip,colorPicker,filePreviewModal,uploadedFileThumb,erd,leaflet,s3ConfigFields,s3Test,tinymce,autoAccordionOpenOnError,dropdownKeyboardNav,credits}.js` |
| Auth | `ui/src/auth/{pageSuperuserLogin,pageInstaller,pageRequestSuperuserPasswordReset,pageConfirmPasswordReset,pageConfirmVerification,pageConfirmEmailChange}.js` |
| Collections | `ui/src/collections/{pageCollections,collectionsSidebar,collectionUpsertModal,collectionFieldsTab,collectionRulesTab,collectionViewQueryTab,collectionAuthOptionsTab,addCollectionFieldButton,autocomplete.utils,indexUpsertModal,collectionsOverviewModal,collectionChangesConfirmationModal,emailTemplateAccordion,passwordAuthAccordion,oauth2Accordion,otpAccordion,mfaAccordion,tokenOptionsAccordion,providerPickerModal,providerSettingsModal}.js`, `oauth2/{apple,lark,microsoft,oidc,selfhost}Options.js` |
| Records | `ui/src/records/{recordsList,recordsSearchbar,recordUpsertModal,recordPreviewModal,recordImpersonateModal,recordSummary,recordsPickerModal,recordFilePickerModal,recordFileThumb}.js` |
| Fields | `ui/src/fields/<type>/{init,settings,input,view,onrecordsave,onrecordduplicate}.js` for `text,editor,number,bool,email,url,date,autodate,file,relation,select,json,geoPoint,password` |
| Logs | `ui/src/logs/{pageLogs,logsChart,logsList,logPreviewModal,logsSettingsModal,logLevel,defaultLogLevels}.js` |
| Settings | `ui/src/settings/{settingsSidebar,application/*,mail/*,storage/*,backups/*,crons/*,sync/*,sql/*}` |
| API preview | `ui/src/apiPreview/{apiPreviewModal,docs*,expandInfo,fieldsInfo,filterSyntax}.js` |
