# Settings pages

Source: `ui/src/store/AppContext.jsx`, `ui/src/pages/settings/SettingsLayout.jsx`, `ui/src/pages/settings/settingsCommon.jsx`, `ui/src/pages/settings/SettingsApplication.jsx`, `ui/src/pages/settings/ApplicationSection.jsx`, `ui/src/pages/settings/RateLimitsSection.jsx`, `ui/src/pages/settings/TrustedProxySection.jsx`, `ui/src/pages/settings/SuperuserIPsSection.jsx`, `ui/src/pages/settings/SettingsMail.jsx`, `ui/src/pages/settings/MailTestModal.jsx`, `ui/src/pages/settings/SettingsStorage.jsx`, `ui/src/pages/settings/S3ConfigFields.jsx`, `ui/src/pages/settings/SettingsBackups.jsx`, `ui/src/pages/settings/BackupsForm.jsx`, `ui/src/pages/settings/BackupCreateModal.jsx`, `ui/src/pages/settings/BackupRestoreModal.jsx`, `ui/src/pages/settings/SettingsCrons.jsx`, `ui/src/pages/settings/SettingsExportCollections.jsx`, `ui/src/pages/settings/SettingsImportCollections.jsx`, `ui/src/pages/settings/collectionHelpers.js`, `ui/src/pages/settings/CollectionsDiffTable.jsx`, `ui/src/pages/settings/ImportReviewModal.jsx`, `ui/src/pages/settings/SettingsSql.jsx`, `ui/src/pages/settings/SqlResultTable.jsx`, `ui/src/pages/settings/sqlUtils.js`

Settings pages live under `#/settings` and require a superuser session through `AppLayout`. A sticky left sidebar (`SettingsLayout`) groups links:

- **System**: Application (`/settings`), Mail settings (`/settings/mail`), Files storage (`/settings/storage`), Backups (`/settings/backups`), Crons (`/settings/crons`).
- **Sync**: Export collections (`/settings/export-collections`), Import collections (`/settings/import-collections`).
- **Debug**: SQL console (`/settings/sql`).

Each group is a `<details open>` block; `/settings` uses exact active matching and the other links match their subpaths. On narrow screens (`≤ 768px`) the sidebar becomes static above the content.

## Shared settings form behavior

`useSettingsForm(normalize, toServer, sectionKeys)` in `settingsCommon.jsx` provides the form state for Application, Mail, Storage and Backup options:

- Loads settings with `pb.settings.getAll({ requestKey: 'settingsPage.load' })`, normalizes the response into an editable shape, and keeps a deep-cloned baseline.
- Tracks changed top-level sections by comparing JSON of each section key against the baseline. `dirty` means at least one section changed.
- Save computes the changed sections, converts only those via the page's `toServer`, then recursively strips keys whose value is `undefined` or the redacted mask `"******"` (`filterRedactedProps`). If nothing remains, no request is sent. Otherwise it calls `pb.settings.update(payload, { requestKey: 'settingsPage.save' })`.
- On success it normalizes the response (or refetches if the response is not an object), resets baseline and form, calls the context's `loadSettings()` (failure non-fatal), shows the success toast and optional `afterSave` callback. On error it calls `handleApiError` and keeps the edits.
- `reset()` restores the baseline and clears errors. `setField(path, value)` uses dot paths with immutable nested copies.
- `SaveFooter` renders a **Cancel** button only while dirty and a **Save changes** button disabled unless dirty/saving; saving shows a spinner and "Saving...". Saving pages show a loader or an error card with a **Retry** button.

`ApplicationSection` is a collapsible card header with optional icon, title, summary text/element, error icon, and chevron; it opens automatically when its error flag is set. `S3ConfigFields` and `normalizeS3Config` are shared between file storage and backups S3 configuration. Secrets are omitted from API responses (`GET /api/settings` removes `smtp.password`, `s3.secret`, `backups.s3.secret`). The UI treats an `undefined` or `"******"` secret as redacted: the input displays empty with placeholder `* * * * * *`, and pressing Backspace while it is empty prevents the default and explicitly sets the field to `''`, marking the section dirty so a save can clear the secret. Typing a new value replaces it.

## Application settings (`#/settings`)

Sections top to bottom:

### General card

- **Application name** (`meta.appName`, text, required).
- **Application URL** (`meta.appURL`, text, required; help "The public URL used for links in emails and OAuth2 redirects.").
- **Accent color** (`meta.accentColor`): color picker, hex text input, and 12 preset color swatches (`#1055c9`, `#0d6efd`, `#0a58ca`, `#6610f2`, `#6f42c1`, `#b02a37`, `#dc3545`, `#c2410c`, `#198754`, `#146c43`, `#212529`, `#343a40`). Invalid hex shows "Invalid - must be a hex color like #1055c9"; colors with YIQ brightness ≥ 128 show "Invalid - color is too light" and are rejected (not previewed; saving is blocked with toast "Invalid accent color - the selected color is too light for white text."). While editing, valid dark-enough colors preview live after a 100 ms debounce by applying the accent theme; leaving the page restores the saved color (or removes the override).

`applyAccentTheme` in `AppContext.jsx` applies `settings.meta.accentColor` whenever settings load and after every save. It sets `--accentColor`, `--bs-primary` and `--bs-primary-rgb` on `<html>`, injects `<style id="nb-accent-theme">` overriding Bootstrap's primary-derived styles (`.btn-primary`, `.btn-outline-primary`, `.text-primary`, `.bg-primary`, `.link-primary`, links, focus rings, form controls/checks, nav pills, dropdown/list-group active states) with light/dark-mode-aware shades (darker links/text emphasis in light mode, lighter links/text in dark mode), and updates `<meta name="theme-color">`. An empty/invalid accent color removes the overrides and meta content.
- **Hide/Lock collection and record controls** toggle (`meta.hideControls`), help "When enabled, collection create/update controls and record editing are hidden or locked in the admin UI." When enabled, `AppLayout` gets the `hide-controls` class and `hideControls.css` hides the **Edit collection** button (`.btn-collection-settings`), the "New collection" controls (`.sidebar-content.new-collection` / `.new-collection`) and the Settings **Sync** sidebar group (`.settings-sidebar [data-group="Sync"]`). Existing records open locked in the record editor with an **Unlock to save** button (new records and duplicates are unlocked); see [Records](records.md). The SQL console also requires a confirmation on its first query per page mount. `useSettingsForm` calls `loadSettings()` after saving, so the `hide-controls` class and locked state react immediately to the saved setting.

On mount and whenever the saved trusted proxy headers change, the page calls `pb.health.check({ requestKey: 'loadProxyInfo' })` and extracts `data.realIP` and `data.possibleProxyHeader` for the IP proxy headers and superuser IPs sections.

### Batch Web API (collapsible)

Summary shows "Enabled"/"Disabled"; error badge when `errors.batch` exists.

- **Enable (experimental)** toggle (`batch.enabled`). When disabled, all numeric inputs are disabled.
- **Max requests in a batch** (`batch.maxRequests`), number min 1 required when enabled; help "Rate limiting applies to the entire batch as a single request."
- **Max processing time (in seconds)** (`batch.timeout`), number min 1 required when enabled.
- **Max body size (in bytes)** (`batch.maxBodySize`), number min 0; placeholder "Default to 128MB"; help "0 uses the default 128MB limit."

### LLM documentation (`/llm.txt`) (collapsible)

Coronet-only section `LLM documentation (/llm.txt)` (robot icon), summary "Enabled"/"Disabled", error badge on `errors.llms`.

- Toggle **Serve the documentation at /llm.txt** (`llms.enabled`, id `llms-enabled`); normalized `s.llms?.enabled !== false` (default on; only explicit `false` disables). Help says the full built-in docs are readable at `/llm.txt` (also `/llms.txt`, `/llms-full.txt`), contain no app data, and answer 404 when disabled.
- `llms` is a tracked Application form key; toggling marks dirty and saves `{"llms":{"enabled": <bool>}}` via `PATCH /api/settings`.

### IP proxy headers (collapsible)

Summary shows "Enabled" (headers configured), "Disabled", or a warning: "Proxy header detected" when a proxy header is detected but none configured, or "Configured header mismatch" when configured does not include the detected header.

- Blue info box shows "Resolved user IP: <realIP or N/A>" and "Detected proxy header: <header or N/A>" (spinner while loading).
- Explanatory paragraphs about reverse proxies and only enabling headers overwritten by the trusted proxy.
- **Trusted proxy headers** (`trustedProxy.headers`) text input (comma-separated) with Clear button; help "Comma-separated list of trusted proxy header names. Leave empty to disable."
- **Suggestions** buttons: detected header (if any) followed by `X-Forwarded-For`, `Fly-Client-IP`, `CF-Connecting-IP`; clicking a suggestion replaces the input value with that single header. Active configured header uses primary style; detected header appends " (detected)".
- **IP priority** (`trustedProxy.useLeftmostIP`) select: "Use leftmost IP" (`true`) or "Use rightmost IP" (`false`); help explains choosing the client address from the forwarded chain.

### Rate limiting (collapsible)

Summary shows "Enabled"/"Disabled" and a warning "Rules changed" when rules differ from baseline while disabled. Error badge for `rateLimits`.

- **Enable** toggle (`rateLimits.enabled`).
- **Learn more about the rate limit rules** button opens a large scrollable modal with rule resolution order (exact tag, wildcard tag, method + exact path, method + path prefix ending `/`, exact path, path prefix ending `/`; first match wins; same label with different audience kept separately), label formats (`[METHOD ]/path`, `[METHOD ]/prefix/`, `collection:tag`, `*:tag`), the 19 base tags (`*:list`, `*:view`, `*:create`, `*:update`, `*:delete`, `*:file`, `*:listAuthMethods`, `*:authRefresh`, `*:auth`, `*:authWithPassword`, `*:authWithOAuth2`, `*:authWithOTP`, `*:requestOTP`, `*:requestPasswordReset`, `*:confirmPasswordReset`, `*:requestVerification`, `*:confirmVerification`, `*:requestEmailChange`, `*:confirmEmailChange`), and dynamically built tags for non-system collections (list, view, create/update/delete for non-view, auth tags for auth collections, file when collection has a file field).
- Warning alert when rules changed while disabled: "The rate limit rules have changed but rate limiting is currently disabled. Enable rate limiting to apply the new rules."
- Rules table with columns **Rate limit label** (text with datalist suggestions of base + collection tags; placeholder `tag (users:create) or path (/api/)`), **Max requests (per IP)** (number min 1 required), **Interval (seconds)** (number min 1 required), **Targeted users** (select All `""`, Guest only `@guest`, Auth only `@auth`), and a remove X button. Empty table shows "No rate limit rules configured."
- **Add rate limit rule** appends `{label:"", maxRequests:200, duration:3, audience:""}` and enables rateLimits when adding the first rule. Removing the last rule disables it.
- **More options** toggle reveals **Excluded IPs** (`rateLimits.excludedIPs`) text input with Clear button; help: comma-separated IPs or CIDR ranges excluded from rate limiting, superusers always excluded. It opens automatically when there is an error under `rateLimits.excludedIPs`.

### Superuser IPs (collapsible)

Summary "Enabled"/"Disabled". Help text explains restricting superuser dashboard access to a comma-separated IP/CIDR list; empty allows any IP.

- **Allowed superuser IPs** (`superuserIPs`) text input with placeholder "Leave empty for no restriction" and Clear button. When `healthInfo.realIP` is known, help shows "Your current IP: <ip> (you)" as a link button that appends the IP to the comma-separated list if not already present (disabled if included).
- Saving with a changed non-empty list asks for confirmation: "The ONLY allowed superuser IPs will change to:\n<list>\n\nMake sure you can access the dashboard from one of these IPs, otherwise you may lock yourself out." (title "Confirm superuser IPs", Yes "Yes, save changes", No "Cancel"). If the list is changed to empty, no confirmation is shown.
- After a successful save, if the list changed, the page calls `pb.collection('_superusers').authRefresh({ requestKey: null })`; any error (except abort) triggers the global clear-auth-and-redirect to login.

### Logs (collapsible)

Summary shows `Disabled` when `logs.maxDays == 0`, otherwise `<maxDays> days`.

- **Max days retention** (`logs.maxDays`), number min 0 required; help "Set to 0 to delete all logs and disable logs persistence."
- **Min log level** (`logs.minLevel`), number min -100 max 100 required; help maps default levels `-4:DEBUG, 0:INFO, 4:WARN, 8:ERROR` and says lower levels are ignored.
- **Enable IP logging** toggle (`logs.logIP`).
- **Enable Auth ID logging** toggle (`logs.logAuthId`).

No input exists for `logs.maxDataSize`; the normalized form preserves the server value when saving other log fields.

Save uses `Successfully saved application settings.` toasts.

## Mail settings (`#/settings/mail`)

Loaded sections: `meta`, `smtp`. Normalized SMTP defaults: `enabled:false`, `port:587`, `host:""`, `username:""`, `tls:false`, `localName:""`, `authMethod: s.smtp?.authMethod || 'PLAIN'`.

- **Sender** card: **Sender name** (`meta.senderName`, required text), **Sender address** (`meta.senderAddress`, email, required).
- **SMTP** card: **Use SMTP mail server (recommended)** toggle (`smtp.enabled`) with note "When disabled, the local unix `sendmail` executable is used if available."
- When enabled:
  - **SMTP server host** (`smtp.host`, required, placeholder `smtp.example.com`).
  - **Port** (`smtp.port`, number min 0 required).
  - **Username** (`smtp.username`).
  - **Password** (`smtp.password`, password input, autocomplete new-password; redacted handling/Backspace clear described above).
  - **Show more options** / **Hide more options** toggle reveals:
    - **TLS** select (`smtp.tls`): `Auto (StartTLS)` (`false`) / `Always` (`true`).
    - **Auth method** select (`smtp.authMethod`): `PLAIN` / `LOGIN`.
    - **EHLO/HELO domain** (`smtp.localName`, placeholder "Default to localhost"; help mentions Gmail relays).
- Footer: while dirty, **Cancel** and **Save changes** (success toast `Successfully saved mail settings.`); while clean, **Send test email** opens `MailTestModal`.

### Send test email modal

- On open resets template to `verification`, clears collection/errors/sending, loads the recipient from `localStorage.pbLastTestEmail` or the superuser email, and fetches collections (`pb.collections.getFullList({ requestKey: 'mailTestCollections' })`). It prefers non-system auth collections; if none exist it falls back to all auth collections; candidates are sorted by name and the first is preselected. Errors show toast "Failed to load auth collections." (or global 401 handling). No auth collections shows warning "No auth collections were found. Create an auth collection first to send a test email."
- Fields:
  - **Email template** radio group (`name="template"`): Verification (`verification`, default), Password reset (`password-reset`), Confirm email change (`email-change`), OTP (`otp`), Login alert (`login-alert`).
  - **Auth collection** select of the candidate collections (value is id or name; placeholder "Loading auth collections..." or "Select auth collection").
  - **To email address** (`name="email"`, required email, autocomplete off; help "The test email is sent using the currently saved mail settings.").
- **Send** is enabled only with non-empty email, template, collection, not sending and not loading collections. On submit it stores the email in `pbLastTestEmail` when different from the superuser email (removes the key otherwise), starts a 15-second timeout that cancels the request, shows toast "Test email send timeout." and closes the modal, then calls `pb.settings.testEmail(collection, email, template, { requestKey: 'email_test_request' })` (POST `/api/settings/test/email` with `{email, template, collection}`). Success toasts "Successfully sent test email." and closes; errors are shown with `handleApiError` fallback "Failed to send test email." Cancel/Close are disabled while sending; closing cancels only on unmount (`pb.cancelRequest('email_test_request')`).

## File storage (`#/settings/storage`)

Loaded section: `s3`. Shows a blue info alert describing the default local filesystem in `data/storage` (relative to the data directory, configurable with `--dir`) and optional S3-compatible storage. If the S3 enabled flag differs from baseline, a yellow alert warns that switching between local and S3 does not move existing files and suggests migrating with rclone or s5cmd.

Card contains `S3ConfigFields` with `pathPrefix="s3"`, toggle label "Use S3 storage", `testFilesystem="storage"`:

| Control | Field | Behavior |
|---|---|---|
| **Use S3 storage** toggle | `s3.enabled` | Shows the rest of the fields when enabled. |
| **Endpoint** | `s3.endpoint` | Required when enabled, placeholder `https://s3.amazonaws.com`. |
| **Bucket** | `s3.bucket` | Required when enabled. |
| **Region** | `s3.region` | Required when enabled. |
| **Access key** | `s3.accessKey` | Required when enabled. |
| **Secret key** | `s3.secret` | Password input; redacted handling above. |
| **Force path-style addressing** | `s3.forcePathStyle` | Checkbox; help "Use https://s3.amazonaws.com/BUCKET/KEY instead of the virtual-hosted https://BUCKET.s3.amazonaws.com/KEY format." |
| **Test connection** | none | Calls `pb.settings.testS3('storage', { requestKey: 's3_test_request_storage' })` (POST `/api/settings/test/s3` with `{filesystem: 'storage'}`). Disabled while disabled, while the form differs from the saved config, or while testing. Title explains "Save changes before testing the new configuration" when unsaved. |

S3 connection test behavior: when `enabled` and the filtered config (ignoring `"******"`/undefined) equals the baseline, the component automatically tests after a 150 ms debounce (including on page load) and also when the user clicks Test connection, with a 30-second timeout that cancels the request and shows "S3 test connection timeout." States: "Testing S3 connection..." spinner; green "S3 connected successfully"; yellow "Failed to establish S3 connection" with the error message; idle "Save changes to test the updated S3 configuration." when unsaved. 401 triggers global auth redirect. Footer saves changed `s3` with toast `Successfully saved storage settings.`

## Backups (`#/settings/backups`)

Header actions: **Refresh** (reloads list, spinning icon while loading), **Upload backup** (opens hidden file input accepting `.zip`).

Backups list:

- Loads with `pb.backups.getFullList({ requestKey: 'backups.list' })`, sorted client-side by modified time descending.
- Polls `pb.health.check({ requestKey: null })` immediately and every 3.5 seconds to read `data.canBackup` (defaults to true unless explicitly `false`). When it transitions from false to true the list reloads; 401 redirects to login.
- Loading shows a skeleton table; empty shows "No backups found."
- Table columns: **Backup** (zip icon + monospace key truncated with full key tooltip), **Size** (`formatFileSize`: B/KB/MB/GB/TB, one decimal under 10), **Modified** (`FormattedDate` short local), **Actions**:
  - Download: fetches a file token with `pb.files.getToken()`, builds `pb.backups.getDownloadURL(token, key)` and triggers an `<a download>` click; spinner on the active row; disabled while uploading; errors toast "Failed to download backup."
  - Restore: opens restore modal; disabled when `canBackup` is false or uploading.
  - Delete: confirm `Do you really want to delete <key>?` (title "Delete backup", Yes "Delete", No "Cancel", danger); calls `pb.backups.delete(key)`, toasts `Successfully deleted <key>.`, reloads.
- Upload: file input change resets input, asks `Note that we don't perform validations for the uploaded backup files. Proceed with extreme caution and only if you trust the source.\n\nDo you really want to upload "<file>"?` (title "Upload backup", Yes "Upload", No "Cancel", danger). On confirm builds `FormData` with field `file`, calls `pb.backups.upload(formData, { requestKey: 'backup_upload' })`, toasts `Successfully uploaded a new backup.` and reloads. File-specific errors (`response.data.file.message` or `response.formData.file.message`) are toasted directly; others use `handleApiError`.
- Bottom button: when `canBackup` is true, **Initialize new backup** opens the create modal (disabled while loading); otherwise a disabled button with spinner reads "Backup/restore operation is in process".

### Create backup modal

- Warning alert: creating a backup may temporarily degrade performance; files stored in S3 are not included in the backup.
- **Backup name** optional input; if non-empty must match `^[a-z0-9_-]+\.zip$`, otherwise field error "Must be in the format [a-z0-9_-].zip". Leave empty to autogenerate.
- Cancel / **Start backup**. On submit calls `pb.backups.create(trimmed, { requestKey: 'backup_create' })`.
- If the request takes longer than 1500 ms, the modal closes optimistically with info toast "The backup was started but may take a while to complete. You can come back later."; a later error is then shown as an error toast (fallback "Failed to start backup."). On completion within 1.5s: success toast "Successfully generated new backup.", reload list, close. Close while submitting is blocked.

### Restore backup modal

- Static, non-keyboard-dismissible modal titled `Restore <key>`.
- Red warning box lists: restore only from trusted sources; restore currently supported only on UNIX (Linux/macOS); restoring replaces the entire `pb_data` directory including settings, users, superusers, collections and records; invalid/failed restore may make the app unusable. It also lists the restore process: replace current pb_data with backup data, restart application, run pending migrations, re-initialize server.
- Error display box for failed restore messages.
- Confirmation input with copy button in the label; help `Type "<key>" exactly to enable the restore button.`/`placeholder=<key>`. Restore button disabled until the typed text exactly equals the key and while submitting.
- Submit calls `pb.backups.restore(key, { requestKey: 'backup_restore' })`, shows success toast "Backup restore started. Reloading..." and reloads the browser after 2 seconds. Errors show the formatted message in the box, toast it, and re-enable the form. Cancel/close disabled while submitting.

### Backup options (collapsible card)

`BackupsForm` is a separate collapsible card on the Backups page ("Backup options") with its own settings form for the `backups` section and its own loader/error retry/Unsaved changes badge:

- **Enable auto backups** toggle: checking sets `backups.cron` to the existing value or `0 0 * * *`; unchecking sets it to `""`.
- **Cron expression** text input (monospace, required when auto backups enabled, disabled otherwise) with a **Presets** dropdown (disabled when auto backups off): `Every day at 00:00h` (`0 0 * * *`), `Every sunday at 00:00h` (`0 0 * * 0`), `Every Mon and Wed at 00:00h` (`0 0 * * 1,3`), `Every first day of the month at 00:00h` (`0 0 1 * *`). Help: supports numeric lists, steps, ranges or macros `@yearly`, `@annually`, `@monthly`, `@weekly`, `@daily`, `@midnight`, `@hourly`; default timezone UTC.
- **Max @auto backups to keep** (`backups.cronMaxKeep`), number min 1 required when enabled, default 3.
- **Store backups in S3 storage** section uses `S3ConfigFields` with `pathPrefix="backups.s3"`, `testFilesystem="backups"`, same fields/behavior as File storage but calls `testS3('backups')`.
- SaveFooter saves the `backups` section (`Successfully saved backups settings.`) and triggers `onSaved` to reload the backup list.

## Crons (`#/settings/crons`)

Page description in the UI reads "Registered app cron jobs. Jobs are registered programmatically from Nim code with app.cron.add." Loads `pb.crons.getFullList({ requestKey: 'settingsCrons.list' })`, with a **Refresh** button and skeleton loading state. Empty state "No registered crons found." Table columns: **Cron job** (monospace id truncated with tooltip), **Expression** (monospace expression), **Action** with a **Run** button (spinner and disabled per job while its request is running). Clicking Run calls `pb.crons.run(job.id, { requestKey: 'settingsCrons.run.' + id })`; success toast `Successfully triggered "<id>".`; errors use `handleApiError` with fallback `Failed to trigger "<id>".`

## Export collections (`#/settings/export-collections`)

Loads all collections via `pb.collections.getFullList({ requestKey: 'settingsExport.collections' })`, strips `created`, `updated` and `oauth2.providers` from each (`stripCollection`), sorts by type (`auth`, `base`, `view`), system-flagged collections after non-system, then name, and initially selects all.

Layout:

- Left column: **Select all** checkbox (indeterminate when partially selected) with counter `selected/total`; scrollable list of collection rows (checkbox, monospace name, type badge). Clicking a row toggles it; Shift+click selects/deselects the contiguous range from the last toggled row. Empty message "No collections found."
- Right column: **JSON preview** of the selected collections in export order, count "N collection(s) selected", **Copy** button, **Download as JSON** button (disabled with none selected) downloading `pb_schema.json` as pretty JSON, and a JSON `CodeBlock` preview.
- Load failure shows alert "Failed to load collections." with Retry.

## Import collections (`#/settings/import-collections`)

- Blue info alert explains paste/load of `pb_schema.json`: same-id collections updated, new added, missing collections/fields deleted or kept per delete-missing option; changes reviewed before applying.
- Toolbar: **Load from JSON file** (hidden `.json,application/json` input; reads text, rejects empty/unparseable/non-array content with toast "Invalid collections configuration." and clears text), **Clear** when text exists, loading indicator "Loading existing collections...".
- **Collections JSON** textarea (12 rows, monospace, help says must be an array of collection objects in the export format).
- Parsing (`parseImportedCollections`): strips `created`/`updated`/`oauth2.providers` from every item; drops duplicate collection ids (keeps first); for each collection filters `fields` to objects, dropping duplicate field ids (keeps first). Non-object array items or invalid JSON produce `Invalid collections configuration.`; a syntactically valid array whose items lack non-empty string `id` and `name` shows warning "Every imported collection must have a non-empty `id` and `name`."
- **Delete missing collections and fields** toggle (`deleteMissing`, default `true`): help explains missing existing collections/fields will be deleted including stored data; disable to merge and keep.
- Replacement warning: when an imported collection shares a name with an existing collection but has a different collection id or a same-named field with a different field id, an alert shows "Some imported collections or fields share a name with existing ones but use different IDs. Replace the imported IDs with the existing ones to keep existing records linked." with **Replace with original IDs** button. That button rewrites imported collection/field ids to the existing ids by name, updates `field.collectionId` references and index SQL strings (collecting old→new collection and field id replacements sorted by descending old-id length), updates the textarea, and shows info toast "Replaced imported IDs with the original IDs." It does not handle deeper arbitrary JSON references outside those fields/indexes.
- Diff card (**Detected changes**) computed by collection id against loaded existing collections (with `stripCollection`): Deleted (only when deleteMissing), Changed (deep JSON inequality), Added badges with collection name and id. If no changes: green alert "Your collections configuration is already up-to-date!"
- **Review** button enabled only when the parsed list is valid, diff has changes, and existing collections finished loading; opens `ImportReviewModal`.

### Import review modal

- Large scrollable modal titled "Import collections review". Info alert summarizes `N added, M changed, K deleted` and whether missing collections/fields will be kept or deleted.
- Displays error box if import fails.
- Shows each changed pair via `CollectionsDiffTable`: badge (Added/Deleted/Changed), collection name and id, collection property diff table excluding `fields`, `created`, `updated` (changed rows highlighted), then a **Fields** section comparing fields by id (or `name:<name>:<index>` for fields without ids): added/deleted/changed fields with their property diff tables; deleted fields show red warning "All stored data related to '<name>' will be deleted!".
- **Confirm and import** (disabled while submitting or when there are no change pairs): if `deleteMissing` and there are deleted items (missing collections shown as `<name>.*`, missing fields as `<name>.<field> (<id>)`), asks `You are about to delete the following collections and fields:\n\n<items>\n\nAll stored data related to them will be permanently deleted. Do you really want to import?` (title "Confirm collections import", Yes "Yes, delete and import", No "Cancel", danger). Then calls `pb.collections.import(newCollections, deleteMissing, { requestKey: 'collectionsImport' })` (PUT `/api/collections/import` with `{collections, deleteMissing}`), reloads collections in context, toasts `Successfully imported collections configuration.`, calls the page's `onImported` (clears textarea and reloads existing collections) and closes. Errors show a red error box and toast with fallback "Failed to import collections."

## SQL console (`#/settings/sql`)

Page description "Execute SQL statements against the application database." Actions in the header:

- **Caveats** dropdown: rows limited to 1000 per query; maximum query timeout 3 minutes; data returned as raw byte strings; multiple queries supported but only the last result returned.
- History dropdown (clock icon, title "Recently executed queries"): up to 10 queries persisted in `localStorage.pbSQLConsoleHistory`; picking one fills the query and focuses the textarea; each entry has a remove X. Empty text "No recently executed queries."
- **Execute** button (spinner + "Executing..." while running).

Body: query textarea (`#sql-query`, monospace, 10 rows, min height 220px, placeholder `e.g. EXPLAIN QUERY PLAN SELECT * from users WHERE verified=true`, spellcheck off). Trims surrounding whitespace on blur. `Ctrl/Cmd+Enter` executes. Help text notes the shortcut and multiple query behavior.

Execution:

- Empty/whitespace query cancels any pending `sql_console` request and returns; blocked while already executing.
- Confirmation (danger, title "Confirm SQL query", Yes "Execute", No "Cancel") is shown when either (a) it is the first executed query in this page mount and `settings.meta.hideControls` is true, or (b) `isDangerousSqlQuery(query)` is true. Dangerous detection uppercases the query, replaces whitespace and `;` with spaces, appends a trailing space, and checks for the substrings `ALTER `, `REPLACE `, `INSERT `, `CREATE `, `UPDATE `, `DELETE `, `DROP `, `DETACH `, `PRAGMA `.
- Adds the query to history (deduplicated against normalized queries ignoring whitespace, semicolons and case; max 10) and sends `pb.send('/api/sql', { method: 'POST', body: { query }, requestKey: 'sql_console' })`.
- Error displays a red alert with the response message/message, except HTTP 404 is replaced with "The SQL console endpoint is not available on this server (404)." Coronet registers `POST /api/sql` on every API server (superuser only; see [SQL console API](../api/sql.md)), so the console works out of the box.
- Successful result renders `SqlResultTable`:
  - No columns: green card "Query executed successfully!" with "Affected rows: N" when `affectedRows` is truthy, and footer `Time: <execTime>ms`.
  - Columns: table with sortable headers (client-side sort by column index, lexicographic string comparison, nulls first in ascending; `SortHeader` toggle), cells truncate at 2000 characters with `...`, null shown as italic `NULL`. Up to 250 rows are shown initially with **Load remaining (N)** button. Footer shows `Time: <execTime>ms`, `Rows: <total>` and `(Export as CSV)` link that downloads `export_<UTC timestamp>.csv` (quoted CSV of all sorted rows; timestamp from ISO string with `-:.` removed).
  - Empty row set shows "No rows found." Before any result: "Run a query to see the results here."

## See also

- [Overview](overview.md)
- [Collections and the collection editor](collections.md)
- [Logs](logs.md)
- [Settings](../concepts/settings.md)
- [Email](../concepts/email.md)
- [S3 storage](../concepts/s3-storage.md)
- [Backups](../concepts/backups.md)
- [Crons](../concepts/crons.md)
- [Settings API](../api/settings.md)
- [Backups API](../api/backups.md)
