# Collections and the collection editor

Source: `ui/src/pages/collections/CollectionsPage.jsx`, `ui/src/pages/collections/CollectionsSidebar.jsx`, `ui/src/pages/collections/editor/CollectionEditor.jsx`, `ui/src/pages/collections/editor/useCollectionEditor.js`, `ui/src/pages/collections/editor/utils.js`, `ui/src/pages/collections/editor/FieldsTab.jsx`, `ui/src/pages/collections/editor/FieldCard.jsx`, `ui/src/pages/collections/editor/ApiRulesTab.jsx`, `ui/src/pages/collections/editor/AuthOptionsTab.jsx`, `ui/src/pages/collections/editor/PasswordAuthSection.jsx`, `ui/src/pages/collections/editor/OAuth2Section.jsx`, `ui/src/pages/collections/editor/ProviderPickerModal.jsx`, `ui/src/pages/collections/editor/ProviderSettingsModal.jsx`, `ui/src/pages/collections/editor/AppleSecretModal.jsx`, `ui/src/pages/collections/editor/providerConfig.js`, `ui/src/pages/collections/editor/OtpSection.jsx`, `ui/src/pages/collections/editor/MfaSection.jsx`, `ui/src/pages/collections/editor/TokenOptionsSection.jsx`, `ui/src/pages/collections/editor/EmailTemplatesSection.jsx`, `ui/src/pages/collections/editor/ViewQueryTab.jsx`, `ui/src/pages/collections/editor/IndexesTab.jsx`, `ui/src/pages/collections/editor/IndexModal.jsx`, `ui/src/pages/collections/editor/EditorFooter.jsx`, `ui/src/pages/collections/editor/ConfirmNameModal.jsx`, `ui/src/pages/collections/editor/authDefaults.js`, `ui/src/pages/collections/editor/CollapsibleCard.jsx`, `ui/src/pages/collections/apiPreview/ApiPreviewModal.jsx`, `ui/src/pages/collections/apiPreview/components.jsx`, `ui/src/pages/collections/apiPreview/docsUtils.js`, `ui/src/pages/collections/apiPreview/docs*.jsx`, `ui/src/fields/options/`

The Collections screen is the landing page of the dashboard (`#/collections`). It hosts the collection sidebar, the selected collection's records table (documented in [Records](records.md)), and the collection editor offcanvas. The collection editor creates and edits base, auth and view collections, including fields, API rules, indexes, view queries and auth options.

## Page state and URL query parameters

`CollectionsPage` reads four query parameters from the hash URL and keeps them in sync using `replace` history updates except when switching collections (which pushes a history entry):

| Parameter | Meaning |
|---|---|
| `collection` | Collection name or id |
| `filter` | Records search/filter string; empty values are removed from the URL |
| `sort` | Records sort string; empty values are removed |
| `record` | Existing record id to open in the record editor (base/auth) or preview modal (view) |

The active collection is resolved in this order: `collection` query param (matched by id or name), `localStorage.pbLastActiveCollection` (id or name), the context's active collection, then the first collection in the sorted list. Whenever a collection resolves, the page sets `document.title` to its name (or `Collections`), replaces the `collection` query param with the resolved name, calls the context's `setActiveCollection(id)` and stores the id in `pbLastActiveCollection`.

Changing collection via the sidebar updates `collection` to the collection name, clears `filter`, `sort` and `record`, sets the context active collection and last-active id, closes the sidebar on narrow screens, and closes any open record editor/preview. Switching collections in `resolved.id` also closes editor/preview.

`record` query handling: when a `record` param appears and neither editor nor preview is open, it opens the preview for view collections and the editor for other collections. The same `collectionId:recordId` key is not re-opened after the modal was dismissed or saved/deleted until the `record` param is cleared. Opening a record sets `record=<id>`; closing clears it. Saving with "keep open" updates `record` to the saved id; otherwise it clears it. Deleting closes the editor and clears it. Refreshing records increments a `refreshKey` passed to the records table.

## Sidebar

`CollectionsSidebar` contains:

- A search input (`Search collections...`) that filters case- and whitespace-insensitively over each collection's `name`, `id` and `type`; a clear button appears while text is present. Empty result shows "No collections found." and a "Clear search" button.
- Sections: **Pinned** (if any pinned ids match the filter), **Others** (when pins exist) or **Collections** (when no pins exist), and a collapsible **System** `<details>` section (system flag or name starting with `_`). System is automatically opened when the active collection is a system collection; the open/closed state is remembered in component state while no search is active, and search forces it open. Clicking its summary toggles it when search is empty.
- Each collection item has a type icon (`bi-people` auth, `bi-table` view, `bi-folder2` base), name, and a warning icon when an auth collection has `oauth2.enabled` but an empty `oauth2.providers` array (title "OAuth2 is enabled but no providers are configured"). A pin button toggles the id in `localStorage.pbPinnedCollections` (JSON array of ids); pinned items show `bi-pin-angle-fill`.
- Clicking an item selects it. Middle-clicking (`button === 1`) opens `#/collections?collection=<encoded name>` in a new tab.
- The active item is scrolled into view (`scrollIntoView({block: 'nearest'})`). When 12 or more collections are visible the list gets the `.compact` class (smaller row padding/font).
- The bottom "New collection" button calls the new-collection action. Its wrapper has the classes `sidebar-content new-collection`, so `hideControls.css` hides it when `meta.hideControls` is enabled.
- CSS: on viewports `≤ 1000px` the sidebar becomes a fixed off-canvas panel (top 57px) toggled by the hamburger button in the page header; it closes when selecting a collection.

## Page header and records integration

The header shows "Collections" (with `/ <active name>` when a collection is selected), the type icon, the collection name and a type badge. Controls:

- Sidebar toggle button (`aria-label="Toggle collections sidebar"`).
- When a collection is selected: **Refresh records** button (`bi-arrow-clockwise`, title "Refresh records").
- **Edit collection** button with gear icon and class `btn-collection-settings`; disabled when no collection is resolved. Hidden by `hideControls.css` when `meta.hideControls` is on.
- **New record** primary button; hidden for view collections.
- When a collection is selected: the records search bar (history dropdown, search input, submit/clear controls) documented in [Records](records.md).

Loading collections with none loaded shows a full-page "Loading collections..." loader. If no collection exists, the body shows "No collections found." with a "New collection" button (class `new-collection`, hidden when `meta.hideControls` is on). Otherwise it renders `RecordsList` keyed by collection id.

When `meta.hideControls` is enabled the app shell gets the `hide-controls` class (see [Overview](overview.md)); `hideControls.css` hides the **Edit collection** and "New collection" buttons so collections cannot be created or updated from the dashboard UI. The server does not enforce `meta.hideControls` itself (it is a UI safety option, matching PocketBase).

## API preview modal

The header's **API preview** button (`bi-code-slash`, class `nb-api-preview-btn`) opens a modal with the generated API documentation for the active collection (`ApiPreviewModal` in `ui/src/pages/collections/apiPreview/`). The modal has a left sidebar of endpoint tabs and a scrollable content pane; the content header shows `<tab> (<collection name>)` with a close button. Opening increments a session key so every open starts on **List/Search**; switching collections closes the modal.

Sidebar tabs depend on the collection type:

- Every collection: **List/Search**, **View**.
- Base and auth collections (`type !== "view"`): **Create**, **Update**, **Delete**, **Realtime**, **Batch**.
- Auth collections: a separator, then **List auth methods**, **Auth with password**, **Auth with OAuth2** (omitted for `_superusers`), **Auth with OTP**, **Auth refresh**, **Verification** (omitted for `_superusers`), **Password reset**, **Email change**. Password, OAuth2 and OTP tabs are shown disabled with the tooltip "Not enabled for the collection" unless the collection enables `passwordAuth.enabled`, `oauth2.enabled` or `otp.enabled`.

Each tab renders the same structure as PocketBase's API preview:

- A description and SDK snippets in **JS SDK / Dart SDK / curl** sub-tabs. The selected SDK tab is remembered in `localStorage.pbLastSDK`; the JS and Dart tabs link to the official SDK docs.
- An **API details** alert with the HTTP method badge (GET info, POST success, PATCH warning, DELETE danger), the endpoint path, and "Requires superuser Authorization:TOKEN header" when the relevant rule (`listRule`, `viewRule`, `createRule`, `updateRule` or `deleteRule`) is `null`. Auth refresh and request-email-change also note the required `Authorization:TOKEN` header.
- Parameter tables (path/body/query) with types, required/optional markers, per-field type descriptions and links, plus expandable filter-syntax, `expand` and `fields` helpers.
- **Example responses** tabs per status code (`200`, `204`, `400`, `401`, `403`, `404`, `429`) with generated dummy records/values per field type: random id for primary keys, "example text", rich-editor lorem ipsum, `123.456`, random bool, `test_<digits>@example.com`, `https://example.com`, current UTC datetime, file names or `new File(...)` placeholders in submit snippets, relation IDs, select choices, `{"example":123}` JSON and `{lon:0,lat:0}` geo points. Hidden fields (including system `password`/`tokenKey`) are omitted; unknown types fall back to `"[[DATA]]"`.

The **Create** and **Update** tabs generate a complete example body from the collection fields (`fullDummyPayload`): the JS snippet shows JSON with raw `new File(...)` placeholders, the Dart snippet keeps only primitives/arrays, and auth collections add `password`/`passwordConfirm`, `oldPassword` on update, and the optional verification request note. The **List auth methods** tab calls `pb.collection(name).listAuthMethods()` live and shows the real JSON response. Snippet base URLs come from `getApiExampleURL()`: `pb.baseURL` when it is absolute (e.g. `VITE_BACKEND_URL`), otherwise the current origin (or the path before `/_/` when hosted under a subpath), with `//localhost` rewritten to `//127.0.0.1`.

## Collection editor offcanvas

The editor is an end-placed offcanvas (`width: min(980px, 100vw)`, class `nb-collection-editor`) shared by create and edit. Its title is "Create collection" or "Edit <name> collection".

### Header and tabs

- **Name** input: label `Name` (plus `(system)` for system collections), help "Unique collection name used in the API routes." Input is monospace, required, autocomplete off, spellcheck off; disabled when editing an existing system collection. Every change is passed through `slugifyName`: Cyrillic transliteration table, NFKD diacritic removal, whitespace to `_`, and removal of characters outside `[A-Za-z0-9_]`. New collections auto-focus this input after 200 ms when empty.
- **Type** dropdown: "Base collection", "Auth collection", "View collection"; disabled once the collection exists (`!isNew || saving`). Editing shows help "The collection type cannot be changed after creation."
- Tabs are generated from the draft type and errors:
  - Base: **Fields** (badge = non-deleted field count), **API Rules**, **Indexes** (badge = index count).
  - Auth: same plus **Options** after API Rules.
  - View: **Query**, **API Rules** (no Fields/Indexes/Options).
  - Each tab shows a red error icon when errors exist for its area. Error mapping: `fields`, rule keys, auth option keys, `indexes`, or `viewQuery`/view `fields`. If the current tab has no error after a failed save, the first errored tab is selected.

### Draft lifecycle

- New collections start from the server scaffolds (`GET /api/collections/meta/scaffolds`, loaded at login) with a fallback scaffold if missing. The scaffold's `id`, `name`, `system`, `created`, `updated` are cleared; for base/auth collections `created` (`onCreate: true`) and `updated` (`onCreate: true, onUpdate: true`) autodate fields are appended if not already present; auth scaffold unique index names get a fresh random 10-character suffix so multiple new auth collections do not reuse index names. View scaffolds have empty fields/indexes and empty `viewQuery`.
- Editing loads a deep clone of the collection and attaches internal `__key` identifiers to fields for React keys/drag state.
- `hasChanges` compares JSON of the serialized draft (stripping internal `__*` keys and `@ToDelete` fields) against the initial baseline. Save is disabled when saving or when editing with no changes.
- Switching type is only allowed for new collections. It starts from the target scaffold, keeps the name and list/view/create/update/delete rules (view forces create/update/delete to `null`), merges non-system fields from the current draft, adds missing `created`/`updated`, recomputes indexes for existing fields, and clears fields/indexes/view query for view. Errors are cleared and the first tab of the new type is selected (`fields` or `query`).
- Closing with unsaved changes confirms "You have unsaved changes. Do you really want to discard them?" (Discard/No). Declining keeps the offcanvas open (the editor forces it back open if Bootstrap had hidden it). Saving is blocked while `saving`.

### Fields tab

Toolbar: "Fields (N)", hint "Drag the handle or use the arrows to reorder. Click a field to edit its options.", and a **New field** dropdown listing all 14 types:

`Plain text` (`text`), `Rich editor` (`editor`), `Number` (`number`), `Bool` (`bool`), `Email` (`email`), `URL` (`url`), `Datetime` (`date`), `Autodate` (`autodate`), `File` (`file`), `Relation` (`relation`), `Select` (`select`), `JSON` (`json`), `Geo point` (`geoPoint`), `Password` (`password`).

Adding a field creates a unique name (`<type>`, `<type>2`, ...) and defaults, inserts autodate fields at the end and other types after the last non-autodate field, opens and focuses the new card. Errors under `errors.fields` open the failing field cards.

A field card shows a drag handle (HTML5 drag/drop reorder; drop on another card moves the field there), expand/collapse chevron, type icon, name input, and actions:

| Action / indicator | Behavior |
|---|---|
| Name input | Monospace; changes are slugified. Disabled for `@ToDelete` fields and system fields. Renaming updates index definitions and `passwordAuth.identityFields` entries that referenced the old name (when not used by another field), and shows "Original field name: <old>" under an expanded edited field. |
| Error icon | Shown when `errors.fields.<index>` exists. |
| Move up/down | Disabled at first/last position. |
| Duplicate | Available for non-system, non-password fields. Creates a copy with `id: ""`, `system: false`, `primaryKey: false`, name `<name>_copy` made unique, inserted right after the original; opens/focuses it. |
| Delete | Available for non-system fields. Unsaved fields are removed immediately. Saved fields are marked `@ToDelete` (red border, "Deleted" badge, name restored to the original name) and can be restored with **Restore**. |
| Deleted badge / Restore | Shown for fields marked for deletion; Restore removes the deletion mark. |

Expanded options (not for deleted fields):

- **Required** switch: hidden for autodate fields; locked for `id` and for auth system `password`/`tokenKey`.
- **Hidden** switch: locked for `id`, password fields, and auth system `password`, `tokenKey`, `email`. Turning Hidden on while Presentable is on shows info toast "The field cannot be presentable if hidden." and also disables Presentable.
- **Presentable** switch: disabled when the field is hidden or is a password field.
- Help text textarea (not shown for autodate): "Optional help text shown below the field in the record form."
- A divider and `<Type label> options` section for the per-type option panel below. `Bool` and `GeoPoint` show "No additional options." Their option components return `null`, and `FieldCard` renders that fallback text.

Per-type option panels:

| Field type | Options rendered |
|---|---|
| `text` | `min` number (min 0; help "Minimum number of characters (0 = no limit)."), `max` number (min 0; help "Maximum number of characters (0 = default 5000)."), `pattern` text (help optional regex), `autogeneratePattern` text (placeholder `[a-z0-9]{15}`). Keep `primaryKey` option in existing data; new text fields default `primaryKey: false`. |
| `editor` | `maxSize` number (0 = default ~5MB), `convertURLs` toggle labeled "Strip URLs domain". |
| `number` | `min` nullable number ("No min limit"), `max` nullable number ("No max limit"), `onlyInt` toggle "No decimals (integer only)". |
| `bool` | None (renders "No additional options."). |
| `email` / `url` | `onlyDomains` and `exceptDomains` tag inputs. Filling one disables the other; help notes they cannot be used together. |
| `date` | `min` and `max` `datetime-local` inputs with step 1, labeled "(Local)", converted between local time and UTC API strings (`toISOString().replace('T', ' ')`). |
| `autodate` | `onCreate` select labeled "Auto set on" with options Create, Update, Create/Update. Locked for system autodate fields with an id; help "System autodate settings cannot be changed." |
| `select` | Selection Single/Multiple; when multiple, `maxSelect` number (min 2, max = values length when values exist; switching to multiple sets `maxSelect` to `max(values.length, 2)`); `values` tag input ("Add choices..." comma/Enter separated). Adding values clamps `maxSelect` to values length if it became larger. |
| `json` | `maxSize` number (0 = default ~1MB) and a collapsible "String value normalizations" note. |
| `file` | Selection Single/Multiple; when multiple, `maxSelect` number (min 2; switching to multiple sets `maxSelect` to `max(maxSelect, 10)`); `maxSize` bytes per file (0 = default ~5MB); `thumbs` tag input placeholder `50x50, 480x720` with format help (`WxH`, `WxHt`, `WxHb`, `WxHf`, `0xH`, `Wx0`); `mimeTypes` tag input with a **Presets** dropdown adding image/document/video/archive MIME lists; `protected` toggle ("Protected files are accessible only with a valid file token or through a custom API rule."). |
| `relation` | `collectionId` select of target collections sorted by name, excluding view targets unless the current collection is a view; placeholder "Select collection*"; disabled for existing fields (help explains target cannot be changed). Selection Single/Multiple (`minSelect: 0` when switched to single; `maxSelect` defaults to 10 when switching to multiple). Multiple shows `maxSelect` (min 2; clamps `minSelect` down if needed) and `minSelect` (min 0, max `maxSelect`; raises `maxSelect` if min exceeds it). `cascadeDelete` select False/True. |
| `password` | `min` and `max` 0–71 (help says 0-71), `cost` 0–31 (0 = default 10), `pattern` text. |
| `geoPoint` | None (renders "No additional options."). |

Field defaults used when adding a field (`FIELD_DEFAULTS`): `text` `{min:0,max:0,pattern:"",autogeneratePattern:"",primaryKey:false}`, `editor` `{maxSize:0,convertURLs:false}`, `number` `{min:null,max:null,onlyInt:false}`, `bool` `{}`, `email`/`url` `{exceptDomains:[],onlyDomains:[]}`, `date` `{min:"",max:""}`, `autodate` `{onCreate:true,onUpdate:false}`, `file` `{maxSelect:1,maxSize:0,mimeTypes:[],thumbs:[],protected:false}`, `relation` `{collectionId:"",cascadeDelete:false,minSelect:0,maxSelect:1}`, `select` `{values:[],maxSelect:1}`, `json` `{maxSize:0}`, `geoPoint` `{}`, `password` `{min:0,max:0,cost:0,pattern:""}`. Non-autodate new fields also start with `required:false`, `help:""`, `hidden:false`, `presentable:false`, `system:false`, `id:""`.

When saving, deleted fields are excluded from `fields` before sending; field validation error indices from the server are remapped to the original draft indices so errors stay attached to the right cards. Save sends the whole serialized collection; existing fields keep their ids, new fields are sent with an empty `id` string and the server assigns ids (and for a new collection an empty collection `id` is omitted so the server generates it).

### API Rules tab

- Intro text links to the PocketBase rules documentation; a **Show available fields** button toggles an alert listing:
  - Record fields: all non-deleted draft fields except password fields (or "No fields").
  - Request/collection identifiers: `@request.method`, `@request.context`, `@request.headers.*`, `@request.query.*`, `@request.body.*`, `@request.auth.*`, `@collection.ANY_COLLECTION_NAME.*`.
  - An example rule using the first date/autodate field if present: `@request.auth.id != "" && <field> > "2022-01-01 00:00:00.000Z"`, otherwise `@request.auth.id != ""`.
- When editing a system collection, a blue info alert says "System collection rules cannot be changed." and all rule inputs are disabled.
- Rule fields use `RuleInput` (locked `null` = superusers only, `""` = public):
  - **List/Search rule** (`listRule`, default `null` unless existing value, placeholder "Leave empty to grant everyone access...")
  - **View rule** (`viewRule`)
  - Non-view only: **Create rule** (`createRule`), **Update rule** (`updateRule`; help says main fields hold old values, use `@request.body.*` for submitted values), **Delete rule** (`deleteRule`).
- Auth collections show an expandable "Additional auth collection rules" section, initially expanded only if `manageRule !== null` or `authRule !== ""`:
  - **Authentication rule** (`authRule`): defaults to `""` when missing; nullable; placeholder `e.g. verified = true`; help explains it limits authentication and locking it disables auth entirely.
  - **Manage rule** (`manageRule`): nullable; placeholder "Leave empty to disable superuser-like management..."; help explains it grants superuser-like management.
  - View collections have no auth rules.

### Auth Options tab (auth collections only)

Options are shown in collapsible cards (`CollapsibleCard`), with status text and error icon; cards with errors open automatically. Missing sub-objects are merged over the defaults in `authDefaults.js`.

Top-level:

- **Send email alert for new logins** toggle (`authAlert.enabled`, default `true`).

**Identity / Password** card (default open, status Enabled/Disabled):

- `passwordAuth.enabled` toggle "Enable" (default `true`). Enabling with no identity fields sets `identityFields` to `["email"]`.
- Identity fields checkbox list: `email` plus every non-deleted, non-hidden field (other than `email`) that has a single-column UNIQUE index in `collection.indexes` parsed from the SQL, plus any already-selected identity fields. Help: "Only non-hidden fields with a UNIQUE index constraint can be selected. At least one identity field is required when password auth is enabled."

**OAuth2** card (hidden for `_superusers`; status Enabled/Disabled):

- `oauth2.enabled` toggle "Enable".
- Providers header with count and **Add provider** button.
- Empty list message: "No OAuth2 providers configured."
- Provider cards show logo (inline SVG data URI or generic badge icon), display name (provider metadata or config), monospace provider name and client id if present, error text when `errors.oauth2.providers.<i>` exists. Buttons: move up/down (only when more than one provider), settings gear, remove trash (confirm `Do you really want to remove provider "<name>"?`, Yes/Remove danger).
- Adding the first provider automatically sets `oauth2.enabled = true`; removing the last provider sets it to `false`.
- **Provider picker modal** (`Select OAuth2 provider`, size lg): search input filtering by normalized name/display name; grid of provider cards from `GET /api/collections/meta/oauth2-providers`, excluding providers already configured; clicking picks the provider and closes. Empty state "No providers found." with Clear search.
- **Provider settings modal** with heading display name + `(name)` when different, footer Cancel / **Set provider config**. Local validation (errors in a red alert):
  - Client ID is required; client secret is required for a new provider or when the existing config had a `clientSecret` property; editing with an omitted/redacted secret allows leaving it empty to keep the existing secret (placeholder `••••••••`).
  - OIDC providers (`oidc`, `oidc2`, `oidc3`, or `oidc<N>`): require display name, auth URL, token URL; "Fetch user info from" select: `ID Token` or `User info URL`. In user-info mode `userInfoURL` is required and `extra` is set to `null`. In ID-token mode `userInfoURL` is cleared, `extra.jwksURL` is trimmed, and `extra.issuers` is split on commas into an array. Shared OIDC fields include `pkce` toggle "Support PKCE" (checked unless `pkce === false`). New OIDC defaults: displayName from provider metadata or `OIDC`, `pkce: true`, empty endpoints/extra.
  - Microsoft: auth URL and token URL required (default `https://login.microsoftonline.com/common/oauth2/v2.0/authorize` and `.../token`); "Extract email from" select maps `extra.idTokenEmailClaim` to `""` (Graph API mail field, default), `email`, `email_and_xms_edov`, `verified_primary_email`, or `any_verified`.
  - Self-hosted GitLab/Gitea and Mailcow show endpoint fields (Auth URL, Token URL, User info URL); Mailcow requires all three (local error "All provider endpoints are required for mailcow.") and fields are marked required.
  - Lark/Feishu: info alert says Lark and Feishu use the Union ID and cannot be mixed in the same app. Site select (Lark International / Feishu China) rewrites all three endpoint URLs from `LARK_SITES`. New Lark defaults to Lark international URLs.
  - Apple: a **Generate secret** button opens the **Generate Apple client secret** modal (`AppleSecretModal`) with fields **Client ID**, **Team ID**, **Key ID**, **Duration (in seconds)** (number min 0, max/default 15777000, step 1, help `Max 15777000 seconds (~6 months).`), and **Private key** (textarea, 8 rows, monospace, required, placeholder `-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----`, help "The key is not stored on the server and it is used only for generating the signed JWT."). Submitting calls `pb.settings.generateAppleClientSecret(clientId, teamId, keyId, privateKey.trim(), duration)` (`POST /api/settings/apple/generate-client-secret` with `{clientId,teamId,keyId,privateKey,duration}`, returning `{secret}`), disables closing/submitting while in flight, toasts `Successfully generated client secret.`, sets the provider's `clientSecret` to the returned secret and closes. A 400 response's field errors are shown under the matching fields plus the API error toast; closing is blocked while submitting. New Apple providers no longer rely on a paste-a-secret note.
  - Common fields: Display name, Client ID, Client secret (password input; clearing the input stores `""` when the initial config had a `clientSecret` property, or deletes the property when it did not).
- Collapsible **Optional users create fields mapping**: selects for OAuth2 full name, avatar, id and username with `Auto` (`""`) or existing field names. `name`/`id`/`username` candidates are fields of type `text`, `editor`, `url`, `email`, `json`; `avatarURL` also allows `file`. Fields named `id`, `email`, `emailVisibility`, `verified`, `tokenKey`, `password` are excluded.

**One-time password (OTP)** card:

- `otp.enabled` toggle "Enable"; a note is shown for `_superusers`: "Superusers can have OTP only as part of Two-factor authentication."
- `otp.duration` number min 1 required, help "How long an OTP code remains valid (min 10 seconds)."
- `otp.length` number min 1 required, help "Number of characters in the generated OTP code."
- For `_superusers`, changing OTP enabled also sets `mfa.enabled` to the same value (and changing MFA enabled sets `otp.enabled` to the same value).

**Multi-factor authentication (MFA)** card:

- Info alert explaining MFA requires at least two different auth methods.
- `mfa.enabled` toggle "Enable".
- `mfa.duration` number min 1 required, help "How long the MFA session remains valid (min 10 seconds)."
- `mfa.rule` uses `RuleInput` with `nullable={false}` (no lock button), default `""`, placeholder "Leave empty to require MFA for everyone", help "Optional rule limiting which records must use MFA, e.g. email != ''." Kept as a string even when empty.

**Mail templates** section: five collapsible cards with placeholder chips (each with a copy button), a required Subject input, and a required HTML Body textarea (8 rows, monospace). Templates: `verificationTemplate`, `resetPasswordTemplate`, `confirmEmailChangeTemplate`, `otp.emailTemplate` (`otp.emailTemplate` stored under `otp.emailTemplate`), `authAlert.emailTemplate` (stored under `authAlert.emailTemplate`). Placeholders shown: `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`, `{TOKEN}` for verification/reset/confirm-email; plus `{OTP}`, `{OTP_ID}` for OTP; `{ALERT_INFO}` for login alert (with `{APP_NAME}`, `{APP_URL}`, `{RECORD:*}`). Defaults match `DEFAULT_AUTH_TEMPLATES` in `authDefaults.js`. The form shows defaults when a template is absent rather than writing them until edited.

**Other → Token options** card:

- Token keys: `authToken`, `verificationToken`, `passwordResetToken`, `emailChangeToken`, `fileToken`; `_superusers` shows only `authToken`, `passwordResetToken`, `fileToken`.
- Each has a number input `<label> duration (in seconds)` (`Auth`, `Email verification`, `Password reset`, `Email change`, `Protected file`), min 1, help "Duration in seconds (min 10 seconds)." Defaults: `authToken` 432000, `verificationToken` 86400, `passwordResetToken` 1800, `emailChangeToken` 1800, `fileToken` 180.
- A link-style button toggles secret invalidation: when no secret exists it generates a random 50-character alphanumeric `secret`; when a secret exists it removes `secret` from the config and changes the label to "All previously issued tokens will be invalidated on save (click to undo)". The server also rotates the `authToken` secret when `authRule` changes (see [Collections](../concepts/collections.md)).

### View Query tab (view collections)

- Intro text: "View collections are read-only and their fields are inferred automatically from the query." A **Query caveats** toggle shows five caveats: no wildcard `*` columns, query needs a unique id column (or `(ROW_NUMBER() OVER()) as id`), aliases must be valid field names, combined/multi-spaced expressions need parentheses, `UNION` queries supported if wrapped as a subquery.
- **Select query** field (`viewQuery`): monospace textarea, 8 rows, required, placeholder `SELECT id, title, created\nFROM posts\nWHERE published = 1`, help explains automatic field inference. A status icon beside the label shows a spinner while testing, a red icon with the error tooltip, or a green check when the query succeeded.
- Typing is debounced 250 ms and calls `pb.collections.dryRunViewQuery(query, { requestKey: 'collectionEditor.dryRunView' })` (a POST to `/api/collections/meta/dry-run-view`). Cleanup cancels the pending request. Errors (unless aborted/401) set the error text; 401 triggers global auth redirect.
- **Inferred fields (read-only)** card lists inferred fields from the dry-run result (`result.fields`), falling back to the draft's fields; each row shows the field type icon, name, type label and `PK` badge for primary keys. Otherwise shows "No fields inferred yet. Enter a valid query to see the inferred fields."
- **Sample output** shows a loading spinner while testing, a red alert with the error text on failure, or a JSON `CodeBlock` (max height 260) of `result.sample`; an empty sample shows "Query executed successfully, but no sample records were returned." Before a result it says "Provide a valid query to preview sample records."

### Indexes tab

- Header "Unique constraints and indexes (N)", hint "Manage the collection SQL indexes and unique constraints.", and **New index** button.
- Empty state "No indexes" with a New index button.
- Each index row shows the SQL in monospace (clickable to edit), a parsed summary (`Unique index` or `Index` on comma-separated column names, or "Custom index expression" when parsing fails), edit pencil, delete trash (confirm "Do you really want to remove the selected index from the collection?" Yes/Remove; removes locally), and an inline error for `indexes.<i>`.
- **Index modal** (`Create index` / `Update index`, size lg):
  - **Unique** toggle. Help: "A unique index prevents duplicate values and is required for auth identity fields."
  - **Columns** button list of all non-deleted fields; clicking toggles a column in the SQL. If all columns are removed, SQL is cleared.
  - **Index expression** textarea (error name `indexes.<i>` for editing or `indexes.<existing length>` for new) with help "Raw SQL CREATE INDEX statement. The table name is automatically normalized on save." Placeholder example uses backticked collection/table.
  - When the SQL matches the parser regex, toggling Unique/columns rebuilds it with `CREATE [UNIQUE] INDEX [IF NOT EXISTS] \`name\` ON \`table\` (...)`; for multi-column indexes columns are placed one per line with two-space indentation. New index names are generated as `idx_<column names joined by _>_<collection slug>` truncated to 55 characters, deduplicated against existing index names with `_2`, `_3`, ... suffixes. Expression columns containing `(` or whitespace are left unquoted; plain identifiers are wrapped in backticks. `COLLATE` and `ASC`/`DESC` from an existing SQL are preserved.
  - If the SQL is non-empty but not parseable as a standard CREATE INDEX, a yellow warning says "The expression could not be parsed as a standard CREATE INDEX statement." Parsed SQL shows a summary line.
  - Footer: Delete (only when editing an existing index; asks the same confirmation), Cancel, **Set index** enabled only when the SQL is non-empty and parses with at least one column. Saving writes the trimmed SQL into the draft indexes (no server call until collection save).

### Footer and collection actions

The footer (`EditorFooter`) is left-to-right: **Close**, optionally "Unsaved changes", a red warning icon with raw errors JSON in its tooltip when errors exist, then **More** dropdown, then **Save**.

**More** items:

- `Save and continue (Ctrl+S)` (disabled when saving cannot save)
- `Reset form` (disabled while saving)
- `Copy JSON` (copies the serialized draft JSON and toasts "Collection copied to clipboard!" or "Failed to copy collection JSON.")
- `Duplicate` (only when editing an existing collection): confirms discarding changes if dirty, then creates a new unsaved draft based on the baseline with name `<name>_duplicate` (made unique with `_2`, ...), empty id, system false, empty field ids, index names rewritten with a random 3-character suffix and table name set to the new name, and shows info toast `Created a new collection draft from "<name>".`
- `Truncate records...` (existing, non-view): opens `ConfirmNameModal` titled "Truncate collection" with warning text, the exact collection name in a code chip with copy button, an input labeled `Type "<name>" to confirm`, Cancel and red **Truncate** button enabled only when the typed text exactly equals the baseline/draft name. Enter in the input confirms. The modal is static and does not close on Escape/backdrop. Confirming calls `pb.collections.truncate(target, { requestKey: 'collectionEditor.truncate' })`, toasts success, reloads collections; errors are toasted (401 redirects via `clearAuthAndRedirect`).
- `Delete collection...` (existing, non-system): same confirmation modal titled "Delete collection" with warning "Delete collection <name> and all its records? This action cannot be undone." and red **Delete** button. Calls `pb.collections.delete(target, { requestKey: 'collectionEditor.delete' })`, removes from context, calls the parent's `onDeleted` (which reloads collections, clears active/last-active if needed and closes the editor), toasts success.

**Save** sends `pb.collections.create(payload, { requestKey: 'collectionEditor.save' })` for a new collection or `pb.collections.update(originalId, payload, ...)` for an existing one. On success it updates the draft/baseline/original id, updates context via `addOrUpdateCollection`, calls `onSaved(saved)` (parent reloads collections, sets active collection and clears filter/sort/record), shows success toast, and closes when saved with the main Save button. Payload error data is remapped and shown with a toast; validation errors switch to an errored tab.

**Keyboard shortcuts**

- `Ctrl/Cmd+S` while the editor is open and no `.modal.show` is present prevents the default, blurs the active element, and saves with `close: false` ("Save and continue").
- The ConfirmNameModal and standard Confirm modal do not close via Escape/backdrop where configured.

## See also

- [Records](records.md)
- [Developing the dashboard](development.md)
- [Collections](../concepts/collections.md)
- [Fields (all 14 types)](../concepts/fields.md)
- [API rules](../concepts/api-rules.md)
- [Collections API](../api/collections.md)
- [Compatibility with PocketBase](../internals/compatibility.md)
