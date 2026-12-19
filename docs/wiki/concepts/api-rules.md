# API rules
Source: `src/coronet/core/resolver.nim`, `src/coronet/core/collections.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/apis/records_auth.nim`, `src/coronet/core/records.nim`

API rules are filter expressions stored on collections that decide whether a request may list/view/create/update/delete a record, whether an auth record may authenticate, and whether a manager/MFA rule applies. Rules use the same expression language as the `filter` query parameter (see [Filter syntax](filter-syntax.md)), evaluated with access to the current record's fields, related fields, `@request.*`, and `@collection.*`.

## Rule fields

| Rule | Collection type | Default | Meaning |
|---|---|---|---|
| `listRule` | all | `null` (superuser-only) | Filters which records are returned by list/search endpoints. |
| `viewRule` | all | `null` (superuser-only) | Restricts which single records may be viewed (and which protected files may be downloaded). |
| `createRule` | base/auth | `null` (superuser-only) | Rule evaluated against the record being created. |
| `updateRule` | base/auth | `null` (superuser-only) | Rule evaluated against the existing record being updated (with the new request body available). |
| `deleteRule` | base/auth | `null` (superuser-only) | Restricts which records may be deleted. |
| `authRule` | auth | `""` (public) | Restricts which auth records may complete authentication (password, OAuth2, OTP, refresh, etc.). `null` disables authentication for non-superuser requests. |
| `manageRule` | auth | `null` | Grants manager-level form/email-visibility privileges to records matching the rule. `null` = disabled; `""` is **invalid** at collection save. |
| `mfa.rule` | auth (`authOptions.mfa`) | `""` | When MFA is enabled, records matching this rule require MFA; non-matching records skip MFA. Empty = MFA applies to all. |

Rule values have three distinct states:

- **`null` (Option none):** no one except a superuser may perform the action. For record endpoints a non-superuser gets `403` `Only superusers can perform this action.`.
- **`""` (empty string):** public — everyone (including guests) may perform the action, subject to record existence for view/update/delete. For list, all records are eligible.
- **Non-empty expression:** the filter expression must evaluate true for the record/request. An unknown field or syntax error in the rule fails collection validation.

View collections must keep `createRule`, `updateRule`, and `deleteRule` null (`validation_nil`: `Must be blank.`).

## Request data available to rules

Rules are compiled by `RecordFieldResolver` with `allowHiddenFields = true` (rules may reference hidden fields, relations, JSON paths, etc.). The request info supplied to rules contains:

| Path | Value |
|---|---|
| `@request.context` | Request context string: `default`, `password`, `otp`, `oauth2`, `realtime`, `protectedFile`, `expand` (during record expansion), or `batch` (batch sub-requests). |
| `@request.method` | HTTP method (e.g. `GET`, `POST`; uppercased for real requests). |
| `@request.query.<name>` | First value of the query parameter as a string (nested paths into strings resolve to `NULL`). |
| `@request.headers.<name>` | Header value; header names are lowercased and `-` is replaced with `_` (e.g. `X-Test` → `x_test`). |
| `@request.body.<path>` | Parsed submitted body. On record create/update this is the processed body: modifiers resolved to base fields, hidden fields removed for non-superusers, file uploads represented by generated file names, unknown keys retained. On other endpoints it is the parsed JSON/form body (multipart file fields as filenames). Nested object/array paths are supported. |
| `@request.auth.*` | Current authenticated record, or `NULL` for guests. Exact plain paths `@request.auth.id`, `.collectionId`, `.collectionName`, `.email`, `.emailVisibility`, `.verified` are resolved statically from the auth record export (email is always available here, regardless of `emailVisibility`; `password` and `tokenKey` are never included). Other `@request.auth.<path>` paths join the auth collection row by id and resolve its fields and relations normally. |

`@request.*` and `@collection.*` details, modifiers (`:lower`, `:isset`, `:changed`, etc.), and body-field behavior are documented in [Filter syntax](filter-syntax.md).

### REST list filter/sort restrictions

On the record list endpoint, non-superusers:

- May not reference hidden fields in `filter`/`sort`; resolution fails with a generic `400` (`Something went wrong while processing your request.`, `data: {}`).
- May not use `@collection.` or `@request.` substrings anywhere in the `filter` or `sort` query parameter value (decoded). The check is a plain substring check performed before parsing: `403` `Only superusers can filter by @collection.` or `Only superusers can filter by @request.`. Internal rules are not subject to this restriction.
- When traversing a relation field to another collection, that target collection's `listRule` is enforced on the join:
  - `listRule = null` → access to its fields is rejected (generic 400 in the API): `"<collection>" fields can be accessed only when allowHiddenFields is enabled or by superusers`.
  - Non-empty `listRule` → a join-level rule filter `id='' || (<listRule>)` is appended to the query (so a missing left-joined relation still passes), using a cloned resolver with hidden fields allowed; nested joins are added too.
  - Empty `listRule` → no extra filter.
- Filtering on an auth collection's `email` field (when hidden fields are not allowed) is wrapped with `(expr) AND (emailVisibility = TRUE)`, so only records with `emailVisibility` true can match on email.
- When a non-superuser list request has a non-empty `listRule`, a non-empty `filter`, and returns zero items, a per-collection/IP timing limiter (3 attempts per 3 seconds) may sleep up to 500 ms to reduce rule timing leaks.

Realtime subscriptions apply the same superuser-only check for `@collection.`/`@request.` in subscription filters (`apis/realtime.nim`).

## Rule evaluation by action

| Action | What is evaluated | Failure behavior |
|---|---|---|
| **List** | `listRule` is compiled into the base query before the user's `filter`/`sort`. The rule resolver allows hidden fields; client filters/sorts then use `allowHiddenFields = superuser`. Superuser skips the rule entirely. | Non-superuser with `listRule = null` → `403` `Only superusers can perform this action.`. Rule false just filters rows (empty result is `200` with `items: []`). Runtime rule compile/resolution error → `400` generic. |
| **View** | `viewRule`: superuser skips; empty rule looks up by id; non-empty rule looks up by `id` + rule. | `viewRule = null` non-superuser → `403`. No matching record (missing, rule false, or runtime rule error caught) → `404` `The requested resource wasn't found.`. |
| **Create** | `createRule`: superuser skips; `null` → `403`. For an expression (or empty rule when `manageRule` needs evaluating), a dummy single-row CTE with the new collection's fields is built from the processed record (fields normalized, testable through collection field names; an empty `id` is replaced by `__temp_id__<random>`; `verified` is set to false in the dummy when present), and the rule is evaluated as a `SELECT 1` against that row with the request info. | Rule false or rule evaluation/DB error → `400` `Failed to create record.` with `data: {}`. An empty `createRule` passes. |
| **Update** | `updateRule`: superuser skips; `null` → `403`. The record must exist; for a non-superuser with a non-empty rule, the record is looked up by `id` + rule using request info (whose `body` is the newly submitted/processed body), so the rule can reference both existing fields and `@request.body`. A non-empty rule that does not match → `404`. Empty rule → any existing record may be updated. | Missing/mismatch/rule error → `404`; validation errors → `400` `Failed to update record.` with field errors. |
| **Delete** | `deleteRule`: superuser skips; `null` → `403`. Non-empty rule looks up the record by `id` + rule; empty rule looks up by id only. | Missing/mismatch/rule error → `404`. Required relation failure → `400` `Failed to delete record. Make sure that the record is not part of a required relation reference.`. |
| **Auth** | `authRule` is checked in `recordAuthResponse` after credentials are verified, using `canAccessRecord` with the request info. | `authRule = null` (for non-superuser context) or rule false/error → `403` `The request doesn't satisfy the collection requirements to authenticate.` with `data: {}`. |
| **Manager** | `manageRule` is evaluated against an auth record (see below). | Does not itself reject requests; it only grants manager access when matched. |
| **MFA** | `mfa.rule` is evaluated against the auth record when MFA is enabled and the rule is non-empty. | Rule evaluation error → `400` `Failed to authenticate.`. Matching records require MFA (auth endpoints return `401` with `{"mfaId": "..."}` until the second factor completes); non-matching records skip MFA. |

Superusers bypass all record rules (`listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`), hidden-field restrictions in filters/sorts, the `@collection.`/`@request.` filter restriction, and email visibility restrictions. Superuser authentication itself still goes through `authRule` (the built-in `_superusers` collection has `authRule = ""`, and system rules cannot be changed).

## Rules on collection save

`validateCollection` validates rule expressions and immutability:

- `checkRuleField` for `listRule`, `viewRule`, `createRule`, `updateRule`, `deleteRule`: if the value is a non-empty string, `validateRuleExpr` compiles and resolves it with the record field resolver; failure → error key `validation_invalid_rule`, message `Invalid rule. Raw error: <parser/resolver message>.`. On an existing `system` collection, any change to a rule (including `null` ↔ `""` via Option comparison) → `validation_collection_system_rule_change` (`System collection API rule cannot be changed.`).
- For views, any non-null `createRule`/`updateRule`/`deleteRule` (even `""`) → `validation_nil` (`Must be blank.`).
- `authRule`: `null` or `""` allowed; non-empty validated; system change rejected. `manageRule`: `null` allowed; `some("")` → `validation_nil_or_not_empty_required` (`Cannot be blank.`); non-empty validated; system change rejected.
- `mfa.rule`: validated only when MFA is enabled and the rule is non-empty (after other auth option checks pass); system collection rule changes rejected.
- `validateRuleExpr` mirrors PocketBase `collectionValidator.checkRule`: it parses with `fexpr.parse` and resolves the entire expression using `newRecordFieldResolver(app, c, RequestInfo(), true)` + `buildRuleFilter` (hidden fields allowed, empty request info). At save time this rejects unknown fields, paths through non-relation fields, invalid `@request.*` paths (anything outside the allowed forms `@request.context`, `.method`, `.auth.*`, `.body.*`, `.query.*`, `.headers.*`), unknown `@collection.<name>.*` collections or fields, unknown `:modifier` names, and unknown function names or wrong argument counts/arity (`geoDistance` requires 4 arguments; `strftime` accepts 1–10 with the documented argument types, etc.). Messages are sentenized as `Invalid rule. Raw error: <error>.`. Because the check uses an empty `RequestInfo` (nil auth), `@request.auth.*` and request paths that resolve to `NULL` at save time are accepted; they are only resolved against real request data when the rule runs. The same validation applies to `authRule`, `manageRule` and enabled `mfa.rule`.

Collection rule/option errors surface through the collections API as `400` with `message` `Failed to create collection.` / `Failed to update collection.` and `data` containing the nested error object (e.g. `data.listRule`, `data.fields.0...`); imports format them into `collections.validation_collections_import_failure`.

## Hidden fields, email visibility and `manageRule`

### Hidden fields and password fields

- Hidden fields are excluded from public record JSON for everyone except when `showHidden` or `customVisibility` is used (superusers in API responses get hidden non-secret fields via `customVisibility`).
- Non-superusers cannot filter/sort by hidden fields on the record list endpoint (400 generic). Rules themselves are resolved with hidden fields allowed.
- Auth records never serialize `password` or `tokenKey` (even if custom visibility is set). Password fields serialize only `plainPassword` (empty after load/save), never the bcrypt hash.
- **Password fields (Coronet divergence):** non-superusers can't use any `password` field in `filter` or `sort`, even a non-hidden one, and also not through a relation (`lock.pin`): the request answers `400`. PocketBase allows it, which can leak a bcrypt hash one character at a time (`pin~'$2a$10$a%'`). Rules themselves may still reference password fields (for example `pin != ''`), and superusers are unaffected (`docs/DECISIONS.md`).

### Email visibility

- `recordToJson` removes the `email` field of an auth record when `emailVisibility` is false unless `ignoreEmailVisibility` is true.
- In API responses, `autoResolveRecordsFlags` sets `ignoreEmailVisibility = true` when:
  - the requester is a superuser (also sets `customVisibility` true for all non-secret fields),
  - the requested record is the requester's own auth record,
  - the collection has a non-empty `manageRule` that matches that record for the requester.
- `onRecordEnrich` hooks run before serialization on list/view/create/update and on expanded records.
- Filters on `email` for non-superusers are also guarded by `emailVisibility = TRUE` (as noted above).

### `manageRule`

On auth collections, `manageRule` grants "manager access" to an authenticated user whose request matches the rule for a record:

- **Form validation (update):** if the record matches `manageRule` (evaluated against the persisted record by id with the request info, including the submitted body), the update runs with manager access, bypassing the email/verified change restrictions and the `oldPassword` requirement; the manager may change email and verified directly and set passwords without `oldPassword`.
- **Create:** a manager match is evaluated against the dummy create CTE; if it matches, the create form has manager access (so e.g. `verified: true` can be submitted).
- **Email visibility:** records matching `manageRule` serialize `email` regardless of `emailVisibility`.
- `manageRule` does **not** replace or bypass `createRule`/`updateRule`/other API rules; those still apply. It also does not affect `listRule`/`viewRule`/`deleteRule` access.

## `authRule` and MFA rules

- `authRule` is checked on successful credential verification in all auth responses (`recordAuthResponse`): superusers bypass via `canAccessRecord` when the request already carries a superuser auth context; otherwise `null` → denied, `""` → allowed, expression → record must match. Failure is `403` `The request doesn't satisfy the collection requirements to authenticate.`.
- As documented in [Collections](collections.md), changing `authRule` on an existing auth collection regenerates `authToken.secret`, which invalidates previously issued auth tokens (nil ↔ "" changes compare equal as empty strings and do not rotate the secret).
- When MFA is enabled, `mfa.rule` selects which auth records must complete MFA: an empty rule requires MFA for every login; a non-empty rule is evaluated against the auth record with the request info and only matching records require MFA. Rule evaluation errors return `400` `Failed to authenticate.`.

## Examples

Create an auth collection with owner rules and a manage rule (curl):

```bash
curl -X POST http://127.0.0.1:8090/api/collections \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "members",
    "type": "auth",
    "fields": [
      {"name": "name", "type": "text"},
      {"name": "role", "type": "text"}
    ],
    "listRule": "",
    "viewRule": "",
    "createRule": "",
    "updateRule": "id = @request.auth.id || @request.auth.role = '\''admin'\''",
    "deleteRule": "id = @request.auth.id",
    "authRule": "verified = true",
    "manageRule": "@request.auth.role = '\''admin'\''"
  }'
```

Update a rule with the JS SDK:

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8090');
await pb.collection('_superusers').authWithPassword('admin@example.com', '1234567890');

await pb.collections.update('posts', {
  listRule: 'published = true || author = @request.auth.id',
  createRule: '@request.body.title != "" && author = @request.auth.id',
});
```

Query records using a rule-aware list filter (superuser may use `@collection.`/`@request.` in filter):

```js
const result = await pb.collection('posts').getList(1, 30, {
  filter: 'author.role = "admin" && created >= @todayStart',
  sort: '-created',
});
```

Nim library example evaluating a rule for a record:

```nim
import std/[json, options, tables]
import coronet/core/[types, app, collections, collections_db, records, resolver]

proc main() =
  let pbApp = newApp(AppConfig(dataDir: "tmp/coronet_rules_example"))
  pbApp.bootstrap()
  defer: pbApp.close()

  var c = newCollection(CollectionTypeBase, "notes")
  c.fields.add TextField(id: "text_title", name: "title")
  c.listRule = some("title != ''")
  saveCollection(pbApp, c)
  c = pbApp.findCollection("notes")

  let rec = newRecord(c)
  rec.set("title", %"Rule check")
  saveRecord(pbApp, rec)

  # No request/auth context: the rule query runs against the record.
  echo recordMatchesRule(pbApp, c, rec.id, "title != ''", nil) # true

main()
```

## See also

- [Filter syntax](filter-syntax.md)
- [Collections](collections.md)
- [Fields (all 14 types)](fields.md)
- [Records](records.md)
- [Authentication](authentication.md)
- [Records API](../api/records.md)
- [Auth API](../api/auth.md)
- [Realtime](realtime.md)
- [Hooks reference](../library/hooks.md)
