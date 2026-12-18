## Field types: base methods, registry and JSON (de)serialization.
##
## Every concrete field type (TextField, NumberField, ...) is declared in types.nim and
## overrides the methods below. See docs/CORE-SPEC.md "fields.nim" and
## docs/pocketbase-ref/03-collections-fields.md for the exact PocketBase behaviour.

import std/[json, tables]
import types

export types

# ---------------------------------------------------------------- base methods

method typeName*(f: Field): string {.base.} =
  ## The JSON "type" value, e.g. "text".
  raise newException(ValueError, "typeName not implemented")

method columnType*(f: Field): string {.base.} =
  ## SQLite column definition (type + default), e.g. "TEXT DEFAULT '' NOT NULL".
  "JSON DEFAULT NULL"

method isMultiple*(f: Field): bool {.base.} =
  ## True for select/file/relation fields with maxSelect > 1 (array values).
  false

method zeroValue*(f: Field): JsonNode {.base.} =
  ## Canonical empty value (e.g. "" for text, 0 for number, false for bool, [] for multiple).
  newJNull()

method prepareValue*(f: Field, record: Record, raw: JsonNode): JsonNode {.base.} =
  ## Normalises/casts a raw input value (from JSON, form strings or DB) into the
  ## canonical JSON representation stored in `record.data` (e.g. "12" -> 12 for number).
  raw

method toDbValue*(f: Field, record: Record, value: JsonNode): DbValue {.base.} =
  ## Canonical JSON value -> value bound in INSERT/UPDATE.
  dbValue(value)

method fromDbValue*(f: Field, record: Record, v: DbValue): JsonNode {.base.} =
  ## Column value read from SQLite -> canonical JSON value (via prepareValue).
  f.prepareValue(record, v.toJson)

method validateValue*(f: Field, app: App, record: Record): JsonNode {.base.} =
  ## Validates record.data[f.name]. Returns nil when valid, otherwise
  ## fieldError("validation_xxx", "message").
  nil

method validateSettings*(f: Field, app: App, collection: Collection): JsonNode {.base.} =
  ## Validates the field options. Returns nil or a JObject {optionName: fieldError(...)}.
  nil

method optionsToJson*(f: Field, node: JsonNode) {.base.} =
  ## Adds the type specific option keys to `node` (base keys are written by fieldToJson).
  discard

method optionsFromJson*(f: Field, node: JsonNode) {.base.} =
  ## Reads the type specific option keys from `node` (missing keys keep defaults).
  discard

method onRecordSave*(f: Field, app: App, record: Record) {.base.} =
  ## Called right before a record is persisted (after validation). Used e.g. by
  ## autodate (set timestamps) and text (autogenerate). Default: no-op.
  discard

# ---------------------------------------------------------------- registry

type FieldFactory* = proc (): Field {.closure.}

var fieldFactories {.threadvar.}: Table[string, FieldFactory]

proc registerFieldType*(name: string, factory: FieldFactory) =
  fieldFactories[name] = factory

proc newFieldByType*(typeName: string): Field =
  ## Creates an empty field of the given type. Raises ValueError for unknown types.
  if typeName notin fieldFactories:
    raise newException(ValueError, "unknown field type: " & typeName)
  fieldFactories[typeName]()

proc fieldTypes*(): seq[string] =
  for k in fieldFactories.keys: result.add k

# ---------------------------------------------------------------- json

proc fieldToJson*(f: Field): JsonNode =
  ## {"id","name","type","system","hidden","presentable", <options...>} — same keys as PocketBase.
  result = %*{
    "hidden": f.hidden,
    "id": f.id,
    "name": f.name,
    "presentable": f.presentable,
    "system": f.system,
    "type": f.typeName,
  }
  if f.help.len > 0: result["help"] = %f.help
  f.optionsToJson(result)

proc fieldFromJson*(node: JsonNode): Field =
  ## Builds a field from its JSON. Raises ValueError for unknown/missing type.
  if node.kind != JObject or not node.hasKey("type") or node["type"].kind != JString:
    raise newException(ValueError, "invalid field definition")
  result = newFieldByType(node["type"].str)
  result.id = node{"id"}.getStr
  result.name = node{"name"}.getStr
  result.system = node{"system"}.getBool
  result.hidden = node{"hidden"}.getBool
  result.presentable = node{"presentable"}.getBool
  result.help = node{"help"}.getStr
  result.required = node{"required"}.getBool
  result.optionsFromJson(node)
