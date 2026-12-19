# Coronet admin UI — implementation spec

Functional reference: `docs/pocketbase-ref/07-admin-ui.md` (screen-by-screen spec of the
PocketBase dashboard). This file fixes **our** technical choices; follow it over the
reference when they differ.

## Stack

* Vite 8 + React 19 (plain JSX, no TypeScript), `react-router-dom` v7 **HashRouter**
  (URLs like `/_/#/collections?collection=posts`).
* **Bootstrap 5.3** for all styling (CSS + JS bundle) and **bootstrap-icons** for icons
  (`<i className="bi bi-database" />`). No other UI/CSS frameworks, no Tailwind, no
  styled-components. A small `src/styles.css` for app-specific tweaks only.
* Bootstrap JS: `import 'bootstrap/dist/js/bootstrap.bundle.min.js'` once in `main.jsx`
  (dropdowns/tooltips/collapse through `data-bs-*`). Modals/offcanvas are React-controlled
  via our `<Modal>`/`<Offcanvas>` wrappers (see below) using Bootstrap's classes + JS API
  (`bootstrap.Modal.getOrCreateInstance`), always unmount-safe.
* Dark mode: Bootstrap `data-bs-theme` on `<html>`: "light" | "dark" | auto (follows OS);
  persisted in `localStorage.nbColorScheme`.
* API access only through the official **`pocketbase` JS SDK** (our server is
  PocketBase-API compatible): `src/pb.js` exports a singleton
  `new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')`
  (the UI is served at `/_/`, so `../` is the server root). Superuser auth via
  `pb.collection('_superusers')`. Auth persisted by the SDK's default LocalAuthStore.
* Dev: `VITE_BACKEND_URL=http://127.0.0.1:8091 npm run dev` against any PocketBase/Coronet.
* `npm run build` must succeed with no errors; output `src/coronet/ui_dist/` (embedded into the binary).

## Source layout (ui/src)

```
main.jsx                 bootstrap css/js, bootstrap-icons css, styles.css, <App/>
App.jsx                  providers + router
pb.js                    SDK singleton + helpers: getApiErrorData(err), isAbort(err)
store/AppContext.jsx     superuser, settings, collections, scaffolds, oauth2Providers,
                         activeCollection, loadSettings(), loadCollections(activeIdOrName),
                         reloadCollections(), addOrUpdateCollection(c), removeCollection(id),
                         colorScheme + setColorScheme
components/
  Toasts.jsx             <ToastProvider>, useToast() -> {success(msg), error(msg), info(msg)}
  Confirm.jsx            <ConfirmProvider>, useConfirm() -> async confirm(message, {yesText, danger}) => bool
  Modal.jsx              <Modal show onHide title size="lg|xl" footer> children
  Offcanvas.jsx          <Offcanvas show onHide title placement="end" width> (record/collection panels)
  Field.jsx              <Field label name errors help> wraps an input; shows errors[name] (dot path)
                         as .invalid-feedback + adds .is-invalid; also exports useErrors()
  Loader.jsx, EmptyState.jsx, CopyButton.jsx, CodeBlock.jsx (pre/code + copy),
  FormattedDate.jsx (local + UTC tooltip), Searchbar.jsx (filter input, submit on enter,
  clear button), SortHeader.jsx (th with sort toggle "field" / "-field"),
  Dropdown.jsx, Tabs.jsx, Toggle.jsx (form-switch), TagsInput.jsx (comma/enter separated list),
  RuleInput.jsx (textarea for API rules: null = locked "superusers only" state with
  unlock button; "" = public; autocomplete of fields/@request/@collection is a NICE-to-have)
layout/
  AppLayout.jsx          top navbar: logo "Coronet", links Collections/Logs/Settings (active state),
                         right: color scheme toggle + superuser avatar dropdown (email, Logout).
                         Requires superuser, else redirect #/login.
  GuestLayout.jsx        centered narrow card with logo; redirects to #/ if already logged in.
pages/
  auth/Login.jsx, auth/Installer.jsx (#/pbinstall/:token), auth/RequestPasswordReset.jsx,
  auth/ConfirmPasswordReset.jsx (#/confirm-password-reset/:token)
  collections/...        PageRecords (#/collections), sidebar, collection editor, record editor
  logs/...               #/logs
  settings/...           #/settings/* with SettingsLayout (left nav)
fields/                  per field type: <XInput> (record editor widget), <XCell> (table cell),
                         <XOptions> (collection editor option panel), registry in fields/index.js
apiPreview/              API docs modal (NICE)
```

## Conventions

* Functional components + hooks only. Keep components < ~300 lines; split otherwise.
* Every SDK call: `try { ... } catch (err) { if (!isAbort(err)) { toast.error(msg); setErrors(getApiErrorData(err)) } }`.
  A 401 from any call clears `pb.authStore` and goes to `#/login`.
* Pass `requestKey: null` (or unique keys) to SDK calls to avoid unwanted auto-cancellation.
* Dates from the API are UTC strings `"2024-01-02 15:04:05.000Z"`.
* Field errors come back as `{"status":400,"message":"...","data":{"fields":{"0":{"name":{"code":"...","message":"..."}}}}}`
  i.e. nested objects keyed by path; `<Field name="fields.0.name">` resolves them.
* Accessibility basics: labels bound to inputs (`htmlFor`/`id`), buttons have text or `aria-label`.
* No placeholder "TODO" UIs in MUST features.

## Work split

1. **ui-shell**: everything above except collections/logs/settings page contents (those
   are placeholders with the right routes).
2. **ui-records**: records list page (sidebar, table, search, sort, pagination, bulk
   delete, column picker) + record editor offcanvas + all field input widgets + relation picker.
3. **ui-collections**: collection editor (base/auth/view), fields list editor with per-type
   options, API rules tab, indexes, auth options tabs, truncate/duplicate/delete.
4. **ui-settings**: all settings pages + export/import collections + backups + crons.
5. **ui-logs**: logs list, filters, chart (simple SVG or canvas bars, no chart lib), log detail.
