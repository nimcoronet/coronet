# Records

Source: `ui/src/pages/collections/CollectionsPage.jsx`, `ui/src/pages/collections/RecordsList.jsx`, `ui/src/pages/collections/RecordsSearchbar.jsx`, `ui/src/pages/collections/recordsUtils.js`, `ui/src/pages/collections/RecordEditor.jsx`, `ui/src/pages/collections/RecordFormFields.jsx`, `ui/src/pages/collections/RecordEditorAuthFields.jsx`, `ui/src/pages/collections/RecordExternalAuths.jsx`, `ui/src/pages/collections/recordHelpers.js`, `ui/src/pages/collections/RecordImpersonateModal.jsx`, `ui/src/pages/collections/RecordPreviewModal.jsx`, `ui/src/pages/collections/RelationPickerModal.jsx`, `ui/src/fields/`, `ui/src/fields/options/`

Records are viewed and edited on the Collections screen (`#/collections`). Base and auth collections use the record editor offcanvas; view collections use a read-only preview modal. This page covers the records table, search/sort/expand behavior, bulk actions, the record editor and its field widgets, drafts, impersonation and preview.

## Records table

`RecordsList` is rendered for the active collection and reset whenever the collection id changes. Page size is **40** (`PER_PAGE = 40`). Loading:

- First page: `pb.collection(name).getList(1, 40, { filter, sort, expand, requestKey: null })` with `filter`, `sort` and `expand` omitted when empty. Reads `items`, `totalItems` (falls back to item count) and sets `hasMore = items.length >= 40`.
- More pages: `getList(nextPage, 40, { ..., skipTotal: 1 })`, appending unseen records by id and updating `hasMore` from the returned page length.
- Requests are sequence-tagged so responses from superseded loads are ignored; changing filter, sort, refresh key or local refresh cancels logically and reloads from page 1, clearing selection and `pageRef`.
- Error shows toast `Failed to load records.` (via `handleApiError`) and clears records/total.

Visible columns:

- All collection fields except type `password`, name `tokenKey`, and field `verified` for the `_superusers` collection. If no field has `name === 'id'` or `primaryKey`, a synthetic `id` text primary-key column is prepended.
- Primary-key columns are always visible; every other column except the `id` field can be toggled in the **Visible columns** dropdown (list of toggleable fields with checkbox, field icon, name, optional `hidden` badge). Preferences are stored per collection in `localStorage.pbColumns_<collectionId>` as a map keyed by field id (fallback name) to boolean; absent entries default to `!field.hidden`. The dropdown is hidden when there are no toggleable fields.
- Header checkbox selects/deselects all loaded records and shows an indeterminate state when some are selected. Rows have their own checkbox (click stopPropagation); Shift+click selects/deselects the contiguous range from the last clicked row to the current row.
- Column headers use `SortHeader`: clicking toggles `-field` (descending) first, and switches to `field` (ascending) when already descending. Sort changes update the hash query (`sort`) and reload.
- Clicking a row (or Enter/Space while the row is focused) opens the record editor for base/auth collections or the preview modal for view collections. Last cell shows a chevron.

Table footer shows `Total: <n>` and `Loaded <n>` plus `of <total>` when more records exist. Bottom **Load more** button appears while `hasMore`.

### Search, filter, sort and expand

`RecordsSearchbar` combines a search-history dropdown and a `Searchbar` (`placeholder="Search term or filter..."`). History is stored per collection in `localStorage.pbRecordsSearchHistory_<collectionId>`: max 15 entries, newest first, deduplicated, saved on submit; empty history shows "Your recent searches will show up here.".

Submitted text is stored in the URL `filter` param and normalized by `normalizeSearchFilter(filter, collection)`:

- Empty/whitespace returns empty.
- Text matching `isRawFilter` is passed through unchanged. The regex treats any of `~`, `!=`, `>=`, `<=`, `&&`, `||`, `=`, `<`, `>`, `(`, `)` or macro names `@request`, `@collection`, `@now`, `@rowid`, `@year`, `@month`, `@day`, `@hour`, `@minute`, `@second` (as words) as a raw filter.
- Otherwise the term is escaped as a quoted filter string (`\` and `"` escaped) and ORed across searchable fields: non-hidden fields of type `text`, `email`, `url`, `editor`, `select`, `relation`, excluding names `password` and `tokenKey`; if none exist it uses the id field (or `id`). Result format: `(field1~"term" || field2~"term" || ...)`.

Sort normalization (`normalizeSort`): only a single sort expression matching `^[+-]?(@rowid|[A-Za-z_][A-Za-z0-9_]*)$` is accepted; otherwise the default is `-@rowid` for base/auth collections and empty (`undefined`) for view collections.

Expand (`relationExpandNames`): all non-hidden `relation` fields (excluding names `password`/`tokenKey`) are sent comma-separated as `expand=...` on list requests, so relation cells can display labels from expanded records.

## Bulk actions

Selecting one or more loaded records shows a bar: "Selected **N** record(s)", **Reset** (clear selection), **Delete** (hidden for view collections), **JSON**.

- **Delete**: confirms `Do you really want to delete the selected records?` (title "Delete records", Yes button "Delete", danger). Deletes in sequential batches of 100 ids with `Promise.all` per batch using `pb.collection(name).delete(id, { requestKey: null })`. Success toast `Successfully deleted N record(s).`; errors go through `handleApiError`. Always clears selection and reloads from page 1 in `finally`.
- **JSON**: downloads selected records (with `expand` stripped): a single object named `<collection>_<id>.json` when one is selected, otherwise an array named `<N>_<collection>_records.json`.

## Record editor (base and auth collections)

`RecordEditor` is an end-placed offcanvas (`width={720}`). It opens for a new record (`record == null` or no id) or loads an existing record with `getOne(id, { requestKey: null })` and title `Create <collection> record` / `Edit <collection> record`.

### Locked state (`meta.hideControls`)

When the application setting `meta.hideControls` is enabled, opening an existing record starts the editor locked (`locked = true`); new records start unlocked. While locked:

- The footer shows **Close** and an **Unlock to save** button (`bi-unlock`) instead of the Create/Save changes button and save-options dropdown.
- Saving, including via `Ctrl/Cmd+S` or the save dropdown, is blocked; `canSave` is false while locked.
- Fields remain editable, and the header **More options** actions (auth actions, Copy JSON, Duplicate, Delete) remain available. **Duplicate** switches to a new-record draft and unlocks it.
- Clicking **Unlock to save** unlocks the editor for that open record session and restores the normal save controls.

The locked state reacts when the setting changes (`settings.meta.hideControls`) while the editor is open.

### Loading and form preparation

- Existing records: `prepareLoadedRecord` strips meta keys `collectionId`, `collectionName`, `expand` and any `@@*` keys, and strips `tokenKey`, `password`, `passwordConfirm` from the editable form. The loaded object is stored as both `original` and `form`. Loading errors toast `Failed to load record.` and close the editor.
- New records: the passed object (often `{}`) is prepared the same way; `original` is `{}`; `isNew = true`.
- `sourceRecord` keeps the original object including `expand`, so relation fields can display expanded labels while editing.
- `hasChanges` is computed by `recordSignature`, which ignores autodate fields, password fields, `tokenKey`, `password` and `passwordConfirm` from collection fields (but explicitly tracks `form.password` and `form.passwordConfirm`), normalizes file values (stored strings as `s:name`, File-like objects by name/size/lastModified), geoPoints as `{lon,lat}`, and undefined as null. `canSave = (isNew || hasChanges) && !loading && !saving && !locked`.

### Header and More options

The top row shows "New record" or "ID: <id>" plus a collection type badge, and a **More options** dropdown. For existing records in auth collections other than `_superusers`, tabs appear below the header: **Account** (the main form) and **Auth providers**. Switching tabs is disabled while loading or saving; opening another record or duplicating resets to Account. Items are assembled as:

- Existing auth record in a non-`_superusers` collection:
  - **Send verification email** when `!form.verified && form.email`: confirm `Do you really want to send verification email to <email>?` (Yes "Send"); calls `requestVerification(form.email)`, toast `Verification email sent.`
  - **Send password reset email** when `form.email`: confirm `Do you really want to send password reset email to <email>?`; calls `requestPasswordReset(form.email)`, toast `Password reset email sent.`
  - **Impersonate**: opens `RecordImpersonateModal`.
  - **Reset issued tokens**: confirm `Do you really want to reset all issued tokens for the selected auth record?` (Yes "Reset all tokens"). Computes a random token string of length `min(max(50, min), max)` using the `tokenKey` field's `min`/`max` (defaults min 30, max 60) and sends `update(id, { tokenKey: randomString(length) })`. It copies `created`/`updated` from the response into form and original and toasts `Successfully reset all tokens for the selected record.`
  - A divider follows these auth actions.
- **Copy JSON**: copies `redactRecordForJson(form, collection)` as pretty JSON (removes `collectionId`, `collectionName`, `expand`, `password`, `passwordConfirm`, `tokenKey`); success toast `Record copied to clipboard!`, failure toast `Failed to copy record JSON.`
- Non-view collections: **Duplicate**. Clears the current draft, clones the form via `duplicateFormValues` (removes id, autodate/password fields, primary-key fields, `tokenKey`, `passwordConfirm`), resets original to `{}` and switches to a new-record state. There is no confirmation prompt when duplicating from the editor.
- Existing records: a divider, then **Delete** (red, disabled while saving): confirm `Do you really want to delete the selected record?` (title "Delete record", Yes "Delete record", danger). Calls `delete(id)`, removes both saved and new-record draft keys, toasts `Successfully deleted <collection> "<id>".`, and calls the parent's delete handler (closes editor, clears `record` param, refreshes list).

**Auth providers tab** (`RecordExternalAuths`, existing auth records only, not `_superusers`):

- On mount (and after an unlink) it lists linked OAuth2 identities with `pb.collection('_externalAuths').getFullList({ filter: 'collectionRef="<collectionId>" && recordRef="<recordId>"' })`, showing a loading indicator while fetching.
- Each item shows the provider logo (`ProviderLogo`, using the `oauth2Providers` metadata loaded by `AppContext`; generic icon when no logo), the provider display name (falling back to its name), and `ID: <providerId>`. Empty list shows "No external auth providers found."
- Each item has an unlink button (disabled while its delete is in flight). It confirms `Do you really want to unlink the <name> provider?` (title "Unlink provider", Yes "Unlink", danger), then calls `DELETE /api/collections/_externalAuths/records/{id}` (`pb.collection('_externalAuths').delete(id)`), toasts `Successfully unlinked <name>.`, and reloads the list; errors use `handleApiError` with fallback `Failed to unlink provider.`

### Form fields

Fields are rendered in collection order: primary key first, then auth-specific fields for auth collections, then regular fields.

**Primary key field** uses the field's type input (normally text): shows a "Primary key" badge, placeholder "Leave empty to autogenerate..." when `primaryKey` and `autogeneratePattern` are set and the record is new; disabled on existing records. Text input is a one-row textarea with `minLength`, `maxLength`, `pattern` from field options and optional help.

**Auth fields** (`RecordEditorAuthFields`, auth collections):

- **Email**: email input (validated/required according to the collection's email field), placeholder `name@example.com`.
- **Email visibility (public)** toggle (`emailVisibility`), help "Allow everyone to view the record email."
- **Verified** toggle, hidden for `_superusers`. For existing records, changing it asks `Do you really want to manually change the verified account state from "<old>" to "<new>"?` (Yes "Yes, verify" / "Yes, unverify"); Yes applies, No reverts the switch.
- **Change password** toggle: shown only for existing records; defaults to on for new records. Turning it off clears `password` and `passwordConfirm`.
- When changing/new password: a bordered section with:
  - Password input (required when new or when the collection's password field is `required`; `minLength`/`maxLength` from password field `min`/`max` when >0; help from the field) and a **Generate random** button that creates a 20-character password from the alphabet `ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789`, sets both fields, copies it to the clipboard and shows info toast "Generated and copied random password to clipboard." (or "Generated a random password." if copy fails).
  - Confirm password input (`name="passwordConfirm"`, required according to the same rule).
- On save, if either password field is non-empty and they differ, the editor sets error `passwordConfirm: Passwords do not match.` and toasts `Passwords do not match.` without submitting.

For auth collections, `tokenKey` and fields of type `password` are excluded from the regular field list (the auth password block handles passwords). For regular collections a `password` field is rendered as a normal password input (type password, autocomplete new-password) whose cell shows `••••••••`.

**Regular fields** use per-type input components. All inputs show the field name, a red `*` when `field.required`, field `help` (or supplied help), and field errors via the `Field` wrapper.

| Field type | Input behavior | Table/preview cell |
|---|---|---|
| `text` | One-row resizable textarea; minLength/maxLength/pattern; spellcheck off; primary key behavior above. | Primary key: monospace code truncated to 24 chars if `short`, full otherwise, with a copy-id button; other text truncated to 150 chars (`short`) or full with `pre-wrap`; empty shows `-`; title shown when text > 60 chars. |
| `number` | `type=number step=any`; empty sets `null`; parses with `Number()` and emits only non-NaN; min/max from field; placeholder `0` when required and no min. | Empty `-`, otherwise string value. |
| `bool` | Switch checkbox; `checked={!!value}`. | `True` (green semibold) / `False` (muted). |
| `email` | `type=email`, placeholder `name@example.com`, autocomplete off. | `mailto:` link, truncated to 150 in short mode; empty `-`. |
| `url` | `type=url`, placeholder `https://example.com`, autocomplete off. | External link (`target=_blank rel=noopener noreferrer`), truncated; empty `-`. |
| `editor` | HTML textarea (6 rows, monospace) with character count when non-empty, plus **Preview** / **Edit HTML** toggle; preview renders an `iframe` with `sandbox=""` and `srcDoc`, height 240px, or "Nothing to preview." | HTML converted to text (DOMParser or regex fallback), truncated to 200 in short mode; empty `-`. |
| `date` | `datetime-local` input with `step=1`; converted local ↔ UTC (`localInputToUtc` returns `YYYY-MM-DD HH:MM:SS.sssZ`); min/max converted from stored UTC; help defaults to `Local time (<IANA zone or UTC±HH:MM>); stored as UTC.` | `FormattedDate` local time with UTC tooltip. |
| `autodate` | Read-only plain text: if value set shows `FormattedDate`, else `Auto set <on create|on update|on create and update>`. Help: `Automatically set <mode>. Read-only.` | `FormattedDate`. |
| `select` | `maxSelect > 1` is multi: selected value badges with remove buttons, `Select`/`Add` dropdown with checkmarks, counter `Selected N of M`, max reached note "new choices replace the oldest", selecting beyond max drops oldest selected values. Single: native select with `- Select -` plus values; disabled when there are no configured values. Help defaults to "No choices configured for this field." when empty. | One badge per value (truncated 100 short); empty `-`. |
| `json` | Textarea (6 rows, monospace) with pretty-printed JSON. Empty/whitespace sets value `null`; valid JSON parses and emits the JSON value with "Valid JSON" badge; invalid JSON shows "Invalid JSON" badge, inline message `Invalid JSON: <error>`, keeps the raw text as the form value and reports invalidity. | Empty `-`; short mode compact `JSON.stringify` in code truncated 150; full mode pretty `<pre>` with pre-wrap. |
| `file` | Single/multiple by `maxSelect > 1`. Dashed drop zone handles drag/drop or hidden file input via **Upload or drop new file** button. Existing entries show image thumbnail (`?thumb=100x100`, plus `?token=` for protected fields) or file icon, name, New badge + size for pending files, Open link for saved files, remove trash. Multiple overflow shows error toast `You can upload a maximum of <maxSelect> file(s) for "<field>"` and keeps the first `maxSelect` entries. At max, upload button is disabled and reads "Max allowed files reached". Help under the field shows constraints: file count, max size (`formatBytes`), allowed MIME types. Protected fields fetch a file token via `POST /api/files/token` cached in memory until 5s before `exp` (fallback 5 minutes). | Up to 5 (short) or 100 (full) files; images as 28×28 thumbnails (`thumb=48x48`), other files as name chips; `+N` badge for hidden extras; links open image preview or download. |
| `relation` | Shows selected records as rows with link icon, `recordLabel` text (from expanded record or fetched by id), and remove X. **Open records picker** opens `RelationPickerModal`; disabled until target collection can be resolved. Count `N / maxSelect selected`. Missing related records are loaded with `getFullList({ filter: id="a"||id="b"... })`. | Badges link to `#/collections?collection=<targetName>&record=<id>` in a new tab, labeled from `record.expand[field]` or the raw id; up to 3 (short) or 1000 (full), `+N` extra badge. |
| `password` | Password input (autocomplete new-password), value editable. | Fixed `••••••••`. |
| `geoPoint` | Two number inputs in a two-column row: Longitude (min -180 max 180) and Latitude (min -90 max 90), step any, placeholder `0`. Empty coordinate becomes 0; invalid/non-numeric input is not emitted. | `lon, lat` monospace with geo icon; empty `-`. |
| unknown type | Falls back to the text input/cell (`fallbackField`). | Text cell. |

### Relation picker modal

`RelationPickerModal` (`Select <collection name>`, size lg):

- Loads selected ids (deduplicated strings) in chunks of 100 by `id="..."||...` filter with `getFullList`, preserving the original id order and keeping placeholder `{id}` objects if a fetch fails.
- Lists records with `getList(page, 50, { filter: normalizeSearchFilter(search, collection), sort: collection.type === 'view' ? undefined : '-@rowid', skipTotal: 1 })`. Includes its own searchbar (`Search or filter...`). Scrolling within the list within 80 px of the bottom or clicking **Load more** appends the next 50 deduped records.
- Selected summary at the top shows `Selected (N of max)` and removable label badges (preserves order; note "Order is preserved." when multiple). For `maxSelect === 1` shows "Single selection: picking another record replaces the current choice."
- Clicking a record toggles it; single selection replaces, multiple selection caps at `maxSelect` by dropping the oldest entries. Footer **Set selection (N)** returns the selected records' ids and closes. It does not offer editing or creating related records.

### Drafts

Every 300 ms after form changes (when not loading and no pending draft alert), the editor saves a JSON draft in `localStorage` under `draft_<collectionId>_<recordId || ''>` when `hasChanges`, and removes it when clean. `buildDraft` stores editable non-autodate, non-password fields excluding `tokenKey` and `passwordConfirm`; for file fields it stores only existing string file names (not new `File` objects). If storage fails, the draft is deleted.

When opening a record, if a stored draft exists and differs from the current prepared form, a yellow alert appears: "The record has previous unsaved changes." with **Restore draft** (merges draft over original into the form, clears errors) and **Discard** (removes the draft). Drafts are removed on save, delete, reset form, duplicate, and confirmed close.

Closing the editor (`Close`, header X, backdrop, Escape):

- Blocked while loading or saving.
- If `hasChanges`, asks `You have unsaved changes. Do you really want to discard them?` (title "Discard changes", Yes "Discard", danger). Confirming removes the draft and closes; declining keeps the offcanvas open.

### Saving

The **Save** button shows `Create` or `Save changes` with a spinner while saving; disabled when `!canSave` (including while the editor is locked by `meta.hideControls`). It calls `save(false)`; the split dropdown contains **Save and continue (Ctrl+S)** (`save(true)`) and **Reset form** (disabled while saving or when no changes and not new; resets form to original with empty passwords, clears errors/json validity, removes draft, info toast "Form reset."). Footer **Close** is disabled while loading/saving.

`save(keepOpen)`:

1. Refuses while locked, saving/loading, or when editing without changes.
2. Blocks if any JSON field is currently invalid: sets errors `{<field>: {message: "Invalid JSON: <msg>"}}` and toasts `Invalid JSON data.`
3. Blocks mismatched auth passwords as described above.
4. Builds the payload with `buildSavePayload`: skips autodate fields, fields of type password, `tokenKey`, `password`, `passwordConfirm`; skips the primary key when updating; skips fields absent from the form; for files normalizes entries and omits empty file fields when creating; undefined values become `null` (JSON fields explicitly `null`); primary key omitted on create when empty. If either `password` or `passwordConfirm` is non-empty, sends both.
5. Sends `pb.collection(name).create(payload, { requestKey: null })` for new records (the SDK automatically switches to multipart when a `File` object is present) or `.update(id, payload, { requestKey: null })` for existing records.
6. On success removes drafts for previous/saved ids, re-prepares the saved record into original/form, clears json validity and sets `isNew=false`, toasts `Successfully created <collection> "<id>".` or `Successfully updated <collection> "<id>".`, calls the parent `onSaved(saved, wasNew, keepOpen)` (which refreshes the list and updates the `record` query param), and hides the editor unless `keepOpen`.
7. On error: sets field errors from `response.data` and shows error toast via `handleApiError` with fallback `Failed to save record.`

`Ctrl/Cmd+S` while the editor offcanvas is the topmost offcanvas and no `.modal.show` exists prevents default and calls `save(true)` ("Save and continue"); if unsaved changes keep it open.

## Impersonate modal

`RecordImpersonateModal` (`Generate nonrenewable auth token for <email or id>`, size lg) contains:

- Token duration (in seconds) number input (`min=0`, `step=1`), optional; help/placeholder show the collection's `authToken.duration` when present (`Leave empty to use the collection default (<N>s).`). Negative or non-numeric input shows toast `Token duration must be a non-negative number.`
- **Generate token** button calls the SDK `collection.impersonate(record.id, seconds, { requestKey: null })` (POST `/api/collections/<name>/impersonate/<id>` with `{duration}`). On success stores the new client's auth token, shows "Auth token generated." toast, displays the token in a green alert with a copy button, and SDK code tabs (**JS SDK** / **Dart SDK**, Bootstrap tabs, default JS) with literal templates using the API example URL (`getApiExampleURL`: `pb.baseURL`, or the page URL stripped at `/_/`, or the origin; `//localhost` replaced by `//127.0.0.1`):
  - JS SDK:
    ```js
    import PocketBase from 'pocketbase';

    const pb = new PocketBase('<baseURL>');

    // load the token into the store
    const token = '...';
    pb.authStore.save(token, null);
    ```
  - Dart SDK:
    ```dart
    import 'package:pocketbase/pocketbase.dart';

    final pb = PocketBase('<baseURL>');

    // load the token into the store
    final token = '...';
    pb.authStore.save(token, null);
    ```
- Footer: Close (disabled while loading) and **Generate new one** after a token exists (clears the token and resets to the JS SDK tab) or **Generate token** before. Errors use `handleApiError` with fallback `Failed to generate auth token.`

## Record preview modal (view collections)

`RecordPreviewModal` (`<collection> record preview`, size lg, scrollable):

- On open, preloads the passed record if it has an id, then fetches `getOne(id, { expand: relationExpandNames(collection) || undefined, requestKey: null })`; if `collection` or record id is missing it just shows the passed object or "No record data available." Errors toast `Failed to load record.` and close the modal.
- Shows a **Copy JSON** button copying the record with `expand` stripped (toast not shown; CopyButton feedback only).
- Renders a two-column table for every field in the collection except `password` (adds a synthetic `id` field if the collection has none). Rows show the field icon and name and the full cell renderer (`short={false}`, so expand/long content is shown in full).
- Footer **Close** and **Download JSON** (disabled until data loads), which downloads `<collectionName>_<recordId>.json` with `expand` removed.

## See also

- [Collections and the collection editor](collections.md)
- [Logs](logs.md)
- [Records](../concepts/records.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [Filter syntax](../concepts/filter-syntax.md)
- [Records API](../api/records.md)
- [Record auth API](../api/auth.md)
- [Files and thumbnails](../concepts/files-and-thumbnails.md)
