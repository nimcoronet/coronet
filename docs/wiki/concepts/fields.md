# Fields (all 14 types)
Source: `src/nimbase/core/fields.nim`, `src/nimbase/core/types.nim`, `src/nimbase/core/records.nim`

Fields describe the schema of a collection: their options are validated when a collection is saved, their values are normalized into `Record.data` as canonical JSON, each type supplies its SQLite column definition and validation rules, and some types participate in record setters and request-block modifiers.

NimBase registers 14 field types: `text`, `number`, `bool`, `email`, `url`, `editor`, `date`, `autodate`, `select`, `json`, `file`, `relation`, `password`, `geoPoint`.

## Common field structure

Every field is serialized as a JSON object with the following keys:

| Name | Type | Default | Description |
|---|---|---|---|
| `id` | string | `<type><crc32 of name>` | Field identifier. Required, 1–100 characters. |
| `name` | string | `""` | Field name. Required, 1–100 characters, `^[A-Za-z0-9_]+$`, not one of `null`, `true`, `false`, `_rowid_`, `collectionId`, `collectionName`, `expand`, and must not contain `_via_` (case-insensitive). |
| `type` | string | — | One of the 14 type names above. Required in input JSON. |
| `system` | bool | `false` | System fields cannot be deleted or renamed (and have extra rules on auth collections). |
| `hidden` | bool | `false` | Hidden fields are omitted from public record JSON and cannot be filtered/sorted by non-superusers. |
| `presentable` | bool | `false` | UI hint only; no server-side behavior. |
| `help` | string | `""` | Help text for the admin UI, maximum 300 characters. **Not serialized and not validated on `autodate` fields.** |
| `required` | bool | `false` | Whether a zero/empty value is rejected. Serialized on every type **except `autodate`**. |

### Field JSON (de)serialization and IDs

- `fieldToJson` emits `hidden`, `id`, `name`, `presentable`, `system`, `type`, `help`, the type-specific options (and `required` except for `autodate`). `autodate` removes `help` and `required`.
- `fieldFromJson` requires a JSON object with a string `type`; a missing/invalid definition raises `ValueError("invalid field definition")`, an unknown type raises `ValueError("unknown field type: <type>")`.
- Missing option keys keep the default values listed below. Unknown keys are ignored. `readStringSeq` only reads array elements that are JSON strings; `number` `min`/`max` also accept numeric strings.
- `fieldsFromJson` / `fieldsPatchFromJson` accept either a JSON array of field objects or a single field object.
- Field list insertion (`addFieldToList`) mirrors PocketBase:
  - If `id` is empty, `id` becomes `<typeName><decimal CRC32 of name>`. If that id is already in the list, a numeric suffix `2`, `3`, … is appended until unique.
  - An empty-id field replaces the existing field with the same `name` in place (keeping the existing id).
  - A field with an explicit id replaces the existing field with the same id in place.
  - Otherwise the field is appended.
- `defaultFieldId` examples: `id` → `text3208210256`, `tokenKey` → `text2504183744`, `email` → `email3885137012`, `emailVisibility` → `bool1547992806`, `verified` → `bool256245529`, `created` → `autodate2990389176`, `updated` → `autodate3332085495`.
- On collection PATCH, fields are matched by id. If a submitted field has the same id and the same (or omitted) type, its options are overlaid on the existing field; otherwise it is parsed as a new field. Unspecified options are preserved. (See [Collections](collections.md).)

### Common field settings validation

Errors from `validateSettings` are returned as an object keyed by option name; at collection save they are nested under `fields.<index>.<option>`. Everything below uses the standard error shape `{"code": "...", "message": "...", "params": {...}}` (params only when present).

| Check | Code | Message |
|---|---|---|
| `id` empty | `validation_required` | `Cannot be blank.` |
| `id` length > 100 | `validation_length_out_of_range` | `The length must be between 1 and 100.` (`min: 1, max: 100`) |
| `name` empty | `validation_required` | `Cannot be blank.` |
| `name` length > 100 | `validation_length_out_of_range` | `The length must be between 1 and 100.` (`min: 1, max: 100`) |
| `name` fails `^[A-Za-z0-9_]+$` | `validation_match_invalid` | `Must be in a valid format.` |
| `name` in excluded names | `validation_not_in_invalid` | `Must not be in list.` |
| `name` contains `_via_` (any case) | `validation_found_via` | `The value cannot contain "_via_".` |
| `help` length > 300 (not autodate) | `validation_length_out_of_range` | `The length must be between 1 and 300.` (`min: 1, max: 300`; empty help is allowed) |

Regex options (`text.pattern`, `text.autogeneratePattern`, `password.pattern`) are compiled with the Nim `regex` package, not Go's RE2. Common invalid patterns return Go-style messages of the form ``Error parsing regexp: <reason>: `<expr>`.``; patterns that the Go scanner accepts but the Nim engine rejects return `Invalid regular expression.` (code `validation_invalid_regex`). See `docs/DECISIONS.md`.

### Value normalization helpers

These helpers are shared by the field implementations:

- `jsonToString`: string as-is; int/float/bool stringified (`true`/`false`, compact numbers); `null` → `""`; array/object → `""`.
- `jsonToFloat`: `null` → 0; int/float as numbers; bool → 1/0; string trimmed (`""` → 0, `inf`/`infinity`/`+inf` etc → Inf, `-inf` → NegInf, `nan` → NaN, otherwise `parseFloat`, parse errors → 0); array/object → 0.
- `jsonToBool`: bool; int/float ≠ 0; string `1`, `t`, `T`, `TRUE`, `true`, `True` → true; `null`/array/object → false.
- `jsonToUniqueStrings`: `null` → `[]`; a string is treated as a JSON string array if it contains `[` and parses as an array of all strings, otherwise as a single string; a JSON array maps each element with `jsonToString` (dropping empty results); scalar int/float/bool becomes a string; objects produce nothing. Empty strings and duplicates are dropped, preserving first-seen order.

## Field types

### text — `TextField`

SQL column: `TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL` when `primaryKey` is true, otherwise `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `min` | int | `0` | Minimum rune length; `0` disables the minimum check. |
| `max` | int | `0` | Maximum rune length; `0` means `5000` at validation time. |
| `pattern` | string | `""` | Regex the value must match (substring match via the regex engine; empty disables check). |
| `autogeneratePattern` | string | `""` | Random-by-regex pattern used to fill an empty value on create. |
| `primaryKey` | bool | `false` | Marks the primary key field. Only one is allowed and it must be named `id`. |
| `required` | bool | `false` | Rejects empty values. |

**Stored/JSON value:** JSON string. `prepareValue` converts any raw value through `jsonToString` (e.g. number → string, `null`/array/object → `""`). `toDbValue` stores the string.

**Value validation (`validateValue`):**

- Raw value must be a JSON string, else `validation_unsupported_value_type` (`Invalid or unsupported value type.`).
- `required` or `primaryKey` with empty string → `validation_required` (`Cannot be blank.`). Empty non-required value passes immediately.
- `min > 0` and rune length < `min` → `validation_min_text_constraint` (`Must be at least <min> character(s).`, `min` param).
- Effective `max` (`max` if non-zero, else `5000`): rune length > max → `validation_max_text_constraint` (`Must be no more than <max> character(s).`, `max` param).
- Non-empty `pattern` that does not match → `validation_invalid_format` (`Invalid value format.`).
- Primary key, existing record: if the new value differs from the original value → `validation_pk_change` (`The record primary key cannot be changed.`); if the original value was non-empty, validation stops here and returns valid.
- Primary key, new record, and `pattern != "^[a-z0-9]+$"`: checks the table for an existing row with `id = <value> COLLATE NOCASE`; if found → `validation_pk_invalid` (`The record primary key is invalid or already exists.`).
- Primary key with a non-default pattern checks forbidden characters (`. / \ | " ' ` < > : ? * % $`, NUL, tab, LF, CR, space) → `validation_forbidden_pk_character` (`'<ch>' is not a valid primary key character.`, `ch` param), and Windows reserved names (`CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`, compared case-insensitively when the value length is ≤ 4) → `validation_reserved_pk` (`The primary key '<NAME>' is reserved and cannot be used.`, `reserved` param).

**Settings validation:**

- Common checks.
- `primaryKey` requires `name == "id"` → `validation_in_invalid` on `name` (`The primary key must be named "id".`); more than one primary key text field → `validation_unsupported_composite_pk` on `primaryKey` (`Composite PKs are not supported and the collection must have only 1 PK.`).
- `min`: `< 0` → `validation_min_greater_equal_than_required` (`Must be no less than 0.`); `> 9007199254740991` → `validation_max_less_equal_than_required` (`Must be no greater than 9007199254740991.`).
- `max`: non-zero and `< min` → `validation_min_greater_equal_than_required` (`Must be no less than <min>.`, `threshold: min`); `> 9007199254740991` → `validation_max_less_equal_than_required`; `< 0` → `validation_min_greater_equal_than_required` (also reports `<min>` as threshold).
- `pattern`: required when `primaryKey` (`validation_required`, `Cannot be blank.`); otherwise invalid regex → `validation_invalid_regex`.
- `primaryKey` + `hidden` → `validation_empty` on `hidden` (`Must be blank.`); `primaryKey` without `required` → `validation_required` on `required` (`Cannot be blank.`).
- `autogeneratePattern` (when non-empty): invalid regex → `validation_invalid_regex`; otherwise generates up to 10 random samples. A generator error → `validation_invalid_autogenerate_pattern` with the generator message; a generated sample failing value validation → `validation_invalid_autogenerate_pattern_value` (`The provided autogenerate pattern could produce invalid field values, ex.: "<sample>".`).

**Behavior / modifiers:**

- On record create, if the value is empty and `autogeneratePattern` is non-empty, a value is generated (also done by `preCreateAutogen` before hooks; `onRecordSave` repeats the check after validation).
- Setter key `<name>`: normalizes and sets the string.
- Setter key `<name>:autogenerate`: casts the supplied value to a string and, if `autogeneratePattern` is non-empty, appends a freshly generated random string before setting. Works on create and update.
- Unknown keys are ignored.

### number — `NumberField`

SQL column: `NUMERIC DEFAULT 0 NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `min` | number or `null` | `null` | Minimum allowed value (inclusive). |
| `max` | number or `null` | `null` | Maximum allowed value (inclusive). |
| `onlyInt` | bool | `false` | Reject fractional values. |
| `required` | bool | `false` | Rejects zero. |

**Stored/JSON value:** JSON number. `prepareValue` maps through `jsonToFloat`, then emits an integer JSON number if the value is integral and `|value| < 1e15`, otherwise a float (NaN/Inf remain float nodes). JSON null/empty/non-numeric strings normalize to `0`. `toDbValue` binds int64 for integral values (or float otherwise); non-number raw values go through `jsonToFloat`.

**Value validation:**

- Raw value must be a JSON int or float, else `validation_unsupported_value_type`.
- NaN/Inf → `validation_not_a_number` (`The submitted number is not properly formatted.`).
- Value `0`: `required` → `validation_required` (`Cannot be blank.`); otherwise **valid immediately** (min/max/onlyInt are not checked for zero).
- Non-zero: `onlyInt` and (fractional or `|value| > 9e18`) → `validation_only_int_constraint` (`Decimal numbers are not allowed.`).
- `min` present and value < `min` → `validation_min_number_constraint` (`Must be greater or equal than <min>.`, `min` param).
- `max` present and value > `max` → `validation_max_number_constraint` (`Must be less or equal than <max>.`, `max` param).

**Settings validation:** common checks; if `onlyInt`, a fractional or out-of-range `min`/`max` yields `validation_only_int_constraint` on that option; when both `min` and `max` are present and `max < min` → `validation_max_number_constraint` on `max` (`Must be greater or equal than <min>.`, `min` param).

**Modifiers:**

- `<name>` sets the value (normalized).
- `<name>+` adds the supplied number to the current value (`cur + delta`).
- `<name>-` subtracts the supplied number (`cur - delta`).

### bool — `BoolField`

SQL column: `BOOLEAN DEFAULT FALSE NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `required` | bool | `false` | Rejects `false`. |

**Stored/JSON value:** JSON boolean. `prepareValue` uses `jsonToBool` (null/array/object → false; int/float ≠ 0 → true; strings `1`, `t`, `T`, `TRUE`, `true`, `True` → true).

**Value validation:** raw value must be a JSON bool, else `validation_unsupported_value_type`; `required` and `false` → `validation_required`.

**Settings validation:** common checks only.

**Modifiers:** `<name>` only.

### email — `EmailField`

SQL column: `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `exceptDomains` | string[] | `[]` | Disallowed domains (exact string match). |
| `onlyDomains` | string[] | `[]` | Allowed domains (exact string match). Mutually exclusive with `exceptDomains` at settings validation. |
| `required` | bool | `false` | Rejects empty strings. |

Both arrays serialize as JSON arrays (`[]` when empty).

**Stored/JSON value:** JSON string (`prepareValue` → `jsonToString`; `null`/array/object → `""`).

**Value validation:**

- Raw value must be a JSON string, else `validation_unsupported_value_type`.
- `required` and empty → `validation_required`; empty optional → valid.
- Invalid format (length > 320, contains `..`, or fails the email regex `^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$`) → `validation_is_email` (`Must be a valid email address.`).
- Domain = substring after the last `@`. If `onlyDomains` is non-empty and does not contain the domain, or `exceptDomains` contains the domain → `validation_email_domain_not_allowed` (`Email domain is not allowed.`).

**Settings validation:** common checks plus domain rules:

- If both `onlyDomains` and `exceptDomains` are non-empty, each gets `validation_empty` (`Must be blank.`).
- If `onlyDomains` is empty, each `exceptDomains` entry is checked against the domain regex (`^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+(?:[a-zA-Z]{1,63}|xn--[a-z0-9]{1,59})$`, max 253 chars, no spaces); invalid → `validation_is_domain` on `exceptDomains` (`Must be a valid domain.`).
- If `exceptDomains` is empty, each `onlyDomains` entry is checked the same way → `validation_is_domain` on `onlyDomains`.
- `onlyDomains` entries are **not** validated when `exceptDomains` is non-empty (and vice versa), beyond the mutual-exclusion `validation_empty` errors.

**Modifiers:** `<name>` only.

### url — `UrlField`

SQL column: `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `exceptDomains` | string[] | `[]` | Disallowed hosts (exact string match against the URL authority). |
| `onlyDomains` | string[] | `[]` | Allowed hosts. Mutually exclusive with `exceptDomains`. |
| `required` | bool | `false` | Rejects empty strings. |

**Stored/JSON value:** JSON string (`jsonToString`).

**Value validation:**

- Raw value must be a JSON string, else `validation_unsupported_value_type`.
- `required` empty check; empty optional returns valid.
- URL validation (`urlParts`): no spaces/tabs/CR/LF; must contain `://` after a non-empty scheme; scheme (case-insensitive) must be `http` or `https`; authority must be non-empty; userinfo before the last `@` is stripped; hostname is the authority with userinfo removed (for IPv6 `[...]`, the bracketed content is extracted; otherwise a `:port` suffix is stripped) and must be non-empty and not `.`. Invalid → `validation_invalid_url` (`Must be a valid url.`).
- The domain comparison uses the authority string (after stripping userinfo, **including** port/brackets): `onlyDomains` non-empty and not containing it, or `exceptDomains` containing it → `validation_url_domain_not_allowed` (`Url domain is not allowed.`).

**Settings validation:** same common and domain mutual-exclusion/format checks as `email` (`validation_is_domain` on `exceptDomains`/`onlyDomains`, `validation_empty` when both lists are non-empty).

**Modifiers:** `<name>` only.

### editor — `EditorField`

SQL column: `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `maxSize` | int | `0` | Maximum content size in bytes; `0` means `5242880` (5 MiB). |
| `convertURLs` | bool | `false` | Stored and serialized only; NimBase performs no URL conversion. |
| `required` | bool | `false` | Rejects empty strings. |

**Stored/JSON value:** JSON string (HTML content), via `jsonToString`.

**Value validation:** raw must be a JSON string, else `validation_unsupported_value_type`; `required` and empty → `validation_required`; `val.len` (bytes) > effective `maxSize` → `validation_content_size_limit` (`The maximum allowed content size is <maxSize> bytes.`, `maxSize` param).

**Settings validation:** common checks; `maxSize < 0` → `validation_min_greater_equal_than_required` (`Must be no less than 0.`); `maxSize > 9007199254740991` → `validation_max_less_equal_than_required` (`Must be no greater than 9007199254740991.`).

**Modifiers:** `<name>` only.

### date — `DateField`

SQL column: `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `min` | string | `""` | Minimum date (any parseable PocketBase date string); empty disables. |
| `max` | string | `""` | Maximum date; empty disables. |
| `required` | bool | `false` | Rejects an unset date. |

**Stored/JSON value:** PocketBase date string in UTC, formatted `yyyy-MM-dd HH:mm:ss.fffZ` (e.g. `2024-01-02 03:04:05.678Z`), or `""` for unset/invalid input. `prepareValue` / `dateFromRaw` accepts JSON strings, numbers, and booleans (converted to a string then parsed); `null`, arrays, and objects → `""`. `parsePbDate` accepts:

- Unix timestamps (integer seconds, or decimal with fractional seconds), e.g. `1704164645` or `1704164645.5`.
- `YYYY-MM-DD`, optionally followed by `T`, `t`, or space and `HH:MM:SS`, optional fractional seconds after `.` or `,` (up to nanosecond precision; truncated/padded to 9 digits), and optional timezone `Z`/`z` or `±HH`, `±HH:MM`, or `±HHMM`. Input without a timezone is interpreted as UTC; input with an offset is normalized to UTC. Years 1–9999, valid calendar days/times.

**Value validation:**

- Raw value must be a JSON string, else `validation_unsupported_value_type`.
- Unparseable/empty date: `required` → `validation_required`; otherwise valid.
- If `min` parses to a set date and value < min → `validation_min_greater_equal_than_required` (`Must be no less than <Go time.String() UTC>.`, `threshold` param = RFC3339Nano UTC string).
- If `max` parses to a set date and value > max → `validation_max_less_equal_than_required` (`Must be no greater than <Go time.String() UTC>.`, `threshold` param = RFC3339Nano UTC string).

The value messages use Go's `time.Time.String()` form, e.g. `Must be no less than 2020-01-01 00:00:00 +0000 UTC.`.

**Settings validation:** `min` non-empty and unparseable → `validation_date_invalid` on `min` (`Must be a valid date.`); same for `max`. Settings JSON normalizes valid dates to the PocketBase format; no `min <= max` check is performed.

**Modifiers:** `<name>` only.

### autodate — `AutodateField`

SQL column: `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `onCreate` | bool | `false` | Set the field to the current UTC time on record create. |
| `onUpdate` | bool | `false` | Set the field to the current UTC time on record update. |

This field has no `help` or `required` option in its serialized JSON; `validateSettings` only runs the common id/name checks. At least one of `onCreate`/`onUpdate` must be true.

**Stored/JSON value:** same PocketBase date string format as `date`, or `""`.

**Value validation:** always returns valid (`validateValue` is a no-op).

**Settings validation:**

- If the field is `system` and an existing collection cache has a field with the same id, changing `onCreate` or `onUpdate` produces `validation_values_mismatch` (`Values don't match.`) on the changed option.
- If both flags are false, both `onCreate` and `onUpdate` receive `validation_required` with message `Either onCreate or onUpdate must be enabled.`.

**Behavior / modifiers:**

- `record.set("<name>", …)` is a no-op (autodate values are not settable through the normal setter).
- Before persistence (`onRecordSave`), if `(isNew and onCreate)` or `(!isNew and onUpdate)` and the current value equals the original value (both unset for a new record), the field is set to `$nowPb()` (current UTC time in PocketBase format). Manually pre-set values (e.g. via a hook modifying raw `record.data` or an imported record) are preserved because they differ from the original/unset value.

### select — `SelectField`

SQL column: `TEXT DEFAULT '' NOT NULL` when single (`maxSelect <= 1`), `JSON DEFAULT '[]' NOT NULL` when multiple (`maxSelect > 1`).

| Option | Type | Default | Description |
|---|---|---|---|
| `values` | string[] | `[]` | Allowed option values. Required non-empty at settings validation. |
| `maxSelect` | int | `0` | Multiple iff `> 1`. `0` and `1` store a single string; validation treats `<= 1` as maximum 1 selection. |
| `required` | bool | `false` | Rejects an empty selection. |

**Stored/JSON value:** single → JSON string (last value after normalization), multiple → JSON array of unique non-empty strings. `prepareValue` uses `jsonToUniqueStrings`; `toDbValue` writes the string or the JSON array text; `fromDbValue` normalizes back.

**Value validation:**

- Normalized unique values empty: `required` → `validation_required`, otherwise valid.
- `maxSelect` effectively `max(maxSelect, 1)`; more values → `validation_too_many_values` (`Select no more than <maxSelect>.`, `maxSelect` param).
- Any value not in `values` (exact, case-sensitive) → `validation_invalid_value` (`Invalid value <value>.`, `value` param).

**Settings validation:** common checks; empty `values` → `validation_required` on `values` (`Cannot be blank.`); `maxSelect < 0` → `validation_min_greater_equal_than_required` on `maxSelect` (`Must be no less than 0.`); `maxSelect` greater than `max(len(values), 1)` → `validation_max_less_equal_than_required` on `maxSelect` (`Must be no greater than <allowed>.`, `threshold` param).

**Modifiers:**

- `<name>` replaces the selection with the normalized supplied value(s).
- `+<name>` prepends the supplied value(s) to the existing values (existing values come after incoming values; duplicates removed).
- `<name>+` appends the supplied value(s) to the existing values (existing first, then incoming).
- `<name>-` removes supplied value(s) from the existing values.
- For single-value fields the result is the last element of the resulting list (so `+<name>` on a non-empty single field keeps the existing last value, while `<name>+` and `<name>-` update accordingly).

### json — `JsonField`

SQL column: `JSON DEFAULT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `maxSize` | int | `0` | Maximum serialized JSON size in bytes; `0` means `1048576` (1 MiB). |
| `required` | bool | `false` | Rejects empty JSON values. |

**Stored/JSON value:** any JSON value (`object`, `array`, `string`, `number`, `boolean`, `null`). `prepareValue`:

- `null`/missing → JSON `null`.
- Non-string JSON values are kept as-is.
- A JSON string is interpreted as follows: `""` → JSON `""`; `"null"` → JSON `null`; `"true"`/`"false"` → booleans; if the first character is `0`–`9`, `-`, `"`, `[`, or `{` and the string parses as JSON, the parsed value is used; otherwise the original string is kept as a JSON string (so malformed `"[1,2"` or `"{bad"` becomes a JSON string, not an error).

`toDbValue` stores `$value` (for `null`, the text `null`); `fromDbValue` converts `dvNull` to JSON `null`, otherwise parses the stored text through `prepareValue`.

**Value validation:**

- Missing raw value → `validation_unsupported_value_type`.
- Serialized size (`$raw` byte length) > effective `maxSize` → `validation_json_size_limit` (`The maximum allowed JSON size is <maxSize> bytes.`, `maxSize` param).
- `required` rejects JSON `null`, empty string, empty array, and empty object → `validation_required` (`Cannot be blank.`).
- Values are already canonical JSON nodes, so there is no separate JSON-syntax validity error.

**Settings validation:** common checks; `maxSize < 0` → `validation_min_greater_equal_than_required`; `maxSize > 9007199254740991` → `validation_max_less_equal_than_required`.

**Modifiers:** `<name>` only.

### file — `FileField`

SQL column: `TEXT DEFAULT '' NOT NULL` when single (`maxSelect <= 1`), `JSON DEFAULT '[]' NOT NULL` when multiple (`maxSelect > 1`). The column stores only stored file names; files live in the configured filesystem under `<collectionId>/<recordId>/<filename>`.

| Option | Type | Default | Description |
|---|---|---|---|
| `maxSelect` | int | `0` | Multiple iff `> 1`; validation allows `max(maxSelect, 1)` files. |
| `maxSize` | int | `0` | Maximum bytes per uploaded file; `0` means `5242880` (5 MiB). |
| `mimeTypes` | string[] | `[]` | Allowed MIME types; empty disables the check. Entries may be exact (`text/plain`), wildcard (`image/*`), prefix ending in `/`, or a bare parent type (`image` matches `image/*`). |
| `thumbs` | string[] | `[]` | Thumbnail sizes offered by the file API. Validated format `^(\d+)x(\d+)(t|b|f)?$`; the four zero sizes `0x0`, `0x0t`, `0x0b`, `0x0f` are rejected. |
| `protected` | bool | `false` | When true, downloads require a valid file token subject to the collection's `viewRule` (and `@request.context = 'protectedFile'`). |
| `required` | bool | `false` | Rejects an empty file list. |

**Stored/JSON value:** single → JSON string filename, multiple → JSON array of unique non-empty filename strings (same normalization as `select`). New uploads are stored in `record.newFiles` until `saveRecord` uploads them.

**Value validation:**

- Stored names not present in the old persisted/original value and not among the pending uploads are "invalid new files" (each truncated to 250 chars) → `validation_invalid_file` (`Invalid new files: [<names joined by space>].`, `invalidFiles` param array).
- Combined unique count (stored + pending) > `max(maxSelect, 1)` → `validation_too_many_files` (`The maximum allowed files is <max>.`, `maxSelect` param).
- No files: `required` → `validation_required`, otherwise valid.
- Each pending upload is checked:
  - Name length 1–150 → `validation_length_out_of_range` (`The length must be between 1 and 150.`, `min: 1, max: 150`).
  - Name must match `^[^\./\\][^/\\]+$` (cannot start with `.`, `/`, `\`; no `/` or `\`) → `validation_match_invalid` (`Must be in a valid format.`).
  - Content length > effective `maxSize` → `validation_file_size_limit` (`Failed to upload <originalName or truncated name> - the maximum allowed file size is <maxSize> bytes.`, `file` param truncated to 300 chars, `maxSize` param).
  - If `mimeTypes` is non-empty: MIME is detected from content and filename (`detectMime`); if detection returns empty or `application/octet-stream`, the uploaded `Content-Type` is used as fallback. A type matches if the detected type or the uploaded `Content-Type` matches any allowed entry using the rules above. If neither detected type nor content type is available → `validation_invalid_mime_type` (`Failed to upload "<name truncated 300>" due to unsupported file type.`); otherwise → `validation_invalid_mime_type` (`"<name>" mime type must be one of: <entries joined by ", ">.`).
- Existing filenames already stored on the record are not re-checked for size/MIME.

**Settings validation:** common checks; `maxSelect < 0` → min error; `maxSelect > 9007199254740991` → max error; `maxSize < 0` → min error; `maxSize > 9007199254740991` → max error; `thumbs` errors are collected as an object keyed by array index under `thumbs`: invalid zero sizes → `validation_not_in_invalid` (`Must not be in list.`), bad format → `validation_match_invalid` (`Must be in a valid format.`). Empty strings in `thumbs` are skipped.

**Modifiers / uploads:**

- JSON/form fields: `<name>` replaces, `+<name>` prepends, `<name>+` appends, `<name>-` removes matching filenames; removing a persisted file tracks it in `record.deletedFiles` so it is deleted after a successful save (pending uploads are not marked for deletion).
- Multipart upload keys: `field` replaces uploads; `+field` prepends uploads; `field+` appends uploads. For a replace upload, text values submitted under the same field name are preserved before the newly uploaded names. Generated stored names follow the PocketBase scheme (sanitized snake_case base, `_`, 10 random alphanumeric chars, extension; names truncated to the last 300 characters, base ≤ 100 and padded if shorter than 3, extension sanitized/truncated to 20 or detected from content). Existing stored filenames are retained when re-submitted as text.

### relation — `RelationField`

SQL column: `TEXT DEFAULT '' NOT NULL` when single (`maxSelect <= 1`), `JSON DEFAULT '[]' NOT NULL` when multiple (`maxSelect > 1`).

| Option | Type | Default | Description |
|---|---|---|---|
| `collectionId` | string | `""` | Target collection id (required). The target collection must exist; non-view collections may only relate to non-view collections. |
| `cascadeDelete` | bool | `false` | When the referenced record is deleted and this field would become empty, delete the referencing record too. |
| `minSelect` | int | `0` | Minimum number of related records required when non-empty. |
| `maxSelect` | int | `0` | Multiple iff `> 1`; validation allows `max(maxSelect, 1)` ids. |
| `required` | bool | `false` | Rejects an empty relation. |

**Stored/JSON value:** single → JSON string id, multiple → JSON array of unique non-empty id strings (same normalization as `select`).

**Value validation:**

- Empty: `required` → `validation_required`, otherwise valid.
- `minSelect > 0` and count < `minSelect` → `validation_not_enough_values` (`Select at least <minSelect>.`, `minSelect` param).
- Count > `max(maxSelect, 1)` → `validation_too_many_values` (`Select no more than <max>.`, `maxSelect` param).
- Target collection lookup fails → `validation_missing_rel_collection` (`Relation connection is missing or cannot be accessed.`).
- Counts matching rows in the target table (`id IN (ids)`); if count ≠ number of supplied unique ids (including on query error) → `validation_missing_rel_records` (`Failed to find all relation records with the provided ids.`).

**Settings validation:** common checks plus `collectionId`:

- Empty `collectionId` → `validation_required` on `collectionId`.
- Existing field with the same id changed its `collectionId` (compared against the cached existing collection) → `validation_field_relation_change` (`The relation collection cannot be changed.`).
- Target collection not found (lookup by id or name, must resolve to `id == collectionId`) → `validation_field_relation_missing_collection` (`The relation collection doesn't exist.`).
- Non-view collection relating to a view collection → `validation_relation_field_non_view_base_collection` (`Only view collections are allowed to have relations to other views.`).
- `minSelect < 0` → `validation_min_greater_equal_than_required` on `minSelect` (`Must be no less than 0.`).
- `minSelect > 0` and `maxSelect == 0` → `validation_required` on `maxSelect` (`Cannot be blank.`); or `maxSelect != 0` and `< minSelect` → `validation_min_greater_equal_than_required` on `maxSelect` (`Must be no less than <minSelect>.`); or `minSelect == 0` and `maxSelect < 0` → `validation_min_greater_equal_than_required` on `maxSelect` (`Must be no less than 0.`).

**Modifiers:** same as `select` (`<name>`, `+<name>`, `<name>+`, `<name>-`). Cascade/required deletion behavior is implemented in `deleteRecord` (see [Records](records.md)).

### password — `PasswordField`

SQL column: `TEXT DEFAULT '' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `pattern` | string | `""` | Regex the **plain** password must match. |
| `min` | int | `0` | Minimum plain-password rune length. Auth default field sets `8`. |
| `max` | int | `0` | Maximum plain-password rune length; `0` means `71` at validation. |
| `cost` | int | `0` | bcrypt cost used when hashing; `0` means `10`. Valid range when non-zero: 4–31. |
| `required` | bool | `false` | Rejects an empty stored hash. Auth default field sets `true`. |

**Stored/JSON value:** JSON string holding the bcrypt hash. `prepareValue` stores the string as-is. `setPassword` hashes the plain value with bcrypt (cost from the field, default 10; empty plain value stores `""`) and records `plainPassword` and `passwordChanged` on the record. After a successful save `plainPassword` is cleared and `passwordChanged` reset. `recordToJson` emits the password field as `plainPassword` (empty after save/load; the hash is never serialized), and auth collections always delete an auth `password` field from public JSON.

**Value validation:**

- Raw value must be a JSON string, else `validation_unsupported_value_type`.
- `required` and empty stored hash → `validation_required`.
- If `passwordChanged` is false, validation succeeds.
- If `plainPassword` is empty, validation succeeds.
- Plain value rune length < `min` → `validation_min_text_constraint` (`Must be at least <min> character(s).`; no params).
- Plain value rune length > effective max → `validation_max_text_constraint` (`Must be less than <max> character(s).`; no params; effective max `max` or `71`).
- `pattern` non-empty and plain value does not match → `validation_invalid_format` (`Invalid value format.`).

**Settings validation:** common checks;

- `min != 0`: `< 1` → `validation_min_greater_equal_than_required` (`Must be no less than 1.`); `> 71` → `validation_max_less_equal_than_required` (`Must be no greater than 71.`).
- `max != 0`: `< min` → `validation_min_greater_equal_than_required` (`Must be no less than <min>.`); `> 71` → `validation_max_less_equal_than_required` (`Must be no greater than 71.`).
- `cost != 0`: `< 4` → `validation_min_greater_equal_than_required` (`Must be no less than 4.`); `> 31` → `validation_max_less_equal_than_required` (`Must be no greater than 31.`).
- `pattern` invalid regex → `validation_invalid_regex`.

**Modifiers:** setter key `<name>` (or the built-in `password` name) calls `setPassword`, hashing the supplied plain value. There are no `+`/`-` modifiers. API auth forms additionally handle `passwordConfirm` and `oldPassword` (see [Records](records.md) and [Authentication](authentication.md)).

### geoPoint — `GeoPointField`

SQL column: `JSON DEFAULT '{"lon":0,"lat":0}' NOT NULL`.

| Option | Type | Default | Description |
|---|---|---|---|
| `required` | bool | `false` | Rejects the zero point `{lon: 0, lat: 0}`. |

**Stored/JSON value:** JSON object `{"lon": <number>, "lat": <number>}`, always serialized with `lon` then `lat` (`0` values are integers). `prepareValue` (`parseGeoPoint`):

- `null`/missing or empty string → zero point.
- A JSON object reads `lon`/`lat` through `jsonToFloat` (missing keys default to 0).
- A string containing JSON is parsed recursively; unparseable strings and non-object values become the zero point when prepared.

**Value validation:**

- Raw value must be a JSON object, else `validation_unsupported_value_type`; invalid parse → `validation_unsupported_value_type`.
- Zero point (`lat == 0 && lon == 0`): `required` → `validation_required`, otherwise valid.
- `lat < -90` or `lat > 90` → `validation_invalid_latitude` (`Latitude must be between -90 and 90 degrees.`).
- `lon < -180` or `lon > 180` → `validation_invalid_longitude` (`Longitude must be between -180 and 180 degrees.`).

**Settings validation:** common checks only. In filters, `point.lat` / `point.lon` (and other keys) are resolved through JSON extraction, and `geoDistance(lonA, latA, lonB, latB)` computes distances in kilometres (see [Filter syntax](filter-syntax.md)).

**Modifiers:** `<name>` only.

## Field modifiers summary

Modifier keys are accepted in JSON/form record payloads and in `record.set(key, value)`. Keys not matching a field or modifier are ignored by `record.set`; at the API layer unknown keys remain available to rules via `@request.body` but are not stored on the record.

| Field type(s) | Key | Effect |
|---|---|---|
| `text` | `<name>` | Set string value (`prepareValue`). |
| `text` | `<name>:autogenerate` | Cast supplied value to string and append a random value generated from `autogeneratePattern` (if configured). |
| `number` | `<name>` | Set numeric value. |
| `number` | `<name>+` | Add supplied number to current value. |
| `number` | `<name>-` | Subtract supplied number from current value. |
| `select`, `relation`, `file` | `<name>` | Replace value with normalized unique list (single field keeps the last element). |
| `select`, `relation`, `file` | `+<name>` | Prepend incoming values to existing values (unique, empty dropped). |
| `select`, `relation`, `file` | `<name>+` | Append incoming values to existing values. |
| `select`, `relation`, `file` | `<name>-` | Subtract incoming values from existing values. |
| `file` (multipart) | `field`, `+field`, `field+` | Replace / prepend / append uploaded files (generated stored names). |
| `password` | `<name>` | Hash supplied plain value with bcrypt (cost from field or 10); sets `plainPassword` / `passwordChanged`. |
| `autodate` | `<name>` | Ignored (no-op setter); values are maintained by the autodate save logic. |
| `bool`, `email`, `url`, `editor`, `date`, `json`, `geoPoint` | `<name>` | Set normalized value. |
| any | unknown | `record.set` ignores it; API bodies keep it in the request body for rules but do not persist it. |

At the REST record endpoints, modifier keys are resolved before validation; keys are processed sorted by key length ascending (stable for equal lengths), so a base key is processed before its longer modifier keys. Hidden fields are stripped from the submitted data for non-superusers (except the auth `password` field, which is handled by the auth form). The original API body is used as `@request.body` after modifier replacement.

## Examples

Create a collection with several field types (`curl`):

```bash
curl -X POST http://127.0.0.1:8090/api/collections \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "name": "posts",
    "type": "base",
    "fields": [
      {"name": "title", "type": "text", "required": true, "max": 120},
      {"name": "views", "type": "number", "onlyInt": true, "min": 0},
      {"name": "tags", "type": "select", "values": ["news", "tech"], "maxSelect": 3},
      {"name": "cover", "type": "file", "maxSelect": 1, "maxSize": 2097152,
       "mimeTypes": ["image/*"], "thumbs": ["300x300"]},
      {"name": "published", "type": "bool"},
      {"name": "meta", "type": "json"}
    ],
    "listRule": "",
    "viewRule": "",
    "createRule": "",
    "updateRule": "",
    "deleteRule": ""
  }'
```

Using the JS SDK to create a record with field modifiers:

```js
import PocketBase from 'pocketbase';

const pb = new PocketBase('http://127.0.0.1:8090');
await pb.collection('posts').create({
  title: 'Hello',
  'views+': 1,
  '+tags': ['news'],
  meta: { a: 1 },
});
```

## See also

- [Collections](collections.md)
- [Records](records.md)
- [API rules](api-rules.md)
- [Filter syntax](filter-syntax.md)
- [Files and thumbnails](files-and-thumbnails.md)
- [Authentication](authentication.md)
- [Collections API](../api/collections.md)
