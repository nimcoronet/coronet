# 07 — PocketBase Superuser (Admin) UI Reference

Scope: functional specification of the PocketBase superuser dashboard implemented in vanilla JS under `tmp/pocketbase/ui/src` plus `tmp/pocketbase/ui/index.html`. Target: rebuild in Vite + React + Bootstrap 5. Source version shown in `tmp/pocketbase/ui/.env`: `PB_VERSION = "v0.43.1"`; SDK dependency `pocketbase ^0.29.0` (`tmp/pocketbase/ui/package.json:12-15`).

All paths below are relative to repo root unless shown as `ui/src/...` (meaning `tmp/pocketbase/ui/src/...`). Citations give operating line numbers in the inspected source. Statements not directly evidenced by source are marked **UNVERIFIED**.

---

## 1. Runtime bootstrap, libraries, global architecture

| Item | Spec | Source |
|---|---|---|
| HTML shell | `<title>PocketBase</title>`, viewport meta, loads `/libs/shablon/shablon.iife.js`, uPlot CSS+IIFE, Prism JS (`data-manual`), body `noscript`, module `/src/main.js`. | `ui/index.html:1-21` |
| Build | Vite, `envPrefix: "PB"`, `base: "./"`, alias `@` -> `src`. | `ui/vite.config.js:1-15` |
| Env | `PB_BACKEND_URL="../"` (dev override `http://127.0.0.1:8090`), docs URLs, `PB_VERSION=v0.43.1`. All env vars start with `PB_`. | `ui/.env:1-16`, `ui/.env.development:1` |
| Global `t` | Shablon reactive DOM builder (`t.div`, `t.input`, etc.). `main.js` wraps global `t` in a Proxy that supports `pbEvent` config: dispatches `mount:<pbEvent>` / `unmount:<pbEvent>` document CustomEvents. | `ui/src/main.js:82-109` |
| Global mount tree | `document.body.prepend(t.main(...))` with class `app` + `hide-controls` when `app.store.settings?.meta?.hideControls`; contains `appHeader()` and `app.store.page`. | `ui/src/main.js:111-125` |
| Extensions | Loads `<script type="module" src={pb.buildURL("/_/extensions.js")}>`; on `load`/`error` sets `app.store._ready=true`; router initialized when `_ready` turns true. Extensions may register custom routes/field types/collection types by mutating globals (`app.routes`, `app.fieldTypes`, `app.collectionTypes`, `app.oauth2`, etc.). | `ui/src/main.js:127-147` |
| Module load order | Imports all base components, API preview, records, fields, collections, logs modals before header/router init. | `ui/src/main.js:1-80` |
| Services | PocketBase JS SDK (`PocketBase`), Leaflet (`leaflet`), TinyMCE `/libs/tinymce/tinymce.min.js`, uPlot, Prism, Shablon. No Bootstrap currently. | `ui/package.json:11-15`; `ui/src/base/tinymce.js:525-538`; `ui/src/base/leaflet.js:1-7` |

### 1.1 Global state store (`app.store`)

File: `ui/src/store.js`.

| Key | Default / behavior | Source |
|---|---|---|
| `_ready` | `false`; gate for router. | `ui/src/store.js:9` |
| `superuser` | Current auth record from `app.pb.authStore.record`. | `ui/src/store.js:12`; `ui/src/pb.js:41-42` |
| `showHeader` | `true`; routes set `false` for guest/blank layouts. | `ui/src/store.js:15`; `ui/src/router.js:55,86,112` |
| `page` | Default loading placeholder until route handler resolves. | `ui/src/store.js:17-21` |
| `mainLogo`, `headerLogo` | `images/logo.svg`, `images/logo_white.svg` relative to base. | `ui/src/store.js:23-24` |
| `favicon` | Empty falls back to `images/favicon_prod.png` on `https://`, else `images/favicon.png`. | `ui/src/store.js:25,279-294` |
| `title` | String or array; document title = title parts joined `" - "` plus `settings.meta.appName` if set. Reset to `""` on `hashchange`. | `ui/src/store.js:27,244-260` |
| color scheme | `userColorScheme` from `localStorage.pbColorScheme` (`""` auto / `"light"` / `"dark"`); `activeColorScheme` = user value else OS `matchMedia("(prefers-color-scheme: dark)")`, default light. Sets `html[data-color-scheme]`; temporarily sets `--animationSpeed:0` for 100ms. `matchMedia` change listener updates auto scheme. | `ui/src/store.js:29-39,296-324` |
| settings | Initial from `localStorage.pbSettings` via `getLocalHistory`, refreshed by `loadSettings()`: `GET /api/settings` via `pb.settings.getAll({requestKey:"appStore.loadSettings"})`. Persisted JSON to `pbSettings` on change; broadcast to other tabs. | `ui/src/store.js:3,136-152,467-478` |
| settings side effects | `meta.accentColor` sets `<meta name="theme-color">` content and CSS var `--accentColor` on `:root`; removed if empty. | `ui/src/store.js:262-277` |
| collections | Array sorted by type (auth, base, view) then name; system (`_`-prefixed) last within group. `loadCollections(activeIdOrName)`: parallel `GET /api/collections/meta/scaffolds` (`pb.collections.getScaffolds`) and `GET /api/collections` full list (`pb.collections.getFullList`); stores scaffolds + collections; active collection identifier `_activeCollectionIdOrName` (id or name), `activeCollection` getter fallback to first. `silentlyReloadCollections()` reloads full list without scaffolds, logs warning on error. `addOrUpdateCollection(collection)` updates/replaces sorted. | `ui/src/store.js:154-225`; `ui/src/utils.js:1424-1475` |
| oauth2Providers | `GET /api/collections/meta/oauth2-providers` via `pb.collections.getAllOAuth2Providers()`. | `ui/src/store.js:227-241` |
| predefinedAccentColors | `["#1055c9","#a3142a","#096d5c","#e6620a","#007d9c","#3f3da9"]`. | `ui/src/store.js:127-134` |
| headerLinks | Collections (`#/collections`, `ri-database-2-line`), Logs (`#/logs`, `ri-bar-chart-box-line`), Settings (`#/settings`, `ri-settings-3-line`). | `ui/src/store.js:58-75` |
| settingsNavGroups | System: Application `#/settings` (`ri-home-gear-line`), Mail settings `#/settings/mail` (`ri-send-plane-2-line`), Files storage `#/settings/storage` (`ri-archive-drawer-line`), Backups `#/settings/backups` (`ri-archive-line`), Crons `#/settings/crons` (`ri-time-line`). Sync: Export collections `#/settings/export-collections` (`ri-uninstall-line`), Import collections `#/settings/import-collections` (`ri-install-line`). Debug: SQL console `#/settings/sql` (`ri-terminal-box-line`). | `ui/src/store.js:77-125` |
| creditLinks | Docs (env `PB_DOCS_URL`, `ri-book-open-line`), `PocketBase v0.43.1` (env `PB_RELEASES`, `ri-git-pull-request-line`). | `ui/src/store.js:44-57` |

### 1.2 API error handling (`app.checkApiError`)

`ui/src/pb.js:184-233`:

1. Ignores non-Error and `err.isAbort` (logs warning).
2. `statusCode = err.status << 0`, `response = err.response || {}`.
3. If `showToast` (default `true`): `app.toasts.error(response.message || err.message || "Something went wrong!")`.
4. Status 0: `console.log(err)`.
5. If `response.data` non-empty object/array: `app.store.errors = response.data`.
6. Status 401: `app.pb.cancelAllRequests()` then `app.pb.authStore.clear()` (redirects to `#/login` via authStore change).

Form error rendering (`ui/src/store.js:329-429`): a reactive watcher scans all DOM elements with a `name` attribute (skipping `.no-error`), finds top wrapper `.field-list`, `.fields`, or `.field`, looks up error via `getByPath(app.store.errors, name)` (dot path, e.g. `fields.0.name`, `rateLimits.rules.0.label`). Message = `err.message`, or if absent, concatenates one-level nested keys as `key: message` joined `\n`. Adds `.error` to wrapper, sets input `data-error=true`, adds `input`/`change` listener to clear that path from store errors. Inline inputs with class `.inline-error` use `setCustomValidity` + `reportValidity` and `title`; others append `<div class="field-help error generated-error" data-input-name="name">message</div>` after wrapper.

Error response shape expected everywhere (`ui/src/apiPreview/docsCreate.js:33-46`, etc.):

```json
{
  "status": 400,
  "message": "Failed to create record.",
  "data": {
    "someField": { "code": "validation_required", "message": "Missing required value." }
  }
}
```

Other documented codes/messages in UI: `validation_is_email` / `"Must be a valid email address."` (`docsAuthWithOTP.js:167-172`), `invalid_json` / `"Invalid JSON data"` synthesized client-side (`fields/json/onrecordsave.js:15-28`), `"Only superusers can access this action."` 403, `"The requested resource wasn't found."` 404, `"Batch transaction failed."` with `requests.1.code=batch_request_failed` (`docsBatch.js:27-65`), `"Missing collection context."` 404 (`docsListAuthMethods.js:16-24`), auth-refresh 401/403/404 messages (`docsAuthRefresh.js:24-53`), `validation_min_text_constraint` / `"Must be at least 3 character(s)."` with `params.min` (`docsBatch.js:42-46`).

---

## 2. Routing and layouts

File: `ui/src/router.js`. Hash router, definitions registered via `app.routes.guestOnly/superuserOnly/blank`; fallback `#/collections` (`router.js:16`). Router instantiated by external `router()` helper from Shablon (`router.js:119-125`). Routes accept `route.path`, `route.query` (values arrays because parsed from hash query), `route.params`.

| Route | Guard | Page | Source |
|---|---|---|---|
| `#/pbinstall/{token}` | guestOnly | Installer / first superuser setup | `router.js:129-132` |
| `#/login` | guestOnly | Superuser login | `router.js:133-135` |
| `#/request-password-reset` | guestOnly | Forgotten superuser password | `router.js:136-139` |
| `#/auth/confirm-password-reset/{token}` | blank | Confirm password reset (for auth collection encoded in token) | `router.js:142-145` |
| `#/auth/confirm-verification/{token}` | blank | Confirm verification | `router.js:146-149` |
| `#/auth/confirm-email-change/{token}` | blank | Confirm email change | `router.js:150-153` |
| `#/collections` | superuserOnly | Collections + records | `router.js:155` |
| `#/logs` | superuserOnly | Logs | `router.js:156` |
| `#/settings` | superuserOnly | Application settings | `router.js:157` |
| `#/settings/mail` | superuserOnly | Mail settings | `router.js:158` |
| `#/settings/storage` | superuserOnly | Files storage settings | `router.js:159` |
| `#/settings/backups` | superuserOnly | Backups | `router.js:160` |
| `#/settings/crons` | superuserOnly | Crons | `router.js:161` |
| `#/settings/export-collections` | superuserOnly | Export collections | `router.js:162` |
| `#/settings/import-collections` | superuserOnly | Import collections | `router.js:163` |
| `#/settings/sql` | superuserOnly | SQL console | `router.js:164` |

Guard behavior:
- `guestOnly`: if `pb.authStore.isValid && pb.authStore.record?.id`, `window.location.hash = "#/"`; else `showHeader=false`, render page (`router.js:44-58`).
- `superuserOnly`: if not valid or no record id, redirect `#/login`; else `showHeader=true`, render page (`router.js:75-89`).
- `blank`: no check, `showHeader=false` (`router.js:106-115`).
- Registration throws if router already initialized (`store._ready`) (`router.js:45-47,76-78,107-109`).

Hash query parameter helpers (`ui/src/utils.js:938-1013`): `getHashQueryParams` parses after `?` via `URLSearchParams`; `replaceHashQueryParams(params, updateHistory=null)` sets values, deletes keys whose value is empty (`isEmpty`: null/""/[]/{}), `updateHistory=true` pushes history, `false` no-op, null replaces state. Note helper reads `window.location.hash` for query parse while using passed `customHash` for `?` position (`utils.js:938-949`) — edge quirk to preserve or improve.

`isActivePath(href, subPathPattern=true)`: exact-ish regex anchored, exact mode allows only optional trailing slash + optional `?query`; subpath mode allows any suffix (`utils.js:915-926`). Used by header/settings sidebar active highlight (`base/appHeader.js:44`, `settings/settingsSidebar.js:30-33`).

---

## 3. Global chrome

### 3.1 Top header (`ui/src/base/appHeader.js`)

Shown only if `store._ready && showHeader && superuser.id` (`appHeader.js:1-5`). Structure:
- Logo link `#/` with `headerLogo` (`appHeader.js:25-28`).
- Main nav from `headerLinks`; local `#/` links open same tab, other links `_blank` + `rel=noopener noreferrer`; active class based on `isActivePath`; icon + label (`appHeader.js:29-57`). On mount/hashchange scroll active item into view (`appHeader.js:12-23`).
- Spacer.
- Color scheme popover button: icon sun/moon based on `activeColorScheme`; dropdown `#color-scheme-dropdown` options Light (`light`, `ri-sun-line`), Dark (`dark`, `ri-moon-line`), Auto (`""`, `ri-subtract-line`); click hides popover and sets `app.store.userColorScheme` (`appHeader.js:102-149`).
- Logged user button shows `superuser.email` + arrow, popover `#logged-user-dropdown`:
  - "Manage superusers" link `#/collections?collection=_superusers` (`ri-group-line`), hides popover.
  - `<hr>`.
  - "Logout" danger button (`ri-logout-circle-line`) -> `app.pb.authStore.clear()`.
  (`appHeader.js:60-97`)

### 3.2 Footers / credits

Pages render footer `.page-footer` with total counts where relevant and `app.components.credits()` (`ui/src/base/credits.js:9-36`): anchors from `store.creditLinks`, external target/rel when not `#/`, active class via exact `isActivePath(link.href,false)`.

### 3.3 Sidebars (`ui/src/base/pageSidebar.js`)

- Generic resizable aside `.page-sidebar`; width persisted in `localStorage` key `pbPageSidebarWidth` by default (`pageSidebar.js:43,145-163`).
- Responsive threshold 1000px: when `window.innerWidth <= 1000`, sets `data-responsive=true`, inserts toggle button `ri-menu-2-line` before `.page-header .breadcrumbs`, toggles `.active`; outside click closes unless click inside `.page-sidebar`, `.app-header`, `.modal` (`pageSidebar.js:4,54-118`).
- `dragline` handles mousedown/touchstart horizontal resize (`ui/src/base/dragline.js:22-123`).

### 3.4 Settings sidebar (`ui/src/settings/settingsSidebar.js`)

Renders groups from `store.settingsNavGroups` as `<details open data-group="<name>">` with summary and `.nav-item` links; active via exact path match (`settingsSidebar.js:7-53`).

### 3.5 Collections sidebar (`ui/src/collections/collectionsSidebar.js`)

- Sidebar width key default (`pbPageSidebarWidth`).
- Search input placeholder `"Search collections..."`; filters `(name + id + type).toLowerCase()` with spaces stripped; clear button (`ri-close-line`, tooltip "Clear"); overview button (`ri-organization-chart`, tooltip "Collections overview", disabled while loading) opens Collections overview modal (`collectionsSidebar.js:69-109`).
- Empty search result block: "No collections found." + "Clear search" button (`collectionsSidebar.js:111-130`).
- Standalone loader when loading and no collections (`collectionsSidebar.js:132-136`).
- Lists:
  - "Pinned" group (`nav-group-pinned-collections`), open by default, only if pinned items.
  - "Collections" (or "Others" if pinned non-empty) regular non-system group, open; system collections excluded here.
  - "System" group, opens automatically when search non-empty.
  - Compact class when `regularCollections.length + pinnedCollections >= 12` (buggy comparison in source: array + array; treat intended threshold 12) (`collectionsSidebar.js:3,137-181`).
- Item button `.nav-item` with type icon (`app.collectionTypes[type].icon`, fallback `ri-puzzle-line`), name, warning icon if auth collection has `oauth2.enabled` and zero providers (tooltip `"OAuth2 auth is enabled but the collection doesn't have any registered providers"`), pin toggle (`ri-unpin-line`/`ri-pushpin-line`, title Pin/Unpin), title attr name. Left click sets `store.activeCollection = collection.name`; auxclick (middle click) opens new tab `#/collections?collection=<name>` (`collectionsSidebar.js:208-272`). Pinned IDs stored in `localStorage.pbPinnedCollections` (`collectionsSidebar.js:1,7-8,44-48`).
- Bottom "New collection" button (`ri-add-line`) visible unless searching with no matches; opens collection upsert modal with `{}` and sets active collection on save (`collectionsSidebar.js:182-202`).

---

## 4. Shared UI components and conventions

### 4.1 Modal system (`ui/src/base/modal.js`)

- `app.modals.open(el)`: requires connected element; awaits `el.onbeforeopen(el)` (return `false` cancels); sets up `onafteropen` via ResizeObserver when height > 0; stores previous active element; sets `el._forceClose` on `popstate` to force close; z-index = max(1000, largestOpenModalZ)+1; sets attribute `data-modal-state="open"` (`modal.js:70-112`).
- `app.modals.close(el=null, forceClose=false)`: default topmost by largest z-index; removes popstate; if forceClose calls `onbeforeclose(el,true)` ignoring result and sets state close + `onafterclose(el,true)`; otherwise awaits `onbeforeclose(el,false)` (false cancels), waits via ResizeObserver for height <= 0 then calls `onafterclose`, sets close; restores focus to prior element then blurs on next tick (`modal.js:130-174`).
- `initModal`: tabindex `-1`, focuses `[autofocus]` or el; Escape closes unless `.manual` or event target inside modal (only closes when target is modal itself); mousedown/touchstart+click backdrop dismissal unless `.manual` or started/ended inside; restores focus (`modal.js:176-239`).
- `getTop()` returns highest z-index open modal (`modal.js:263-269`).
- Modals dynamically appended to `document.body`, typically removed in `onafterclose`.
- Popovers (`popover="auto"` / `"manual"` / `"hint"`) with `popovertarget` used for dropdowns; keyboard nav handler supports ArrowUp/ArrowDown over `.dropdown-item`, focuses single input on alphanumeric key, marks `data-popover-state` (`ui/src/base/dropdownKeyboardNav.js:3-104`).

### 4.2 Confirm dialog (`ui/src/base/confirm.js`)

`app.modals.confirm(textOrElem, yesCallback, noCallback, settings={className:"sm", yesButton:"Yes", noButton:"No"})`. Centered modal `.modal.popup.manual`. Content can be string (`h6`), function, or Element. Two equal buttons: No (secondary, left) and Yes (warning, right). Callback awaited; showing loading spinner while waiting; if callback returns `false` dialog stays open; catches/logs errors; then closes (`confirm.js:21-157`). Not dismissible by backdrop/Escape (`.manual`).

### 4.3 Toasts (`ui/src/base/toast.js`)

- `app.toasts.info` duration 3000ms, `success` 3000ms, `error` 3500ms; `addToast(content, {duration,key,type="info"})`; container `.toasts-container` appended to body, `prepend` new toast; same key/content replaces existing without animation; toast has icon, content, Clear (`ri-close-line`) button; timer pauses on mouseover and resumes on mouseout; removing animates `.removing` 300ms; `remove(ref, animate)`, `removeAll(animate)` (`toast.js:1-159`).

### 4.4 Search bar + history (`ui/src/base/searchbar.js`, `searchHistoryButton.js`)

- `app.components.searchbar`: form `.fields.searchbar`; optional history button; single-line code editor (`language:"pbrule"`), placeholder, disabled, autocomplete; shows submit "Search" pill when local value differs from committed value, and "Clear" button whenever value non-empty; Enter submits (`searchbar.js:18-128`; single-line Enter in codeEditor clicks hidden submit `codeEditor.js:377-382`).
- `searchHistoryButton`: localStorage key `historyKey` array, default max 15; adds non-empty values on change (unshift, dedupe); displays "Search history", "Your recent searches will show up here." if empty; click selects and re-adds; auxclick opens new tab with hash query param `openInNewTabParam` default `"filter"`; per-item X removes; tooltip "Search history" (`searchHistoryButton.js:19-155`).
- Search normalization (`utils.js:1115-1137`): if term is empty or no fallback fields returns trimmed term; if contains any of `= ~ > <` treats as raw filter expression; otherwise strips leading/trailing quotes (unless numeric/true/false) and builds `field?~{:searchTerm}` for each fallback field joined `||` using `pb.filter`. Used by records list, total count, logs, pickers.

### 4.5 Rule field (`ui/src/base/ruleField.js`)

- Label default `"Rule"`; when value `null` (locked/superusers-only), shows label suffix `"(Superusers only)"`, `.locked` class and overlay button `"Unlock and set custom rule"` (`ri-lock-unlock-line`) which restores previous value or `""` and focuses editor (`ruleField.js:60-79,104-135`).
- When unlocked: code editor language `pbrule`, placeholder default `"Leave empty to grant everyone access..."`, autocomplete callback; if nullable (default true) shows button `"Set superusers only"` (`ri-lock-line`) which saves previous value and sets value `null` (`ruleField.js:26-47,137-160`).
- Dispatches custom `change` event with detail new value (`ruleField.js:54-58`).

### 4.6 Code editor / code block (`ui/src/base/codeEditor.js`, `codeBlock.js`, `codeBlockTabs.js`)

- Code editor: contenteditable `plaintext-only`, Prism highlight overlay synced scroll, optional `singleLine`, placeholder, name, required, disabled, autocomplete (array or async function; debounce 50ms; word chars include alphabetic/number/`_@:."'{}`; dropdown suggestions `.dropdown-item`, active first, Enter/Tab inserts active, ArrowUp/Down navigate, click replaces word; closes on Escape/blur/scroll; hides when selection offscreen). Keyboard shortcuts: Ctrl/Cmd+L select line, Ctrl/Cmd+D select word; Escape blurs; Tab inserts `\t`, Shift+Tab removes preceding tab; single-line Enter triggers hidden submit; overlay highlight not applied above 850 chars (plain fallback) (`codeEditor.js:24-541`).
- Rule syntax Prism language `pbrule`: strings/numbers/functions from JS, boolean `true|false`, constant `null`, comment `//`, italic `_via_` and `:\w+`, keyword operators `&& || ?!~ != >= <= = ~ > <` etc. (`utils.js:10-24`).
- Code block: readonly Prism with NormalizeWhitespace (`remove-trailing`, `remove-indent`, `left-trim`, `right-trim`), footnote slot; Ctrl/Cmd+A selects all text (`codeBlock.js:18-78`).
- Code block tabs: `.tabs-header` with `.tab-item` buttons, active tab index optionally persisted in localStorage `historyKey` (integer), renders active tab's props into codeBlock; hidden if no tabs (`codeBlockTabs.js:26-96`). Used for SDK examples (`historyKey: "pbLastSDK"`), API responses.

### 4.7 Custom select (`ui/src/base/select.js`)

- Single if `max=1` else multiple; options `{value,label?,selected?}` (label can function/node); click toggles; if max reached drops oldest; single closes popover; required single cannot be unset; when options length >= `searchThreshold` (6) shows search input (case-insensitive, spaces stripped, 100ms debounce) with Clear; shows "No items found"; selected chips with unset `ri-close-line` unless disabled/required-single; emits change with selected option objects (`select.js:27-349`).
- Color picker: `<input type=color>`, output swatch with contrast color, optional predefined colors dropdown; input debounced 50ms, lowercases on change (`colorPicker.js:19-143`).
- Copy button: copies text/function value to clipboard, swaps icon to `ri-check-double-line` for 500ms, tooltip "Copied" (`copyButton.js:18-61`).
- Sortable: drag single-level list; optional handle selector; on drop calls `onchange(sortedClone, fromIndex, toIndex)`; adds `data-sortable-child`, sets draggable on handle/item (`sortable.js:21-200`).
- Slide: wrapper `.slide-block.hidden` toggled by boolean function, sets `data-slide=1` after 200ms to animate (`slide.js:20-38`).
- Formatted date: if full renders local datetime primary + original UTC `YYYY-MM-DD HH:mm:ss.nnnZ` secondary; if short splits empty space into date/time primary+secondary; tooltip on short shows local datetime + timezone name (`formattedDate.js:4-54`). `toLocalDatetime` formats `YYYY-MM-DD HH:mm:ss.nnn` local; `toRFC3339Datetime` converts input to `YYYY-MM-DD HH:mm:ss.nnnZ`; `toDatetimeLocalInputValue` -> `YYYY-MM-DDTHH:mm:ss` (`utils.js:696-788`).
- Tooltip: `app.attrs.tooltip(textOrFunc, position="top", styleClass="")` returns function for `ariaDescription`, showing single global `.pb-tooltip[popover=manual]` on mouseenter/focusin; positions left/right/top/top-left/top-right/bottom/bottom-left/bottom-right/bottom with 5px gap and viewport clamping; hides on mouseleave/focusout/blur (`tooltip.js:1-163`).
- Uploaded file thumb: local `File` -> image square-cropped 100x100 base64 canvas thumbnail; non-image/file type icon (`uploadedFileThumb.js:18-86`).
- Record file thumb: image lazy loads via semaphore max 10 concurrent URL resolution, calls `app.getFileToken(collectionId)` then `pb.files.getURL(record, filename, {thumb:"100x100", token})`; click image/audio/video/pdf opens file preview modal (re-resolves URL; image uses `<img>`, others `<object>`), non-preview files download via anchor; title `"Preview <name>"` or `"Download <name>"`; tooltip/filename footer with "Open in new tab" (`recordFileThumb.js:53-150`; `base/filePreviewModal.js:14-120`).
- S3 config fields and connection test: see Settings sections.
- ERD: draggable/zoomable SVG diagram of collections+fields, relation fields `relation` connect from source field row to target collection id row with orthogonal arrows; zoom wheel between 0.4 and 2, pan left-drag, controls zoom in/out ±0.05, Ctrl/Cmd+0 resets scale, hover highlights collection and connected relations; columns default 5, marginX 90, marginY 70, scale 0.8, height 500 (`base/erd.js:4-468`).

### 4.8 Field settings accordion base (`ui/src/base/fieldSettings.js`)

Used by every field in collection editor Fields tab:
- `<details class="accordion record-field-settings field-type-<type>">`; summary: drag handle `ri-draggable`, type icon (tooltip `<type>` or `<type> (system)`), name text input (`name="fields.<index>.name"`, required, placeholder `"Field name*"`, disabled for deleted/system; slugified on change via `utils.slugify`; old name changes update index columns via `replaceIndexColumn` and `auth.passwordAuth.identityFields` via `replaceIdentityFields`), labels: Required (success), Hidden (danger) else Presentable (info).
- Buttons: settings circle button `ri-settings-3-line` toggles details open (red if field has error at `fields.<index>`); restore button `ri-restart-line` when marked deleted; delete does not remove existing field immediately — sets `@toDelete=true`; new fields (`!field.id`) with delete remove via splice.
- Footer: optional `Presentable` checkbox (disabled if hidden; turning hidden on disables presentable with info toast `"The field cannot be presentable if hidden."`), `Hidden` checkbox (tooltip `"Hide from the JSON API response and filters."`), More options button + popover: "Duplicate" (clone with `id:""`, `system:false`, name unique `<name>_copy` numbered, primaryKey false, clears `@toDelete`, inserts after current, opens details) and "Remove" (hidden for system). `showPresentable/showHidden/showDuplicate/showRemove` toggles per field type.
- Protected options: for `id` and auth `password`/`tokenKey`, `required` reverts with info toast `"The option cannot be changed for field \"<name>\"."`; for `id` and auth `password`/`tokenKey`/`email`, `hidden` reverts with same toast (`fieldSettings.js:6-440`).
- Add field button (`ui/src/collections/addCollectionFieldButton.js:4-104`): "New field" opens dropdown listing all `app.fieldTypes` that have `settings`, skipping `password`; new field object `{id:"", name: unique type name (type2...), type, system:false, hidden:false, presentable:false, required:false, __focus:true}` inserted after last non-autodate field (so before trailing autodate) unless autodate then append.
- Index list: sorted draggable index labels; each shows `Unique:` prefix if parsed unique and columns joined `, `; error at `indexes.<i>` adds `.danger.error` and tooltip message; opens index upsert modal; plus "New index" button (`collectionFieldsTab.js:33-80`).

### 4.9 Keyboard shortcuts/events (complete inventory)

| Shortcut / input | Context | Behavior | Source |
|---|---|---|---|
| `Ctrl/Cmd+S` | Collection upsert modal | Blur focused input, `confirmSave(false)` (save and continue), restore focus; only top modal. Global listener on modal keydown. | `collectionUpsertModal.js:274-291` |
| `Ctrl/Cmd+S` | Record upsert main tab | Save and continue (`save(false)`); keydown listener on window, checks top modal. | `recordUpsertModal.js:423-438` |
| `Ctrl/Cmd+S` | Inside TinyMCE | Prevent + stop propagation, re-dispatch KeyboardEvent on hidden textarea so modal handler runs. | `tinymce.js:256-263` |
| `Esc` | Modal | Close if not `.manual` and event target is modal itself (i.e., focus on backdrop), not inner controls. | `modal.js:200-210` |
| `Esc` | Code editor / autocomplete | Autocomplete dropdown closes via window listener; non-singleLine Escape blurs editor. | `codeEditor.js:69-73,335-338` |
| `Enter`/`Tab` | Code editor autocomplete | Insert active suggestion. | `codeEditor.js:287-291` |
| `ArrowUp`/`ArrowDown` | Code editor autocomplete, dropdown nav | Navigate suggestions / `.dropdown-item` options. | `codeEditor.js:293-317`; `dropdownKeyboardNav.js:32-49` |
| `Ctrl/Cmd+L` / `Ctrl/Cmd+D` | Code editor | Select line / select word. | `codeEditor.js:322-332` |
| `Tab` / `Shift+Tab` | Multiline code editor | Insert tab / remove tab around selection. | `codeEditor.js:340-375` |
| `Enter` | Single-line code editor | Triggers hidden submit. | `codeEditor.js:377-382` |
| `Ctrl/Cmd+A` | Code block | Select all block text. | `codeBlock.js:41-46` |
| `Ctrl/Cmd+0` | ERD | Reset scale. | `erd.js:218-222` |
| `Enter` / `Space` | Record/log table row (`role=button` or tabIndex) | Open selected record/log. | `recordsList.js:588-593`; `logsList.js:345-350` |
| `Enter` (autocomplete search) | Global search bars | Submit form; code editor hidden submit. | `codeEditor.js:377-382`; `searchbar.js:66-69` |
| `Shift+Click` | Bulk checkboxes | Range selection from last selected ID to clicked record (records/logs/export). | `recordsList.js:611-621`; `utils.js:1267-1293`; `logsList.js:369-379`; `pageExportCollections.js:144-154` |
| `Escape` | Autocomplete dropdown / modal | close. | `codeEditor.js:69-73`; `modal.js:200-210` |
| TinyMCE `Ctrl/Cmd+S` | Editor | forwarded save. | `tinymce.js:257-263` |

---

## 5. Guest / auth pages

### 5.1 Installer (`#/pbinstall/{token}`)

File: `ui/src/auth/pageInstaller.js`.
- Reads `route.params.token`, uses SDK `getTokenPayload(token)`. If `payload.type != "auth"` or `isTokenExpired(token)`: error toast `"The installer token is invalid or has expired."`, redirect `#/` (`pageInstaller.js:3-11`).
- Title `"Setup your PocketBase instance"`; main centered logo + title (`pageInstaller.js:13-14,120-129`).
- Form:
  - Intro text: `"Create your first superuser account in order to continue:"`.
  - Email input (`id/name=email`, type email, required, autofocus, autocomplete off).
  - Password input (`id=superuser_password`, name `password`, type password, `min=10` HTML attr, required, reveal eye toggle, help `"Recommended at least 10 characters."`).
  - Password confirm (`name=passwordConfirm`, required, separate reveal toggle).
  - Submit button `"Create superuser and login"` + arrow; loading class while submitting; all fields disabled while busy (`pageInstaller.js:130-245`).
- Submit: `POST /api/collections/_superusers/records` via `pb.collection("_superusers").create({email,password,passwordConfirm}, {headers:{Authorization: token}})`, then `pb.collection("_superusers").authWithPassword(email,password)`, then hash `#/`. Errors through `app.checkApiError` (inline errors by field name) (`pageInstaller.js:28-55`).
- Backup initialization: `<label>` button `"Or initialize from backup"` (`ri-upload-cloud-line`) triggers hidden file input `accept=".zip"`. On file chosen confirm dialog text warns no validation, `"Do you really want to upload and initialize \"<file.name>\"?"`; Yes -> `uploadBackup`:
  - `POST /api/backups/upload` multipart form field `file` with superuser installer token header (`pb.backups.upload({file}, {headers:{Authorization:token}})`).
  - `POST /api/backups/{file.name}/restore` with header token (`pb.backups.restore(file.name, {headers})`).
  - info toast `"Please wait while extracting the uploaded archive!"`, wait 3000ms, `window.location.href="#/"`.
  - Errors via `checkApiError`; input reset (`pageInstaller.js:57-118,246-266`).

### 5.2 Superuser login (`#/login`)

File: `ui/src/auth/pageSuperuserLogin.js`.
- Title `"Superuser login"`; query prefill `demoEmail`, `demoPassword` (`route.query.*?.[0]`) (`pageSuperuserLogin.js:2,7-8`).
- On load: `GET /api/collections/_superusers/auth-methods` via `listAuthMethods()` (`pageSuperuserLogin.js:28-55`). If error 401 while token exists: clear authStore and retry; else `checkApiError`.
- Step count: `totalSteps=1`; if `authMethods.mfa?.enabled && authMethods.otp?.enabled` => +2 (OTP request + auth). Heading adds `" (<currentStep>/<totalSteps>)"` when >1; `currentStep = 1 + !!mfaId + !!otpId` (`pageSuperuserLogin.js:16-20,34-40,65-73`).
- Loading state shows centered large loader.
- Rendering logic: if `authMethods.password?.enabled && !mfaId` -> password form; else if `authMethods.otp?.enabled` -> if `!otpId` OTP request form else OTP auth form (`pageSuperuserLogin.js:75-91`).
- **Password form**:
  - Identity label `sentenize(identityFields.join(" or "), false)`, input `name=identity` type email if single identity field email else text, required, autofocus.
  - Password input `name=password`, required, show/hide eye toggle (`tooltip-right`, `"Hide password"`/`"Show password"`), link `"Forgotten password"` -> `#/request-password-reset`.
  - Submit button `"Next"` if totalSteps>1 else `"Login"` + arrow; loading state disables.
  - Submit calls `pb.collection("_superusers").authWithPassword(identity, password)`. On success removes all toasts, clears store errors, hash `#/`.
  - On 401: `data.mfaId = err.response.mfaId`; if password identityFields is exactly `["email"]` set `otpEmail=identity` and immediately call `requestOTP`; else if identity regex `/^[^@\s]+@[^@\s]+$/` prefill `otpEmail=identity` only. Non-400/non-401 -> `checkApiError`; 400 -> error toast `"Invalid login credentials."` (`pageSuperuserLogin.js:98-135,137-228`).
- **Request OTP form**: email input `name=email` type email required autofocus; submit `"Send OTP"` (`ri-mail-send-line`); calls `POST /api/collections/_superusers/request-otp` via `requestOTP(email)`; stores `otpId`, `lastOTPId`; on 429 resets `otpId=lastOTPId`; errors `checkApiError` (`pageSuperuserLogin.js:233-256,258-296`).
- **Auth with OTP form**:
  - If `otpEmail` present: text `"Check your <email> inbox and enter below the received One-time password (OTP)."`.
  - Id input `id/name=otpId` required, placeholder `lastOTPId`, on change fallback to `lastOTPId`.
  - Password input `name=password` label `"One-time password"`, required, show/hide toggle.
  - Submit `"Login"`; link button `"Request another OTP"` clears `otpId` and `otpPassword`.
  - Calls `pb.collection("_superusers").authWithOTP(otpId || lastOTPId, otpPassword, {mfaId})`; success removeAll toasts, clear errors, hash `#/`; errors `checkApiError` (`pageSuperuserLogin.js:301-424`).
  - Endpoint mapping (Go router): `POST /api/collections/_superusers/auth-with-password`, `POST .../request-otp`, `POST .../auth-with-otp` (`tmp/pocketbase/apis/record_auth.go:23-43`).

### 5.3 Request password reset (`#/request-password-reset`)

File: `ui/src/auth/pageRequestSuperuserPasswordReset.js`.
- Title `"Forgotten superuser password"`. Email input required autofocus; submit button `"Send recovery link"` with mail icon, loading state; calls `POST /api/collections/_superusers/request-password-reset` via `requestPasswordReset(email)`.
- On success replaces form with alert `.alert.success`: `"Check <strong>email</strong> for the recovery link!"`. Link `"Back to login"` -> `#/login` (`pageRequestSuperuserPasswordReset.js:1-92`).

### 5.4 Confirm password reset (`#/auth/confirm-password-reset/{token}`)

File: `ui/src/auth/pageConfirmPasswordReset.js`.
- SDK `getTokenPayload(token)`: requires `email` and `collectionId`, else error toast `"Invalid or expired password reset token."` and redirect `#/`.
- Title `"Confirm password reset"`. Text `"Type your new password for <email>:"`.
- Fields: new password (`id=newPassword`, name `password`, autoComplete new-password, reveal toggle), confirm (`id=newPasswordConfirm`, name `passwordConfirm`, reveal toggle), both required.
- Submit `"Set new password"`; creates **new** `PocketBase(app.pb.baseURL)` client (does not touch superuser authStore); calls `client.collection(tokenPayload.collectionId).confirmPasswordReset(token, newPassword, newPasswordConfirm)` -> `POST /api/collections/{collectionIdOrName}/confirm-password-reset` body `{token,password,passwordConfirm}`.
- Success alert: `"The password was successfully changed."` + `"You can go back to sign in with your new password."`; errors `checkApiError` (`pageConfirmPasswordReset.js:1-169`).

### 5.5 Confirm verification (`#/auth/confirm-verification/{token}`)

File: `ui/src/auth/pageConfirmVerification.js`.
- Requires token payload `email` + `collectionId`, else toast `"Invalid or expired verification token."` redirect `#/`.
- Title `"Confirm verification"`. Automatically calls on render `client.collection(collectionId).confirmVerification(token)` (`POST /api/collections/{collection}/confirm-verification` `{token}`).
- States: loading text `"Please wait..."`; success alert `"Successfully verified <email>."`; resend success `"Please check your email for the new verification link."`; error alert `"Invalid or expired verification token."` + button `"Resend"` which calls `client.collection(collectionId).requestVerification(tokenPayload.email)` (`POST .../request-verification` `{email}`) and toasts errors via `checkApiError` (`pageConfirmVerification.js:1-112`).

### 5.6 Confirm email change (`#/auth/confirm-email-change/{token}`)

File: `ui/src/auth/pageConfirmEmailChange.js`.
- Requires payload `newEmail` + `collectionId`, else toast `"Invalid or expired email change token."` redirect `#/`.
- Title `"Confirm email change"`. Text `"Type your password to confirm changing your email address to <newEmail>:"`.
- Password field required autofocus with reveal toggle; submit `"Confirm new email"`; calls `client.collection(collectionId).confirmEmailChange(token, password)` -> `POST .../confirm-email-change` `{token,password}`.
- Success alert `"The email was successfully changed."` + `"You can go back and sign in with your new email address."`; errors `checkApiError` (`pageConfirmEmailChange.js:1-130`).

---

## 6. Collections & records page (`#/collections`)

Files: `ui/src/collections/pageCollections.js`, `ui/src/records/*`. Large screen split: left `.collections-sidebar` (width persisted), right `.page-content.full-height`.

### 6.1 Query parameters & URL state

Keys: `collection`, `filter`, `sort`, `record` (`pageCollections.js:3-23`). Initial:
- `activeCollection = route.query.collection?.[0] || localStorage.pbLastActiveCollection`.
- `activeRecordIdOrModel = route.query.record?.[0] || ""`.
- `sort = route.query.sort?.[0] || ""`, `filter = route.query.filter?.[0] || ""`.
Watchers (`pageCollections.js:60-149`):
- On active collection change: title = collection name or `"Collections"`; if changed collection reset filter & sort to `""`; update hash params `collection=<name>`, `filter`, `sort` (push history when changed else replace); persist `pbLastActiveCollection=<id>` or remove.
- On filter/sort change: replace hash `filter`/`sort`.
- On activeRecordIdOrModel change: clears `record` query when empty; otherwise writes `record=<id>` into hash, force-closes any modal, then:
  - if collection type `view`: open record preview modal with `onafterclose` clearing active record.
  - else: open record upsert modal with raw record `{id, collectionId, collectionName}` or record model; on close clears active record.
- On `[activeCollection.id, filter, reset]`: reload total count: `GET /api/collections/{name}/records?page=1&perPage=1&fields=id&filter=<normalized>` via `getList(1,1,{requestKey:uniqueId, filter, fields:"id"})`, stores `totalItems`; filters out hidden fields as fallback search fields; errors warn + total=0.
- On mount: silently reload collections if not loading; listen document `record:create` (increment total if same active collection) and `record:delete` (decrement if id/name matches); on unmount cancel request + unwatch + remove listeners (`pageCollections.js:151-194`).

### 6.2 Page header

Breadcrumbs `"Collections"` + active name; buttons visible only if active collection:
- Settings gear (`.btn-collection-settings`, tooltip `"Collection settings"`) opens collection upsert for active collection; `ontruncate` refreshes records list; `onsave(collection,isNew)` sets active if new else refreshes (`pageCollections.js:213-239`). Hidden in `hideControls` CSS (`ui/src/css/hideControls.css:1-7`).
- Refresh button (`ri-refresh-line`, tooltip `"Refresh"` or `"Refresh\n(list changed)"` when `suggestReset`; warning color when suggested) triggers `reset=Date.now()` (`pageCollections.js:240-245`; `base/refreshButton.js:17-71`).
- Right primary buttons: `"API preview"` outline with code icon -> API preview modal; `"New record"` (`ri-add-line`) hidden for view collections -> record upsert create modal (`pageCollections.js:247-277`).
- States: loading collections with no active collection shows large loader; no active collection shows `"Select collection from the sidebar."` if collections exist else `"No collections found."` (`pageCollections.js:279-302`).

### 6.3 Records search bar

`recordsSearchbar` wraps searchbar with placeholder `"Search term or filter..."` (or `"Loading..."` when disabled with no collection), history key `"pbRecordsSearchHistory_" + collection.id`, autocomplete from `collectionAutocompleteKeys(collection, word, {requestKeys:false, collectionJoinKeys:false})` (field identifiers + modifiers, relation depth <= 4) (`recordsSearchbar.js:22-62`; `collections/autocomplete.utils.js:21-49,67-146`). Search term committed on submit; page filter synced to hash `filter`.

### 6.4 Records table (`ui/src/records/recordsList.js`)

- Per page `40`; infinite scroll via explicit `"Load more"` button (not automatic); `skipTotal=1`; `loadRecords(reset)` requests `GET /api/collections/{name}/records?page=<p>&perPage=40&skipTotal=1&filter=<normalized>&sort=<normalized>&expand=<non-hidden relation field names>` (no `fields` param currently; `requestFields=undefined`) (`recordsList.js:6,82-180`).
- Filter fallback fields = all non-hidden field names. Sort normalization: matches `/^([\+\-])?(\w+)$/`; if no matching non-hidden field or sort empty: for non-view collections fallback `"-@rowid"`, for view `undefined`; if sorting by relation field: builds comma list `<sign><field>.<presentableField>` for target collection fields with `presentable:true`, deprioritizing `file` fields; if none, picks first field matching `fallbackPresentableProps` order; if target has none, sort omitted (`recordsList.js:8,115-142`; fallback list `utils.js:1397-1416`).
- First page: if `result.page==1` clears previous records/bulk selected; appends or replaces records by id via `pushOrReplaceObject`; yields 20ms every 15 items; `lastTotalItems` controls `canLoadMore` (`>= perPage`); scroll container to top on page 1.
- Columns: bulk select + checkbox (shift range), then one `<th>` per collection field that has `app.fieldTypes[field.type].view` (skip `verified` if `_superusers` collection); each header shows type icon (key icon if primaryKey) + field name, clickable toggles sort: first click sets `"-<field>"`, clicking same again sets `"<field>"` (ASC without +). Classes `col-field-type-<type>`, `col-field-name-<name>`, sort direction classes `asc`/`desc`. Last `col-meta` columns toggle button. Header checkbox selects all loaded records (visible only not loading); loader while loading.
- Column visibility: user prefs stored per collection id in localStorage key `pbColumns_<collectionId>` as `{fieldId: boolean}` (`utils.js` local history). Default hidden = field.hidden. Columns dropdown lists every field except primaryKey, types without view, and auth `tokenKey`; switch per field; prefs applied both table and record editor hidden-field blur (`recordsList.js:11,259-265,769-840`; `recordUpsertModal.js:60,536-541`).
- Rows: click or Enter/Space selects record (opens editor/preview via page watcher). Each cell renders `fieldTypes[type].view({short:true, record, field})`. `data-name` = field name. Meta cell has right arrow. Empty state: if loading skeleton; else `"No records found."` + "New record" button (hidden when filter or view collection) or `"Clear search"` when filter set (`recordsList.js:519-696`).
- Row identity key (`rid`) combines id, first autodate onUpdate field value, collection.updated, record keys, reset (or JSON.stringify(record)+updated+reset) (`recordsList.js:245-257`).
- Bulk bar (`.bulkbar.records-bulkbar`) visible when selections: `"Selected N record(s)"`, Reset button, Delete button (hidden for view; confirm `"Do you really want to delete the selected records?"`; deletes in sequential batches of 100 via `Promise.all` of `DELETE /api/collections/{name}/records/{id}`; on error checkApiError, clear selection, reload; success toast `"Successfully deleted N record(s)."`), JSON button downloads selected as JSON: single -> `<collection>_<id>.json`; multiple -> `<n>_<collection>_records.json`; removes `expand` on exported records (`recordsList.js:193-243,715-764`).
- Custom document events handling: `record:save` (same collection) if record not found reloads; if filter active or sort field changed set `suggestReset=true`; merges returned record into found row. `record:delete`: removes from selection/records; debounce 100ms reload if list empty or collection has self-referencing cascadeDelete relation field (`recordsList.js:282-333`). Events are dispatched by pb.js wrapper after SDK create/update/delete (`ui/src/pb.js:58-115`).

### 6.5 Record editor modal (`ui/src/records/recordUpsertModal.js`)

Opened via `app.modals.openRecordUpsert(collection, record=null, settings)`. Requires collection.id else warn and return. Settings callbacks: `onbeforeopen/onafteropen/onbeforeclose/onafterclose`, `onsave(record,isNew)`, `ondelete(record)`, `onduplicate(record)`, `ontokensreset(record)`, `onpasswordresetsend(record)`, `onverificationsend(record)` (`recordUpsertModal.js:20-44`).

Header: `"Create <collection.name> record"` or `"Edit <collection.name> record"` (max-width 220px name), more-options menu for existing records (`recordUpsertModal.js:694-811`).
More-options menu items:
- For auth collections:
  - `"Send verification email"` (`ri-mail-check-line`) only if `!originalRecord.verified && originalRecord.email && !isSuperusersCollection`; confirm `"Do you really want to send verification email to <email>?"` yes "Send"; calls `POST /api/collections/{name}/request-verification` `{email}` via `requestVerification(email)`; success toast `"Successfully sent verification email to <email>."` (`recordUpsertModal.js:740-747,983-1026`).
  - `"Send password reset email"` (`ri-mail-lock-line`) if originalRecord.email; confirm yes "Send"; `POST .../request-password-reset` `{email}`; toast `"Successfully sent password reset email to <email>."` (`recordUpsertModal.js:749-753,938-981`).
  - `"Impersonate"` (`ri-id-card-line`) opens impersonate modal (`recordUpsertModal.js:755,1028-1041`).
  - `"Reset issued tokens"` (`ri-reset-left-line`) confirm `"Do you really want to reset all issued tokens for the selected auth record?"` yes "Reset all tokens"; payload: if tokenKey field has `autogeneratePattern` send `{"tokenKey:autogenerate":""}` else `{"tokenKey": randomSecret(max || max(2*min,50))}`; `PATCH /api/collections/{name}/records/{id}`; refreshes local autodate values on returned record; toast `"Successfully reset all tokens for the selected record."` (`recordUpsertModal.js:756,869-936`).
  - `<hr>`.
- `"Copy JSON"` copies `JSON.stringify(originalRecord, redactedReplacer, 2)` (redacts `expand`, and for auth `password`,`passwordConfirm`,`tokenKey`), toast `"Record copied to clipboard!"` (`recordUpsertModal.js:761-775`).
- If not view collection: `"Duplicate"` (`ri-file-copy-line`) — if unsaved changes confirm discard (yes "Yes, discard"), then clone original, id "", run field `onrecordduplicate` hooks (autodate fields deleted, file fields deleted), delete draft, callback `onduplicate(clone)`, `initRecord(clone)`. Then `<hr>` + `"Delete"` (`ri-delete-bin-7-line`, danger) — confirm `"Do you really want to delete the selected record?"` yes "Delete record"; `DELETE /api/collections/{name}/records/{id}`; callback `ondelete`; toast `"Successfully deleted record \"<id>\"."`; close modal forced (`recordUpsertModal.js:776-807,1043-1089`).

Tabs (only shown if not new && auth collection && not `_superusers`): `"Account"` (label is `isAuthCollection ? "Account" : "Main"` — since only auth shows tabs it's "Account") and `"Auth providers"`. Main tab shows warning text color/tooltip `"Has unsaved changes"` when changes exist and not active. Buttons disabled while loading/saving (`recordUpsertModal.js:46-48,79-81,812-847`).

Loading existing record: preloads raw record then `GET /api/collections/{name}/records/{id}` (`getOne(id,{requestKey:"upsert_load_"+id})`), preserves rawRecord.expand, merges into originalRecord + record; error `checkApiError`, closes modal (`recordUpsertModal.js:217-270`). If `meta.hideControls` true sets `isLocked=true`: footer shows `"Unlock to save"` button; save disabled until unlocked (`recordUpsertModal.js:237,584-592`).

Drafts:
- Key `draft_<collection.id>_<originalRecord.id || "">` in localStorage; stores serialized record hash whenever `hasChanges`; deletes when no changes/save/reset/duplicate/discard. Serialization ignores `expand`; for auth ignores `password`,`passwordConfirm`,`tokenKey`. `hasChanges` compares original vs serialized record + any auth password/passwordConfirm (`recordUpsertModal.js:91-215`).
- On load if existing draft differs from loaded record and no current changes (and not loading) show alert `"The record has previous unsaved changes."` with `"Restore draft"` button (clears errors, copies draft, deletes draft, sets record) and discard X (`tooltip "Discard draft"`). localStorage quota errors warn + delete draft (`recordUpsertModal.js:166-215,442-478`).
- Footer on main tab: Close; Save options button (`ri-arrow-up-s-line`) dropdown: `"Save and continue"` + hint `(Ctrl+S)`, hr, `"Reset form"`; main button `"Create"` or `"Save changes"`. All disabled while `isFormDisabled = isLoading || isSaving || (!isNew && !hasChanges)` or locked (`recordUpsertModal.js:571-645`).
- Save flow: block if locked/saving/unchanged; set isSaving; `exportPayload()`: copy `data.record` entries excluding `expand` and keys starting `@@`; unwrap `__raw` if present; undefined -> null; run field `onrecordsave` hooks in collection.fields order (file: remove filenames marked in `@@filesToDelete[field]` from payload array `field.name`; json: validate string parses JSON else throw simulated `ClientResponseError` 400 message `"Invalid JSON data"`, data field `{code:"invalid_json", message: err.toString()}`). New -> `POST /api/collections/{name}/records`; existing -> `PATCH /api/collections/{name}/records/{id}`. On success delete draft, replace record for new (structuredClone) or Object.assign for update and delete internal keys (`@@*`, auth `password`,`passwordConfirm`), call `onsave(record,isNew)`, clear store errors, toast success keyed `"recordSave"`: `"Successfully created <collection> \"<id>\"."` / `"Successfully updated <collection> \"<id>\"."`; error `checkApiError(err,false)` + error toast `err.message || "Failed to save record."` key `recordSave`. If `close` true force close modal (`recordUpsertModal.js:272-380`).
- Close guard: if loading/saving return false; if no changes call onbeforeclose; else confirm `"You have unsaved changes. Do you really want to discard them?"` yes `"Yes, discard"` -> delete draft + onbeforeclose, cancel returns false (`recordUpsertModal.js:661-685`).

Main tab field order:
1. Draft alert.
2. Primary key field: `fieldTypes[pkField.type].input(...)`.
3. Auth collection special fields: email, password, verified (unless `_superusers`), then `<hr>` if regular rows exist.
4. All other fields where `fieldTypes[type].input` exists and name not in excluded: for auth exclude `id,email,emailVisibility,verified,password,tokenKey`; non-auth exclude only `id`. Hidden fields get class `hidden-field-blur` unless listing column preference for that field is truthy. Each wrapped `.col-12.record-field-input` (`recordUpsertModal.js:82-90,413-568`).

Auth special widgets:
- **Email** (`authFieldEmail`): label icon + field.name; `<input type=email name=email required=field.required>`; addon button `"Public: On"` / `"Public: Off"` toggles `record.emailVisibility`, success color when on, tooltip `"Make email public or private"`; help text if field.help (`recordUpsertModal.js:1094-1145`).
- **Password** (`authFieldPassword`): for existing record switch `"change password"`; toggled automatically if errors on password/passwordConfirm or values populated; toggling off deletes password/passwordConfirm and clears their errors. When new or change enabled: fields Password (`name=password`), Confirm (`name=passwordConfirm`), both type password, autocomplete new-password, required, inline-error; empty clears property (so omitted from payload); shows field help; link `"Generate and set random password"` generates `randomSecret(20)`, sets both fields, copies to clipboard, info toast `"Generated and copied random password to clipboard."` (`recordUpsertModal.js:1188-1341`).
- **Verified** (`authFieldVerified`): boolean switch input from `fieldTypes.bool.input`; on change asks confirm `"Do you really want to manually change the verified account state from \"<old>\" to \"<new>\"?"` with No reverting `record.verified = !record.verified`, Yes button label `"Yes, verify"`/`"Yes, unverify"` (`recordUpsertModal.js:1147-1186`).

Auth providers tab (`authProvidersTab`): loads `GET /api/collections/_externalAuths/records?filter=collectionRef="<collectionId>" && recordRef="<recordId>"` via `getFullList` filtered by `pb.filter`; loading skeleton; empty `"No external auth providers found."`; each item shows provider logo (base64 SVG from `store.oauth2Providers` logo, fallback `ri-puzzle-line`), display name or provider name, `"ID: <providerId>"`, unlink button (`ri-close-line`, tooltip `"Unlink"`) -> confirm `"Do you really want to unlink the <name> provider?"` yes "Unlink" -> `DELETE /api/collections/_externalAuths/records/{id}` -> toast `"Successfully unlinked <name>."` + reload (`recordUpsertModal.js:1343-1470`). Footer Close.

### 6.6 Record preview modal (`ui/src/records/recordPreviewModal.js`)

- Requires `record.id` and one of `collectionId`/`collectionName`; otherwise error toast `"Failed to load record."` and warn, no modal (`recordPreviewModal.js:56-67`).
- Header: `<collectionName or collection.name> record preview`; more-options button (`ri-more-line`, loading spinner) -> `"Copy JSON"` (`ri-braces-line`), removes `expand`, copies pretty JSON, toast `"Record copied to clipboard!"` (`recordPreviewModal.js:45-54,138-170`).
- On open: preload raw record; eagerly expand non-hidden relation field names via `GET /api/collections/{name}/records/{id}?expand=<...>` (`getOne`, requestKey `record_preview_<id>`); merge response into record; error `checkApiError` then close.
- Body table: for each collection field except `password`, row with `<th>` field.name and `<td>` rendered by `fieldTypes[type].view({short:false, record, field})`; if no view function, `displayValue(record[field], 1000)`.
- Footer: Close; `"Download JSON"` (`ri-download-line`) downloads `<collectionName>_<id>.json` (`recordPreviewModal.js:35-43,171-232`).

### 6.7 Impersonate modal (`ui/src/records/recordImpersonateModal.js`)

- Header `"Generate nonrenewable auth token for <record.email || record.id>"`.
- Form: `"Token duration (in seconds)"` number input min 0 step 1, placeholder `"Default to the collection settings (<authToken.duration>s)"`, value default 0/empty (`duration=0` when empty). Submit button `"Generate token"`.
- Calls `pb.collection(collection.name).impersonate(record.id, duration)` -> SDK `POST /api/collections/{name}/impersonate/{id}` body `{duration}` (superuser only); stores `token = impersonateClient.authStore.token`. Returns response `{token, record}`; modal displays token in success alert with copy button, plus SDK examples tabs JS/Dart showing `pb.authStore.save(token, null)` and links to SDK docs. Footer switches to `"Generate new one"` which resets token/duration; close disabled while loading (`recordImpersonateModal.js:23-203`).

### 6.8 Relation records picker (`ui/src/records/recordsPickerModal.js`)

Opened from relation field `"Open records picker"`. Settings: `{collection, selectedIds[], maxSelect=1, btnText="Set selection", onselect(records)}`. Modal `.popup.lg.records-picker-modal`:
- Size 50 records/page; infinite scroll loads next page when scroll bottom distance <= 100 and last page had 50 (`recordsPickerModal.js:4,205-211`).
- Header: collection name; `recordsSearchbar`; `"Add new record"` button (`ri-plus`) opens record upsert creation for picker collection (`recordsPickerModal.js:287-307`).
- Preselected IDs batch-loaded in groups of 100 via `getFullList` with filter `id="a"||id="b"`; preserves selected order; prepends selected into records if no search term (`recordsPickerModal.js:95-153`).
- List request: `GET .../records?page=&perPage=50&skipTotal=1&sort=-@rowid (or empty for view)&filter=<normalized search>`; fallback search fields from `getAllCollectionIdentifiers(collection)`; records deduped by id (`recordsPickerModal.js:155-203`).
- Item row shows selection state icon `ri-checkbox-circle-fill.txt-success` vs `ri-checkbox-blank-circle-line.txt-disabled`, `recordSummary(record)`, hover Edit button (`ri-pencil-line`) opens upsert modal for that record; click toggles selected (enforces maxSelect by dropping oldest extras; shift? no) (`recordsPickerModal.js:213-230,312-356`).
- Bottom section: `"Selected (N of max M)"`; sortable selected list (labels with recordSummary and remove X), reorder via drag; hint `"No selected records."` (buggy hidden expression `hidden: () => data.selected` — intended when none) (`recordsPickerModal.js:387-416`).
- Footer: Close; empty leftover thumb selector dead code (references `selectedFile` which doesn't exist on this modal, no-op); submit button `btnText` calls `onselect(selectedClone)` (if returns `false` keeps open) then close (`recordsPickerModal.js:418-481`).
- Listens `record:save` (updates selected/records, reload) and `record:delete` (removes + reload) for the collection (`recordsPickerModal.js:236-266`).

### 6.9 Record file picker (`ui/src/records/recordFilePickerModal.js`)

Opened by TinyMCE media menu "Media from collection" with fileTypes `["image","audio","video"]`. Settings `{btnText="Insert", fileTypes[], onselect(selectedFile)}` where selectedFile `{record, name, thumb}`.
- Modal `.popup.record-file-picker-modal`; 100 records/page, explicit `"Load more"` when last batch 100.
- Header: collection select button showing active collection name or "Select collection"; dropdown of collections excluding `view` and requiring at least one non-protected `file` field; active collection id persisted in `localStorage.pbLastRecordFilePickerCollection`; resets search when collection changes. Searchbar; add new record button (`ri-plus`) opens upsert for active collection (`recordFilePickerModal.js:4-107,236-289`).
- Query: fallback search fields = `getAllCollectionIdentifiers(activeCollection)`; filter = normalized search + ` && (<nonProtectedFileField>:length>0 || ...)`; `GET .../records?page=&perPage=100&skipTotal=1&sort=-@rowid` (empty for view); deduped (`recordFilePickerModal.js:118-160`).
- Extracts files from non-protected file fields, filtered by `fileTypes` via `getFileType` extension categories. Grid list of thumb buttons: image shows `pb.files.getURL(record,name,{thumb:"100x100"})`; non-image shows type icon; selected gets success style; tooltip filename; empty message `"No records with selectable files found."` or `No "<types>" files found.`; "Clear search" button if search (`recordFilePickerModal.js:162-178,300-374`).
- Footer: Close; if selected file is image, select dropdown: `"Original size"` (`""`), `"100x100 thumb"`, plus field's `thumbs` entries (e.g. `50x50 thumb`); Insert button disabled until file selected; calls `onselect(selectedClone)` (false keeps open), closes (`recordFilePickerModal.js:376-439`).
- Listens record create/delete to update selected/reload (`recordFilePickerModal.js:188-215`).

### 6.10 Record summary component (`ui/src/records/recordSummary.js`)

Used relation view/pickers. Determines collection by record.collectionId/collectionName; presentable fields = collection fields with `presentable:true`, sorted ascending by `fieldTypes[type].summaryPriority || 0` (file has -1), fallback first field name in `fallbackPresentableProps` if none marked. Renders `.label.record-summary` with eye icon `ri-eye-line` (hover opens tooltip-like popover after 100ms; mouseleave hides after 100ms). It shows view outputs per field (or first 3 array values). Hover dropdown: header link `"Edit relation record"` (`ri-external-link-line`) opens `#/collections?collection=<name>&record=<id>` in `_blank`, close button; `<hr>`; pretty JSON `<pre>` with ordered keys `collectionId, collectionName`, then collection field names in order, values truncated by `truncateObject(...,27)` (`recordSummary.js:17-219`).

### 6.11 Relation field view lazy expansion (`ui/src/fields/relation/view.js`)

- Short max 3 IDs, full max 1000 IDs then marker `"(N more)"`; missing IDs rendered as labels with copy button.
- Recursive references: if parent chain includes record.id, renders `"(recursive)"` marker; `meta.parents` carries chain.
- Missing expanded relations are queued per target collection ID and batch-fetched after `setTimeout(0)`: batches of 500 IDs; `getOne` if 1 id else `getFullList` with `id="..."||...`; eager expand presentable relation fields of target collection; requests `fieldsWithExcerpt(collectionId, presentableRelationFields)` (if any editor fields: `["*","expand.*", "<editor>:excerpt(200,true)", "expand.<rel>.*", "expand.<rel>.<editor>:excerpt(200,true)"]`); dispatches `pb:lazyExpandSummaryRels` event per loaded record which updates `record.expand` in place at preferred index (`relation/view.js:1-214`). This is why relation cells render names even when list request didn't expand them eagerly.

---

## 7. Collection editor modal & related modals

### 7.1 Collection upsert modal (`ui/src/collections/collectionUpsertModal.js`)

Public: `app.modals.openCollectionUpsert(collection={}, settings)`. Collection types/tabs (`collectionUpsertModal.js:32-55`):
- `base`: icon `ri-folder-2-line`; tabs **Fields**, **API rules**.
- `view`: icon `ri-table-line`; tabs **Query**, **API rules**.
- `auth`: icon `ri-group-line`; tabs **Fields**, **API rules**, **Options**.

New collection initialization: if empty, clone `app.store.collectionScaffolds.base` (after `GET /api/collections/meta/scaffolds` loaded at startup), ensure fields `created` (autodate, onCreate true) and `updated` (autodate, onCreate true, onUpdate true) (`collectionUpsertModal.js:108-131`).
State: `originalCollection`, `collection`, `selectedTab`, `errorTabs`, `isSaving`; `hasChanges` compares JSON strings; `canSave = !isSaving && (isNew || hasChanges)`; `activeTab` defaults first tab of current type (`collectionUpsertModal.js:62-106`).

Header:
- Title `"Create "` / `"Edit <name>"` + `" collection"`.
- If existing: more menu: `"Copy JSON"` copies `JSON.stringify(originalCollection,null,2)` toast `"Collection copied to clipboard!"`; `"Duplicate"` (if changes confirm discard `"You have unsaved changes. Do you really want to discard them?"` yes `"Yes, discard"`); hr; Truncate (hidden for view); Delete (hidden if `collection.system`) (`collectionUpsertModal.js:400-493`).
- Name field label `"Name"` or `"Name (system)"`; required, placeholder `"e.g. posts"`, autofocus for new, disabled for existing system; slugified on input via watcher (`slugify`: lowercase? preserves case; see utils `slugify`). Renaming updates collection.name, and after 150ms debounce rewrites `tableName` in all index expressions via `replaceIndexFields` (`collectionUpsertModal.js:349-368,494-528`; `utils.js:461-513`).
- Type dropdown button `"Type: Base collection"` (`sentenize(type,false)` + " collection") disabled unless new; options Base/Auth/View collection with type icons; changing type merges scaffold into collection preserving existing props (`Object.assign(structuredClone(scaffold), current)`), resets originalCollection to scaffold, and `syncFieldsAndIndexesWithScaffold`: keep non-system fields appended, merge system fields with current by name, remove old scaffold indexes by index name, remove indexes referencing nonexistent fields, merge new scaffold indexes, update all index tableName to collection.name (`collectionUpsertModal.js:331-346,529-586,727-795`).
- Tabs nav `.tabs-header.equal-width` with `.tab-item` per tab; disabled while saving; error indicator `ri-error-warning-fill.txt-danger` tooltip `"Has errors"` computed after tick by scanning `.modal-content [data-tab] .error` (`collectionUpsertModal.js:370-392,589-624`).
- On `changeTab`, sets tab then re-triggers errors clone to revalidate (`collectionUpsertModal.js:255-265`).

Footer: Close; raw errors indicator `ri-error-warning-line` tooltip `"Raw errors:\n" + pretty JSON` when errors present; primary `"Create"`/`"Save changes"`; save-options dropdown (`ri-arrow-up-s-line`): `"Save and continue"` hint `(Ctrl+S)`, hr, `"Reset form"` (resets collection to original, clears errors) (`collectionUpsertModal.js:650-721,219-224`).

Save flow:
1. If canSave, set isSaving, open collection changes confirmation modal (see 7.5) with old/new; on Yes continue -> `save(close)`; on No reset isSaving.
2. `exportPayload()` strips `@toDelete` fields from copy.
3. New: `POST /api/collections`; existing: `PATCH /api/collections/{originalCollection.id}` via `pb.collections.create/update`.
4. Reload scaffolds `GET /api/collections/meta/scaffolds` requestKey `save.reloadScaffolds`.
5. Update original+current from response, `store.addOrUpdateCollection`, call `onsave(collection,isNew)`, success toast key `collectionSave` `"Successfully created collection \"<name>\"."` / `"Successfully updated collection \"<name>\"."`.
6. Clear store errors; if close force close modal. Errors: `checkApiError(err,false)` + error toast `err.message || "Failed to save collection."` key `collectionSave` (`collectionUpsertModal.js:133-217`).
- Ctrl/Cmd+S behavior as §4.9.
- Close guard: loading/saving blocks; unsaved changes -> confirm discard, no callback; close button triggers normal close. `onafterclose` calls settings callback and removes modal (`collectionUpsertModal.js:292-324`).

Duplicate flow: clone original, `id=""`, `system=false`, `name=<name>_duplicate`, clears `created`/`updated`, deletes all field ids, updates each index via `replaceIndexFields` with `indexName: parsed.indexName + randomString(3)`, `tableName: clone.name`; calls `onduplicate(clone)`, initializes collection with clone (new modal state) (`collectionUpsertModal.js:226-253`).

Truncate flow (non-view existing): confirm modal: `"Do you really want to delete all records of the collection?"`, `"Type the collection name <name> [copy] to confirm:"`, required input pattern escaped name; Yes `DELETE /api/collections/{name}/truncate`; on success callback `ontruncate(original)`, toast `"Successfully truncated collection \"<name>\"."`, close confirm; errors `checkApiError`; returns false keeps confirm open (`collectionUpsertModal.js:797-890`).

Delete flow (non-system existing): confirm: title `"Do you really want to delete the selected collection"` (view) else `"Do you really want to delete the selected collection and all its records"`; type-name confirmation with copy button + input pattern; Yes `DELETE /api/collections/{name}`; callback `ondelete`, remove from `store.collections`, toast `"Successfully deleted collection \"<name>\"."`, force close collection modal; errors keep confirm (`collectionUpsertModal.js:892-996`).

### 7.2 Fields tab (`ui/src/collections/collectionFieldsTab.js`)

- Sortable fields list filtered to types with `settings`; passes props `field`, getters `originalCollection`, `collection`, `originalField`, `fieldIndex`; reorder sets `collection.fields = sortedList`. Note filter means password field (has no input/init? password has settings) — password settings exists so it would render if present, but Add field hides password (`collectionFieldsTab.js:2-31`; `addCollectionFieldButton.js:73-81`).
- Add field button + index list described in §4.8 (`collectionFieldsTab.js:33-80`).
- Heading `"Unique constraints and indexes (N)"`.

### 7.3 Index upsert modal (`ui/src/collections/indexUpsertModal.js`)

Opened with `(collection, index="", settings)` from index label click or "New index".
- Title `"Create index"` / `"Update index"`.
- `loadIndex`: for new builds default via `parseIndex("")` + `tableName=collection.name` + `buildIndex(parsed)` -> `CREATE INDEX `idx_<10 random>` ON `<table>` ()`.
- Form: `"Unique"` switch checkbox -> parse current, set `unique`, rebuild; code editor required name `indexes.<original index position or -1>` placeholder `e.g. CREATE INDEX idx_test on <collection.name> (created)`, live value is SQL string; editor language default js (not explicitly set; codeEditor default `js`). Presets chips = all collection fields excluding `@toDelete` and `id`; clicking toggles column in parsed columns and rebuilds index; selected chips success.
- Footer: Close; delete icon (`ri-delete-bin-7-line`, tooltip `"Delete index"`, hidden for new) -> confirm `"Do you really want to remove the selected index from the collection?"` -> removes from `collection.indexes` (splice at original position), delete error `indexes.pos`, callback ondelete, close. Submit `"Set index"` disabled if parsed columns empty: replaces matching original index or pushes new; deletes error path `indexes.pos`, callback onsave `{collection,index,oldIndex}`, closes (`indexUpsertModal.js:4-273`; index parsing/building `utils.js:1634-1847`).

Index SQL parsing/building syntax (`utils.js:1659-1821`):
- Regex accepts `CREATE [UNIQUE] INDEX [IF NOT EXISTS] [schema.]name ON table (cols) [WHERE expr]`, case-insensitive; strips quotes `"'`[]{}` around names; columns split commas outside parentheses; rightmost `COLLATE <w>` and `ASC|DESC` parsed; unique flag, optional (IF NOT EXISTS), schemaName, indexName, tableName, columns `{name,collate,sort}`, where.
- Build: ``CREATE [UNIQUE ]INDEX [IF NOT EXISTS ][`schema`.]`idx` ON `table` (``; columns: expression if contains `(` or space else backticked, ` COLLATE x`, sort uppercase; multi-columns formatted with newline + two spaces; append ` WHERE expr`. Missing name gets `idx_` + 10 random chars.
- Renaming a field updates index columns via `replaceIndexColumn` only if no other non-deleted field has old name (`fieldSettings.js:422-440`).

### 7.4 API rules tab (`ui/src/collections/collectionRulesTab.js`)

- Header note: `"All rules follow the PocketBase filter syntax and operators."` link env `PB_RULES_SYNTAX_DOCS`; toggle `"Show available fields"` / `"Hide available fields"` (`collectionRulesTab.js:17-42`).
- "Show available fields" alert warning: lists `getAllCollectionIdentifiers(collection)` as `<code>` chips; mentions `@request.headers.*`, `@request.query.*`, `@request.body.*`, `@request.auth.*`; mentions `@collection.ANY_COLLECTION_NAME.*`; example rule uses first date/autodate field: `@request.auth.id != "" && <dateField> > "2022-01-01 00:00:00.000Z"` else `@request.auth.id != ""` (`collectionRulesTab.js:43-97`).
- Rule fields (all using `ruleField`, `nullable=true`, autocomplete `collectionAutocompleteKeys(collection, word)`, disabled + tooltip `"System collection rule cannot be changed."` if original collection system):
  - `listRule` label `"List/Search rule"`
  - `viewRule` label `"View rule"`
  - if not view collection: `createRule` label `"Create rule"` with info icon shown when value != null explaining main fields are values to insert; `updateRule` label `"Update rule"` info `"The main record fields hold the old/existing record field values.\nTo target the newly submitted ones you can use @request.body.*."`; `deleteRule` label `"Delete rule"` (`collectionRulesTab.js:99-180`).
- Auth collections: hr; toggle button `"Additional auth collection rules"` (starts expanded if `manageRule !== null || authRule !== ""`). Fields:
  - `authRule` label `"Authentication rule"`, empty placeholder (no placeholder), help paragraphs: executed before authentication, restrict who can authenticate, example `verified = true`, empty allows anyone with account, set superusers-only to disable auth entirely.
  - `manageRule` label `"Manage rule"`, help: executed in addition to create/update API rules, superuser-like permissions (change password without old, update verified/email etc.) (`collectionRulesTab.js:182-273`).

Autocomplete implementation (`ui/src/collections/autocomplete.utils.js`):
- `collectionAutocompleteKeys(targetCollection, word, options={maxKeys:30, requestKeys:true, collectionJoinKeys:true})`: merges, sorts shorter keys first, truncates to maxKeys.
- Collection field keys: `getAllCollectionIdentifiers(collection, prefix)` = `prefix+"id"`, view query columns (if view), each field excluding password and auth `tokenKey`, special `identifierExtractor` (geoPoint -> `<prefix><name>.lon` and `.lat`), else `prefix+field.name`. Adds filter modifiers from `fieldTypes[type].filterModifiers(field)` as `<name>:<modifier>`; special for prefix `@request.body.`: `<name>:changed`, `<name>:isset`; recurses into relation fields `prefix + field.name + "."` up to level 4; adds back-relation keys `prefix + ref.name + "_via_" + field.name + "."` recursing level+2 (`autocomplete.utils.js:21-146`; `utils.js:1569-1602`).
- Modifiers by type: text/editor/email -> `["lower"]`; select/relation/file -> `maxSelect>1 ? ["each","length"] : []`; others none (see field init citations).
- `@request.*`: common `@request.context`, `.method`, `.query.`, `.body.`, `.headers.`, `@request.auth.collectionId`, `@request.auth.collectionName`; fields from each non-system auth collection under `@request.auth.`; base collection fields under `@request.body.` (`autocomplete.utils.js:156-207`).
- `@collection.*`: fields for every non-system collection under `@collection.<name>.` when word matches prefix (`autocomplete.utils.js:216-246`).

### 7.5 Collection changes confirmation modal (`ui/src/collections/collectionChangesConfirmationModal.js`)

`openCollectionChangesConfirmation(old, new, yesCallback, noCallback)`:
- Detects conflicting OIDC providers (`oidc`, `oidc2`, `oidc3`) when editing existing auth collection and both old/new provider share same name but different `authURL` host: checks `GET /api/collections/_externalAuths/records?filter=collectionRef="<collectionId>" && provider="<name>"` via `getFirstListItem` with requestKey null; stores `{name,oldHost,newHost}` (`collectionChangesConfirmationModal.js:107-155`).
- `needConfirmation` true only for existing collection with any of: collection renamed, renamed fields (same id, name changed), deleted fields (`@toDelete`), multiple->single conversion (`oldField.maxSelect > 1 && newField.maxSelect <= 1`), changed API rules (ONLY when `window.location.protocol == "https:"`: compares `listRule,viewRule`, plus create/update/delete unless view, plus manage/auth if auth), conflicting OIDC providers. If not needed calls `yesCallback()` directly (`collectionChangesConfirmationModal.js:16-105,159-161`).
- Confirm modal content: title `"Do you really want to save the collection changes?"`; warning alert if rename/delete/rename field: `"If the collection participate in another collection rule, filter or view query, you'll have to update it manually!"`, and if deleted fields: `"All data associated with the removed fields will be permanently deleted!"`; lists:
  - `"Renamed collection old -> new"`.
  - `"Renamed field old -> new"`.
  - `"Deleted field name"`.
  - `"Multiple to single value conversion of field name (will keep only the last array item)"`.
  - `"Changed API rule for <prop>"`, Old/New lines where null -> `"null (superusers only)"`, empty -> `""`.
  - Conflicting OIDC: `"Changed OIDC <name> host old -> new"` plus note to review `_externalAuths` records and link `#/collections?collection=_externalAuths&filter=collectionRef%3D%22<id>%22+%26%26+provider%3D%22<name>%22`.
  - Buttons Yes `"Yes, save changes"` / No. (`collectionChangesConfirmationModal.js:163-350`)

### 7.6 View query tab (`ui/src/collections/collectionViewQueryTab.js`)

- Header link `"Query caveats"` dropdown with bullets: wildcard `*` unsupported; query must have unique `id` column (use `(ROW_NUMBER() OVER()) as id`); expressions aliased valid field name e.g. `MAX(balance) as maxBalance`; combined/multi-spaced expressions wrapped parentheses e.g. `(MAX(balance) + 1) as maxBalance`; UNION supported if entire query wrapped in subquery (`collectionViewQueryTab.js:88-133`).
- Field label `"Select query"` with validity icons: error `ri-error-warning-fill.txt-danger` tooltip `"Invalid query"`, success `ri-checkbox-circle-fill.txt-success` tooltip `"Valid query"`; code editor language `sql`, required, name `viewQuery`, inline-error, autocomplete SQL keyword list: `SELECT, FROM, WHERE, LEFT JOIN, INNER JOIN, ON, AS, GROUP BY, HAVING, ORDER BY, ASC, DESC, LIMIT, OFFSET, WITH, NOT, IN, AND, OR, EXISTS, LIKE, CAST, REAL, DECIMAL, NUMERIC, INT, TEXT, BOOL`; value bound to `collection.viewQuery`; input updates collection (`collectionViewQueryTab.js:7-12,134-168`).
- Debounced 200ms dry run on `collection.viewQuery` change: calls `POST /api/collections/meta/dry-run-view` body `{query}` (`pb.collections.dryRunViewQuery`) requestKey `test_view_query`; clears errors `viewQuery` and `fields`; if no query no request; on success `sample` records: if editing existing collection overwrite `collectionId`/`collectionName` with current collection; on error `testError = err.message || "Invalid query."`.
- Bottom `"Sample output:"` wrapper with loader and code block: JSON array pretty 2-space if sample, else error text or `"N/A"`; error colors danger. On unmount cancels request and clears timeout (`collectionViewQueryTab.js:14-70,170-193`).

### 7.7 Auth Options tab (`ui/src/collections/collectionAuthOptionsTab.js`)

Sections:
1. **Auth methods** heading + switch `name=authAlert.enabled` label `"Send email alert for new logins"` (creates `collection.authAlert || {}` if missing) (`collectionAuthOptionsTab.js:16-36`).
2. **Identity/Password accordion** (`passwordAuthAccordion.js:40-111`):
   - Summary: `ri-lock-password-line`, `"Identity/Password"`, label Enabled/Disabled; error icon if `errors.passwordAuth`.
   - Creates `collection.passwordAuth = {enabled:true, identityFields:["email"]}` if missing.
   - Switch `name=passwordAuth.enabled` `"Enable"`.
   - Identity fields multi-select (`max:99`, required) `name=passwordAuth.identityFields`; options: always `email`, plus any non-hidden field referenced by a unique single-column index (parsed index `unique && columns.length==1 && column.name!="email"`); help `"Only non-hidden fields with UNIQUE index constraint can be selected."` (`passwordAuthAccordion.js:15-37,85-109`).
3. **OAuth2 accordion** (`oauth2Accordion.js:47-327`), omitted if original collection name `_superusers` (`collectionAuthOptionsTab.js:38-44`):
   - Summary `ri-profile-line`, `"OAuth2"`, Enabled/Disabled, error if `errors.oauth2` non-empty.
   - Creates `collection.oauth2 = {enabled:false, mappedFields:{}, providers:[]}` if missing.
   - Switch `name=oauth2.enabled` `"Enable"`.
   - Sortable grid of provider cards (`col-sm-6`), each: logo (base64 data SVG from provider info `logo` or fallback icon), `displayName||info.displayName||name`, secondary tag name; error state if `errors.oauth2.providers.<index>`; options dropdown (`ri-more-2-line`): `"Settings"` opens provider settings modal for edit (namePrefix `oauth2.providers.<idx>`, onsubmit replaces provider and clears index error); hr; `"Remove"` confirm `"Do you really want to remove provider \"<displayName>\"?"` -> deletes provider (clears errors; if no providers left sets `oauth2.enabled=false`).
   - Add provider button `"Add provider"` (`ri-add-line`): opens provider picker excluding existing provider names; on select opens settings modal (no namePrefix? `openProviderSettings({name}, {onsubmit})` — note error matching name lacks `oauth2.providers.<n>`, existing behavior) then if first provider sets enabled true and pushes config.
   - Collapsible `"Optional users create fields mapping"`: selects:
     - `oauth2.mappedFields.name` `"OAuth2 full name"` (regular fields: types text/editor/url/email/json, excluding `id,email,emailVisibility,verified,tokenKey,password`)
     - `oauth2.mappedFields.avatarURL` `"OAuth2 avatar"` (same + `file`)
     - `oauth2.mappedFields.id` `"OAuth2 id"` (regular)
     - `oauth2.mappedFields.username` `"OAuth2 username"` (regular)
     all placeholder `"Select field"`, empty clears value (`oauth2Accordion.js:1-42,213-322`).
4. **One-time password (OTP) accordion** (`otpAccordion.js:21-125`):
   - Creates `collection.otp = {enabled:false, duration:300, length:8}`.
   - Switch `name=otp.enabled`; if `collection.system && name=="_superusers"` toggling also sets `collection.mfa.enabled = checked` and shows info icon tooltip `"Superusers can have OTP only as part of Two-factor authentication."`.
   - Number `otp.duration` label `"Duration (in seconds)"` min 1 step 1 required; number `otp.length` `"Generated password length"` min 1 step 1 required.
5. **Multi-factor authentication (MFA) accordion** (`mfaAccordion.js:21-139`):
   - Creates `collection.mfa = {enabled:false, duration:600, rule:""}`.
   - Info alert explaining MFA requires any 2 different auth methods (otp, identity/password, oauth2) before issuing token, link env `PB_MFA_DOCS`.
   - Switch `name=mfa.enabled`; for superusers toggling also sets `collection.otp.enabled=checked`.
   - Number `mfa.duration` label `"Max duration between 2 authentications (in seconds)"` min 1 required.
   - `mfa.rule` ruleField label `"MFA rule"` `nullable:false` placeholder `"Leave empty to require MFA for everyone"` autocomplete collection keys; help: optional per-account rule, example `email != ''`, empty requires MFA for everyone.
6. **Mail templates** heading with `"Send test email"` label -> opens mail test modal preselected with collection name (`collectionAuthOptionsTab.js:48-60`). Accordions (`emailTemplateAccordion.js:1-113`):
   - `verificationTemplate` title `"Default Verification email template"`, placeholders `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`, `{TOKEN}`.
   - `resetPasswordTemplate` `"Default Password reset email template"` same placeholders.
   - `confirmEmailChangeTemplate` `"Default Confirm email change email template"` same.
   - `otp.emailTemplate` `"Default OTP email template"`, placeholders `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`, `{OTP}`, `{OTP_ID}`.
   - `authAlert.emailTemplate` `"Default Login alert email template"`, placeholders `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`, `{ALERT_INFO}`.
   - Each accordion: if config path missing initializes `{subject:"",body:""}` on collection; error icon when error at path key; Subject single-line code editor `name=<key>.subject` required language text autocomplete placeholders; Body (HTML) code editor `name=<key>.body` required language html class pre-wrap autocomplete placeholders; placeholders listed as copyable labels (`emailTemplateAccordion.js:12-112`).
7. **Other** heading: Token options accordion (`tokenOptionsAccordion.js:24-77`):
   - Summary `ri-key-2-line` `"Token options (invalidate, duration)"`.
   - Token keys: `_superusers`: authToken "Auth", passwordResetToken "Password reset", fileToken "Protected file". Other auth collections: authToken Auth, verificationToken "Email verification", passwordResetToken "Password reset", emailChangeToken "Email change", fileToken "Protected file".
   - Per token: number input `name=<tokenKey>.duration` label `"<label> duration (in seconds)"` min 1 step 1 required value `collection[tokenKey].duration`; link button `"Invalidate all previously issued tokens"` (success colored if `collection[tokenKey].secret` truthy): clicking toggles secret: if exists `delete collection[tokenKey].secret`, else sets `randomSecret(50)` (50-char crypto alphabet `-_0-9A-Za-z`).

### 7.8 OAuth2 provider picker/settings modals & provider-specific options

- **Provider picker** (`providerPickerModal.js:22-175`): title `"Select OAuth2 provider"`; search bar `"Search..."` filters `oauth2Providers` by `(name+displayName)` lowercased spaces stripped and not in `exclude`; Clear button; loading spinner while `isLoadingOAuth2Providers`; empty `"No providers found."` + `"Clear search"`; grid 2 columns of provider card buttons (logo base64 or fallback icon, displayName||name, code name); click closes and calls `onselect(provider)`. Footer Close.
- **Provider settings** (`providerSettingsModal.js:25-200`): finds providerInfo by config.name else warns and returns. `isNew = !providerConfig.clientId`. Title logo + `displayName||info.displayName||name` + `(<name>)`. Form:
  - Client ID text required autocomplete off `name=<prefix>.clientId`, trimmed input.
  - Client secret password required when new or if secret key present (`typeof clientSecret != "undefined"`), autocomplete new-password; name `<prefix>.clientSecret`; trimmed; backspace on empty key initializes `""`; placeholder `"* * * * * *"` when existing and undefined (redacted) else empty.
  - Extra provider fields injected via `app.oauth2[providerInfo.name](providerInfo, namePrefix, data)` if registered.
  - Submit `"Set provider config"` disabled until changes; calls onsubmit(info, configClone) and closes. Errors in `app.store.errors.oauth2` re-triggered after open tick; footer Close.
- **Provider options**:
  - Self-hosted endpoints (`oauth2/selfhostOptions.js:5-115`): component `oauth2EndpointFields(providerInfo,namePrefix,data,{required,title})` renders bold title + fields `authURL` "Auth URL", `tokenURL` "Token URL", `userInfoURL` "User info URL" (type url, names `<prefix>.<field>`). `gitlab` and `gitea`: title `"Self-hosted endpoints (optional)"`, required false. `mailcow`: default required true title `"Provider endpoints"`.
  - OIDC (`oidcOptions.js:5-234`, aliases `oidc2`, `oidc3`): on mount defaults `displayName="OIDC"`, `pkce=true`; `useUserInfoUrl` initialized true if `userInfoURL` or no `extra`; toggling useUserInfoUrl true sets `extra=null` (JSON merge semantics), false sets `userInfoURL=""` and `extra = extra || {}`.
    - Fields: `displayName` "Display name" text required; `authURL` "Auth URL" url required; `tokenURL` "Token URL" url required; select `"Fetch user info from"` options `"User info URL"` (true) / `"ID Token"` (false). If User info URL: `userInfoURL` "User info URL" url required. If ID Token: note both optional because id_token comes from TLS code->token exchange; `extra.jwksURL` "JWKS verification URL" url tooltip `"URL to the public token verification keys."`; `extra.issuers` "Issuers" text comma-separated split/join non-empty, tooltip `"Comma separated list of accepted values for the iss token claim validation."`; checkbox `pkce` "Support PKCE" tooltip usually safe always enabled.
  - Microsoft (`microsoftOptions.js:5-167`): bold `"Azure AD / Entra ID"`; `authURL` required with help example `https://login.microsoftonline.com/YOUR_DIRECTORY_TENANT_ID/oauth2/v2.0/authorize`; `tokenURL` required example `.../oauth2/v2.0/token`; select `extra.idTokenEmailClaim` label `"Extract email from"` options values `""` Graph API mail (default), `"email"`, `"email_and_xms_edov"`, `"verified_primary_email"`, `"any_verified"` with detailed labels; help lists default scopes `User.Read` (plus `openid` if idTokenEmailClaim selected) and note optional claims may need tenant allow.
  - Apple (`appleOptions.js:5-236`): button `"Generate secret"` opens modal `"Generate Apple client secret"` with form fields `clientId` "Client ID", `teamId` "Team ID", `keyId` "Key ID", `duration` "Duration (in seconds)" number min 0 max 15777000 default 15777000 (~6 months; help text `"Max 15777000 seconds (~6 months)."`), `privateKey` "Private key" textarea rows 8 placeholder `-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----`, help `"The key is not stored on the server and it is used only for generating the signed JWT."`. Submit `"Generate secret"` calls `POST /api/settings/apple/generate-client-secret` body `{clientId,teamId,keyId,privateKey:trimmed,duration}` (`pb.settings.generateAppleClientSecret`) -> response `{secret}`; success toast `"Successfully generated client secret."`; invokes `ongenerate(secret)` setting provider config `clientSecret`; errors `checkApiError`.
  - Lark (`larkOptions.js:5-74`): select `"Site"` options Feishu (China) `feishu.cn` / Lark (International) `larksuite.com`; watches selection and sets `authURL=https://accounts.<domain>/open-apis/authen/v1/authorize`, `tokenURL=https://open.<domain>/open-apis/authen/v2/oauth/token`, `userInfoURL=https://open.<domain>/open-apis/authen/v1/user_info`. Info alert: Lark user's Union ID is used for PocketBase association with link.

### 7.9 Collections overview modal (`ui/src/collections/collectionsOverviewModal.js`)

Opened from sidebar overview icon. Modal `.popup.collections-overview-modal`:
- Header title `"Collections overview"`, switch `"System collections"` (off default hides system collections), close X, tabs `"Fields and relations"` and `"Rules"` (`collectionsOverviewModal.js:39-114`).
- Fields and relations tab: ERD over selected collections sorted system/underscore last; height 500, cols 5; shows header name and rows field type icon/name + `Hidden` danger label + `"multiple"`/`"single"` meta when `typeof field.maxSelect !== "undefined"` (`collectionsOverviewModal.js:119-149`; `base/erd.js:323-363`).
- Rules tab: rule selector buttons for `listRule` "List/Search rule", `viewRule` "View rule", `createRule` (non-view), `updateRule` (non-view), `deleteRule` (non-view), `authRule` (auth), `manageRule` (auth), `mfaRule` "MFA rule" (auth+`mfa.enabled`, reads `collection.mfa.rule`, emptyLabel `"Enabled for everyone"`; note no nullLabel set). Table rows: collection icon+name, rule value: `null` -> green label `"Superusers only"`; `""` -> blue label `"Public"` (or `emptyLabel`); otherwise codeBlock language pbrule. No collections message `"No collections with the selected rule."` (`collectionsOverviewModal.js:151-284`).

---

## 8. Field type catalog (collection settings, record input, views, hooks)

Registry `app.fieldTypes[type] = {icon,label,settings,input?,view,filterModifiers?,identifierExtractor?,dummyData,summaryPriority?,onrecordsave?,onrecordduplicate?}`. Loaded from `fields/*/init.js` via `main.js:49-63`. Base `fieldSettings` (§4.8) supplies name/hidden/presentable/duplicate/remove for all.

### 8.1 Common field settings summary table

| Type | Icon / label | Settings fields (besides base name/hidden/presentable/duplicate/remove + footer Required) | Source |
|---|---|---|---|
| `text` | `ri-text` / "Plain text" | `min` number (Min length, placeholder "No min limit"), `max` number (Max length, placeholder "Default to max 5000 characters"), `pattern` text ("Validation pattern", help `Ex. ^[a-z0-9]+$`; pk tooltip notes forbidden chars + unique case-insensitive ASCII), `autogeneratePattern` text (help `Ex. [a-z0-9]{30}`), `help` text. Required hint `(!='')`. | `fields/text/init.js:7-19`; `text/settings.js:11-179` |
| `editor` | `ri-edit-2-line` / "Rich editor" | `maxSize` number bytes placeholder "Default to max ~5MB", `help` text; footer `required`, `convertURLs` "Strip URLs domain" tooltip. | `fields/editor/settings.js:15-109`; `editor/init.js:7-19` |
| `number` | `ri-hashtag` / "Number" | `min` number (nullable; empty -> null), `max` number min=min, `help`; footer `required` `(!=0)`, `onlyInt` "No decimals" tooltip existing decimals unaffected. | `fields/number/settings.js:11-111`; `number/init.js:7-15` |
| `bool` | `ri-toggle-line` / "Bool" | `help`; footer `required` `(=true)`. | `fields/bool/settings.js:11-51`; `bool/init.js:7-15` |
| `email` | `ri-mail-line` / "Email" | `exceptDomains` text comma list (disabled if onlyDomains set), `onlyDomains` text comma list (disabled if exceptDomains set), `help`; footer `required` `(!='')`. Tooltips: except = NOT allowed, only = ONLY allowed. | `fields/email/settings.js:11-103`; `email/init.js:7-18` |
| `url` | `ri-link` / "URL" | identical to email domains + help + required. | `fields/url/settings.js:11-103`; `url/init.js:7-15` |
| `date` | `ri-calendar-line` / "Datetime" | `min` "Min date (Local)" datetime-local step 1 -> RFC3339; `max` "Max date (Local)"; `help`; footer required `(!='')`. | `fields/date/settings.js:11-85`; `date/init.js:7-15` |
| `autodate` | `ri-calendar-check-line` / "Autodate" | Header select "Auto set on" options Create (onCreate true), Update (onUpdate true), Create/Update (both); disabled if system; tooltip "Auto set on". No input; duplicate hook deletes field from clone. | `fields/autodate/settings.js:8-73`; `autodate/init.js:7-19`; `autodate/onrecordduplicate.js:6-8` |
| `file` | `ri-image-line` / "File" | Header select Single/Multiple (multiple sets maxSelect=10 if <2; single=1). Content: `mimeTypes` multi-select (max 99, placeholder "No restriction", options from 150+ mime table, labels ext + mime; presets dropdown: Images jpg/png/svg/gif/webp; Documents pdf/doc/docx/xls/xlsx; Videos mp4/mpeg/avi/mov/3gp; Archives zip/7zip/rar), `thumbs` text comma list placeholder `e.g. 50x50, 480x720` with "Supported formats" popover (WxH center crop, WxHt top, WxHb bottom, WxHf fit, 0xH height preserve, Wx0 width preserve), `maxSize` number bytes placeholder "~5MB default", `maxSelect` number min 2 required hidden unless multiple, switch `protected` (tooltip/file help: downloads require View API rule, link PB_PROTECTED_FILE_DOCS), `help`; footer required `(!=[])` or `(!='')`. | `fields/file/settings.js:8-366`; `file/init.js:9-39` |
| `relation` | `ri-mind-map` / "Relation" | Header: collection select required "Select collection*" options non-view collections sorted, disabled once field has id (cannot change target after creation), plus hr "New collection" button opening collection upsert and setting collectionId on save; Single/Multiple select (multiple sets maxSelect=10 if <2; single=1). Content: `minSelect` number min 0 (hidden unless multiple; reset to 0 when maxSelect<=1 via watcher), `maxSelect` number min=(minSelect||2) (hidden unless multiple; values <=1 coerced 1), `cascadeDelete` select False/True, `help`; footer required `(!=[])`/`(!='')`. | `fields/relation/settings.js:8-205`; `relation/init.js:7-18` |
| `select` | `ri-list-check` / "Select" | Header: choices text input placeholder `"Add choices*"` displays `values.join(" • ")`, opens manual popover textarea "New-line separated choices:" (required; input replaces `\n\n` with `\n` and splits into array including empties while typing; change filters duplicates/empty; clears `fields.<idx>.values` error); Single/Multiple select (multiple sets maxSelect = values.length || 2; single=1). Content: `maxSelect` number min 2 max values.length placeholder "Default to single" only shown when >1; watcher caps maxSelect to values.length; `help`; footer required `(!=[])`/`(!='')`. | `fields/select/settings.js:8-179`; `select/init.js:7-21` |
| `json` | `ri-braces-line` / "JSON" | `maxSize` number placeholder "Default to max ~1MB"; `help`; collapsible `"String value normalizations"` info alert describing plain string normalization ("true"->true, "false"->false, "null"->null, arrays/objects parsed, numeric strings -> number, double quoted left as-is, any other string including empty double-quoted; wrap in object to avoid). Footer required tooltip `"Requires the field value NOT to be null, '', [], {}."`. | `fields/json/settings.js:8-141`; `json/init.js:8-17` |
| `geoPoint` | `ri-map-pin-2-line` / "Geo Point" | `help`; footer required `(=true)` (tooltip bug says requires value true). | `fields/geoPoint/settings.js:8-52`; `geoPoint/init.js:7-18` |
| `password` | `ri-lock-password-line` / "Password" | `showHidden:false`, `showPresentable:false`, `showDuplicate:false`. Content: `min` number min 0 max 71 placeholder "No min limit"; `max` number min min max 71 placeholder "Up to 71 chars"; `cost` number min 4 max 31 placeholder "Default to 10"; `pattern` text placeholder `ex. ^\w+$`; `help`. Footer required unless auth system field name `password` (no footer). Password type has `settings` only — no `input`/`view` (record editor uses custom auth password; password field not shown in collection fields list/table/editor because no input/view, and Add field hides it). | `fields/password/settings.js:8-195`; `fields/password/init.js:4-8` |

Field `filterModifiers` / `dummyData`:
- `text`: modifiers `["lower"]`; dummy primaryKey randomString(15) else `"example text"`.
- `editor`: `["lower"]`; dummy `"Lorem ipsum dolor sit amet..."`.
- `number`: dummy `123.456`; no modifiers.
- `bool`: dummy random true/false.
- `email`: `["lower"]`; dummy `test_<random3 digits>@example.com`.
- `url`: dummy `https://example.com`.
- `date`: dummy now ISO with space instead of T.
- `autodate`: dummy undefined when `forSubmit=true` (hidden) else now ISO.
- `file`: modifiers multiple -> `["each","length"]` else `[]`; summaryPriority -1; dummy forSubmit: dummy file objects (`new File` placeholder wrapped `[[...]]` magic for SDK code); non-submit: `"test_<rand>.txt"` or array of two names.
- `relation`: modifiers multiple -> `["each","length"]`; dummy `"RECORD_ID"` or `["RECORD_ID1","RECORD_ID2"]`.
- `select`: modifiers multiple -> `["each","length"]`; dummy first value or first 2 values.
- `json`: dummy `{ "example": 123 }`.
- `geoPoint`: `identifierExtractor` `<prefix><name>.lon`, `<prefix><name>.lat`; dummy `{lon:0,lat:0}`.
- Sources: each `fields/*/init.js` and `utils.js:1605-1632`.

### 8.2 Record editor input widgets per type

| Type | Input widget & behavior | Source |
|---|---|---|
| `text` | Field label icon (key icon if primaryKey) + name; auto-expanding textarea rows 1 bound to `record[name]`, empty -> `""`; disabled if existing primaryKey (`isDisabled = !!originalRecord.id && primaryKey`); required unless autogenerate on new or disabled; placeholder `"Leave empty to autogenerate..."` if `autogeneratePattern` non-empty and new; pk tooltip showing autodate field values `name: value` per line. | `fields/text/input.js:7-94` |
| `editor` | Lazy TinyMCE mounted `setTimeout(0)`; label icon+name; `value` bound `record[name] || ""`, `required`, `convertURLs`; help. | `fields/editor/input.js:7-52` |
| `number` | `<input type=number step=any>` required if field.required, min/max, value `record[name] || 0`; input coerces `Number(e.target.value)` (skip leading-zero multi-digit unless decimal); change resets null then Number; help. Empty input becomes 0 on input (`Number("")=0`). | `fields/number/input.js:7-53` |
| `bool` | Switch checkbox `name=field.name`, required, checked `record[name] || false`; change sets boolean `|| false`; label field.name; help. | `fields/bool/input.js:7-31` |
| `email` | `<input type=email name=field.name required=field.required>` spellcheck false autocomplete false; oninput sets string; help. | `fields/email/input.js:7-36` |
| `url` | `<input type=url ...>` same. | `fields/url/input.js:7-35` |
| `date` | Label icon+name+`" (<local TZ name>)"`; `<input type=datetime-local step=1>` bound via `toDatetimeLocalInputValue(record[name])`; change converts to RFC3339 with space (`YYYY-MM-DD HH:mm:ss.nnnZ`) only if non-empty (does not clear until blur); blur resets null then converts (empty -> `""` from `toRFC3339Datetime`); help. | `fields/date/input.js:1-48`; `utils.js:697-718,762-788` |
| `select` | Custom `select` component `max=field.maxSelect||1`, required, options field.values `{value}`; value `toArray(record[name])`; single change sets `opts[0]?.value || ""`, multiple sets array of values; help. | `fields/select/input.js:7-48` |
| `relation` | Label icon+name in `.field-list` (required class); output displays loading skeletons per id, then sortable selected records using `recordSummary` + remove X; "Open records picker" button opens records picker with collectionId, selectedIds, maxSelect and updates field (`maxSelect>1 ? ids : ids[0]||""`); on record value change loads selected IDs: first checks `record.expand[field.name]`, remaining via `GET /api/collections/{targetId}/records?page=1&perPage=500&filter=id="a"||...` (`getFullList` filter OR, expand presentable relation fields, requestKey null); preserves id order; warns missing relation id; help. | `fields/relation/input.js:7-215` |
| `file` | Drag/drop area accepts files; hidden `<input type=file multiple if maxSelect>1 accept=mimeTypes.join(",")>`; button `"Upload or drop new file"` (`ri-upload-cloud-line`) disabled when `totalFiles >= maxSelect`, title `"Max allowed files reached"`; sortable list items: existing string filenames with recordFileThumb + filename button (open in new tab with file token) + Remove (`ri-close-line`, tooltip "Remove file") marks existing name in `record["@@filesToDelete"][field.name]` (restorable, item class deleted) or new File with uploadedFileThumb + green `"New"` label + file.name, Remove splices; deleted existing shows `"Restore"` button; sorting puts existing strings before new File objects; filters invalid values (non string/Blob); hr shown only when empty; trigger change event; help. | `fields/file/input.js:9-274`; `file/onrecordsave.js:1-23` |
| `json` | Label icon+name with JSON validity icon (green valid/red invalid `ri-checkbox-circle-fill`/`ri-error-warning-fill` tooltip "Valid JSON"/"Invalid JSON"); code editor language `js` name=field.name required value=local string; watcher normalizes incoming record value: string without wrapping double quotes gets JSON.stringify (and record updated), string wrapped quotes kept, null -> "null", others JSON.stringify(value,null,2); on blur parses trimmed: empty -> record null; JSON string -> store JSON.stringify(parsed) (kept quoted string!), other parsed types stored as value; parse error -> store raw trimmed string (save hook later rejects invalid JSON); help. | `fields/json/input.js:7-122`; `json/onrecordsave.js:9-30` |
| `geoPoint` | Label icon+name in field-list; row with addon `"Longitude:"` number input min -180 max 180 step any placeholder 0 bound `record[name]?.lon || ""` and `"Latitude:"` number min -90 max 90 bound lat; change ensures object and sets Number(value); map toggle button (`ri-map-2-line`, secondary active when shown); when open 250px Leaflet map bound to point `{lat,lon}` default `{0,0}`; help. | `fields/geoPoint/input.js:7-105`; `base/leaflet.js:9-163` |
| `password` | Collection password field type has no record input; auth records use custom password widget in record modal (§6.5). | `fields/password/init.js` |
| `autodate` | No input (all values are read-only in record modal? editor excludes? — record modal loops fields where `fieldTypes[type].input` exists; autodate has no input so skipped); pk tooltip in text field shows autodate values. | `fields/autodate/init.js`; `recordUpsertModal.js:523-561` |

### 8.3 Field view renderers (table cells `short=true` / preview `short=false`)

| Type | View | Source |
|---|---|---|
| text | empty -> `.missing-value`; primaryKey -> `.label` with copy button + truncated value + `" (you)"` bold if current superuser viewing own `_superusers` record; short -> span truncated 150 (`utils.truncate`); full -> raw string. | `fields/text/view.js:6-42`; `utils.js:561-578` |
| editor | short -> plainText via DOMParser, truncated 200, missing optional; full -> read-only lazy TinyMCE with height 30/min30/max500 toolbar false plugins autoresize/codesample/directionality. | `fields/editor/view.js:6-29`; `base/tinymce.js:278-287` |
| number | span value as-is. | `fields/number/view.js:6-11` |
| bool | `.label` (success if true) text `"True"`/`"False"`. | `fields/bool/view.js:6-14` |
| email | missing optional; short truncated span; full raw. | `fields/email/view.js:6-26` |
| url | missing optional; anchor `href=value` target `_blank` rel noopener noreferrer, text truncated 150, tooltip `"Open in new tab"`, stops propagation; ellipsis if short. | `fields/url/view.js:6-29` |
| date / autodate | `formattedDate` component with short flag. | `fields/date/view.js:6-14`; `autodate/view.js:6-14` |
| json | short -> code span truncated `trimQuotedValue(JSON.stringify(value))`; full -> codeBlock pretty JSON 2 spaces. | `fields/json/view.js:6-21` |
| select | array of values; empty -> missing-value; each option `.label` title full, text truncated 100. | `fields/select/view.js:6-25` |
| relation | §6.11: max 3 short / max 1000 full; expanded uses recordSummary with parents meta; missing expanded renders id label copy button and lazy expands; recursive marker. | `fields/relation/view.js:14-95` |
| file | array filenames; empty missing-value; max shown 5 short / 100 full; each `recordFileThumb`; overflow `.thumb.sm` `+<remaining>`. | `fields/file/view.js:6-34` |
| geoPoint | `.label` text `` `${lon || 0}, ${lat || 0}` ``. | `fields/geoPoint/view.js:6-14` |

### 8.4 TinyMCE host integration (`ui/src/base/tinymce.js`)

Editor config: target textarea, `content_style` CSS vars, branding/promotion/menubar/resize false, min_height 265 height 265 max_height 600, `sandbox_iframes: true`, `convert_unsafe_embeds: true`, codesample global Prism, `convert_urls` bound to field.convertURLs (default false), relative_urls false, autoresize_bottom_margin 30, media_poster/alt_source false, `ui_mode: "split"`, codesample languages HTML/XML, CSS, SQL, JS, Go, Dart, Zig, Rust, Lua, PHP, Ruby, Python, Java, C, C#, C++, Markdown, Swift, Kotlin, Elixir, Scala, Julia, Haskell, Swift; plugins autolink, autoresize, code, codesample, directionality, image, link, lists, media, table, wordcount, fullscreen; toolbar `styles | alignleft aligncenter alignright | bold italic forecolor backcolor | bullist numlist | link media_picker table codesample direction | code fullscreen`; file_picker_types image with base64 blob local file callback; paste_postprocess unwraps tags not in allowed list `DIV,P,A,EM,B,STRONG,H1-H6,TABLE,TR,TD,TH,TBODY,THEAD,TFOOT,BR,HR,Q,SUP,SUB,DEL,IMG,OL,UL,LI,CODE` and strips `style`/`class`; onChange debounced 150ms on input and immediate on change; body `data-color-scheme` synced; custom toolbar menu buttons:
- `direction` (icon visualchars tooltip Direction): LTR content / RTL content, persists `localStorage.pbTinymceLastDirection` (`ltr`/`rtl`); blank editors with last rtl auto RTL on init.
- `media_picker` (icon embed tooltip "Insert media"): `"Inline image (Base64)"` -> mceImage; `"Media from collection"` -> open record file picker `{fileTypes:["image","audio","video"]}` and insert image via InsertImage or `<audio controls src>` / `<video controls width=300><source src>...` with entity-escaped name/url; `"Manual embed"` -> mceMedia.
- Lazy-loads script once (`#lazy-tinymce-js`) from `${BASE_URL}libs/tinymce/tinymce.min.js`; preloads hidden editor once first active collection with editor field is known (`tinymce.js:137-294,324-492,494-569`).

### 8.5 GeoPoint map (`ui/src/base/leaflet.js`)

Leaflet map with zoom control false, default zoom 8, OSM tile layer `https://tile.openstreetmap.org/{z}/{x}/{y}.png` attribution OpenStreetMap; draggable marker with tooltip `"drag or right click anywhere on the map to move"`; `moveend` on marker and map `contextmenu` select coords rounded to 6 decimals (`toFixedCoord` = `+(+coord).toFixed(6) || 0`); clamps lat [-90,90], lon [-180,180]; pans inside with 20/40 padding debounce 200ms; address search input placeholder `"Search address..."` debounced 1100ms calling `https://nominatim.openstreetmap.org/search.php?format=jsonv2&q=<encoded>` (AbortController; loader while searching; clear X; results dropdown `.dropdown-item` title "Select address coordinates" selects lat/lon and resets search; network/API non-200 warns only) (`leaflet.js:9-314`).

---

## 9. Logs page (`#/logs`)

Files: `ui/src/logs/pageLogs.js`, `logsChart.js`, `logsList.js`, `logPreviewModal.js`, `logsSettingsModal.js`, `logLevel.js`.

### 9.1 URL/local state

Query keys: `logId`, `filter`, `superuserRequests`. Persisted `localStorage.pbLogSuperuserRequests` (`"0"`/`"1"`). Default preset filter `"data.auth!='_superusers'"` included unless include-superusers checkbox enabled; `presets` array contains that string or empty; query param `superuserRequests = 1` or stored value truthy overrides default (presets `[]`) (`pageLogs.js:7-37`).
Watchers on mount: replace hash `filter` (empty removed), replace hash `superuserRequests` (1 or 0) + store localStorage, active log id (`logId`), open/close preview modal (`pageLogs.js:63-95`).
Header: breadcrumbs `"Logs"`; buttons: settings gear (`ri-settings-3-line`, tooltip `"Logs settings"`) opens logs settings modal (onsave/ondelete refresh list); refresh button; searchbar historyKey `pbLogsSearchHistory`, placeholder `` "Search term or filter like `level > 0`" ``, autocomplete `["id","level","message","created",{value:"data.",label:"data.*"}]`; right meta switch `"Include requests by superusers"` (`pageLogs.js:102-162`). Footer `"Total: <...>"` (ellipsis before stats computed) + credits (`pageLogs.js:164-177`).
Chart container `.logs-chart-container.accent-surface` rendered above page independently.

### 9.2 Chart (`ui/src/logs/logsChart.js`)

- On mount/reset/filter/presets change: compute normalized filter = presets + normalizeSearchFilter(filter, ["level","message","data"]), wrapped each non-empty `(...)` joined `&&`; `GET /api/logs/stats?filter=...` via `pb.logs.getStats({filter})`. Response array `[{date:"YYYY-MM-DD HH:mm:ss", total:number}]`; totalFound sum; converts each date `new Date(date.replace(" ","T")).getTime()/1000`; inserts zero point +3600s after each gap > 1h and after final point; placeholder empty chart after 250ms if stats still empty; errors warn only (`logsChart.js:12-81`).
- uPlot width container, height 150 if body width > 600 && height >= 720 else 100; stepped path align 1, width 2, fill/stroke from CSS vars surfaceAlt2/surfaceAlt4, grid surfaceAlt1, labels surfaceTxtHint; x-axis time ticks (5/10/15/30 min, hours, days), y-axis; legend off; zoom/pan/tooltip plugins (`logsChart.js:1-3,174-298`).
- Interactions: drag select x-range -> `logsSettings.zoom={min,max}`; double click resets zoom; reset zoom button visible when zoomed text `"Reset zoom"` + `(drag the timeline to pan)`; dragging x axis pans zoomed timeline (debounced 100ms update zoom); chart `setScale` watcher follows zoom; tooltips on hover show `"<total> request(s)"` and date formatted `"MMM DD h:mm(am/pm)-h:mm(am/pm)"` (start to start+1h); skip zero points; hides on leave (`logsChart.js:139-150,162-172,300-509`).
- Zoom min/max converted to filter (`logsList.js:47-59`): min timestamp -> Date, `setSeconds(0)`, `setMilliseconds(0)` -> RFC3339; max timestamp -> `setSeconds(59)`, `setMilliseconds(999)` -> RFC3339; adds `created >= "<min>" && created <= "<max>"`. Filter/preset change resets zoom (`logsList.js:199-206`).

### 9.3 Logs list (`ui/src/logs/logsList.js`)

- `perPage=50`; load(reset): filter parts = presets + normalized filter; if page>1 && existing logs add `created <= "<data.logs[0].created>"` to avoid shifting; zoom range filter; all non-empty wrapped `(...)` joined `&&`; `GET /api/logs?page=<p>&perPage=50&skipTotal=1&sort=-@rowid&filter=...` requestKey `logs_list`; first page clears logs/bulkSelected; dedupe by id; yield every 20 items; sets total? totalFound comes only from chart stats; `"Load older"` button shown if last batch 50 (`logsList.js:3-101,459-475`).
- Columns: select-all checkbox + loader; Level (`ri-bookmark-line`, info icon tooltip `"Default levels\n  -4: DEBUG\n   0: INFO\n   4: WARN\n   8: ERROR"` sorted by key string lexicographically — actually keys `-4,0,4,8` padded 2); Message (`ri-file-list-2-line`); Created (`ri-calendar-line`); empty col-meta. Rows: `.handle` + `.log-request` class if `data.type=="request"`; row click/Enter/Space sets active log -> preview; bulk checkbox stopPropagation; level cell renders `.label.log-level-label.level-<level>` text `"<LABEL> (<level>)"` (`logUtils.logLevels` mapping -4 DEBUG, 0 INFO success, 4 WARN warning, 8 ERROR danger, unknown UNKN); message cell primary truncated 1000 chars + secondary small labels from `getLogPreviewKeys(log)`:
  - if request log: keys in order `status,execTime,auth,authId,userIP` when defined; adds `referer` only if `referer` present and doesn't include current host.
  - otherwise first 6 keys of `data` excluding `error`, `details`, `__pb_truncated__`; then `error` (label danger) and `details` (label warning) appended last.
  - value formatted via `logDataFormatters.execTime` -> `"<n>ms"` or `"N/A"`, others `displayValue(value,80)`; label text `` `${key}: ${value}` `` (`logsList.js:114-157,416-439`; `utils.js:1139-1164`).
  - Created cell formattedDate full.
- Empty state: skeleton while loading else `"No logs found."`; `"Reset zoom"` button if no filter and zoom set; `"Clear search"` if filter set (`logsList.js:293-333`).
- Bulk bar visible when selected: `"Selected N log(s)"`, Reset, JSON download: sort selected DESC by `created` (string compare); single -> `log_<created formatted no [-:. ] with T instead of first space>.json`; multiple -> `<n>_logs_<from>_to_<to>.json` (oldest from, newest to) (`logsList.js:103-112,159-190,478-509`).

### 9.4 Log preview modal (`ui/src/logs/logPreviewModal.js`)

- Given `logIdOrModel`: if object clone; else `GET /api/logs/{id}` via `getOne(id,{requestKey:"log_preview"})`.
- Header `"Log details"` + more menu `"Copy JSON"` (pretty 2, toast `"Log copied to clipboard!"`).
- Body while loading loader; table `.log-view-table` rows: `id` (value + copy button), `level` (logLevel + copy numeric), `created` (formattedDate + copy raw), for non-request `message` (truncated 1000 + copy); then for each key in ordered data keys (prioritized first: `execTime,type,auth,authId,status,method,url,referer,remoteIP,userIP,userAgent,error,details`, then all remaining keys insertion order): row `data.<key>`, value: `execTime` formatted; empty -> `"N/A"` hint; object -> JSON pretty 2 as code block; `error` -> danger label; `details` -> warning label; otherwise displayValue(value,1000); copy button (`copyButton(value)`; for objects copy expanded formatted string? value after stringify). Footer Close + `"Download JSON"` downloads `log_<created stripped [-:. ]>.json` (`logPreviewModal.js:38-277`).

### 9.5 Logs settings modal (`ui/src/logs/logsSettingsModal.js`)

- On open `GET /api/settings` (`getAll({requestKey:"logsSettings"})`), initializes `formSettings={logs: settings.logs || {}}`.
- Fields:
  - `logs.maxDays` number min 0 required, label `"Max days retention"`, help `` Set to `0` to delete all logs and disable logs persistence. ``
  - `logs.minLevel` number min -100 max 100 required, label `"Min log level"`, help `"Logs with level below the minimum will be ignored."` + default levels inline codes sorted.
  - `logs.maxDataSize` number min 0 max max-safe, label `"Max data size (bytes)"` tooltip `"The max size in bytes of the serialized log JSON data field (truncated on \"best-effort\" basis)."`, placeholder `"Default to ~16KB"`; input <=0 sets 0, change forces null then 0 for placeholder re-render.
  - `logs.logIP` switch `"Enable IP logging"`.
  - `logs.logAuthId` switch `"Enable Auth Id logging"`.
- Footer: Close; delete all icon (`ri-delete-bin-7-line`, tooltip `"Delete all logs"`) confirm `"Do you really want to delete all logs?"` yes `"Yes, delete"` -> `DELETE /api/logs` via `pb.logs.truncate()`; callback ondelete; toast `"Successfully deleted all logs."`; closes only if no unsaved changes. Save button `"Save changes"` disabled unless changes/saving: `PATCH /api/settings` body `filterRedactedProps(formSettings)` (`{logs:{...}}`; properties equal `"******"` stripped recursively to preserve redacted password fields), callback onsave, reset baseline, toast `"Successfully saved logs settings."`, close (`logsSettingsModal.js:24-319`; `utils.js:194-213`).

---

## 10. Settings pages

All settings pages (except sidebar itself) share layout: left `settingsSidebar()`, page content breadcrumbs `Settings` + section. Every page footer credits. Save pattern for settings forms: load full `GET /api/settings`, extract only relevant top-level section(s) (`meta`, `smtp`, `s3`, `backups`, `logs`, etc.) into `formSettings`; `hasChanges` compares JSON; `PATCH /api/settings` with `filterRedactedProps(formSettings)` (partial update); update `app.store.settings` from response; success toast; Cancel/reset restores initial.

### 10.1 Application settings (`#/settings`)

File: `ui/src/settings/application/pageApplicationSettings.js`. Title `"Application settings"`. Load `GET /api/settings`; form model sections `superuserIPs`, `meta`, `batch`, `trustedProxy`, `rateLimits`; default missing sections: `superuserIPs:[]`, `meta:{}`, `batch:{}`, `trustedProxy:{headers:[]}`, `rateLimits:{excludedIPs:[],rules:[]}`. Fallback accent color from computed CSS `--accentColor` if `meta.accentColor` empty. `sortRules` applied to original and before save (`pageApplicationSettings.js:44-53,96-153`).

Form fields:
- `meta.appName` text required label `"Application name"` (col-md-5).
- `meta.appURL` text required label `"Application URL"` (col-md-5; intentionally text not url for backward compatibility) (`pageApplicationSettings.js:192-225`).
- Accent color picker `name=meta.accentColor` label `"Accent"` with predefined colors; live CSS var preview debounced 100ms; rejects color not `isDarkEnoughForWhiteText` (YIQ >=128) with warning label/icon tooltip `"Invalid - color is too light"` and does not update model; on unmount restores saved accent (`pageApplicationSettings.js:226-230,295-366`; `utils.js:1241-1254`).
- `meta.hideControls` switch `"Hide/Lock collection and record controls"` tooltip explanation: production safety, hides collection create/update buttons, record updates require unlock before save (`pageApplicationSettings.js:238-261`).
- Batch Web API accordion (`batchAccordion.js:1-120`): summary `ri-archive-stack-line` `"Batch Web API"` + Enabled/Disabled label + error icon if `errors.batch`; field `batch.enabled` switch `"Enable"` hint `(experimental)`; `batch.maxRequests` number min1 step1 required+disabled when enabled false label `"Max requests in a batch"` tooltip rate limiting also applies to batch create/update/upsert/delete; `batch.timeout` number min1 required+disabled toggled label `"Max processing time (in seconds)"`; `batch.maxBodySize` number min0 placeholder `"Default to 128MB"` disabled toggled label `"Max body size (in bytes)"`.
- IP proxy headers accordion (`trustedProxyAccordion.js:44-244`): summary `ri-route-line` `"IP proxy headers"`; loader while health check; warning icon if disabled but `possibleProxyHeader` detected (tooltip `"Detected proxy header.\nIt is recommend to list it as trusted."`); hint icon if enabled and possibleProxyHeader not in configured headers (tooltip mismatch); Enabled/Disabled label; error icon `errors.trustedProxy`. Loads `GET /api/health` (`pb.health.check`) on mount and when saved settings.trustedProxy changes; shows resolved `realIP` and detected `possibleProxyHeader` or `"N/A"`/`"..."`; explanatory copy about proxies (Fly, NGINX, etc.), security recommendation bold list, clear field if no proxy.
  - `trustedProxy.headers` text comma list placeholder `"Leave empty to disable"`, clear button, suggested chips: `possibleProxyHeader` first if any then `X-Forwarded-For`, `Fly-Client-IP`, `CF-Connecting-IP`; clicking chip sets headers `[header]` (replaces list). 
  - `trustedProxy.useLeftmostIP` select label `"IP priority"` options `"Use leftmost IP"` true / `"Use rightmost IP"` false, required, value default false; tooltip explains multi-IP header trust.
- Rate limiting accordion (`rateLimitAccordion.js:74-531`): summary `ri-pulse-fill` `"Rate limiting"` Enabled/Disabled + error icon `errors.rateLimits`. Loads collections full list to build datalist predefined tags (all non-system collections: `<name>:list`, `:view`, plus create/update/delete unless view; auth adds listAuthMethods, authRefresh, auth, authWithPassword, authWithOAuth2, authWithOTP, requestOTP, requestPasswordReset, confirmPasswordReset, requestVerification, confirmVerification, requestEmailChange, confirmEmailChange; file fields add `:file`) plus base wildcard tags (`rateLimitInfoModal.js:1-21`): `*:list`, `*:view`, `*:create`, `*:update`, `*:delete`, `*:file` (files download endpoint), `*:listAuthMethods`, `*:authRefresh`, `*:auth` (all auth methods), `*:authWithPassword`, `*:authWithOAuth2`, `*:authWithOTP`, `*:requestOTP`, `*:requestPasswordReset`, `*:confirmPasswordReset`, `*:requestVerification`, `*:confirmVerification`, `*:requestEmailChange`, `*:confirmEmailChange`.
  - Fields: `rateLimits.enabled` switch `"Enable"` (warning text if rules exist changed but disabled), link `"Learn more about the rate limit rules"` opens info modal explaining match resolution order (exact tag, wildcard tag, METHOD+exact path, METHOD+prefix path, exact path, prefix path; same-label different audience only matching audience considered), formats `[METHOD ]/my/path` exact (no trailing slash), `[METHOD ]/my/prefix/` prefix (trailing slash), `collectionName:predefinedTag` with `*` wildcard, lists predefined tags (`rateLimitInfoModal.js:23-152`).
  - Rules table columns: `"Rate limit label"`, `"Max requests (per IP)"`, `"Interval (in seconds)"`, `"Targeted users"`, action. Rows per rule index:
    - text `name=rateLimits.rules.<i>.label` required inline-error placeholder `"tag (users:create) or path (/api/)"`, datalist id `rateLimits.rules.<i>.label_list` options predefinedTags value + label (labels fallback tag value? `t.option({value:tag.value}, tag.label||"")`).
    - number `...maxRequests` required inline-error min1 placeholder `"Max requests*"` value `rule.maxRequests || 0`.
    - number `...duration` required inline-error min1 placeholder `"Interval*"`.
    - select `...audience` required inline-error options `{value:"",label:"All"}`, `{"@guest","Guest only"}`, `{"@auth","Auth only"}`.
    - remove X button (`ri-close-line`, tooltip "Remove rule"; typo attr `araiaDescription`).
  - `"Add rate limit rule"` button pushes `{label:"",maxRequests:200,duration:3,audience:""}`; if first rule also sets `rateLimits.enabled=true`; removing last rule sets enabled false. Any rules change clears `errors.rateLimits` (for duplicate tag errors).
  - "More options" collapsible: `rateLimits.excludedIPs` text comma list + Clear; help comma separated IPs and CIDR subnets excluded; superusers always excluded. Auto-opens if `errors.rateLimits.excludedIPs`.
  - Rules sorted before save by `sortRules`: priority tags > paths; tag exact +10 vs wildcard +5 plus base 1000; non-tag method +10, non-prefix +5; prefix-with-method/non-method pairs longer path +1; higher priority first (`rateLimitAccordion.js:4-72`).
- Superuser IPs accordion (`superuserAccordion.js:23-157`): summary `ri-fingerprint-2-line` `"Superuser IPs"` Enabled if `formSettings.superuserIPs.length` else Disabled; error icon is buggy checks `errors.batch` instead of `superuserIPs` (source shows `errors?.batch`; implement correct field if desired or preserve). Loads `GET /api/health` on mount and when saved trustedProxy headers change; shows real IP chip `<realIP> (you)` clickable to append to list. Field `superuserIPs` text label `"Superuser IPs and subnets"` placeholder `"Leave empty for no restriction"`, comma split/join, Clear button. Explanatory copy + console command `superuser ips` link env `PB_SUPERUSER_IPS_RESET_DOCS`.
- Save: if `superuserIPs` changed and non-empty, confirm modal: title `"The ONLY allowed superuser IPs will change to: <list>"`, warning `"Please make sure that your IP is in the list or you'll be locked."`, hint with console command link, Yes `"Yes, save changes"`. Save `PATCH /api/settings` with redacted form; if superuserIPs changed call `pb.collection("_superusers").authRefresh()` (`POST /api/collections/_superusers/auth-refresh`) and clear authStore on failure; update store.settings; toast `"Successfully saved application settings."`; errors `checkApiError`. Footer buttons Cancel (hidden unless changes) and Save changes (`pageApplicationSettings.js:44-127,155-157,262-286`).

### 10.2 Mail settings (`#/settings/mail`)

File: `ui/src/settings/mail/pageMailSettings.js`. Title `"Mail settings"`. Model extracts `meta` and `smtp` from settings; defaults `smtp.authMethod="PLAIN"` if falsy. Intro `"Configure common settings for sending emails."`
Fields:
- `meta.senderName` text required label `"Sender name"`.
- `meta.senderAddress` email required label `"Sender address"`.
- `smtp.enabled` switch label `"Use SMTP mail server (recommended)"` tooltip: default uses unix `sendmail`; SMTP recommended for deliverability.
- When enabled slide:
  - `smtp.host` text required `"SMTP server host"`.
  - `smtp.port` number min 0 required `"Port"`.
  - `smtp.username` text autocomplete off `"Username"`.
  - `smtp.password` password autocomplete new-password `"Password"`; placeholder `"* * * * * *"` when redacted (undefined); backspace on undefined key sets `""`.
  - Toggle button `"Show more options"` / `"Hide more options"` -> slide:
    - `smtp.tls` select `"TLS encryption"` options `"Auto (StartTLS)"` false, `"Always"` true, required.
    - `smtp.authMethod` select `"AUTH method"` options `"PLAIN (default)"` / `"LOGIN"`, required.
    - `smtp.localName` text placeholder `"Default to localhost"` label `"EHLO/HELO domain"` tooltip Gmail relay needs proper domain and rejects localhost.
- Footer actions: if unsaved changes -> Cancel + Save changes (same PATCH redacted `{meta,smtp}`; toast `"Successfully saved mail settings."`). If no changes -> outline button `"Send test email"` (`ri-mail-check-line`) opens mail test modal (`pageMailSettings.js:3-385`).
- Mail test modal (`mailTestModal.js:4-203`): title `"Send test email"`; radio template options `"Verification"` (`verification`), `"Password reset"` (`password-reset`), `"Confirm email change"` (`email-change`), `"OTP"` (`otp`), `"Login alert"` (`login-alert`) default first; if `preselectedCollectionIdOrName` not provided shows required select `"Auth collection"` (placeholder loading/select auth collection, options all auth collections sorted, default first after collections loaded); `"To email address"` email input required default localStorage `pbLastTestEmail` or superuser email; stores new email in `pbLastTestEmail` unless equal superuser email. Submit `"Send"` (`ri-mail-send-line`) disabled !canSubmit/sending, 15s timeout auto-cancel + closes + error toast `"Test email send timeout."`; calls `POST /api/settings/test/email` body `{email, template, collection}` (`pb.settings.testEmail(collectionIdOrName,email,template,{requestKey})`; collection optional falls back `_superusers`); toast `"Successfully sent test email."`; errors `checkApiError`; footer Close.

### 10.3 Files storage settings (`#/settings/storage`)

File: `ui/src/settings/storage/pageStorageSettings.js`. Title `"File storage"`. Model `{s3: settings.s3 || {}}`. Intro: local filesystem recommended (performant, easier backup), alternative S3 for limited disk space. Uses `s3ConfigFields({config:()=>formSettings.s3, before: warning when enabled toggled})`:
- s3ConfigFields (`base/s3ConfigFields.js:17-216`): switch `${configKey}.enabled` label default `"Use S3 storage"`; slide when enabled with grid:
  - `endpoint` text required `"Endpoint"` (col-lg-6)
  - `bucket` text required `"Bucket"` (col-lg-3)
  - `region` text required `"Region"` (col-lg-3)
  - `accessKey` text autocomplete off required `"Access key"` (col-lg-6)
  - `secret` password autocomplete new-password `"Secret"` required-indicator when enabled; placeholder `"* * * * * *"` when redacted; backspace initializes `""` (col-lg-6)
  - `forcePathStyle` checkbox `"Force path-style addressing"` tooltip path-style URL example vs virtual-hosted (col-lg-6)
  - right col: live `s3Test` widget shown only when enabled and config hash equals originalHash (no unsaved changes) — tests connection `POST /api/settings/test/s3` body `{filesystem: testFilesystem}` via `pb.props.testS3(filesystem,{requestKey:"s3_test_request"})` (called `app.pb.props.testS3`; Go route `/api/settings/test/s3`), debounce 150ms on config change, auto-cancel request after 30s with error `"S3 test connection timeout."`, renders loader / green `"S3 connected successfully"` (`ri-checkbox-circle-line`) / warning `"Failed to establish S3 connection"` (`ri-error-warning-line`) with tooltip error message (`base/s3Test.js:17-125`).
- Storage page passes `before` warning when `enabled` differs from original: `"If you have existing uploaded files, you'll have to migrate them manually from the <local/S3> to the <S3/local>."` + suggestion tools rclone/s5cmd (`pageStorageSettings.js:116-156`).
- Footer Cancel + Save changes; PATCH redacted `{s3:{...}}`; toast `"Successfully saved storage settings."` (`pageStorageSettings.js:34-181`).

### 10.4 Backups settings (`#/settings/backups`)

File: `ui/src/settings/backups/pageBackupsSettings.js`. Title `"Backups"`. Header `"Backup and restore your PocketBase data"` with refresh button + upload button (`backupUploadButton`). Below backups list, then backup options form.

- **Backups list** (`backupsList.js:4-229`): on mount loads `GET /api/backups` via `pb.backups.getFullList()` (list response array `{key,size,modified}` sorted manually DESC by `modified`); polls `GET /api/health` every 3500ms for `data.canBackup`; if becomes true reloads. List items: zip icon `ri-folder-zip-line`, key filename ellipsis title, size formatted (`formattedFileSize`: `1024^n` two decimals + B/KB/MB/GB/TB), actions on hover: Download (`ri-download-line`, tooltip "Download") — gets file token `POST /api/files/token` via `pb.files.getToken({requestKey:null})` then downloads `pb.backups.getDownloadURL(token,key)` = `/api/backups/{key}?token=<token>` (Go route GET `/api/backups/{key}` relies on superuser file token; `apis/backup.go:22,66-86`), disabled during deleting/downloading; Restore (`ri-restart-line`, tooltip "Restore") opens restore modal; Delete (`ri-delete-bin-7-line`, tooltip "Delete") confirm `"Do you really want to delete <key>?"` -> `DELETE /api/backups/{key}`, toast `"Successfully deleted <key>."`, reloads. Empty `"No backups found."`; initial skeleton item. Bottom list item: button `"Initialize new backup"` (`ri-play-circle-line`) disabled when !canBackup; when cannot backup shows loader + `"Backup/restore operation is in process"`; click opens create modal with oncreated reload.
- **Backup create modal** (`backupCreateModal.js:14-151`): title `"Initialize new backup"`; warning alert: backup may degrade performance; S3 collection files not included in local backup (back up separately). Field `name` text label `"Backup name"`, pattern `^[a-z0-9_-]+\.zip$`, placeholder `"Leave empty to autogenerate"`, help `"Must be in the format [a-z0-9_-].zip"`. Footer Cancel + `"Start backup"` (loading). Submit `POST /api/backups` body `{name}` (`pb.backups.create(name,{requestKey})`, empty name autogenerated by server); success `oncreated(name)`, toast `"Successfully generated new backup."`, close; error `checkApiError`. Auto-close after 1500ms timer if submitting; if closed while submitting info toast `"The backup was started but may take a while to complete. You can come back later."`.
- **Backup restore modal** (`backupRestoreModal.js:9-181`): title `"Restore <strong>key</strong>"`; danger alert: extreme caution only trusted backups; restore only works on UNIX; replaces `pb_data` and restarts; reverted if invalid (e.g. missing `data.db`); flow list replace pb_data, restart, apply missing migrations, init server. Confirm field: `"Type the backup name <key> [copy] to confirm:"` text input `name=key` required; canSubmit only exact equality. Submit `"Restore backup"` -> `POST /api/backups/{key}/restore` (`pb.backups.restore(keyConfirm)`); on success optimistic `window.location.reload()` after 2000ms; loading state; close blocked while submitting; errors `checkApiError` clear timer and reset loading.
- **Backup upload button** (`backupUploadButton.js:1-89`): hidden file input `accept="application/zip"`; upload icon button `ri-upload-cloud-line` tooltip `"Upload backup"` loading state; selected file triggers confirm: `"Note that we don't perform validations for the uploaded backup files. Proceed with extreme caution and only if you trust the source.\n\nDo you really want to upload \"<name>\"?"`; Yes builds `FormData` field `file`; `POST /api/backups/upload` (`pb.backups.upload(formData,{requestKey})`); success `onSuccess(file)` reload list + toast `"Successfully uploaded a new backup."`; errors: if `err.response?.formData?.file?.message` toast that else checkApiError; resets input both paths; cancel resets input. On unmount cancels request.
- **Backup options form** (`backupsForm.js:1-288`): button `"Backup options"` toggle (disabled while loading or unsaved changes), slides form (loads `GET /api/settings` on mount):
  - switch `"Enable auto backups"`; enabling when cron empty sets default preset cron `"0 0 * * *"`; disabling watcher clears `backups.cron=""`.
  - When auto enabled: `backups.cron` text class txt-code placeholder `"e.g. 0 0 * * *"` required + Presets dropdown: `"Every day at 00:00h"` `0 0 * * *`, `"Every sunday at 00:00h"` `0 0 * * 0`, `"Every Mon and Wed at 00:00h"` `0 0 * * 1,3`, `"Every first day of the month at 00:00h"` `0 0 1 * *`; help supports numeric list/steps/ranges or macros (`@yearly @annually @monthly @weekly @daily @midnight @hourly` tooltip), default timezone UTC. `backups.cronMaxKeep` number required min1 `"Max @auto backups to keep"`.
  - S3 backup fields: `s3ConfigFields({toggleLabel:"Store backups in S3 storage", testFilesystem:"backups", config:()=>formSettings.backups.s3})` (tests `filesystem:"backups"`).
  - Footer Cancel (hidden unless changes) + Save changes; PATCH redacted `{backups:{...}}`; update `store.settings`; `onsave` reloads list; toast `"Successfully saved backups settings."` (`backupsForm.js:43-80`).

### 10.5 Crons page (`#/settings/crons`)

File: `pageCronsSettings.js`, `cronsList.js`. Title `"Crons"`; header `"Registered app cron jobs"` + refresh button; footer credits + hint: cron jobs registered programmatically with Go/JS links to docs (`pageCronsSettings.js:1-63`).
List: `GET /api/crons` full list (`pb.crons.getFullList()`) returns jobs `{id, expression}` sorted server side non-`__pb*` first then id. Loading shows 4 skeleton tiles; empty `"No registered crons found."`; each row: id code (`txt-code`), expression small code, run button (`ri-play-large-line`, tooltip "Run", loading): `POST /api/crons/{id}` (`pb.crons.run(jobId)`), success toast `"Successfully triggered \"<id>\"."`; error currently calls nonexistent `ApiClient.error(err)` bug (`cronsList.js:28-45`; intended `app.checkApiError`) (`cronsList.js:1-113`).

### 10.6 Export collections (`#/settings/export-collections`)

File: `pageExportCollections.js`. Title `"Export collections"`; loads `GET /api/collections` full list requestKey unique; for each collection deletes `created`, `updated`, and `oauth2.providers`; sorted by type; selects all initially. UI: `.export-panel` with left list of checkboxes: top `"Select all"` checkbox (toggle all), each collection checkbox + name (shift-click range), default all selected. Right output preview code block language plain showing JSON pretty 2 of `sortedCollectionsByType(selected)` + copy button. Button `"Download as JSON"` downloads file `pb_schema.json` via `downloadJSON(collectionsArr, "pb_schema")` (adds `.json` automatically) (`pageExportCollections.js:8-53,55-79,102-208`).

### 10.7 Import collections (`#/settings/import-collections`)

File: `pageImportCollections.js`, `collectionsDiffTable.js`, `importCollectionsReviewModal.js`.
- Loads old collections `GET /api/collections` full list, strips `created`,`updated`,`oauth2.providers`.
- Top: text `"Paste below the collections configuration you want to import or"` + label button `"Load from JSON file"` for hidden file input accept `.json`; links to Go/JS migrations docs.
- Textarea `name=collections` rows 12 class txt-code no autocorrect/autocomplete/capitalize spellcheck; bound `rawNewCollections`. On change parse JSON; must be array else empty; dedupes by id (`filterDuplicatesByKey`); for each delete timestamps and dedupe fields by id. Invalid state shows error help `"Invalid collections configuration."` when text non-empty and invalid (`isRawValid = non-empty && newCollections.length>0 && all have id && name`). File read via FileReader; invalid/empty -> toast `"Invalid collections configuration."` + clear; read error toast `"Failed to load the imported JSON."`.
- If valid: switch `"Merge with the existing collections"` (`mergeWithOldCollections`); if valid and no changes shows info alert `"Your collections configuration is already up-to-date!"`.
- Detected changes list:
  - Deleted: old collections with no matching new id when `deleteMissing` true and not merge mode; label danger `"Deleted"` + name + id hint.
  - Changed: pairs where old has id, `hasCollectionChanges(old,new,deleteMissing)` true; label warning `"Changed"` + old name strikethrough -> new name + id.
  - Added: new collections with no matching old id; label success `"Added"`.
  - `deleteMissing` checkbox? UI data has `deleteMissing: true` default; no explicit checkbox rendered (merge checkbox controls alternative); review modal receives deleteMissing true.
- ID replacement warning: when any new collection shares name or id with old but id differs or shared field name has different id -> warning alert `"Some of the imported collections share the same name and/or fields but are imported with different IDs."` + button `"Replace with original IDs"` -> `replaceIds()` for each matching old by name or id: sets collection.id old.id; for fields with same name sets field.id oldField.id; updates every relation field collectionId references from originalId to replacedId; updates index definitions replacing original id in index name portion (regex over CREATE [UNIQUE] INDEX [IF NOT EXISTS] name ON) and rewrites textarea JSON; `idReplacableCollections` computed.
- Footer-ish buttons: `"Clear"` (clears text, file input, store errors, hidden when no text); `"Review"` (disabled unless canReview = !loadingOld && valid && hasChanges) -> opens import review modal with oldCollections, collectionsToImport = merge ? deduped concat old+new : new, settings `{deleteMissing:true, onsubmit: clear + reload old collections}`.
- **Review modal** (`importCollectionsReviewModal.js:20-180`): `.modal.popup.full` title `"Side-by-side diff"`; computes pairs: for each old collection, if deleteMissing and missing new, or new exists and `hasCollectionChanges(old,new,deleteMissing)`; plus new collections without old id. Body renders `collectionsDiffTable` per pair:
  - Title: no A id -> green `"Added"` + B name; no B id -> red `"Deleted"` + A name; else `"Changed"` warning + old name strikethrough -> new name.
  - Table columns `Props | Old | New`; main collection props = union of keys excluding `fields,created,updated`; rows highlight changed cells (`changed-old-col`, `changed-new-col`, create/delete non-col); object values JSON pretty 4, undefined empty.
  - Deleted fields section (if !deleteMissing? code `if (!props.deleteMissing && !data.isDeleteDiff) return;` — note this means deleted fields shown only when deleteMissing true OR delete is true, for delete-diff always; when deleteMissing false, missing fields are appended from A to B so not counted removed): rows `field: <name>` + danger label `"Deleted - All stored data related to '<name>' will be deleted!"`; each prop row old value, empty new.
  - Shared fields: `field: <name>` + warning `"Changed"` if changed; each prop row old/new highlighting diff.
  - Added fields: `field: <name>` + success `"Added"`; each prop old empty/new.
  - Footer Close; `"Confirm and import"` -> if deleteMissing, compute deleted collection/field names (old missing entirely -> `<name>.*`; fields deleted -> `<name>.<field> (<id>)`) and if any confirm `"Do you really want to delete the following collection fields and their related records data:"` list; on yes call submit: `PUT /api/collections/import` body `{collections: newCollections, deleteMissing}` (`pb.collections.import(newCollections, deleteMissing)`); `GET /api/collections` full list into store (`app.store.loadCollections()`); call `onsubmit`; toast `"Successfully imported collections configuration."`; errors `checkApiError`; close (blocked while importing).

### 10.8 SQL console (`#/settings/sql`)

File: `pageSQLConsole.js`. Title `"SQL console"`. Header secondary: history button (`ri-history-line`, tooltip `"Recently executed queries"`, popover dropdown; empty `"No recently executed queries."`; list of up to 10 stored entries truncated 500, click sets query and focuses editor, X removes; localStorage `pbSQLConsoleHistory`; dedupe loose normalized ignoring whitespace/`;` and case, add each successful execution `unshift` + splice >10; source `pageSQLConsole.js:141-165,193-283`). Header primary: `"Execute"` button (`ri-play-large-line`, loading). Body:
- Code editor language `sql`, required, name `query`, placeholder `"EXPLAIN QUERY PLAN SELECT * from users WHERE verified=true"`, value bound; blur trims query (`pageSQLConsole.js:299-311`).
- Right help link `"SQL console caveats"` dropdown: returned rows limited up to 1000; max timeout 3 minutes; data returned as byte strings no formatting; multiple queries supported but only result of last returned (`pageSQLConsole.js:312-336`).
- Confirmation: before execute `needConfirmation(query)`: false if empty; true if hideControls enabled and not yet confirmed once; otherwise uppercase query with whitespace/semicolons normalized and contains any of `ALTER `, `REPLACE `, `INSERT `, `CREATE `, `UPDATE `, `DELETE `, `DROP `, `DETACH `, `PRAGMA ` (note checks `includes` so substrings like `UPDATE ` anywhere; no word-boundary logic beyond trailing space). Confirm modal text `"Be careful and continue only if you really know what you are doing because, depending on the query, the operation could break your application and may not be reversible."`, yes `"Execute"`, no `"Cancel"`, sets asked flag.
- Execute: resets maxRows=250, result={}, sort={}, errorMsg=""; trims query, empty cancels request and returns; `POST /api/sql` body `{query}` (`pb.sql.run(query,{requestKey})`) requestKey unique; on success add history; errors show response.message || err.message || `"Failed to execute query."` in danger pre alert. Result shape from Go `runSQLResult`: `{execTime:number ms, affectedRows:number, columns:[{name,type,nullable}], rows:any[][]}` (`apis/sql.go:70-77`).
- Success alert when no columns and non-empty result: `"Query executed successfully!"` + if affectedRows truthy `"Affected rows: <n>"`.
- Result table (when columns length): sticky header column names clickable sort toggle (first click asc, next desc; client-side `toSorted` comparing string `localeCompare`, nulls first; toggleSort). Rows initially only first 250; cell null -> `"NULL"` else truncate 2000; `"No rows found."` empty; `"Load remaining (N)"` button increases maxRows to rows.length.
- Footer: `"Time: <execTime||0>ms"`, `"Rows: <rows.length>"` + `(Export as CSV)` link when rows; CSV header column names + shown sorted rows (current maxRows slice), filename `export_<ISO timestamp stripped -:.>.csv` via downloadCSV; credits (`pageSQLConsole.js:167-191,337-481`).

---

## 11. API preview modal

File: `ui/src/apiPreview/apiPreviewModal.js`. Opened from collections page `"API preview"` for active collection. Modal `.modal.api-preview-modal` with left nav sidebar, right content header `"<activeTab> (<collection.name)>"` + close X; tab switch dynamically imports doc builder, sets content; content scrolls top on tab change; faded while loading; `data.tabEl` shared across tabs (same element re-rendered by tab module). Tab order and availability:
- Always: `"List/Search"`, `"View"`.
- If `collection.type != "view"`: `"Create"`, `"Update"`, `"Delete"`, `"Realtime"`, `"Batch"`.
- If `collection.type == "auth"`: separator `<hr>`, then `"List auth methods"`, `"Auth with password"` (enabled only if `passwordAuth?.enabled`), `"Auth with OAuth2"` (only if name != `_superusers`; enabled only if `oauth2?.enabled`), `"Auth with OTP"` (enabled only if `otp?.enabled`), `"Auth refresh"`, `"Verification"` (only if name != `_superusers`), `"Password reset"`, `"Email change"`. Disabled buttons show tooltip `"Not enabled for the collection"` (`apiPreviewModal.js:28-228`).

Common doc components:
- `expandInfo`: `?expand=relField1,relField2.subRelField`; supports up to 6-level nested relation expansion; appended under `expand` property; only relations user has view permission are expanded (`apiPreview/expandInfo.js:1-25`).
- `fieldsInfo`: comma-separated fields, `?fields=*,expand.relField.someField`, `*` wildcard per depth, `:excerpt(maxLength, withEllipsis?)` modifier example `?fields=*,someTextField:excerpt(200,true)` (`fieldsInfo.js:1-25`).
- `filterSyntax`: collapsible details; operand = field literal/function/string single/double quoted/number/null/true/false; operators `=`, `!=`, `>`, `>=`, `<`, `<=`, `~`, `!~`, any-of variants `?=`, `?!=`, `?>`, `?>=`, `?<`, `?<=`, `?~`, `?!~`; `~`/`!~` auto wrap right string in `%` if not explicitly set; grouping `(...)`, `&&`, `||`. | `filterSyntax.js:6-165`.
- SDK examples use `CodeBlockTabs` with `historyKey: "pbLastSDK"` preserving last selected SDK (JS SDK/Dart SDK/curl), with env doc links. Base URL from `getApiExampleURL`: if `pb.baseURL` absolute use it (replacing `//localhost` with `//127.0.0.1`); else current URL stripped at `/_/` if present else origin (`utils.js:879-903`).
- Dummy response data `getDummyFieldsData(collection, forSubmit)`: skip hidden fields; per-field `dummyData(field, forSubmit)`; fallback `"[[DATA]]"`; file dummy placeholders wrapped `[[new File(...)]]` then `replaceDummyPayloadPlaceholder` strips `"[[`/`]]"` for JS code; excludes `id` in payloads, auth payloads add `password:"123456789"`, `passwordConfirm:"123456789"`, update adds `oldPassword:"987654321"` and removes `email`; `verified` removed (`utils.js:1605-1632`; `docsCreate.js:375-414`).
- CodeBlockTabs responses title numeric status code; body JSON or "null" for 204.

Per-tab content:
1. **List/Search** (`docsList.js`): description `"Fetch a paginated <name> records list, supporting sorting and filtering."`; JS SDK example `pb.collection('<name>').getList(1,50,{filter:'someField1 != someField2'})`, `getFullList({sort:'-someField'})`, `getFirstListItem('someField="test"',{expand:'relField1,relField2.subRelField'})`; Dart equivalent; curl `curl -H 'Authorization:TOKEN' '<base>/api/collections/<name>/records?perPage=50'`. API details method GET path `/api/collections/<name>/records`; if `listRule === null` adds `"Requires superuser Authorization:TOKEN header"`. Query params table: `page` Number default 1; `perPage` Number default 30; `sort` String `-/+` prefix, special `@random` and `@rowid` (rowid hidden for view); `filter` String example `?filter=(id='abc' && created>'2022-01-01')` + filter syntax details + note URL encode; `expand`; `fields`; `skipTotal` Boolean 1/true -> totalItems/totalPages -1, used by `getFirstListItem()`/`getFullList()`. Responses: 200 `{page:1,perPage:30,totalPages:1,totalItems:2,items:[dummyRecord, dummyRecord]}` (note source mutates same baseDummyRecord twice; expected both items same object in generated example), 400 generic `{"status":400,"message":"Something went wrong while processing your request.","data":{}}`, 403 if superusers-only `"Only superusers can access this action."`.
2. **View** (`docsView.js`): description `"Fetch a single <name> record."`; examples `getOne('RECORD_ID',{expand:...})`; curl GET `/api/collections/<name>/records/RECORD_ID`. API details GET `/api/collections/<name>/records/:id`, optional superuser note if `viewRule===null`. Path param `id` String "ID of the record to view."; query params `expand`, `fields`. Responses: 200 dummy record; 403 if superuser only; 404 `"The requested resource wasn't found."`.
3. **Create** (`docsCreate.js`): description `"Creates a new <name> record."`; body as JSON or multipart; file upload only multipart link `PB_FILE_UPLOAD_DOCS`. JS SDK example body `fullDummyPayload(collection)`; auth adds optional `requestVerification(record.email)` example; Dart escaped map + `files:[]`; curl POST `/api/collections/<name>/records` with Content-Type application/json `-d '{ ... }'`; auth adds curl request-verification example. API details POST `/api/collections/<name>/records`; superuser note if `createRule===null`. Body params table: auth-specific fields `email` (required if field required else optional) String "Auth record email address."; `emailVisibility` Boolean explanation superusers/owner always see email; `password` (required) String; `passwordConfirm` (required) String; `verified` (optional) String "Indicates whether the auth record is verified or not." + only superusers or auth records with Manage access can set; `"Other fields"` row then each non-hidden non-autodate field excluding auth specials: name + `(required)` if `f.required && !f.autogeneratePattern` else `(optional)`, type derived from dummyData (`File` for file, String/Number/Boolean/Array/Object/Mixed), description `"<code><type></code> field type value."` + fields docs link. Query params `expand`, `fields`. Responses 200 dummy record; 400 `"Failed to create record."` with data first non-primary field (or `email` for auth) code `validation_required` message `"Missing required value."`; 403 if superuser-only message `"Only superusers can perform this action."`.
4. **Update** (`docsUpdate.js`): description `"Updates an existing <name> record."`; same JSON/multipart + file upload notes; warning auth: password change invalidates all previously issued tokens for record, reauthenticate manually. Examples `update('RECORD_ID', body)` + curl PATCH `/api/collections/<name>/records/RECORD_ID`. API details PATCH `/api/collections/<name>/records/:id`; superuser note if updateRule null. Path param id "ID of the record to update."; query params expand, fields. Responses 200 dummy record; 400 message bug `"Failed to create record."` with `validation_required`; 403; 404. (Source uses "Failed to create record." in example response `docsUpdate.js:37`.)
5. **Delete** (`docsDelete.js`): description `"Delete a single <name> record."`; examples `delete('RECORD_ID')`; curl DELETE. API details DELETE `/api/collections/<name>/records/:id`, superuser note if deleteRule null; path param id "ID of the record to delete." Responses 204 `"null"`; 400 `"Failed to delete record. Make sure that the record is not part of a required relation reference."`; 403; 404.
6. **Realtime** (`docsRealtime.js`): description SSE subscribe; events create/update/delete; info alert: single record subscription uses collection View rule; entire collection uses List/Search rule. Examples JS/Dart `subscribe('*', cb, options)`, `subscribe('RECORD_ID', cb, options)`, unsubscribe topic/topic/all. Curl: `curl -N '<base>/api/realtime'` initial message always `PB_CONNECT` with `clientId`; POST `/api/realtime` body `{"clientId":"YOUR_CLIENT_ID","subscriptions":["<name>/*"]}`. API details `GET/POST /api/realtime` + Realtime docs link. Event data format JSON `{action:"create", record:dummyRecord}` with comment `// create, update or delete`. Note: the admin UI itself does **not** open an SSE connection; it relies on custom DOM events dispatched after its own SDK calls (§1 pb.js) and BroadcastChannel; realtime is only documented in API preview.
7. **Batch** (`docsBatch.js`): description transactional batch create/update/upsert/delete; warning batch API must be enabled in App settings (`#/settings` link new tab) and performance caveats. Examples `pb.createBatch()` with `.collection(name).create/update/delete/upsert` + `batch.send()`; curl POST `/api/batch` `-d '{ "requests": [...] }'`. API details POST `/api/batch`. Request body requires `requests: Array<Request>`. Supported actions: create `POST /api/collections/{collection}/records`, update `PATCH .../records`, upsert `PUT .../records` (body must have `id`), delete `DELETE .../records/{id}`. Request element properties: `url` (may include query params), `method` (GET, POST, PUT, PATCH, DELETE), `headers` (custom per-request Authorization not supported; same auth state), `body` (multipart: serialized action fields under `@jsonPayload`, files keys `requests.N.fileField` or `requests[N].fileField`; example FormData snippet). Responses 200 array `[{status:200, body:dummyRecord}, ...]`; 400 `"Batch transaction failed."` data `requests: { "1": { code:"batch_request_failed", message:"Batch request failed.", response:{status:400,message:"Failed to create record.",data:{id:{code:"validation_min_text_constraint",message:"Must be at least 3 character(s).",params:{min:3}}}}}}`; 403 `"Batch requests are not allowed."`.
8. **List auth methods** (`docsListAuthMethods.js`): description public list of allowed auth methods; example GET `/api/collections/<name>/auth-methods`; API details; query param `fields`; responses 200 actual API response from `pb.collection(name).listAuthMethods()` live fetched on mount (`data.authMethods`), loading `"..."`; 404 `"Missing collection context."`.
9. **Auth with password** (`docsAuthWithPassword.js`): description Authenticate with combination `<identityFields joined "/">` and password. JS/Dart `authWithPassword('<YOUR_IDENTITY_OR_...>','YOUR_PASSWORD')`, authStore logging, clear logout. Curl POST `/api/collections/<name>/auth-with-password` JSON `{identity, password}`. API details; body params: `identity` required String sentenize(identity fields join " or ") + " of the record to authenticate."; `identityField` optional String — explicit field when multiple identity fields, auto-detect if empty; `password` required String. Query params `expand`,`fields`. Responses 200 `{token:"...JWT...", record:dummyRecord}`; 400 message `"Failed to authenticate."` data `identity` `validation_required` `"Missing required value."`.
10. **Auth with OAuth2** (`docsAuthWithOAuth2.js`): description authenticate OAuth2 provider returns token+record; link docs. JS example `authWithOAuth2({provider:'google'})` with note register `${baseURL}/api/oauth2-redirect`; `authWithOAuth2Code(...)`; Dart `authWithOAuth2('google', launchUrl)`; curl POST `/api/collections/<name>/auth-with-oauth2` JSON `{provider:"google",code:"OAUTH2_CODE",codeVerifier:"...",redirectURL:"..."}`. API details; body params: `provider` required (eg google), `code` required, `codeVerifier` required (sent as code_challenge initial request), `redirectURL` required, `createData` optional String (data used when creating auth record on sign-up; must comply same validations as create; JSON only no file uploads). Query `expand`,`fields`. Responses 200 `{token, record, meta:{id,name,username,email,avatarURL,accessToken,refreshToken,expiry,isNew,rawUser}}`; 400 message `"An error occurred while submitting the form."` data provider validation_required.
11. **Auth with OTP** (`docsAuthWithOTP.js`): description authenticate with one-time/short-lived password; successful auth marks user verified if OTP source email and not verified; notes requesting OTP returns `otpId` even if email doesn't exist (basic enumeration protection). SDK examples requestOTP then authWithOTP(req.otpId,"YOUR_OTP"). Curl request-otp `{email}` and auth-with-otp `{otpId,password}`. Sub-tabs buttons `"OTP request"` / `"OTP auth"`:
    - Request: POST `/api/collections/<name>/request-otp`; body `email` required String (send OTP if exists); responses 200 `{otpId:"njvv1b1lkdbpp3m"}`, 400 message `"An error occurred while validating the submitted data."` email `validation_is_email`, 429 `"You've send too many OTP requests, please try again later."`.
    - Auth: POST `/api/collections/<name>/auth-with-otp`; body `otpId` required, `password` required; query expand,fields; responses 200 token+record; 400 `"Failed to authenticate."` data otpId validation_required.
12. **Auth refresh** (`docsAuthRefresh.js`): description returns new auth response (token+record) for already authenticated record; used on reload to verify stored authStore. Examples `authRefresh()`; curl POST with Authorization header. API details POST `/api/collections/<name>/auth-refresh`, requires `Authorization:TOKEN` header; query expand,fields; responses 200 token+record; 401 `"The request requires valid record authorization token to be set."`; 403 `"The authorized record model is not allowed to perform this action."`; 404 `"Missing auth record context."`.
13. **Verification** (`docsVerification.js`): description `"Sends <name> account verification request."`; SDK examples requestVerification(email), confirmVerification(token); curl POSTs. Sub-tabs `"Request verification"` / `"Confirm verification"`:
    - Request: POST `/api/collections/<name>/request-verification` body `email` required String; responses 204 `"null"`, 400 message `"An error occurred while validating the submitted data."` email validation_required.
    - Confirm: POST `/api/collections/<name>/confirm-verification` body `token` required; responses 204 `"null"`, 400 token validation_required.
14. **Password reset** (`docsPasswordReset.js`): description sends password reset email; note on successful reset all previously issued auth tokens invalidated and user marked verified if not already. SDK examples requestPasswordReset(email), confirmPasswordReset(token,newPassword,newPasswordConfirm); curl both. Sub-tabs `"Request password reset"` / `"Confirm password reset"`:
    - Request: POST `/api/collections/<name>/request-password-reset` body email required; responses 204 null, 400 validation error.
    - Confirm: POST `/api/collections/<name>/confirm-password-reset` body token required, password required, passwordConfirm required; responses 204 null, 400 token validation_required.
15. **Email change** (`docsEmailChange.js`): description sends email change request; note on success all auth tokens invalidated and user marked verified if not already. SDK examples authWithPassword then requestEmailChange(new@example.com), confirmEmailChange(token,password); curl request with Authorization header body `{newEmail}` and confirm `{token,password}`. Sub-tabs `"Request email change"` / `"Confirm email change"`:
    - Request: POST `/api/collections/<name>/request-email-change`, requires Authorization header; body newEmail required; responses 204 null; 400 newEmail validation_required; 401 `"The request requires valid record authorization token to be set."`; 403 `"The authorized record model is not allowed to perform this action."`.
    - Confirm: POST `/api/collections/<name>/confirm-email-change`; body token required, password required; responses 204 null; 400 token validation_required.

---

## 12. API endpoints used by the admin UI (consolidated)

Derived from UI SDK calls (`pb.js`, pages/components) and confirmed against Go routes (`tmp/pocketbase/apis/*.go`). All requests carry header `x-request-source: pbui` on top of SDK defaults (`ui/src/pb.js:16-20`). Auth header is superuser JWT from `LocalAuthStore("__pb_superusers__" + pathname without trailing slash)` (`pb.js:5-14`). If valid token on startup: background `POST /api/collections/<superuser collection>/auth-refresh`; on 401/403 cancels all requests and clears authStore; invalid stored token cleared (`pb.js:22-38`).

| Operation | Method + endpoint | Request params/body | Used by |
|---|---|---|---|
| Login | `POST /api/collections/_superusers/auth-with-password` (SDK), `POST .../request-otp`, `POST .../auth-with-otp` | `{identity,identityField?,password}`, `{email}`, `{otpId,password,mfaId?}` | Login page |
| Auth methods | `GET /api/collections/{collection}/auth-methods` | — | Login page, API preview list auth methods |
| Auth refresh | `POST /api/collections/{collection}/auth-refresh` | — | Startup, app settings, API preview |
| Impersonate | `POST /api/collections/{collection}/impersonate/{id}` | `{duration}` seconds (0 default) | Record modal |
| Record CRUD | `GET /api/collections/{collection}/records`, `GET/PATCH/DELETE .../records/{id}`, `POST .../records` | list query `page,perPage,filter,sort,expand,fields,skipTotal`; body JSON/multipart incl. file fields, `@@` stripped | Collections page/list/modal/pickers/preview |
| Record auth actions | `POST .../request-verification`, `.../request-password-reset`, `.../confirm-password-reset`, `.../confirm-verification`, `.../request-email-change`, `.../confirm-email-change`, `.../auth-with-password`, `.../auth-with-oauth2`, `.../request-otp`, `.../auth-with-otp` | see §11 docs | Record modal actions, auth pages |
| External auths | `GET/DELETE /api/collections/_externalAuths/records[/{id}]` | filter `collectionRef="..." && recordRef="..."` or `collectionRef="..." && provider="..."` | Auth providers tab, OIDC conflict check |
| File token | `POST /api/files/token` | — (requires auth) -> token string | Protected file previews/downloads, backup download |
| File download URL | `GET /api/files/{collection}/{recordId}/{filename}` | `?thumb=WxH...&token=<fileToken>`; also `?download=1` SDK option not used by UI | Thumbs, link open, file preview, TinyMCE media insert |
| Health | `GET /api/health` | — response data `{realIP, possibleProxyHeader, canBackup}` | Trusted proxy, superuser IPs, backups polling |
| Settings | `GET /api/settings`, `PATCH /api/settings` | partial redacted JSON of settings sections | Store load, all settings pages, logs settings |
| Test S3 | `POST /api/settings/test/s3` | `{filesystem:"storage"|"backups"}` | s3ConfigFields live test |
| Test email | `POST /api/settings/test/email` | `{email, template, collection?}` | Mail test modal; templates values `verification`,`password-reset`,`email-change`,`otp`,`login-alert` |
| Apple secret | `POST /api/settings/apple/generate-client-secret` | `{clientId,teamId,keyId,privateKey,duration}` -> `{secret}` | Apple OAuth2 options modal |
| Collections | `GET /api/collections`, `POST /api/collections`, `GET/PATCH/DELETE /api/collections/{idOrName}`, `DELETE /api/collections/{idOrName}/truncate` | collection model JSON; find by id or name | Collections sidebar/editor, sync pages, rate limit tags |
| Collection meta | `GET /api/collections/meta/scaffolds` -> `{base,auth,view}`; `GET /api/collections/meta/oauth2-providers` -> `[{name,displayName,logo(base64)}]`; `POST /api/collections/meta/dry-run-view` body `{query}` -> `{sample}` (Go `DryRunView` result) | requestKey per caller | Store load, collection create/type switch, OAuth2 picker, view query dry-run |
| Import collections | `PUT /api/collections/import` | `{collections:[...], deleteMissing:boolean}` | Import page review modal |
| Logs | `GET /api/logs` (`page,perPage,sort=-@rowid,filter,skipTotal`), `GET /api/logs/{id}`, `GET /api/logs/stats` (`filter`), `DELETE /api/logs` | see §9 | Logs page, preview, settings modal |
| Backups | `GET /api/backups`, `POST /api/backups` `{name}`, `POST /api/backups/upload` multipart `file`, `GET /api/backups/{key}?token=<fileToken>`, `DELETE /api/backups/{key}`, `POST /api/backups/{key}/restore` | see §10.4 | Backups page, installer backup restore |
| Crons | `GET /api/crons`, `POST /api/crons/{id}` | — | Crons page |
| SQL | `POST /api/sql` | `{query}` length <= 5000 (Go validation) -> `{execTime,affectedRows,columns,rows}` | SQL console |
| Installer | `POST /api/collections/_superusers/records` with `Authorization: <installer token>` (no authStore yet), then `auth-with-password` | `{email,password,passwordConfirm}` | Installer page |
| Realtime | `GET/POST /api/realtime` | SSE connect / set `{clientId,subscriptions}` | API preview docs only; UI itself does not subscribe |

Go route confirmation sources: `tmp/pocketbase/apis/settings.go:14-21`; `apis/collection.go:19-31`; `apis/collection_import.go:53-57`; `apis/backup.go:19-24,66-86`; `apis/logs.go:14-22`; `apis/cron.go:16-18`; `apis/sql.go:23-24`; `apis/record_auth.go:12-69`; `apis/record_auth_impersonate.go:12-52`; `apis/file.go:44-45`; `apis/health.go:14`; `apis/batch.go:28`; `apis/realtime.go:38-39`.

Auth-store behavior: `LocalAuthStore` key `__pb_superusers__` + current pathname minus trailing slash; authStore change with record id triggers `loadCollections()`, `loadSettings()`, `loadOAuth2Providers()`; logout clears local file token `pbLastFileToken` and closes all modals forcing then routes `#/login` unless already on login (`pb.js:10-14,41-56,124-129`).

File token helper (`app.getFileToken(collectionIdOrName="")`):
- If collection known and no field `type=="file" && protected`, returns undefined without fetching.
- Else uses `localStorage.pbLastFileToken`; if missing or `isTokenExpired(token, 60)` fetches `POST /api/files/token` via `pb.files.getToken()` (coalesces concurrent callers with promise array); caches token in `pbLastFileToken` (`pb.js:117-182`).

Record custom events (`pb.js:58-115`): wraps `app.pb.collection(idOrName)` service; intercepts `.create`, `.update`, `.delete`:
- create success (setTimeout 0): dispatch document `record:create` detail=record, then `record:save` detail=record.
- update success: `record:update`, then `record:save`.
- delete success: minimal detail `{id: arguments[0], collectionId: service.collectionIdOrName, collectionName: service.collectionIdOrName}` dispatch `record:delete`.
- Used by recordsList, pageCollections, recordsPickerModal, recordFilePickerModal.

---

## 13. Local storage, BroadcastChannel, DOM events, realtime usage

### 13.1 LocalStorage keys

| Key | Value | Written / read | Source |
|---|---|---|---|
| `__pb_superusers__<pathname>` | PocketBase SDK authStore JSON (managed by SDK `LocalAuthStore`) | pb.js | `pb.js:10-14` |
| `pbSettings` | JSON full app settings | store (initial read, write on change, BroadcastChannel sync) | `store.js:3,136,467-478` |
| `pbColorScheme` | `"light"`/`"dark"`/removed for auto | store | `store.js:4,30,302-310` |
| `pbLastFileToken` | superuser file JWT | pb.js | `pb.js:120-129,150-173` |
| `pbPinnedCollections` | JSON array of pinned collection ids (stringified twice in saveLocalHistory call: `JSON.stringify(data.pinned)` passed; `getLocalHistory` parses to array; verify normalization when rebuild) | collectionsSidebar | `collectionsSidebar.js:1,7-8,46-48` |
| `pbLastActiveCollection` | collection id (plain string) | pageCollections | `pageCollections.js:7,13,81-83` |
| `pbColumns_<collectionId>` | JSON map `{fieldId:boolean}` column visibility | recordsList, recordUpsertModal reads | `recordsList.js:11,352-354,395-400`; `recordUpsertModal.js:60` |
| `draft_<collectionId>_<recordId-or-empty>` | JSON serialized record draft | recordUpsertModal | `recordUpsertModal.js:144-179` |
| `pbRecordsSearchHistory_<collectionId>` | JSON array search terms max 15 | recordsSearchbar/searchHistoryButton | `recordsSearchbar.js:50`; `searchHistoryButton.js:19-155` |
| `pbLogsSearchHistory` | JSON array search terms | logs searchbar | `pageLogs.js:127` |
| `pbLogSuperuserRequests` | `"0"`/`"1"` | pageLogs | `pageLogs.js:10,18-19,71-77` |
| `pbPageSidebarWidth` | CSS px string, resizable sidebar width (both collections and settings sidebars use default key) | pageSidebar | `pageSidebar.js:43,145-163` |
| `pbLastRecordFilePickerCollection` | collection id | recordFilePickerModal | `recordFilePickerModal.js:12,93-95` |
| `pbLastTestEmail` | last test email address | mailTestModal | `mailTestModal.js:14,26,64` |
| `pbSQLConsoleHistory` | JSON array max 10 queries | pageSQLConsole | `pageSQLConsole.js:3,21,193-200` |
| `pbLastSDK` | last selected tab index of SDK example tabs | codeBlockTabs (used by all api preview + impersonate modal `sdk-examples`) | `codeBlockTabs.js:19,44-61`; `docsList.js:63`; `docsCreate.js:88`; `recordImpersonateModal.js:122` |
| `pbTinymceLastDirection` | `"ltr"`/`"rtl"` | tinymce direction menu | `tinymce.js:325-363` |

Other `codeBlockTabs` without explicit historyKey do not persist.

### 13.2 BroadcastChannel

`new BroadcastChannel("tabsSync")` (`store.js:1,434-478`):
- On collections store change (new/old non-"[]" hashes differ) posts `{collections: JSON.parse(newHash)}`; on settings change posts `{settings}` (and writes localStorage regardless).
- On message: updates `store.collections` or `store.settings` if JSON differs; `{colorScheme}` from user colorScheme watcher sets `store.userColorScheme`.
- AuthStore itself syncs via SDK LocalAuthStore storage events (SDK behavior; UNVERIFIED exact API, standard PocketBase SDK feature).

### 13.3 DOM/custom events

| Event | Type | Dispatched by | Consumed by |
|---|---|---|---|
| `record:create`, `record:update`, `record:save`, `record:delete` | document CustomEvent detail record/minimal | pb.js service wrapper | collections page total count; records list; pickers; file picker |
| `mount:<pbEvent>` / `unmount:<pbEvent>` | document CustomEvent detail Element | main.js `t` Proxy for elements with `pbEvent` config (e.g. appHeader, pageSidebar, pageCollections, recordsList, modals, forms, chart, page disclosures) | extensions / potential plugins; no built-in listeners except none found (`main.js:82-109`) |
| `pb:lazyExpandSummaryRels` | document CustomEvent detail expanded record | relation/view.js lazy expansion loader | relation view components; records list relations |
| `invalid` (capture) | native bubbling? capture listener | browser invalid event | autoAccordionOpenOnError opens enclosing `<details>` and calls reportValidity (`base/autoAccordionOpenOnError.js:1-14`) |
| `hashchange` | window | browser/router | title/errors reset, active nav scroll |
| `popstate` | window | browser/back-forward | modal force close listener per open modal |
| `tinymceLoadSuccess` / `tinymceLoadError` | document CustomEvent | lazy TinyMCE loader | concurrent editor init promises (`tinymce.js:494-544`) |

### 13.4 Realtime usage

The admin UI does not subscribe to PocketBase realtime SSE. Data freshness is handled by: explicit refresh buttons; refetch on route/page mount; local merge from custom record events after UI-initiated SDK writes; cross-tab BroadcastChannel for collections/settings/color scheme; polling health every 3.5s on backups page; status check `canBackup`; S3 connection live test; view query dry-run live. Realtime is only presented in API preview docs (§11 item 6) with no live connection.

---

## 14. Prioritized rebuild checklist (Vite + React + Bootstrap 5)

### MUST (core; product unusable without these)
1. **Bootstrap/auth shell**: hash router routes/guards exact paths, `#/login`, `#/pbinstall/{token}`, `#/request-password-reset`, `#/auth/confirm-*/{token}`, superuserOnly redirect, guestOnly redirect, fallback `#/collections`; authStore key/prefix, auto `auth-refresh`, `x-request-source: pbui`, 401 clears session, logout, Manage superusers link, document title (`router.js`, `pb.js`, `store.js`, auth pages).
2. **Global store + error handling**: settings/collections/scaffolds/oauth2 providers load; `checkApiError` toast + inline error mapping; error rendering for dotted names `fields.N.name`, `rateLimits.rules.N.label`; toast/confirm/modal primitives with loaders, disabled/loading states, unsaved-change guards, Escape/backdrop dismissal behavior; copy button; tooltips; select component; searchbar + history; code editor/autocomplete + rule field lock/unlock semantics; collapsing accordions and auto-open on validation error.
3. **Collections page + records list**: sidebar search/pin/system group/new collection; query params `collection/filter/sort/record` sync + last active collection; records searchbar normalized filter; total count; header actions API preview/New record/settings/refresh; table columns per field view (short), sort toggle `-field` then `field`, fallback `-@rowid`, `perPage=40`, Load more, relation presentable expand+sort, column visibility prefs, infinite load-more, row selection shift-range, bulk JSON download + batch delete 100, empty states, local record:save/delete updates.
4. **Collection editor**: create/edit/duplicate/delete/truncate/name slugify/type scaffold switching; Fields tab with add field (exclude password), drag reorder, per-type settings (all §8.1 options), hidden/presentable/required, duplicate/remove/restore, protected system field guards, index list + index modal parser/builder; API rules tab all rules + auth authRule/manageRule + rule autocomplete (fields, modifiers, relations, back-relations, @request, @collection) + show available fields; view Query tab with caveats, SQL editor, debounce dry-run, sample output/error; Auth Options tab all accordions (password identity fields from unique indexes, OAuth2 enable/providers/mapping + picker/settings + provider-specific fields + Apple secret generator, OTP, MFA, mail templates, tokens duration/invalidate secret); collection changes confirmation warnings.
   - Can sequence: base fields/base rules first, then auth OAuth2/mfa/otp/mail templates, then view.
5. **Record editor modal**: loading by id, draft save/restore/discard, create/update payload export, per-field input widgets all types with exactly recorded value normalization (date timezone RFC3339, json, file File objects + `@@filesToDelete`, select single/multiple, relation picker + selected list, geo point map optional Leaflet, editor TinyMCE, password/auth email/verified/emailVisibility), primary key/autodate tooltip, save/reset/duplicate/delete, auth actions send verification/reset email/impersonate/reset tokens, auth providers tab list/unlink, hideControls lock/unlock, Ctrl/Cmd+S save continue.
6. **Relation picker modal** (preselected batch load, 50/page, infinite scroll, search, multi-select limit, ordering, record summary, add/edit/delete integration) and **file picker modal** for editor media insertion (collections with non-protected files, filters, image thumbs, thumb selection).
7. **Record preview modal** (view fields full renderers, copy/download JSON, delete not present) and **record summary hover/link popup**.
8. **Logs page**: chart stats with total count/zoom select-drag/doubleclick reset/pan/tooltip + filters persisted in URL/localStorage (`superuserRequests`), searchbar autocomplete, list 50/page/load older/filter/zoom range, level labels, preview keys, bulk download JSON, preview modal, logs settings modal save/delete all + retention/minLevel/maxDataSize/IP/authId.
9. **Application settings**: appName/appURL/accent color validation, hideControls, batch, trusted proxy health detection, rate limit rules table + predefined tags + sort + validation + info modal, superuser IPs + lockout confirm + auth refresh, save/cancel redaction.
10. **Mail settings** + test email modal (template radio, auth collection select, email memory, 15s timeout), **Storage settings** S3 config + live test, **Backups** list/poll canBackup/create/restore/delete/download/upload + options form + S3 backups, **Crons** list/run, **Import collections** paste/file validation/diff replace IDs/review modal/import confirm, **Export collections** select/download, **SQL console** execute/confirm hazards/sort/CSV/load remaining/history/caveats.
11. **API preview modal** all tabs/availability and doc content/examples/response statuses/dummy payloads/filter syntax/expand/fields info, SDK tab memory.
12. **Local storage + BroadcastChannel** exact keys and tab sync; **health/file token helpers**; **responsive sidebars/resizable width**; color scheme + accent CSS variable + favicon.

### SHOULD (important completeness/parity)
1. TinyMCE full config: custom toolbar direction/media picker menus, paste cleanup whitelist, lazy script load/preload, dark-mode body sync, URL conversion toggle, read-only preview variant, media insert HTML/audio/video escaping.
2. Leaflet geo map: OSM tiles, search debounce/Nominatim dropdown, marker drag + right-click select, coord clamp/rounding, map toggle button.
3. All collection overview modal tabs: ERD pan/zoom/hover relations/add fields style + rules overview grid (superusers-only/public/rule code) + system switch.
4. Auth login MFA/OTP multi-step flow including 429 retry preservation, prefilled email, “(current/total)” steps; password reset/verification/email-change flows using separate PocketBase clients and token payload checks; installer backup restore flow.
5. Extra polish: copy-to-clipboard toasts, tooltips everywhere, toast pause-on-hover/dedupe keys, auto-expand details on validation errors, keyboard dropdown navigation, code editor shortcuts/tab handling, code block select-all, ERD keyboard reset.
6. Auth providers tab + external auths unlink + OIDC host conflict detection via `_externalAuths`.
7. Column visibility prefs applied to record editor hidden-field blur; draft localStorage quota error handling.
8. Settings sidebar resize/responsive; collection sidebar compact mode threshold; pin persistence; shift-click bulk ranges everywhere; search history auxclick new tab.

### NICE (extras/edge parity)
1. Extension bootstrap `/_/extensions.js`, `pbEvent` mount/unmount proxy, global extensibility (`app.routes`, field/collection registries, `app.oauth2` custom providers).
2. S3 live test timeout/cancel/semaphore behavior, upload optimistic reload timings (installer 3s, restore 2s, create auto-close 1.5s), backup list polling 3.5s.
3. All decorative icons/classes/labels matching vanilla UI (RemixIcon), small style details (tooltips, code highlight thresholds, syntax highlighting, dark/light CSS tokens), `hideControls` hiding settings Sync group and collection controls.
4. Ergonomic extras: toast stickiness on hover, local drafts records `@@` internal keys, file token expiry 60s margin, `GET /api/health` accessible realIP suggestion chip, SQL history loose dedupe, query caveats text.
5. Preserve quirk/compatibility behaviors where harmless: docs 400 message copy, create/update example 400 message mismatch, crons error handler typo, `a`+`a` compact threshold, hidden expression bugs, async recorder for relation lazy expansion; or consciously fix and document divergences.

---

## 15. Source citation index (major files)

- Router: `tmp/pocketbase/ui/src/router.js:1-164`
- Store/theme/errors/tabs sync: `tmp/pocketbase/ui/src/store.js:1-478`
- SDK/auth/file token/events/errors: `tmp/pocketbase/ui/src/pb.js:1-233`
- Globals bootstrap/extensions: `tmp/pocketbase/ui/src/main.js:1-147`; `tmp/pocketbase/ui/index.html:1-21`
- Utilities (dates, slugs, errors, autocomplete identifiers, index parser, fields dummy, search normalize, file size, download, local history): `tmp/pocketbase/ui/src/utils.js:1-1851`
- Base: `tmp/pocketbase/ui/src/base/{appHeader,modal,confirm,toast,searchbar,searchHistoryButton,select,codeEditor,codeBlock,codeBlockTabs,ruleField,fieldSettings,sortable,pageSidebar,dragline,slide,formattedDate,tooltip,copyButton,credits,filePreviewModal,leaflet,erd,s3ConfigFields,s3Test,uploadedFileThumb,tinymce}.js`
- Auth pages: `tmp/pocketbase/ui/src/auth/page{Installer,SuperuserLogin,RequestSuperuserPasswordReset,ConfirmPasswordReset,ConfirmVerification,ConfirmEmailChange}.js`
- Collections: `tmp/pocketbase/ui/src/collections/{pageCollections,collectionsSidebar,collectionUpsertModal,collectionFieldsTab,collectionRulesTab,collectionViewQueryTab,collectionAuthOptionsTab,passwordAuthAccordion,oauth2Accordion,otpAccordion,mfaAccordion,emailTemplateAccordion,tokenOptionsAccordion,providerPickerModal,providerSettingsModal,indexUpsertModal,collectionsOverviewModal,collectionChangesConfirmationModal,addCollectionFieldButton,autocomplete.utils}.js` and `oauth2/*.js`
- Records: `tmp/pocketbase/ui/src/records/{recordsList,recordsSearchbar,recordUpsertModal,recordPreviewModal,recordImpersonateModal,recordSummary,recordsPickerModal,recordFilePickerModal,recordFileThumb}.js`
- Fields: `tmp/pocketbase/ui/src/fields/*/{init,settings,input,view,onrecordsave,onrecordduplicate}.js`
- Logs: `tmp/pocketbase/ui/src/logs/{pageLogs,logsChart,logsList,logPreviewModal,logsSettingsModal,logLevel,defaultLogLevels}.js`
- Settings: `tmp/pocketbase/ui/src/settings/application/*.js`, `settings/mail/*.js`, `settings/storage/*.js`, `settings/backups/*.js`, `settings/crons/*.js`, `settings/sync/*.js`, `settings/sql/*.js`, `settings/settingsSidebar.js`
- API preview: `tmp/pocketbase/ui/src/apiPreview/*.js`
- Go route confirmation: `tmp/pocketbase/apis/{collection,collection_import,record_crud,record_auth,record_auth_impersonate,settings,backup,logs,cron,sql,file,health,batch,realtime}.go`
