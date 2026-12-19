# Admin dashboard overview

Source: `ui/src/main.jsx`, `ui/src/App.jsx`, `ui/src/pb.js`, `ui/src/store/AppContext.jsx`, `ui/src/hideControls.css`, `ui/src/layout/AppLayout.jsx`, `ui/src/layout/GuestLayout.jsx`, `ui/src/components/`, `ui/src/pages/auth/Login.jsx`, `ui/src/pages/auth/Installer.jsx`, `ui/src/pages/auth/RequestPasswordReset.jsx`, `ui/src/pages/auth/ConfirmPasswordReset.jsx`, `ui/src/pages/auth/ConfirmVerification.jsx`, `ui/src/pages/auth/ConfirmEmailChange.jsx`, `ui/src/pages/Placeholder.jsx`

The Coronet administration dashboard is a React single-page application served by the Coronet binary at `/_/`. It talks to the server exclusively through the official `pocketbase` JavaScript SDK. This page describes its shell, routing, authentication, shared UI primitives and client-side conventions. The individual screens are covered in [Collections](collections.md), [Records](records.md), [Settings](settings.md) and [Logs](logs.md).

## Bootstrap and navigation

`main.jsx` imports Bootstrap 5.3 CSS and JS, `bootstrap-icons` CSS, `styles.css` and `hideControls.css`, then renders `<App/>` in React `StrictMode`.

`App.jsx` wraps the application in `ToastProvider`, `ConfirmProvider`, `AppProvider` and a `react-router-dom` `HashRouter`. All application URLs are hash routes below `/_/`, for example `/_/#/collections?collection=posts`.

Routes registered in `App.jsx`:

| Route | Layout | Page |
|---|---|---|
| `/` | none | Redirects to `/collections` when a superuser is logged in, otherwise to `/login` |
| `/login` | `GuestLayout` | Superuser login (password, OTP, MFA) |
| `/pbinstall/:token` | `GuestLayout` | First-superuser installer and backup initialization |
| `/request-password-reset` | `GuestLayout` | Request a superuser password reset email |
| `/confirm-password-reset/:token` | `GuestLayout redirectIfAuth={false}` | Set a new password |
| `/auth/confirm-password-reset/:token` | `GuestLayout redirectIfAuth={false}` | Same component as above (alias for default email template links) |
| `/confirm-verification/:token` | `GuestLayout redirectIfAuth={false}` | Confirm an auth record email address |
| `/auth/confirm-verification/:token` | `GuestLayout redirectIfAuth={false}` | Same component as above (default verification email link) |
| `/confirm-email-change/:token` | `GuestLayout redirectIfAuth={false}` | Confirm a new auth record email address |
| `/auth/confirm-email-change/:token` | `GuestLayout redirectIfAuth={false}` | Same component as above (default email-change email link) |
| `/collections` | `AppLayout` | Collections and records screen |
| `/logs` | `AppLayout` | Logs screen |
| `/settings` | `AppLayout` → `SettingsLayout` | Application settings |
| `/settings/mail` | `AppLayout` → `SettingsLayout` | Mail settings |
| `/settings/storage` | `AppLayout` → `SettingsLayout` | File storage settings |
| `/settings/backups` | `AppLayout` → `SettingsLayout` | Backups |
| `/settings/crons` | `AppLayout` → `SettingsLayout` | Crons |
| `/settings/export-collections` | `AppLayout` → `SettingsLayout` | Export collections |
| `/settings/import-collections` | `AppLayout` → `SettingsLayout` | Import collections |
| `/settings/sql` | `AppLayout` → `SettingsLayout` | SQL console |
| `*` | none | Redirects to `/` |

The default verification and email-change templates link to `/_/#/auth/confirm-verification/{TOKEN}` and `/_/#/auth/confirm-email-change/{TOKEN}`; those routes (and the short `/confirm-verification/:token` / `/confirm-email-change/:token` aliases) are handled by the dedicated public pages below. They use `redirectIfAuth={false}` and their own standalone SDK client, so they work whether or not a superuser is logged in.

`AppLayout` requires a superuser (the context checks `pb.authStore.isValid` and that the auth record's `collectionName`, if present, is `_superusers`); otherwise it renders a redirect to `/login`. Both layouts add the `app` class and toggle `hide-controls` from `settings.meta.hideControls`; `hideControls.css` hides the collection settings button (`.btn-collection-settings`), the "New collection" controls (`.sidebar-content.new-collection` / `.new-collection`) and the Settings **Sync** sidebar group (`.settings-sidebar [data-group="Sync"]`). See [Collections](collections.md), [Records](records.md) and [Settings](settings.md).

`AppLayout`'s top navbar contains:

- The Coronet brand link to `/collections`.
- Links Collections (`/collections`), Logs (`/logs`) and Settings (`/settings`), with active styling. Collections and Logs use exact path matching; Settings stays active on its child routes.
- A color-scheme dropdown (Light, Dark, Auto) with the current resolved icon (`bi-sun` or `bi-moon-stars`).
- An account dropdown showing a two-letter uppercase avatar (first two characters of email/name, fallback `SU`) and the superuser email or `Superuser`; items: "Manage superusers" (`#/collections?collection=_superusers`), "Logout" (`pb.authStore.clear()` then navigate to `/login`).

`GuestLayout` centers a narrow card with the Coronet logo and "Administration dashboard" subtitle. With the default `redirectIfAuth`, an authenticated superuser is redirected to `/`; the confirm-password-reset routes disable that redirect so a logged-in superuser can still use a reset link.

## API client and global state

`pb.js` exports a singleton `PocketBase` client:

```js
new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')
```

The default `../` is relative to `/_/`, so it resolves to the Coronet server root in production. The SDK's default `LocalAuthStore` persists the session in `localStorage` under `pocketbase_auth`. Superuser login/logout is done through `pb.collection('_superusers')`.

Helpers in `pb.js`:

| Helper | Behavior |
|---|---|
| `isAbort(err)` | True when `err.isAbort` is set or `err.name === 'AbortError'`. |
| `isUnauthorized(err)` | True when `err.status === 401`. |
| `getApiErrorData(err)` | Returns `err.response.data` when it is an object, otherwise `{}`. |
| `getByPath(obj, path)` | Resolves dot-separated keys in nested error objects. |
| `resolveError(errors, path)` | Converts a nested error entry to a display string: strings as-is, objects with `message`, otherwise `key: message` lines joined by newlines. |
| `formatApiError(err, fallback)` | `err.response.message || err.message || fallback`. |
| `handleApiError(err, toast, setErrors, fallback)` | Ignores aborts (returns `true`); on 401 cancels all requests, clears `pb.authStore` and sets `location.hash = '#/login'` (returns `false`); otherwise toasts the formatted error and calls `setErrors(err.response.data)` (returns `false`). |

`AppContext.jsx` holds:

| State / function | Behavior |
|---|---|
| `superuser` | Auth record from `pb.authStore` when the store is valid and either has no `collectionName` or has `collectionName === '_superusers'`. Updated on `authStore.onChange`. |
| `settings`, `collections`, `scaffolds`, `oauth2Providers` | Loaded when `superuser` becomes truthy, cleared on logout. Settings via `pb.settings.getAll({ requestKey: 'appStore.loadSettings' })`; collections via parallel `pb.collections.getScaffolds({ requestKey: 'appStore.loadScaffolds' })` and `pb.collections.getFullList({ requestKey: 'appStore.loadCollections' })`; OAuth2 providers via `pb.collections.getAllOAuth2Providers({ requestKey: 'appStore.oauth2Providers' })`. Settings pages call `loadSettings()` after saving, so `settings.meta.hideControls` (and the app `hide-controls` class) update immediately. |
| `sortCollections` | Sorts by type (`auth` 0, `base` 1, `view` 2), then non-system before system (`system` flag or name starting with `_`), then `name.localeCompare`. |
| `loadCollections(activeIdOrName)` | Fetches scaffolds and collections, stores them; sets active collection to the given key or keeps the current one if it still exists, else picks the first collection's id/name. |
| `reloadCollections()` | Fetches only `getFullList({ requestKey: 'appStore.reloadCollections' })`. |
| `addOrUpdateCollection`, `removeCollection`, `setActiveCollection` | In-memory collection list updates and active key selection. `activeCollection` resolves by id or name and falls back to the first collection. |
| `loadSettings()` | Reloads settings and updates the context. |
| `colorScheme`, `resolvedColorScheme`, `setColorScheme` | `light`, `dark` or `auto` (default `auto`), persisted in `localStorage.nbColorScheme`. `auto` follows `matchMedia('(prefers-color-scheme: dark)')` and reacts to system changes. Sets `<html data-bs-theme="...">`. |

## Shared UI primitives

- **Toasts** (`components/Toasts.jsx`): `useToast()` returns `{success, error, info, remove}`. Success and info last 3000 ms, error 3500 ms. New toasts are prepended, at most 12 are kept, each has a close button, and removal fades for 150 ms. Container is fixed bottom-right.
- **Confirm** (`components/Confirm.jsx`): `useConfirm()` returns an async `confirm(message, options)` resolving to a boolean. Options: `yesText` (default `Yes`), `noText` (default `No`), `danger` (red Yes button instead of primary), `title`. It renders a small Bootstrap modal with `backdrop="static"` and `keyboard={false}` (neither Escape nor backdrop closes it) and No/Yes buttons. A new confirm while one is open resolves the previous with `false`.
- **Modal** (`components/Modal.jsx`): React wrapper around `bootstrap.Modal` (`getOrCreateInstance` with `backdrop`, `keyboard`, `focus: true`). Props: `show`, `onHide`, `title`, `size`, `footer`, `children`, `backdrop`, `keyboard`, `closeButton`, `className`, `bodyClassName`, `scrollable`. Header is rendered only when there is a title or the close button. Focus is restored by Bootstrap; the component disposes the instance on unmount.
- **Offcanvas** (`components/Offcanvas.jsx`): wrapper around `bootstrap.Offcanvas` with backdrop and body scroll enabled. Props: `show`, `onHide`, `title`, `placement` (default `end`), `width` (number = px, or CSS string), `children`, `footer`, `className`, `bodyClassName`. Header always has a close button; footer is optional.
- **Field** (`components/Field.jsx`): renders a label, children, an `.invalid-feedback` error line and optional help text. Error source is the `errors` prop or the nearest `useErrors()` context; `name` is resolved as a dot path with `resolveError`. String `input`/`select`/`textarea` children receive class `is-invalid` and an auto-generated `id` when an error exists. `labelExtra` renders on the right of the label row.
- **Dropdown** (`components/Dropdown.jsx`): Bootstrap dropdown using `data-bs-toggle="dropdown"`. Items support `label`, `icon`, `hint`, `href`/`target`, `onClick`, `active`, `disabled`, `danger`, `divider`, `header`. `align` defaults to `start`; `variant` defaults to `outline-secondary`; `size` defaults to `sm`.
- **RuleInput** (`components/RuleInput.jsx`): textarea for API rules. `value === null` renders a locked box labeled "Superusers only" and an "Unlock and set custom rule" button; unlocking restores the last string value (or `""`). When unlocked and `nullable` (default true), a "Set superusers only" button sets the value back to `null`. The label shows `(Superusers only)` while locked. Default placeholder: `Leave empty to grant everyone access...`.
- **Searchbar** (`components/Searchbar.jsx`): form with search icon, text input, clear button when non-empty, and submit button (spinner when `loading`). Submit on Enter or button click calls `onSearch(local.trim())`; Clear calls `onSearch('')`.
- **TagsInput** (`components/TagsInput.jsx`): comma/Enter-separated list editor. Typing a comma commits the part before it; Enter commits the draft; Backspace on an empty draft removes the last tag; blur commits the draft; duplicates are ignored; each tag has a remove button.
- **SortHeader** (`components/SortHeader.jsx`): clickable/Enter/Space-sortable `<th>`. For field `f`, clicking while sorted `-f` switches to `f` (ascending); otherwise it selects `-f` (descending). Shows up/down sort caret and `aria-sort`.
- **Tabs** (`components/Tabs.jsx`): Bootstrap tabs; tabs support `key`, `label`, `icon`, `badge`, `error` (string tooltip or indicator), `disabled`.
- **Toggle** (`components/Toggle.jsx`): Bootstrap form-switch checkbox with label.
- **CopyButton** (`components/CopyButton.jsx`): copies text/value/function result to the clipboard; icon changes to a check for 500 ms; stops propagation and prevents default by default (`stopPropagation` prop). Falls back to a hidden textarea + `execCommand('copy')`.
- **CodeBlock** (`components/CodeBlock.jsx`): `<pre><code>` with a copy button, optional title and `maxHeight`; object code is pretty-printed JSON.
- **FormattedDate** (`components/FormattedDate.jsx`): parses API UTC strings and displays local time (`YYYY-MM-DD HH:mm:ss`, or `YYYY-MM-DD HH:mm` when `short`), with the raw UTC value in the `title` tooltip. Empty/missing values show `-` or the raw string.
- **Loader**, **EmptyState**: Bootstrap spinner and centered empty-state block with optional action children.

## Authentication pages

### Superuser login (`#/login`)

On mount the page calls `pb.collection('_superusers').listAuthMethods({ requestKey: null })`. If it returns 401 while a token exists, the auth store is cleared and the request retried once. If loading still fails, an error toast is shown and the form falls back to password auth with identity field `email`.

The page has three modes:

1. **Password** (when `methods.password.enabled` and no MFA id is pending):
   - Identity input (`name="identity"`, label is the sentenized identity field name, or `field1 or field2` for multiple fields; input type `email` only when the single identity field is `email`, otherwise `text`). Prefilled from hash query `demoEmail`.
   - Password input with show/hide eye button, autocomplete `current-password`; prefilled from hash query `demoPassword`.
   - "Forgotten password" link to `#/request-password-reset`.
   - Submit calls `authWithPassword(identity.trim(), password, { requestKey: null })`. On success navigates to `/`. On 401 with `response.mfaId`, stores the MFA id; if the sole identity field is `email`, immediately requests an OTP and pre-fills the OTP request email; otherwise if the identity looks like an email it pre-fills it. Other 400 errors show the API field errors and toast `Invalid login credentials.`; other errors use `handleApiError`.
   - Button reads "Next" when multiple steps are expected (`mfa.enabled && otpEnabled`), otherwise "Login".
2. **OTP request** (when password auth is unavailable or an MFA id is pending, and OTP is enabled and no OTP id exists):
   - Info text and email input (`name="email"`), prefilled from `demoEmail` or the identity entered, "Send OTP" button, and "Back to login".
   - Calls `requestOTP(email.trim())`; stores `otpId`/`lastOtpId`; a 429 restores `otpId` to `lastOtpId` and goes through `handleApiError`.
3. **OTP verification** (OTP request succeeded):
   - Info text mentioning the email if known; OTP id input (`name="otpId"`, placeholder `lastOtpId`, required), one-time password input with show/hide, "Login", "Request another OTP" and "Back to login".
   - Calls `authWithOTP(otpId || lastOtpId, otpPassword, { mfaId: mfaId || undefined, requestKey: null })`.

The heading shows `Superuser login (current/total)` when multiple steps apply. All inputs and buttons are disabled while a request is in flight.

### First superuser installer (`#/pbinstall/:token`)

The page decodes the token with the SDK's `getTokenPayload` and accepts it only when `type === 'auth'` and `isTokenExpired(token)` is false. Otherwise it shows toast `The installer token is invalid or has expired.` and replaces the hash with `/`.

Content: heading "Setup your Coronet instance", intro text, and a form with:

- Email (`type=email`, required, autofocus, autocomplete off).
- Password (`minLength=10`, required, show/hide button) with help "Recommended at least 10 characters."
- Confirm password (required, show/hide button).
- "Create superuser and login": creates the superuser with `pb.collection('_superusers').create({email, password, passwordConfirm}, {headers: {Authorization: token}, requestKey: null})`, then signs in with `authWithPassword(email, password)` and navigates to `/`.

Below a divider, "Or initialize from backup" opens a hidden `.zip` file input. After choosing a file it asks `Do you really want to upload and initialize "<file name>"?` (Yes/Cancel, danger confirm), then calls `pb.backups.upload({file}, {headers: {Authorization: token}})` and `pb.backups.restore(file.name, {headers: {Authorization: token}})`, shows info toast `Please wait while extracting the uploaded archive!` and sets `window.location.hash = '#/'` after 3 seconds. Errors go through `handleApiError`.

The server prints this installer URL when no real superuser exists. See [Architecture](../internals/architecture.md) and [Request pipeline](../internals/request-pipeline.md) for the temporary installer superuser lifecycle.

### Forgotten password (`#/request-password-reset`)

Email form (required, autofocus) calling `pb.collection('_superusers').requestPasswordReset(email.trim(), { requestKey: null })`. On success the form is replaced by a green alert containing the email and a "Back to login" link. A "Back to login" link is also shown under the form.

### Confirm password reset (`#/confirm-password-reset/:token` and `#/auth/confirm-password-reset/:token`)

The token must decode to a payload with `email` and `collectionId`; otherwise toast `Invalid or expired password reset token.` and redirect to `/`. A separate `new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')` client (without the superuser auth store) is created. The form contains "New password" and "Confirm password" inputs with show/hide buttons and a "Set new password" button. Submit calls `confirmPasswordReset(token, password, passwordConfirm, { requestKey: null })` on the collection named by `payload.collectionId`. Success replaces the form with a green alert "The password was successfully changed." / "You can go back to sign in with your new password."

### Confirm verification (`#/confirm-verification/:token` and `#/auth/confirm-verification/:token`)

The token must decode to a payload with `email` and `collectionId`; otherwise toast `Invalid or expired verification token.` and redirect to `/`. A separate standalone `PocketBase` client is used. On mount the page calls `collection(collectionId).confirmVerification(token, { requestKey: null })` automatically and shows a "Please wait..." spinner while the request is in flight. On success it shows a green alert `Successfully verified <email>.`. On failure it shows a red alert `Invalid or expired verification token.` and a **Resend** button that calls `collection(collectionId).requestVerification(email, { requestKey: null })`; success replaces the page with a green alert `Please check your email for the new verification link.`, while errors go through `handleApiError`.

### Confirm email change (`#/confirm-email-change/:token` and `#/auth/confirm-email-change/:token`)

The token must decode to a payload with `newEmail` and `collectionId`; otherwise toast `Invalid or expired email change token.` and redirect to `/`. A separate standalone `PocketBase` client is used. The form explains "Type your password to confirm changing your email address to `<newEmail>`:" and contains a required password input (show/hide button, autofocus) and a **Confirm new email** button. Submit calls `collection(collectionId).confirmEmailChange(token, password, { requestKey: null })`. API errors are shown as field errors (for example an invalid password) and a toast via `handleApiError`. Success replaces the form with a green alert "The email was successfully changed." / "You can go back and sign in with your new email address."

## Client-side storage keys

| Key | Used by |
|---|---|
| `pocketbase_auth` | SDK default auth store (token + record) |
| `nbColorScheme` | `light`, `dark` or `auto` |
| `pbLastActiveCollection` | Collections page active collection id |
| `pbPinnedCollections` | Collections sidebar pinned ids |
| `pbColumns_<collectionId>` | Records table visible-column map |
| `pbRecordsSearchHistory_<collectionId>` | Record search history (max 15) |
| `draft_<collectionId>_<recordId or empty>` | Record editor unsaved draft |
| `pbLogSuperuserRequests` | Logs "Include requests by superusers" toggle (`1`/`0`) |
| `pbLastTestEmail` | Last non-default test email in the mail test modal |
| `pbSQLConsoleHistory` | SQL console history (max 10) |

## See also

- [Collections and the collection editor](collections.md)
- [Records](records.md)
- [Settings pages](settings.md)
- [Logs](logs.md)
- [Developing the dashboard](development.md)
- [Authentication](../concepts/authentication.md)
- [HTTP API overview](../api/overview.md)
