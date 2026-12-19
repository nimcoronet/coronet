## Record field resolver and API rule helpers.
##
## Faithful port of PocketBase's core/record_field_resolver.go,
## record_field_resolver_runner.go and record_field_resolver_replace_expr.go.

import std/[json, tables, options, strutils, math, algorithm]
import regex
import ./types
import ./fields
import ./records
import ../db/[sqlite, query]
import ../tools/[search, fexpr, inflector, security, dbindex]

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

const
  EachModifier* = "each"
  IssetModifier* = "isset"
  LengthModifier* = "length"
  LowerModifier* = "lower"
  ChangedModifier* = "changed"

  MaxNestedRels = 6
  ConcatDelimiter = "-"

  DefaultAllowedFields = [
    r"^\w+[\w\.\:]*$",
    r"^\@request\.context$",
    r"^\@request\.method$",
    r"^\@request\.auth\.[\w\.\:]*\w+$",
    r"^\@request\.body\.[\w\.\:]*\w+$",
    r"^\@request\.query\.[\w\.\:]*\w+$",
    r"^\@request\.headers\.[\w\.\:]*\w+$",
    r"^\@collection\.\w+(\:\w+)?\.[\w\.\:]*\w+$",
  ]

  PlainRequestAuthFields = [
    "@request.auth." & FieldNameId,
    "@request.auth." & FieldNameCollectionId,
    "@request.auth." & FieldNameCollectionName,
    "@request.auth." & FieldNameEmail,
    "@request.auth." & FieldNameEmailVisibility,
    "@request.auth." & FieldNameVerified,
  ]

# ---------------------------------------------------------------------------
# Types
# ---------------------------------------------------------------------------

type
  RuleJoin = object
    collection: Collection
    tableAlias: string

  RecordFieldResolver* = ref object of FieldResolver
    app: App
    baseCollection: Collection
    requestInfo: RequestInfo
    staticRequestInfo: JsonNode
    allowedFieldsList: seq[string]
    joins: seq[Join]
    allowHiddenFieldsFlag: bool
    ruleJoins: seq[RuleJoin]
    joinAliasSuffix: string
    baseCollectionAlias: string

  Runner = ref object
    resolver: RecordFieldResolver
    fieldName: string
    activeProps: seq[string]
    activeCollectionName: string
    activeTableAlias: string
    nullifyMissingField: bool
    withMultiMatch: bool
    multiMatchActiveTableAlias: string
    multiMatch: ref MultiMatchSubquery

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

proc fail(msg: string) {.noreturn.} =
  raise newException(ValueError, msg)

proc regexFind(prop, pattern: string): seq[string] =
  let re = re2(pattern)
  var m: RegexMatch2
  if not prop.find(re, m):
    return @[]
  result = @[]
  for i in 0 ..< m.groupsCount:
    let sl = m.group(i)
    if sl.a <= sl.b and sl.a >= 0 and sl.b < prop.len:
      result.add prop[sl.a .. sl.b]
    else:
      result.add ""

proc isGoAtoi(s: string): bool =
  if s.len == 0:
    return false
  var i = 0
  if s[0] == '+' or s[0] == '-':
    i = 1
  if i >= s.len:
    return false
  while i < s.len:
    if s[i] < '0' or s[i] > '9':
      return false
    inc i
  try:
    discard parseBiggestInt(s)
    true
  except ValueError:
    false

proc formatFloatCompact(f: float): string =
  if f != f:
    return "NaN"
  if classify(f) == fcInf:
    return "+Inf"
  if classify(f) == fcNegInf:
    return "-Inf"
  if f == trunc(f) and abs(f) < 1.0e15:
    return $int64(f)
  $f

proc detJsonSorted(node: JsonNode): string =
  if node.isNil:
    return "null"
  case node.kind
  of JNull: "null"
  of JBool: (if node.bval: "true" else: "false")
  of JInt: $node.getBiggestInt()
  of JFloat: formatFloatCompact(node.fnum)
  of JString: $node
  of JArray:
    var parts: seq[string]
    for item in node.elems:
      parts.add detJsonSorted(item)
    "[" & parts.join(",") & "]"
  of JObject:
    var keys: seq[string]
    for k, _ in node:
      keys.add k
    keys.sort()
    var parts: seq[string]
    for k in keys:
      parts.add($newJString(k) & ":" & detJsonSorted(node[k]))
    "{" & parts.join(",") & "}"

proc jsonToStringNode(v: JsonNode): string =
  if v.isNil:
    return ""
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: formatFloatCompact(v.fnum)
  of JBool: (if v.bval: "true" else: "false")
  of JNull: ""
  of JArray, JObject: ""

proc castToStringNode(v: JsonNode): string =
  ## Approximates spf13/cast.ToStringE(v) for the values used by the resolver.
  if v.isNil:
    return ""
  case v.kind
  of JNull: ""
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: formatFloatCompact(v.fnum)
  of JBool: (if v.bval: "true" else: "false")
  of JArray, JObject: ""

proc nodeToDbValue(v: JsonNode): DbValue =
  if v.isNil or v.kind == JNull:
    return DbValue(kind: dvNull)
  case v.kind
  of JString: dbValue(v.str)
  of JInt: dbValue(int64(v.getBiggestInt()))
  of JFloat: dbValue(v.fnum)
  of JBool: dbValue(v.bval)
  of JArray, JObject: dbValue(detJsonSorted(v))
  of JNull: DbValue(kind: dvNull)

proc jsonEach(column: string): string =
  "json_each(CASE WHEN iif(json_valid([[" & column & "]]), json_type([[" &
    column & "]])='array', FALSE) THEN [[" & column &
    "]] ELSE json_array([[" & column & "]]) END)"

proc jsonArrayLength(column: string): string =
  "json_array_length(CASE WHEN iif(json_valid([[" & column & "]]), json_type([[" &
    column & "]])='array', FALSE) THEN [[" & column & "]] ELSE (CASE WHEN [[" &
    column & "]] = '' OR [[" & column & "]] IS NULL THEN json_array() ELSE json_array([[" &
    column & "]]) END) END)"

proc jsonExtract(column, path: string): string =
  var p = path
  if p.len > 0 and p[0] != '[':
    p = "." & p
  "(CASE WHEN json_valid([[" & column & "]]) THEN JSON_EXTRACT([[" & column &
    "]], '$" & p & "') ELSE JSON_EXTRACT(json_object('pb', [[" & column &
    "]]), '$.pb" & p & "') END)"

proc splitModifier(combined: string): tuple[name, modifier: string] =
  let parts = combined.split(':')
  if parts.len != 2:
    return (combined, "")
  case parts[1]
  of IssetModifier, EachModifier, LengthModifier, LowerModifier, ChangedModifier:
    return (parts[0], parts[1])
  else:
    fail("unknown modifier in " & goQuote(combined))

proc isMultiValuer(f: Field): bool =
  f of SelectField or f of FileField or f of RelationField

proc matchesAllowedField(field: string, allowed: seq[string]): bool =
  if allowed.len == 0:
    return true
  for pattern in allowed:
    try:
      let re = re2(pattern)
      if field.contains(re):
        return true
    except RegexError:
      discard
  false

proc hashExp(col: string, value: string): tuple[sql: string, params: Params] =
  let p = nextParamName("p")
  ("[[" & col & "]]={:" & p & "}", @[(p, dbValue(value))])

proc inExp(col: string, values: seq[string]): tuple[sql: string, params: Params] =
  if values.len == 0:
    return ("0=1", @[])
  if values.len == 1:
    return hashExp(col, values[0])
  var placeholders: seq[string]
  var params: Params = @[]
  for v in values:
    let p = nextParamName("p")
    placeholders.add("{:" & p & "}")
    params.add((p, dbValue(v)))
  ("[[" & col & "]] IN (" & placeholders.join(", ") & ")", params)

# ---------------------------------------------------------------------------
# Collection lookup (local helper, avoids depending on collections_db.nim)
# ---------------------------------------------------------------------------

proc lookupCollection(app: App, nameOrId: string): Collection =
  if app.isNil or nameOrId.len == 0:
    return nil
  if app.collectionsById.hasKey(nameOrId):
    return app.collectionsById[nameOrId]
  let low = nameOrId.toLowerAscii
  if app.collectionsByName.hasKey(low):
    return app.collectionsByName[low]
  nil

proc loadCollection(r: RecordFieldResolver, nameOrId: string): Collection =
  if r.baseCollection != nil and
     (nameOrId == r.baseCollection.name or nameOrId == r.baseCollection.id):
    return r.baseCollection
  lookupCollection(r.app, nameOrId)

# ---------------------------------------------------------------------------
# Auth record public export (static @request.auth data)
# ---------------------------------------------------------------------------

proc buildAuthPublicExport(auth: Record): JsonNode =
  result = newJObject()
  if auth.isNil:
    return newJNull()
  let c = auth.collection
  if c.isNil:
    return newJNull()
  for f in c.fields:
    if f.isNil:
      continue
    if not auth.data.isNil and auth.data.kind == JObject and auth.data.hasKey(f.name):
      if f of PasswordField:
        # PocketBase's PublicExport exports record.Get(name) which for
        # password fields is the plain component (the hash is never exposed).
        result[f.name] = newJString(auth.plainPassword)
      else:
        result[f.name] = auth.data[f.name].copy()
    else:
      result[f.name] = newJNull()
  if c.isAuth():
    result.delete(FieldNamePassword)
    result.delete(FieldNameTokenKey)
  result[FieldNameCollectionId] = newJString(c.id)
  result[FieldNameCollectionName] = newJString(c.name)
  if not auth.expand.isNil:
    result[FieldNameExpand] = auth.expand.copy()

# ---------------------------------------------------------------------------
# Constructor and accessors
# ---------------------------------------------------------------------------

proc newRecordFieldResolver*(app: App, baseCollection: Collection,
                             requestInfo: RequestInfo,
                             allowHiddenFields: bool): RecordFieldResolver =
  result = RecordFieldResolver(
    app: app,
    baseCollection: baseCollection,
    requestInfo: requestInfo,
    allowHiddenFieldsFlag: allowHiddenFields,
    joins: @[],
    ruleJoins: @[],
    allowedFieldsList: @DefaultAllowedFields,
  )

  result.staticRequestInfo = newJObject()
  if requestInfo != nil:
    result.staticRequestInfo["context"] = newJString(requestInfo.context)
    result.staticRequestInfo["method"] = newJString(requestInfo.httpMethod)
    result.staticRequestInfo["query"] =
      if requestInfo.query.isNil: newJNull() else: requestInfo.query.copy()
    result.staticRequestInfo["headers"] =
      if requestInfo.headers.isNil: newJNull() else: requestInfo.headers.copy()
    result.staticRequestInfo["body"] =
      if requestInfo.body.isNil: newJNull() else: requestInfo.body.copy()
    if requestInfo.auth.isNil:
      result.staticRequestInfo["auth"] = newJNull()
    else:
      result.staticRequestInfo["auth"] = buildAuthPublicExport(requestInfo.auth)

proc allowedFields*(r: RecordFieldResolver): seq[string] =
  result = @[]
  for f in r.allowedFieldsList:
    result.add f

proc setAllowedFields*(r: RecordFieldResolver, newAllowedFields: seq[string]) =
  r.allowedFieldsList = @[]
  for f in newAllowedFields:
    r.allowedFieldsList.add f

proc isNonFilterable(f: Field): bool =
  ## Hidden fields, and (NimBase divergence from PocketBase) every password
  ## field even when not hidden: filtering or sorting on a bcrypt hash would
  ## let a client recover it character by character (`pin ~ "$2a$10$a%"`).
  ## Only applies where hidden fields are not allowed (client filter/sort of
  ## non-superusers); API rules and superusers are unaffected.
  f.hidden or f of PasswordField

proc allowHiddenFields*(r: RecordFieldResolver): bool =
  r.allowHiddenFieldsFlag

proc setAllowHiddenFields*(r: RecordFieldResolver, allowHiddenFields: bool) =
  r.allowHiddenFieldsFlag = allowHiddenFields

# ---------------------------------------------------------------------------
# Static request field extraction
# ---------------------------------------------------------------------------

proc extractNestedVal(rawData: JsonNode, keys: seq[string]):
    tuple[ok: bool, val: JsonNode, err: string] =
  if keys.len == 0:
    return (false, nil, "at least one key should be provided")

  var cur = rawData
  for i, key in keys:
    if cur.isNil:
      return (false, nil, "expected map or array, got <nil>")
    case cur.kind
    of JObject:
      if not cur.hasKey(key):
        return (false, nil, "invalid key path - missing key " & goQuote(key))
      cur = cur[key]
    of JArray:
      var idx = 0
      var valid = key.len > 0
      if valid:
        var j = 0
        if key[0] == '+' or key[0] == '-':
          j = 1
        if j >= key.len:
          valid = false
        else:
          while j < key.len:
            if key[j] < '0' or key[j] > '9':
              valid = false
              break
            inc j
          if valid:
            try:
              idx = parseInt(key)
            except ValueError:
              valid = false
      if not valid or idx < 0 or idx >= cur.elems.len:
        return (false, nil,
          "invalid key path - invalid or missing array index " & goQuote(key))
      cur = cur.elems[idx]
    else:
      return (false, nil, "expected map or array, got " & $cur.kind)
    if i == keys.len - 1:
      return (true, cur, "")
  (false, nil, "invalid key path")

proc resolveStaticRequestField(r: RecordFieldResolver, path: seq[string]):
    ResolverResult =
  if path.len == 0:
    fail("at least one path key should be provided")

  let (lastProp, modifier) = splitModifier(path[^1])
  var keys = path
  keys[^1] = lastProp

  let extracted = extractNestedVal(r.staticRequestInfo, keys)
  if modifier == IssetModifier:
    if not extracted.ok:
      return ResolverResult(identifier: "FALSE")
    return ResolverResult(identifier: "TRUE")

  var resultVal = extracted.val
  var isNullValue = not extracted.ok or resultVal.isNil or resultVal.kind == JNull

  if not isNullValue:
    case resultVal.kind
    of JString:
      let field = if r.baseCollection.isNil: nil
                  else: r.baseCollection.getField(keys[^1])
      if field != nil and field.typeName == FieldTypeNumber:
        try:
          let nv = parseFloat(resultVal.str)
          resultVal = newJFloat(nv)
        except ValueError:
          discard
    of JBool, JInt, JFloat:
      discard
    else:
      resultVal = newJString(detJsonSorted(resultVal))

  if modifier.len > 0 and modifier != LowerModifier:
    fail("invalid modifier sequence " & lastProp & ":" & modifier)

  if isNullValue:
    return ResolverResult(identifier: "NULL")

  let placeholder = "f" & pseudorandomString(10)
  let dv = nodeToDbValue(resultVal)
  if modifier == LowerModifier:
    return ResolverResult(
      identifier: "LOWER({:" & placeholder & "})",
      params: @[(placeholder, dv)])
  ResolverResult(
    identifier: "{:" & placeholder & "}",
    params: @[(placeholder, dv)])

# ---------------------------------------------------------------------------
# Joins / query updates
# ---------------------------------------------------------------------------

proc registerRuleJoin(r: RecordFieldResolver, collection: Collection,
                      tableAlias: string) =
  for i in 0 ..< r.ruleJoins.len:
    if r.ruleJoins[i].tableAlias == tableAlias:
      r.ruleJoins[i].collection = collection
      return
  r.ruleJoins.add RuleJoin(collection: collection, tableAlias: tableAlias)

proc registerJoin(r: RecordFieldResolver, tableName, tableAlias, on: string,
                  params: Params = @[]) =
  let newJoin = Join(tableName: tableName, tableAlias: tableAlias,
    on: on, params: params)

  if not r.allowHiddenFieldsFlag:
    let c = r.loadCollection(tableName)
    if c != nil:
      if c.listRule.isNone:
        fail(goQuote(c.name) &
          " fields can be accessed only when allowHiddenFields is enabled or by superusers")
      r.registerRuleJoin(c, tableAlias)

  for i in 0 ..< r.joins.len:
    if r.joins[i].tableAlias == newJoin.tableAlias:
      r.joins[i] = newJoin
      return
  r.joins.add newJoin

proc cloneForRule(r: RecordFieldResolver, c: Collection,
                  tableAlias: string): RecordFieldResolver =
  RecordFieldResolver(
    app: r.app,
    baseCollection: c,
    requestInfo: r.requestInfo,
    staticRequestInfo: r.staticRequestInfo,
    allowedFieldsList: r.allowedFieldsList,
    joins: @[],
    allowHiddenFieldsFlag: true,
    ruleJoins: @[],
    joinAliasSuffix: pseudorandomString(8),
    baseCollectionAlias: tableAlias,
  )

proc updateQueryWithCollectionListRule(r: RecordFieldResolver, c: Collection,
                                       tableAlias: string, q: var SelectQuery) =
  if r.allowHiddenFieldsFlag or c.isNil or c.listRule.isNone or
     c.listRule.get == "":
    return

  let cloneR = r.cloneForRule(c, tableAlias)
  let ruleFilter = "id='' || (\n" & c.listRule.get & "\n)"

  var expr: string
  var params: Params
  try:
    (expr, params) = buildFilterExpr(ruleFilter, cloneR)
  except ValueError as e:
    fail("failed to build " & goQuote(c.name) &
      " ListRule join subquery filter expression: " & e.msg)

  q.andWhere(expr, params)

  if cloneR.joins.len > 0:
    q.`distinct` = true
    for j in cloneR.joins:
      q.addJoin("LEFT JOIN", j.tableName, j.tableAlias, j.on, j.params)

proc updateQueryWithDeduplicateConstraint(r: RecordFieldResolver,
                                         q: var SelectQuery) =
  discard r
  q.`distinct` = true

method updateQuery*(r: RecordFieldResolver, q: var SelectQuery) =
  if r.joins.len > 0:
    r.updateQueryWithDeduplicateConstraint(q)
    for join in r.joins:
      q.addJoin("LEFT JOIN", join.tableName, join.tableAlias, join.on,
        join.params)

  if r.ruleJoins.len > 0:
    for rj in r.ruleJoins:
      r.updateQueryWithCollectionListRule(rj.collection, rj.tableAlias, q)

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

proc processActiveProps(r: Runner): ResolverResult
proc finalizeActivePropsProcessing(r: Runner, collection: Collection,
                                   prop: string, propDepth: int): ResolverResult

proc processCollectionField(r: Runner): ResolverResult =
  if r.activeProps.len < 3:
    fail("invalid @collection field path in " & goQuote(r.fieldName))

  let collectionParts = r.activeProps[1].split(':', 1)
  let collection = r.resolver.loadCollection(collectionParts[0])
  if collection.isNil:
    fail("failed to load collection " & goQuote(r.activeProps[1]) &
      " from field path " & goQuote(r.fieldName))

  r.activeCollectionName = collection.name
  if collectionParts.len == 2 and collectionParts[1] != "":
    r.activeTableAlias = columnify("__collection_alias" & ConcatDelimiter &
      collectionParts[1]) & r.resolver.joinAliasSuffix
  else:
    r.activeTableAlias = columnify("__collection" & ConcatDelimiter &
      r.activeCollectionName) & r.resolver.joinAliasSuffix

  r.withMultiMatch = true

  r.resolver.registerJoin(columnify(collection.name), r.activeTableAlias, "")

  r.multiMatchActiveTableAlias = "__mm" & ConcatDelimiter & r.activeTableAlias
  r.multiMatch.joins.add Join(
    tableName: columnify(collection.name),
    tableAlias: r.multiMatchActiveTableAlias)

  r.activeProps = r.activeProps[2 .. ^1]
  r.processActiveProps()

proc processRequestAuthField(r: Runner): ResolverResult =
  if r.resolver.requestInfo.isNil or r.resolver.requestInfo.auth.isNil or
     r.resolver.requestInfo.auth.collection.isNil:
    return ResolverResult(identifier: "NULL")

  var isPlain = false
  for p in PlainRequestAuthFields:
    if r.fieldName == p:
      isPlain = true
      break
  if isPlain:
    return r.resolver.resolveStaticRequestField(r.activeProps[1 .. ^1])

  let collection = r.resolver.requestInfo.auth.collection
  r.activeCollectionName = collection.name
  r.activeTableAlias = "__auth" & ConcatDelimiter &
    columnify(r.activeCollectionName) & r.resolver.joinAliasSuffix

  let mainOn = hashExp(r.activeTableAlias & ".id",
    r.resolver.requestInfo.auth.id)
  r.resolver.registerJoin(columnify(r.activeCollectionName),
    r.activeTableAlias, mainOn.sql, mainOn.params)

  r.multiMatchActiveTableAlias = "__mm" & ConcatDelimiter & r.activeTableAlias
  let mmOn = hashExp(r.multiMatchActiveTableAlias & ".id",
    r.resolver.requestInfo.auth.id)
  r.multiMatch.joins.add Join(
    tableName: columnify(r.activeCollectionName),
    tableAlias: r.multiMatchActiveTableAlias,
    on: mmOn.sql,
    params: mmOn.params)

  r.activeProps = r.activeProps[2 .. ^1]
  r.processActiveProps()

proc toSlice(value: JsonNode): seq[JsonNode] =
  if value.isNil or value.kind == JNull:
    return @[]
  if value.kind == JArray:
    return value.elems
  @[value]

proc toUniqueStringSlice(raw: JsonNode): seq[string] =
  var vals: seq[string]
  if raw.isNil or raw.kind == JNull:
    discard
  elif raw.kind == JString:
    let s = raw.str
    if s.len > 0:
      if '[' in s:
        try:
          let parsed = parseJson(s)
          if parsed.kind == JArray:
            var allStrings = true
            var tmp: seq[string]
            for e in parsed.elems:
              if e.kind == JString:
                tmp.add e.str
              else:
                allStrings = false
                break
            if allStrings:
              vals = tmp
            else:
              vals = @[s]
          else:
            vals = @[s]
        except CatchableError:
          vals = @[s]
      else:
        vals = @[s]
  elif raw.kind == JArray:
    for e in raw.elems:
      if e.kind == JString:
        vals.add e.str
      elif e.kind in {JInt, JFloat, JBool}:
        vals.add jsonToStringNode(e)
  elif raw.kind in {JInt, JFloat, JBool}:
    vals.add jsonToStringNode(raw)

  var seen: seq[string]
  for v in vals:
    if v.len == 0:
      continue
    if v in seen:
      continue
    seen.add v
  seen

proc processRequestBodyChangedModifier(r: Runner,
                                       bodyField: Field): ResolverResult =
  let name = bodyField.name
  let aliasFilter = "@request.body." & name & ":isset = true && @request.body." &
    name & " != " & name
  var aliasExpr: string
  var aliasParams: Params
  try:
    (aliasExpr, aliasParams) = buildFilterExpr(aliasFilter, r.resolver)
  except ValueError as e:
    fail(e.msg)

  let placeholder = "@changed@" & name & pseudorandomString(8)
  let replaceTarget = placeholder
  let replacement = aliasExpr

  result = ResolverResult(
    identifier: placeholder,
    nullFallback: NullFallbackDisabled,
    noCoalesce: true,
    params: aliasParams,
    afterBuild: proc (expr: string): string =
      expr.replace(replaceTarget, replacement))

proc processRequestBodyLowerModifier(r: Runner,
                                     bodyField: Field): ResolverResult =
  var rawValue = ""
  if r.resolver.requestInfo != nil and
     not r.resolver.requestInfo.body.isNil and
     r.resolver.requestInfo.body.kind == JObject and
     r.resolver.requestInfo.body.hasKey(bodyField.name):
    rawValue = castToStringNode(r.resolver.requestInfo.body[bodyField.name])
  let placeholder = "infoLower" & bodyField.name & pseudorandomString(8)
  ResolverResult(
    identifier: "LOWER({:" & placeholder & "})",
    params: @[(placeholder, dbValue(rawValue))])

proc processRequestBodyLengthModifier(r: Runner,
                                      bodyField: Field): ResolverResult =
  if not isMultiValuer(bodyField):
    fail("field " & goQuote(bodyField.name) &
      " doesn't support multivalue operations")
  var bodyVal: JsonNode = nil
  if r.resolver.requestInfo != nil and
     not r.resolver.requestInfo.body.isNil and
     r.resolver.requestInfo.body.kind == JObject and
     r.resolver.requestInfo.body.hasKey(bodyField.name):
    bodyVal = r.resolver.requestInfo.body[bodyField.name]
  let bodyItems = toSlice(bodyVal)
  ResolverResult(identifier: $bodyItems.len)

proc processRequestBodyEachModifier(r: Runner,
                                    bodyField: Field): ResolverResult =
  if not isMultiValuer(bodyField):
    fail("field " & goQuote(bodyField.name) &
      " doesn't support multivalue operations")
  var bodyVal: JsonNode = nil
  if r.resolver.requestInfo != nil and
     not r.resolver.requestInfo.body.isNil and
     r.resolver.requestInfo.body.kind == JObject and
     r.resolver.requestInfo.body.hasKey(bodyField.name):
    bodyVal = r.resolver.requestInfo.body[bodyField.name]
  let bodyItems = toSlice(bodyVal)

  var arr = newJArray()
  for item in bodyItems:
    arr.add (if item.isNil: newJNull() else: item)
  let bodyItemsRaw = detJsonSorted(arr)

  let placeholder = "dataEach" & pseudorandomString(8)
  let cleanFieldName = columnify(bodyField.name)
  let jeTable = "json_each({:" & placeholder & "})"
  let jeAlias = "__dataEach_je" & ConcatDelimiter & cleanFieldName &
    r.resolver.joinAliasSuffix

  r.resolver.registerJoin(jeTable, jeAlias, "")

  result = ResolverResult(
    identifier: "[[" & jeAlias & ".value]]",
    params: @[(placeholder, dbValue(bodyItemsRaw))])

  if bodyField.isMultiple:
    r.withMultiMatch = true

  if r.withMultiMatch:
    let placeholder2 = "mm" & placeholder
    let jeTable2 = "json_each({:" & placeholder2 & "})"
    let jeAlias2 = "__mm" & ConcatDelimiter & jeAlias

    r.multiMatch.joins.add Join(tableName: jeTable2, tableAlias: jeAlias2)
    r.multiMatch.params.add((placeholder2, dbValue(bodyItemsRaw)))
    r.multiMatch.valueIdentifier = "[[" & jeAlias2 & ".value]]"
    result.multiMatchSubquery = r.multiMatch

proc processRequestBodyRelationField(r: Runner, bodyField: Field):
    ResolverResult =
  if not (bodyField of RelationField):
    fail("failed to initialize data relation field " & goQuote(bodyField.name))
  let relField = RelationField(bodyField)

  let dataRelCollection = r.resolver.loadCollection(relField.collectionId)
  if dataRelCollection.isNil:
    fail("failed to load collection " & goQuote(relField.collectionId) &
      " from data field " & goQuote(relField.name))

  var dataRelIds: seq[string]
  if r.resolver.requestInfo != nil and
     not r.resolver.requestInfo.body.isNil and
     r.resolver.requestInfo.body.kind == JObject and
     r.resolver.requestInfo.body.fields.len != 0:
    if r.resolver.requestInfo.body.hasKey(relField.name):
      dataRelIds = toUniqueStringSlice(r.resolver.requestInfo.body[relField.name])
  if dataRelIds.len == 0:
    return ResolverResult(identifier: "NULL")

  r.activeCollectionName = dataRelCollection.name
  r.activeTableAlias = columnify("__data" & ConcatDelimiter &
    dataRelCollection.name & ConcatDelimiter & relField.name) &
    r.resolver.joinAliasSuffix

  let mainIn = inExp(r.activeTableAlias & ".id", dataRelIds)
  r.resolver.registerJoin(r.activeCollectionName, r.activeTableAlias,
    mainIn.sql, mainIn.params)

  if relField.isMultiple:
    r.withMultiMatch = true

  r.multiMatchActiveTableAlias = "__mm" & ConcatDelimiter & r.activeTableAlias
  let mmIn = inExp(r.multiMatchActiveTableAlias & ".id", dataRelIds)
  r.multiMatch.joins.add Join(
    tableName: r.activeCollectionName,
    tableAlias: r.multiMatchActiveTableAlias,
    on: mmIn.sql,
    params: mmIn.params)

  r.activeProps = r.activeProps[3 .. ^1]
  r.processActiveProps()

proc processActiveProps(r: Runner): ResolverResult =
  let totalProps = r.activeProps.len

  for i, prop in r.activeProps:
    let collection = r.resolver.loadCollection(r.activeCollectionName)
    if collection.isNil:
      fail("failed to resolve field " & goQuote(prop))

    if i == totalProps - 1:
      return finalizeActivePropsProcessing(r, collection, prop, i)

    let field = collection.getField(prop)

    if field != nil and field.isNonFilterable and not r.resolver.allowHiddenFieldsFlag:
      fail("non-filterable field " & goQuote(prop))

    if field != nil and
       (field.typeName == FieldTypeJson or field.typeName == FieldTypeGeoPoint):
      var jsonPath = ""
      for j, p in r.activeProps[i + 1 .. ^1]:
        if isGoAtoi(p):
          jsonPath.add "[" & columnify(p) & "]"
        else:
          if j > 0:
            jsonPath.add "."
          jsonPath.add columnify(p)

      result = ResolverResult(
        identifier: jsonExtract(r.activeTableAlias & "." & columnify(prop),
          jsonPath),
        nullFallback: NullFallbackDisabled,
        noCoalesce: true)
      if r.withMultiMatch:
        r.multiMatch.valueIdentifier = jsonExtract(
          r.multiMatchActiveTableAlias & "." & columnify(prop), jsonPath)
        result.multiMatchSubquery = r.multiMatch
      return result

    if i >= MaxNestedRels:
      fail("max nested relations reached for field " & goQuote(prop))

    if field.isNil:
      let parts = regexFind(prop, r"^(\w+)_via_(\w+)$")
      if parts.len != 2:
        if r.nullifyMissingField:
          return ResolverResult(identifier: "NULL")
        fail("failed to resolve field " & goQuote(prop))

      let backCollection = r.resolver.loadCollection(parts[0])
      if backCollection.isNil:
        if r.nullifyMissingField:
          return ResolverResult(identifier: "NULL")
        fail("failed to load back relation field " & goQuote(prop) & " collection")

      let backField = backCollection.getField(parts[1])
      if backField.isNil:
        if r.nullifyMissingField:
          return ResolverResult(identifier: "NULL")
        fail("missing back relation field " & goQuote(parts[1]))

      if backField.typeName != FieldTypeRelation:
        if r.nullifyMissingField:
          return ResolverResult(identifier: "NULL")
        fail("invalid back relation field " & goQuote(parts[1]))

      if backField.hidden and not r.resolver.allowHiddenFieldsFlag:
        fail("non-filterable back relation field " & goQuote(backField.name))

      if not (backField of RelationField):
        fail("failed to initialize back relation field " &
          goQuote(backField.name))
      let backRelField = RelationField(backField)
      if backRelField.collectionId != collection.id:
        if r.nullifyMissingField:
          return ResolverResult(identifier: "NULL")
        fail("invalid collection reference of a back relation field " &
          goQuote(backField.name))

      let cleanProp = columnify(prop)
      let cleanBackFieldName = columnify(backRelField.name)
      let newTableAlias = r.activeTableAlias & ConcatDelimiter & cleanProp &
        r.resolver.joinAliasSuffix
      let newCollectionName = columnify(backCollection.name)
      let isBackRelMultiple = backRelField.isMultiple

      if not isBackRelMultiple:
        let on = "[[" & newTableAlias & "." & cleanBackFieldName & "]] = [[" &
          r.activeTableAlias & ".id]]"
        r.resolver.registerJoin(newCollectionName, newTableAlias, on)
      else:
        let jeAlias = "__je" & ConcatDelimiter & newTableAlias
        let on = "[[" & r.activeTableAlias & ".id]] IN (SELECT [[" & jeAlias &
          ".value]] FROM " & jsonEach(newTableAlias & "." & cleanBackFieldName) &
          " {{" & jeAlias & "}})"
        r.resolver.registerJoin(newCollectionName, newTableAlias, on)

      r.activeCollectionName = newCollectionName
      r.activeTableAlias = newTableAlias

      if isBackRelMultiple:
        r.withMultiMatch = true
      elif not r.withMultiMatch:
        let idx = findSingleColumnUniqueIndex(backCollection.indexes,
          backRelField.name)
        r.withMultiMatch = not idx.found

      let newTableAlias2 = r.multiMatchActiveTableAlias & ConcatDelimiter &
        cleanProp & r.resolver.joinAliasSuffix

      if not isBackRelMultiple:
        let on2 = "[[" & newTableAlias2 & "." & cleanBackFieldName &
          "]] = [[" & r.multiMatchActiveTableAlias & ".id]]"
        r.multiMatch.joins.add Join(
          tableName: newCollectionName,
          tableAlias: newTableAlias2,
          on: on2)
      else:
        let jeAlias2 = "__je" & ConcatDelimiter & newTableAlias2
        let on2 = "[[" & r.multiMatchActiveTableAlias & ".id]] IN (SELECT [[" &
          jeAlias2 & ".value]] FROM " &
          jsonEach(newTableAlias2 & "." & cleanBackFieldName) & " {{" &
          jeAlias2 & "}})"
        r.multiMatch.joins.add Join(
          tableName: newCollectionName,
          tableAlias: newTableAlias2,
          on: on2)

      r.multiMatchActiveTableAlias = newTableAlias2
      continue

    # direct relation
    if field.typeName != FieldTypeRelation:
      fail("field " & goQuote(prop) & " is not a valid relation")

    if not (field of RelationField):
      fail("failed to initialize relation field " & goQuote(prop))
    let relField = RelationField(field)

    let relCollection = r.resolver.loadCollection(relField.collectionId)
    if relCollection.isNil:
      fail("failed to load field " & goQuote(prop) & " collection")

    if not relField.isMultiple and i == totalProps - 2 and
       r.activeProps[i + 1] == FieldNameId:
      return finalizeActivePropsProcessing(r, collection, relField.name, i)

    let cleanFieldName = columnify(relField.name)
    let prefixedFieldName = r.activeTableAlias & "." & cleanFieldName
    let newTableAlias = r.activeTableAlias & ConcatDelimiter & cleanFieldName &
      r.resolver.joinAliasSuffix
    let newCollectionName = relCollection.name

    if not relField.isMultiple:
      let on = "[[" & newTableAlias & ".id]] = [[" & prefixedFieldName & "]]"
      r.resolver.registerJoin(columnify(newCollectionName), newTableAlias, on)
    else:
      let jeAlias = "__je" & ConcatDelimiter & newTableAlias
      r.resolver.registerJoin(jsonEach(prefixedFieldName), jeAlias, "")
      let on = "[[" & newTableAlias & ".id]] = [[" & jeAlias & ".value]]"
      r.resolver.registerJoin(columnify(newCollectionName), newTableAlias, on)

    r.activeCollectionName = newCollectionName
    r.activeTableAlias = newTableAlias

    if relField.isMultiple:
      r.withMultiMatch = true

    let newTableAlias2 = r.multiMatchActiveTableAlias & ConcatDelimiter &
      cleanFieldName
    let prefixedFieldName2 = r.multiMatchActiveTableAlias & "." & cleanFieldName

    if not relField.isMultiple:
      r.multiMatch.joins.add Join(
        tableName: columnify(newCollectionName),
        tableAlias: newTableAlias2,
        on: "[[" & newTableAlias2 & ".id]] = [[" & prefixedFieldName2 & "]]")
    else:
      let jeAlias2 = r.multiMatchActiveTableAlias & ConcatDelimiter &
        cleanFieldName & ConcatDelimiter & "je"
      r.multiMatch.joins.add Join(
        tableName: jsonEach(prefixedFieldName2),
        tableAlias: jeAlias2)
      r.multiMatch.joins.add Join(
        tableName: columnify(newCollectionName),
        tableAlias: newTableAlias2,
        on: "[[" & newTableAlias2 & ".id]] = [[" & jeAlias2 & ".value]]")

    r.multiMatchActiveTableAlias = newTableAlias2
    continue

  fail("failed to resolve field " & goQuote(r.fieldName))

proc finalizeActivePropsProcessing(r: Runner, collection: Collection,
                                   prop: string, propDepth: int):
    ResolverResult =
  discard propDepth
  let (name, modifier) = splitModifier(prop)

  let field = collection.getField(name)
  if field.isNil:
    if r.nullifyMissingField:
      return ResolverResult(identifier: "NULL")
    fail("unknown field " & goQuote(name))

  if field.isNonFilterable and not r.resolver.allowHiddenFieldsFlag:
    fail("non-filterable field " & goQuote(name))

  let multiVal = isMultiValuer(field)
  let cleanFieldName = columnify(field.name)

  if modifier == LengthModifier and multiVal:
    let jePair = r.activeTableAlias & "." & cleanFieldName
    result = ResolverResult(identifier: jsonArrayLength(jePair))
    if r.withMultiMatch:
      let jePair2 = r.multiMatchActiveTableAlias & "." & cleanFieldName
      r.multiMatch.valueIdentifier = jsonArrayLength(jePair2)
      result.multiMatchSubquery = r.multiMatch
    return result

  if modifier == EachModifier and multiVal:
    let jePair = r.activeTableAlias & "." & cleanFieldName
    let jeAlias = "__je" & ConcatDelimiter & r.activeTableAlias &
      ConcatDelimiter & cleanFieldName & r.resolver.joinAliasSuffix
    r.resolver.registerJoin(jsonEach(jePair), jeAlias, "")

    result = ResolverResult(identifier: "[[" & jeAlias & ".value]]")

    if field.isMultiple:
      r.withMultiMatch = true

    if r.withMultiMatch:
      let jePair2 = r.multiMatchActiveTableAlias & "." & cleanFieldName
      let jeAlias2 = "__je" & ConcatDelimiter & r.multiMatchActiveTableAlias &
        ConcatDelimiter & cleanFieldName & r.resolver.joinAliasSuffix
      r.multiMatch.joins.add Join(
        tableName: jsonEach(jePair2),
        tableAlias: jeAlias2)
      r.multiMatch.valueIdentifier = "[[" & jeAlias2 & ".value]]"
      result.multiMatchSubquery = r.multiMatch
    return result

  # default
  result = ResolverResult(
    identifier: "[[" & r.activeTableAlias & "." & cleanFieldName & "]]")

  if r.withMultiMatch:
    r.multiMatch.valueIdentifier = "[[" & r.multiMatchActiveTableAlias & "." &
      cleanFieldName & "]]"
    result.multiMatchSubquery = r.multiMatch

  if field.name == FieldNameEmail and not r.resolver.allowHiddenFieldsFlag and
     collection.isAuth():
    let alias = r.activeTableAlias
    result.afterBuild = proc (expr: string): string =
      "((" & expr & ") AND ([[" & alias & "." & FieldNameEmailVisibility &
        "]] = TRUE))"

  if field.typeName == FieldTypeJson:
    result.nullFallback = NullFallbackDisabled
    result.noCoalesce = true
    result.identifier = jsonExtract(r.activeTableAlias & "." & cleanFieldName, "")
    if r.withMultiMatch:
      r.multiMatch.valueIdentifier = jsonExtract(
        r.multiMatchActiveTableAlias & "." & cleanFieldName, "")

  if modifier == LowerModifier:
    result.identifier = "LOWER(" & result.identifier & ")"
    if r.withMultiMatch:
      r.multiMatch.valueIdentifier = "LOWER(" & r.multiMatch.valueIdentifier & ")"

proc prepare(r: Runner) =
  r.activeProps = r.fieldName.split('.')
  r.activeCollectionName = r.resolver.baseCollection.name
  if r.resolver.baseCollectionAlias == "":
    r.activeTableAlias = columnify(r.activeCollectionName)
  else:
    r.activeTableAlias = r.resolver.baseCollectionAlias

  r.nullifyMissingField = r.activeProps[0] == "@request"

  r.multiMatch = new(MultiMatchSubquery)
  r.multiMatch.targetTableAlias = r.activeTableAlias
  r.multiMatch.params = @[]
  r.multiMatch.fromTableName = columnify(r.activeCollectionName)
  r.multiMatch.fromTableAlias = "__mm" & ConcatDelimiter & r.activeTableAlias
  r.multiMatchActiveTableAlias = r.multiMatch.fromTableAlias
  r.withMultiMatch = false

proc run(r: Runner): ResolverResult =
  if r.resolver.allowedFieldsList.len > 0 and
     not matchesAllowedField(r.fieldName, r.resolver.allowedFieldsList):
    fail("failed to resolve field " & goQuote(r.fieldName))

  r.prepare()

  if r.activeProps[0] == "@collection":
    return r.processCollectionField()

  if r.activeProps[0] == "@request":
    if r.resolver.requestInfo.isNil:
      return ResolverResult(identifier: "NULL")

    if r.fieldName.startsWith("@request.auth."):
      return r.processRequestAuthField()

    let totalProps = r.activeProps.len
    if r.fieldName.startsWith("@request.body.") and totalProps > 2:
      let (name, modifier) = splitModifier(r.activeProps[2])
      let bodyField = r.resolver.baseCollection.getField(name)
      if bodyField.isNil:
        return r.resolver.resolveStaticRequestField(r.activeProps[1 .. ^1])

      if bodyField.typeName == FieldTypeRelation and totalProps > 3:
        return r.processRequestBodyRelationField(bodyField)

      if totalProps == 3:
        case modifier
        of EachModifier:
          return r.processRequestBodyEachModifier(bodyField)
        of LengthModifier:
          return r.processRequestBodyLengthModifier(bodyField)
        of LowerModifier:
          return r.processRequestBodyLowerModifier(bodyField)
        of ChangedModifier:
          return r.processRequestBodyChangedModifier(bodyField)
        else:
          discard

    return r.resolver.resolveStaticRequestField(r.activeProps[1 .. ^1])

  r.processActiveProps()

method resolve*(r: RecordFieldResolver, field: string): ResolverResult =
  let runner = Runner(resolver: r, fieldName: field)
  runner.run()

# ---------------------------------------------------------------------------
# Public rule helpers
# ---------------------------------------------------------------------------

proc buildRuleFilter*(app: App, c: Collection, rule: string,
                      requestInfo: RequestInfo):
    tuple[expr: string, params: Params, resolver: RecordFieldResolver] =
  let resolver = newRecordFieldResolver(app, c, requestInfo, true)
  if rule.len == 0:
    return ("", @[], resolver)
  let (expr, params) = buildFilterExpr(rule, resolver)
  (expr, params, resolver)

proc ruleWhere*(app: App, c: Collection, rule: string,
                requestInfo: RequestInfo):
    tuple[expr: string, params: Params, resolver: RecordFieldResolver] =
  buildRuleFilter(app, c, rule, requestInfo)

proc recordMatchesRule*(app: App, c: Collection, recordId, rule: string,
                        requestInfo: RequestInfo, allowHiddenFields = true): bool =
  ## Whether the record matches `rule`. Pass `allowHiddenFields = false` for
  ## client-supplied filters (e.g. realtime subscription options), so hidden
  ## and password fields can't be used as an oracle.
  if app.isNil or app.db.isNil or c.isNil:
    return false
  var q = newSelect(quoteIdent(c.name))
  q.selects = @["(1)"]
  let idParam = nextParamName("p")
  q.andWhere(quoteIdent(c.name) & "." & quoteIdent(FieldNameId) &
    " = :" & idParam, @[(idParam, dbValue(recordId))])

  if rule.len > 0:
    let resolver = newRecordFieldResolver(app, c, requestInfo, allowHiddenFields)
    let (expr, params) = buildFilterExpr(rule, resolver)
    if expr.len > 0:
      q.andWhere(expr, params)
    resolver.updateQuery(q)

  q.limit = 1
  let rows = app.db.query(q.build(), q.params)
  rows.len > 0

proc rowToRecord(c: Collection, row: Row): Record =
  recordFromRow(c, row)

proc findRecordsByFilter*(app: App, c: Collection, filter: string,
                          sort = "", limit = 0, offset = 0,
                          params: JsonNode = nil): seq[Record] =
  if app.isNil or app.db.isNil or c.isNil:
    return @[]

  var q = newSelect(quoteIdent(c.name))
  q.selects = @[columnify(c.name) & ".*"]

  let resolver = newRecordFieldResolver(app, c, nil, true)

  if filter.len > 0:
    var replacements: JsonNode = params
    var expr: string
    var fparams: Params
    try:
      (expr, fparams) = buildFilterExpr(filter, resolver, replacements)
    except ValueError as e:
      fail("invalid filter expression: " & e.msg)
    if expr.len > 0:
      q.andWhere(expr, fparams)

  if sort.len > 0:
    for sortField in parseSortFromString(sort):
      let expr = buildSortExpr(sortField, resolver)
      if expr.len > 0:
        q.orderBy.add expr

  resolver.updateQuery(q)

  if offset > 0:
    q.offset = offset
  if limit > 0:
    q.limit = limit

  let rows = app.db.query(q.build(), q.params)
  result = @[]
  for row in rows:
    result.add rowToRecord(c, row)

proc findFirstRecordByFilter*(app: App, c: Collection, filter: string,
                              params: JsonNode = nil): Record =
  let records = findRecordsByFilter(app, c, filter, "", 1, 0, params)
  if records.len == 0:
    return nil
  records[0]

proc canAccessRecord*(app: App, r: Record, requestInfo: RequestInfo,
                      rule: Option[string]): bool =
  if requestInfo != nil and requestInfo.auth != nil and
     requestInfo.auth.isSuperuser():
    return true
  if rule.isNone:
    return false
  if rule.get == "":
    return true
  if r.isNil or r.collection.isNil:
    return false
  try:
    recordMatchesRule(app, r.collection, r.id, rule.get, requestInfo)
  except CatchableError:
    false
