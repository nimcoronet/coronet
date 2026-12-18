## Collection model, JSON serialization, normalization and validation.
##
## Port of PocketBase `core/collection_model*.go`, `core/collection_validate.go`
## and the view options validation.

import std/[json, options, tables, strutils, sets]
import ../tools/[security, datetime, fexpr, dbindex, inflector]
import types
import fields
import tablesync

export types

# ---------------------------------------------------------------------------
# Default auth templates (exact PocketBase strings)

const
  DefaultVerificationSubject* = "Verify your {APP_NAME} email"
  DefaultVerificationBody* = """<p>Hello,</p>
<p>Thank you for joining us at {APP_NAME}.</p>
<p>Click on the button below to verify your email address.</p>
<p>
  <a class="btn" href="{APP_URL}/_/#/auth/confirm-verification/{TOKEN}" target="_blank" rel="noopener">Verify</a>
</p>
<p><i>If you didn't recently register, please ignore this email.</i></p>
<p>
  Thanks,<br/>
  {APP_NAME} team
</p>"""

  DefaultResetPasswordSubject* = "Reset your {APP_NAME} password"
  DefaultResetPasswordBody* = """<p>Hello,</p>
<p>Click on the button below to reset your password.</p>
<p>
  <a class="btn" href="{APP_URL}/_/#/auth/confirm-password-reset/{TOKEN}" target="_blank" rel="noopener">Reset password</a>
</p>
<p><i>If you didn't ask to reset your password, please ignore this email.</i></p>
<p>
  Thanks,<br/>
  {APP_NAME} team
</p>"""

  DefaultConfirmEmailChangeSubject* = "Confirm your {APP_NAME} new email address"
  DefaultConfirmEmailChangeBody* = """<p>Hello,</p>
<p>Click on the button below to confirm your new email address.</p>
<p>
  <a class="btn" href="{APP_URL}/_/#/auth/confirm-email-change/{TOKEN}" target="_blank" rel="noopener">Confirm new email</a>
</p>
<p><i>If you didn't ask to change your email address, please ignore this email.</i></p>
<p>
  Thanks,<br/>
  {APP_NAME} team
</p>"""

  DefaultOTPSubject* = "OTP for {APP_NAME}"
  DefaultOTPBody* = """<p>Hello,</p>
<p>Your one-time password is: <strong>{OTP}</strong></p>
<p><i>If you didn't ask for the one-time password, you can ignore this email.</i></p>
<p>
  Thanks,<br/>
  {APP_NAME} team
</p>"""

  DefaultAuthAlertSubject* = "Login from a new location"
  DefaultAuthAlertBody* = """<p>Hello,</p>
<p>We noticed a login to your {APP_NAME} account from a new location:</p>
<p><em>{ALERT_INFO}</em></p>
<p><strong>If this wasn't you, you should immediately change your {APP_NAME} account password to revoke access from all other locations.</strong></p>
<p>If this was you, you may disregard this email.</p>
<p>
  Thanks,<br/>
  {APP_NAME} team
</p>"""

const
  TokenConfigNames* = ["authToken", "passwordResetToken", "emailChangeToken",
                       "verificationToken", "fileToken"]
  AuthOptionKeys* = ["authAlert", "oauth2", "passwordAuth", "mfa", "otp",
                     "authToken", "passwordResetToken", "emailChangeToken",
                     "verificationToken", "fileToken", "verificationTemplate",
                     "resetPasswordTemplate", "confirmEmailChangeTemplate"]
  KnownOAuth2Providers = [
    "apple", "bitbucket", "box", "discord", "facebook", "gitea", "gitee",
    "github", "gitlab", "google", "instagram", "kakao", "lark", "linear",
    "livechat", "mailcow", "microsoft", "monday", "notion", "oidc", "oidc2",
    "oidc3", "okta", "patreon", "planningcenter", "spotify", "strava",
    "trakt", "twitch", "twitter", "vk", "wakatime", "yandex"
  ]

# ---------------------------------------------------------------------------
# Small helpers

proc crc32Checksum(s: string): uint32 =
  var crc = 0xFFFFFFFF'u32
  for ch in s:
    crc = crc xor uint32(ord(ch))
    for _ in 0 ..< 8:
      if (crc and 1'u32) != 0'u32:
        crc = (crc shr 1) xor 0xEDB88320'u32
      else:
        crc = crc shr 1
  result = not crc

proc generateId*(): string =
  ## 15 chars id from [a-z0-9] (PocketBase default record id).
  randomStringWithAlphabet(15, "abcdefghijklmnopqrstuvwxyz0123456789")

proc collectionChecksumId*(kind, name: string): string =
  "pbc_" & $crc32Checksum(kind & name)

proc isWord(s: string): bool =
  if s.len == 0: return false
  for ch in s:
    if not (ch in {'a'..'z', 'A'..'Z', '0'..'9', '_'}):
      return false
  true

proc optJson*(opt: Option[string]): JsonNode =
  if opt.isSome: newJString(opt.get) else: newJNull()

proc parseOptString(node: JsonNode, key: string, current: Option[string]): Option[string] =
  if not node.hasKey(key):
    return current
  let v = node[key]
  if v.isNil or v.kind == JNull:
    return none(string)
  if v.kind == JString:
    return some(v.str)
  none(string)

proc objNode(parent: JsonNode, key: string): JsonNode =
  if parent.isNil or parent.kind != JObject or not parent.hasKey(key):
    return nil
  let v = parent[key]
  if v.kind == JObject: v else: nil

proc strVal(node: JsonNode, key: string, default = ""): string =
  if node.isNil or node.kind != JObject or not node.hasKey(key): return default
  let v = node[key]
  if v.kind == JString: v.str else: default

proc intVal(node: JsonNode, key: string, default = 0'i64): int64 =
  if node.isNil or node.kind != JObject or not node.hasKey(key): return default
  let v = node[key]
  case v.kind
  of JInt: v.getBiggestInt().int64
  of JFloat: int64(v.getFloat())
  of JString:
    try: parseBiggestInt(v.str).int64 except ValueError: default
  else: default

proc boolVal(node: JsonNode, key: string, default = false): bool =
  if node.isNil or node.kind != JObject or not node.hasKey(key): return default
  let v = node[key]
  if v.kind == JBool: v.bval else: default

proc stringSeq(node: JsonNode): seq[string] =
  result = @[]
  if node.isNil or node.kind != JArray: return
  for e in node.elems:
    if e.kind == JString: result.add e.str

proc makeStringArray(values: seq[string]): JsonNode =
  result = newJArray()
  for v in values: result.add newJString(v)

proc emailTemplateJson(subject, body: string): JsonNode =
  result = newJObject()
  result["subject"] = newJString(subject)
  result["body"] = newJString(body)

proc defaultAuthOptions*(): JsonNode =
  result = newJObject()
  var authAlert = newJObject()
  authAlert["enabled"] = newJBool(true)
  authAlert["emailTemplate"] = emailTemplateJson(DefaultAuthAlertSubject, DefaultAuthAlertBody)
  result["authAlert"] = authAlert

  var oauth2 = newJObject()
  oauth2["providers"] = newJArray()
  var mapped = newJObject()
  mapped["id"] = newJString("")
  mapped["name"] = newJString("")
  mapped["username"] = newJString("")
  mapped["avatarURL"] = newJString("")
  oauth2["mappedFields"] = mapped
  oauth2["enabled"] = newJBool(false)
  result["oauth2"] = oauth2

  var passwordAuth = newJObject()
  passwordAuth["enabled"] = newJBool(true)
  passwordAuth["identityFields"] = makeStringArray(@["email"])
  result["passwordAuth"] = passwordAuth

  var mfa = newJObject()
  mfa["enabled"] = newJBool(false)
  mfa["duration"] = newJInt(600)
  mfa["rule"] = newJString("")
  result["mfa"] = mfa

  var otp = newJObject()
  otp["enabled"] = newJBool(false)
  otp["duration"] = newJInt(180)
  otp["length"] = newJInt(8)
  otp["emailTemplate"] = emailTemplateJson(DefaultOTPSubject, DefaultOTPBody)
  result["otp"] = otp

  proc tokenJson(duration: int64): JsonNode =
    result = newJObject()
    result["secret"] = newJString(randomString(50))
    result["duration"] = newJInt(BiggestInt(duration))

  result["authToken"] = tokenJson(432000)
  result["passwordResetToken"] = tokenJson(1800)
  result["emailChangeToken"] = tokenJson(1800)
  result["verificationToken"] = tokenJson(86400)
  result["fileToken"] = tokenJson(180)

  result["verificationTemplate"] = emailTemplateJson(DefaultVerificationSubject, DefaultVerificationBody)
  result["resetPasswordTemplate"] = emailTemplateJson(DefaultResetPasswordSubject, DefaultResetPasswordBody)
  result["confirmEmailChangeTemplate"] = emailTemplateJson(DefaultConfirmEmailChangeSubject, DefaultConfirmEmailChangeBody)

proc mergeMissingDefaults(target, defaults: JsonNode) =
  if target.kind != JObject or defaults.kind != JObject: return
  for k, v in defaults.pairs:
    if not target.hasKey(k):
      target[k] = v.copy()
    elif target[k].kind == JObject and v.kind == JObject:
      mergeMissingDefaults(target[k], v)

proc normalizeAuthOptionsObject(c: Collection) =
  if not c.isAuth: return
  if c.authOptions.isNil or c.authOptions.kind != JObject:
    c.authOptions = newJObject()
  mergeMissingDefaults(c.authOptions, defaultAuthOptions())

# ---------------------------------------------------------------------------
# Fields list helpers

proc addFieldToList(list: var seq[Field], f: Field) =
  var replaceByName = false
  if f.id.len == 0:
    replaceByName = true
    let baseId = defaultFieldId(f)
    var newId = baseId
    var i = 2
    while i < 1000:
      var exists = false
      for existing in list:
        if existing.id == newId:
          exists = true
          break
      if not exists: break
      newId = baseId & $i
      inc i
    f.id = newId

  if replaceByName:
    if f.name.len > 0:
      for i, existing in list:
        if existing.name == f.name:
          f.id = existing.id
          list[i] = f
          return
  else:
    for i, existing in list:
      if existing.id == f.id:
        list[i] = f
        return
  list.add f

proc addField*(c: Collection, f: Field) =
  ## Mirrors PocketBase `FieldsList.Add` semantics.
  addFieldToList(c.fields, f)

proc fieldIndexName(c: Collection, fieldName: string): string =
  var name = "idx_" & fieldName & "_"
  if c.id.len > 0:
    name.add c.id
  elif c.name.len > 0:
    name.add c.name
  else:
    name.add pseudorandomString(10)
  if name.len > 64:
    name = name[0 ..< 64]
  result = name

proc initIdField(c: Collection) =
  let fld = c.getField(FieldNameId)
  if fld of TextField:
    let f = TextField(fld)
    f.system = true
    f.required = true
    f.primaryKey = true
    f.hidden = false
    if f.pattern.len == 0:
      f.pattern = "^[a-z0-9]+$"
  else:
    let def = newTextFieldId()
    var newList: seq[Field] = @[]
    addFieldToList(newList, def)
    for f in c.fields:
      addFieldToList(newList, f)
    c.fields = newList

proc initPasswordField(c: Collection) =
  let fld = c.getField(FieldNamePassword)
  if fld of PasswordField:
    let f = PasswordField(fld)
    f.system = true
    f.hidden = true
    f.required = true
  else:
    addFieldToList(c.fields, PasswordField(
      name: FieldNamePassword, system: true, hidden: true,
      required: true, min: 8
    ))

proc initTokenKeyField(c: Collection) =
  let fld = c.getField(FieldNameTokenKey)
  if fld of TextField:
    let f = TextField(fld)
    f.system = true
    f.hidden = true
    f.required = true
  else:
    addFieldToList(c.fields, TextField(
      name: FieldNameTokenKey, system: true, hidden: true,
      min: 30, max: 60, required: true,
      autogeneratePattern: "[a-zA-Z0-9]{50}"
    ))
  if not findSingleColumnUniqueIndex(c.indexes, FieldNameTokenKey).found:
    c.indexes.add "CREATE UNIQUE INDEX `" & c.fieldIndexName(FieldNameTokenKey) &
      "` ON `" & c.name & "` (`" & FieldNameTokenKey & "`)"

proc initEmailField(c: Collection) =
  let fld = c.getField(FieldNameEmail)
  if fld of EmailField:
    let f = EmailField(fld)
    f.system = true
    f.hidden = false
  else:
    addFieldToList(c.fields, EmailField(
      name: FieldNameEmail, system: true, required: true
    ))
  if not findSingleColumnUniqueIndex(c.indexes, FieldNameEmail).found:
    c.indexes.add "CREATE UNIQUE INDEX `" & c.fieldIndexName(FieldNameEmail) &
      "` ON `" & c.name & "` (`" & FieldNameEmail & "`) WHERE `" &
      FieldNameEmail & "` != ''"

proc initEmailVisibilityField(c: Collection) =
  let fld = c.getField(FieldNameEmailVisibility)
  if fld of BoolField:
    BoolField(fld).system = true
  else:
    addFieldToList(c.fields, BoolField(
      name: FieldNameEmailVisibility, system: true
    ))

proc initVerifiedField(c: Collection) =
  let fld = c.getField(FieldNameVerified)
  if fld of BoolField:
    BoolField(fld).system = true
  else:
    addFieldToList(c.fields, BoolField(
      name: FieldNameVerified, system: true
    ))

proc initDefaultFields(c: Collection) =
  case c.kind
  of CollectionTypeBase:
    initIdField(c)
  of CollectionTypeAuth:
    initIdField(c)
    initPasswordField(c)
    initTokenKeyField(c)
    initEmailField(c)
    initEmailVisibilityField(c)
    initVerifiedField(c)
  of CollectionTypeView:
    discard
  else:
    discard

proc unsetMissingOAuth2MappedFields(c: Collection) =
  if not c.isAuth: return
  if c.authOptions.isNil or c.authOptions.kind != JObject: return
  let oauth2 = objNode(c.authOptions, "oauth2")
  if oauth2.isNil: return
  let mapped = objNode(oauth2, "mappedFields")
  if mapped.isNil: return
  for key in ["id", "name", "username", "avatarURL"]:
    let v = mapped.getOrDefault(key)
    if not v.isNil and v.kind == JString and v.str.len > 0:
      if c.getField(v.str).isNil:
        mapped[key] = newJString("")

proc getIndex*(c: Collection, name: string): string =
  ## Returns a collection index expression by name (case-insensitive) or "".
  if c.isNil: return ""
  for idx in c.indexes:
    if parseIndex(idx).indexName.toLowerAscii == name.toLowerAscii:
      return idx
  ""

proc removeIndex*(c: Collection, name: string) =
  if c.isNil: return
  for i, idx in c.indexes:
    if parseIndex(idx).indexName.toLowerAscii == name.toLowerAscii:
      c.indexes.delete(i)
      return

proc addIndex*(c: Collection, name: string, unique: bool, columnsExpr: string,
               whereExpr = "") =
  ## Port of PocketBase `Collection.AddIndex`.
  if c.isNil: return
  c.removeIndex(name)
  var sql = "CREATE "
  if unique: sql.add "UNIQUE "
  sql.add "INDEX `" & name & "` ON `" & c.name & "` (" & columnsExpr & ")"
  if whereExpr.len > 0:
    sql.add " WHERE " & whereExpr
  c.indexes.add sql

proc normalizeIndexTableNames(c: Collection) =
  for i in 0 ..< c.indexes.len:
    let raw = c.indexes[i]
    var parsed = parseIndex(raw)
    if parsed.tableName == c.name:
      continue
    parsed.tableName = c.name
    let normalized = parsed.build
    if normalized.len > 0:
      c.indexes[i] = normalized

var generatedCollectionIds {.threadvar.}: Table[pointer, string]

proc newCollection*(kind, name: string, id = ""): Collection =
  var typ = kind
  if typ notin [CollectionTypeBase, CollectionTypeAuth, CollectionTypeView]:
    typ = CollectionTypeBase
  result = Collection(kind: typ, name: name, id: id)
  let explicitId = result.id.len > 0
  if result.id.len == 0:
    result.id = collectionChecksumId(typ, name)
  result.fields = @[]
  result.indexes = @[]
  initDefaultFields(result)
  if result.isAuth:
    result.authRule = some("")
    result.manageRule = none(string)
    result.authOptions = defaultAuthOptions()
  if not explicitId:
    generatedCollectionIds[cast[pointer](result)] = result.id

proc normalizeCollection*(c: Collection) =
  ## (Re)adds/forces required system fields and type options.
  if c.isNil: return
  if c.kind.len == 0:
    c.kind = CollectionTypeBase
  # rebuild fields list to apply ids / replace-by-name semantics
  var rebuilt: seq[Field] = @[]
  for f in c.fields:
    if not f.isNil:
      addFieldToList(rebuilt, f)
  c.fields = rebuilt
  initDefaultFields(c)
  if c.isAuth:
    unsetMissingOAuth2MappedFields(c)
  normalizeIndexTableNames(c)

proc copyCollection*(c: Collection): Collection =
  if c.isNil: return nil
  result = Collection(
    id: c.id,
    name: c.name,
    kind: c.kind,
    system: c.system,
    indexes: c.indexes,
    listRule: c.listRule,
    viewRule: c.viewRule,
    createRule: c.createRule,
    updateRule: c.updateRule,
    deleteRule: c.deleteRule,
    created: c.created,
    updated: c.updated,
    viewQuery: c.viewQuery,
    authRule: c.authRule,
    manageRule: c.manageRule
  )
  if not c.authOptions.isNil:
    result.authOptions = c.authOptions.copy()
  result.fields = @[]
  for f in c.fields:
    if not f.isNil:
      result.fields.add fieldFromJson(fieldToJson(f))

# ---------------------------------------------------------------------------
# JSON serialization

proc emitProvider(p: JsonNode, includeSecrets: bool): JsonNode =
  result = newJObject()
  let pkce = if p.isNil: nil else: p.getOrDefault("pkce")
  if pkce.isNil or pkce.kind == JNull:
    result["pkce"] = newJNull()
  else:
    result["pkce"] = newJBool(pkce.kind == JBool and pkce.bval)
  result["name"] = newJString(strVal(p, "name"))
  result["clientId"] = newJString(strVal(p, "clientId"))
  if includeSecrets:
    let cs = strVal(p, "clientSecret")
    if cs.len > 0:
      result["clientSecret"] = newJString(cs)
  result["authURL"] = newJString(strVal(p, "authURL"))
  result["tokenURL"] = newJString(strVal(p, "tokenURL"))
  result["userInfoURL"] = newJString(strVal(p, "userInfoURL"))
  result["displayName"] = newJString(strVal(p, "displayName"))
  let extra = if p.isNil: nil else: p.getOrDefault("extra")
  if extra.isNil or extra.kind != JObject:
    result["extra"] = newJObject()
  else:
    result["extra"] = extra.copy()

proc collectionToJson*(c: Collection, includeSecrets = false): JsonNode =
  ## Full PocketBase Collection JSON (API shape by default: secrets redacted).
  result = newJObject()
  if c.isNil: return result
  result["id"] = newJString(c.id)
  result["listRule"] = optJson(c.listRule)
  result["viewRule"] = optJson(c.viewRule)
  result["createRule"] = optJson(c.createRule)
  result["updateRule"] = optJson(c.updateRule)
  result["deleteRule"] = optJson(c.deleteRule)
  result["name"] = newJString(c.name)
  result["type"] = newJString(c.kind)
  result["fields"] = fieldsToJson(c.fields)
  result["indexes"] = makeStringArray(c.indexes)
  result["created"] = newJString(c.created)
  result["updated"] = newJString(c.updated)
  result["system"] = newJBool(c.system)

  case c.kind
  of CollectionTypeView:
    result["viewQuery"] = newJString(c.viewQuery)
  of CollectionTypeAuth:
    result["authRule"] = optJson(c.authRule)
    result["manageRule"] = optJson(c.manageRule)

    let opts = if c.authOptions.isNil or c.authOptions.kind != JObject:
      newJObject()
    else:
      c.authOptions

    # authAlert
    let alert = objNode(opts, "authAlert")
    var alertOut = newJObject()
    alertOut["enabled"] = newJBool(boolVal(alert, "enabled", true))
    let alertTpl = objNode(alert, "emailTemplate")
    alertOut["emailTemplate"] = emailTemplateJson(
      strVal(alertTpl, "subject", DefaultAuthAlertSubject),
      strVal(alertTpl, "body", DefaultAuthAlertBody))
    result["authAlert"] = alertOut

    # oauth2
    let o2 = objNode(opts, "oauth2")
    var o2Out = newJObject()
    var provsOut = newJArray()
    let provs = if o2.isNil: nil else: o2.getOrDefault("providers")
    if not provs.isNil and provs.kind == JArray:
      for p in provs.elems:
        if p.kind == JObject:
          provsOut.add emitProvider(p, includeSecrets)
    o2Out["providers"] = provsOut
    let mapped = objNode(o2, "mappedFields")
    var mappedOut = newJObject()
    for k in ["id", "name", "username", "avatarURL"]:
      mappedOut[k] = newJString(strVal(mapped, k))
    o2Out["mappedFields"] = mappedOut
    o2Out["enabled"] = newJBool(boolVal(o2, "enabled", false))
    result["oauth2"] = o2Out

    # passwordAuth
    let pa = objNode(opts, "passwordAuth")
    var paOut = newJObject()
    paOut["enabled"] = newJBool(boolVal(pa, "enabled", true))
    let identNode = if pa.isNil: nil else: pa.getOrDefault("identityFields")
    var ident = stringSeq(identNode)
    if pa.isNil or not pa.hasKey("identityFields"):
      ident = @["email"]
    paOut["identityFields"] = makeStringArray(ident)
    result["passwordAuth"] = paOut

    # mfa
    let mfa = objNode(opts, "mfa")
    var mfaOut = newJObject()
    mfaOut["enabled"] = newJBool(boolVal(mfa, "enabled", false))
    mfaOut["duration"] = newJInt(BiggestInt(intVal(mfa, "duration", 600)))
    mfaOut["rule"] = newJString(strVal(mfa, "rule"))
    result["mfa"] = mfaOut

    # otp
    let otp = objNode(opts, "otp")
    var otpOut = newJObject()
    otpOut["enabled"] = newJBool(boolVal(otp, "enabled", false))
    otpOut["duration"] = newJInt(BiggestInt(intVal(otp, "duration", 180)))
    otpOut["length"] = newJInt(BiggestInt(intVal(otp, "length", 8)))
    let otpTpl = objNode(otp, "emailTemplate")
    otpOut["emailTemplate"] = emailTemplateJson(
      strVal(otpTpl, "subject", DefaultOTPSubject),
      strVal(otpTpl, "body", DefaultOTPBody))
    result["otp"] = otpOut

    # tokens
    for name in TokenConfigNames:
      let cfg = objNode(opts, name)
      var outCfg = newJObject()
      if includeSecrets:
        let secret = strVal(cfg, "secret")
        if secret.len > 0:
          outCfg["secret"] = newJString(secret)
      outCfg["duration"] = newJInt(BiggestInt(intVal(cfg, "duration", 0)))
      result[name] = outCfg

    # templates
    for name in ["verificationTemplate", "resetPasswordTemplate", "confirmEmailChangeTemplate"]:
      let tpl = objNode(opts, name)
      result[name] = emailTemplateJson(strVal(tpl, "subject"), strVal(tpl, "body"))
  else:
    discard

proc collectionToDbOptions(c: Collection): JsonNode =
  result = newJObject()
  case c.kind
  of CollectionTypeView:
    result["viewQuery"] = newJString(c.viewQuery)
  of CollectionTypeAuth:
    result["authRule"] = optJson(c.authRule)
    result["manageRule"] = optJson(c.manageRule)
    let opts = if c.authOptions.isNil: newJObject() else: c.authOptions
    for k in AuthOptionKeys:
      if opts.hasKey(k):
        result[k] = opts[k].copy()
      else:
        result[k] = newJNull()
  else:
    discard

# ---------------------------------------------------------------------------
# JSON deserialization

proc mergeObjectPatch(target, patch: JsonNode)

proc mergeProvidersPatch(baseO2: JsonNode, patchProviders: JsonNode) =
  if patchProviders.isNil or patchProviders.kind == JNull:
    baseO2["providers"] = newJArray()
    return
  if patchProviders.kind != JArray:
    return
  let origProvs = baseO2.getOrDefault("providers")
  var outProvs = newJArray()
  for item in patchProviders.elems:
    if item.kind != JObject:
      continue
    var p = newJObject()
    let name = strVal(item, "name")
    if not origProvs.isNil and origProvs.kind == JArray:
      for orig in origProvs.elems:
        if orig.kind == JObject and strVal(orig, "name") == name:
          p = orig.copy()
          break
    for k, v in item.pairs:
      p[k] = v.copy()
    outProvs.add p
  baseO2["providers"] = outProvs

proc mergeOAuth2Patch(baseO2, patchO2: JsonNode) =
  for k, v in patchO2.pairs:
    if k == "providers":
      mergeProvidersPatch(baseO2, v)
    elif k == "mappedFields" and v.kind == JObject and
         baseO2.hasKey("mappedFields") and baseO2["mappedFields"].kind == JObject:
      mergeObjectPatch(baseO2["mappedFields"], v)
    else:
      baseO2[k] = v.copy()

proc mergeObjectPatch(target, patch: JsonNode) =
  if target.kind != JObject or patch.kind != JObject: return
  for k, v in patch.pairs:
    if k == "oauth2" and v.kind == JObject and target.hasKey("oauth2") and
       target["oauth2"].kind == JObject:
      mergeOAuth2Patch(target["oauth2"], v)
    elif target.hasKey(k) and target[k].kind == JObject and v.kind == JObject:
      mergeObjectPatch(target[k], v)
    else:
      target[k] = v.copy()

proc overlayFieldFromJson(f: Field, node: JsonNode) =
  if node.hasKey("name"): f.name = node{"name"}.getStr
  if node.hasKey("system"): f.system = node["system"].getBool
  if node.hasKey("hidden"): f.hidden = node["hidden"].getBool
  if node.hasKey("presentable"): f.presentable = node["presentable"].getBool
  if node.hasKey("help"): f.help = node{"help"}.getStr
  if node.hasKey("required"): f.required = node["required"].getBool
  f.optionsFromJson(node)

proc fieldsPatchFromJson(node: JsonNode, baseFields: seq[Field]): seq[Field] =
  result = @[]
  if node.isNil or node.kind == JNull: return
  var items: seq[JsonNode]
  if node.kind == JArray:
    items = node.elems
  elif node.kind == JObject:
    items = @[node]
  else:
    raise newException(ValueError, "invalid fields definition")
  for item in items:
    if item.isNil or item.kind != JObject:
      continue
    var existing: Field = nil
    if item.hasKey("id") and item["id"].kind == JString and item["id"].str.len > 0:
      for f in baseFields:
        if f.id == item["id"].str:
          existing = f
          break
    if not existing.isNil and
       (not item.hasKey("type") or item{"type"}.getStr == existing.typeName):
      let merged = fieldFromJson(fieldToJson(existing))
      overlayFieldFromJson(merged, item)
      addFieldToList(result, merged)
    else:
      addFieldToList(result, fieldFromJson(item))

proc resolveCollectionDate(s: string): string =
  if s.len == 0: return ""
  try:
    let d = parsePbDate(s)
    if d.isSet: $d else: ""
  except ValueError:
    s

proc applyCollectionJson(c: Collection, node: JsonNode, isPatch: bool) =
  if node.isNil or node.kind != JObject: return

  if node.hasKey("name") and node["name"].kind == JString:
    c.name = node["name"].str
  if node.hasKey("type") and node["type"].kind == JString:
    c.kind = node["type"].str
  if node.hasKey("id") and node["id"].kind == JString:
    c.id = node["id"].str
  if node.hasKey("system") and node["system"].kind == JBool:
    c.system = node["system"].bval
  if node.hasKey("fields"):
    if isPatch:
      c.fields = fieldsPatchFromJson(node["fields"], c.fields)
    else:
      c.fields = fieldsFromJson(node["fields"])
  if node.hasKey("indexes"):
    c.indexes = @[]
    let idx = node["indexes"]
    if idx.kind == JArray:
      for e in idx.elems:
        if e.kind == JString: c.indexes.add e.str

  if node.hasKey("listRule"): c.listRule = parseOptString(node, "listRule", c.listRule)
  if node.hasKey("viewRule"): c.viewRule = parseOptString(node, "viewRule", c.viewRule)
  if node.hasKey("createRule"): c.createRule = parseOptString(node, "createRule", c.createRule)
  if node.hasKey("updateRule"): c.updateRule = parseOptString(node, "updateRule", c.updateRule)
  if node.hasKey("deleteRule"): c.deleteRule = parseOptString(node, "deleteRule", c.deleteRule)
  if node.hasKey("authRule"): c.authRule = parseOptString(node, "authRule", c.authRule)
  if node.hasKey("manageRule"): c.manageRule = parseOptString(node, "manageRule", c.manageRule)

  if node.hasKey("viewQuery") and node["viewQuery"].kind == JString:
    c.viewQuery = node["viewQuery"].str
  if node.hasKey("created") and node["created"].kind == JString:
    c.created = resolveCollectionDate(node["created"].str)
  if node.hasKey("updated") and node["updated"].kind == JString:
    c.updated = resolveCollectionDate(node["updated"].str)

  if c.isAuth:
    if c.authOptions.isNil or c.authOptions.kind != JObject:
      c.authOptions = newJObject()
    var patchOpts = newJObject()
    for k in AuthOptionKeys:
      if node.hasKey(k):
        patchOpts[k] = node[k].copy()
    if patchOpts.fields.len > 0:
      mergeObjectPatch(c.authOptions, patchOpts)

proc collectionFromJson*(node: JsonNode, base: Collection = nil): Collection =
  if base.isNil:
    var minimalType = ""
    var minimalName = ""
    var minimalId = ""
    if not node.isNil and node.kind == JObject:
      if node.hasKey("type") and node["type"].kind == JString:
        minimalType = node["type"].str
      if node.hasKey("name") and node["name"].kind == JString:
        minimalName = node["name"].str
      if node.hasKey("id") and node["id"].kind == JString:
        minimalId = node["id"].str
    result = newCollection(minimalType, minimalName, minimalId)
    applyCollectionJson(result, node, isPatch = false)
    normalizeCollection(result)
  else:
    result = copyCollection(base)
    applyCollectionJson(result, node, isPatch = true)

# ---------------------------------------------------------------------------
# DB row conversion

proc collectionFromRow*(r: Row): Collection =
  result = Collection()
  result.id = r["id"].getStr
  result.name = r["name"].getStr
  result.kind = r["type"].getStr
  result.system = r["system"].getBool
  result.created = r["created"].getStr
  result.updated = r["updated"].getStr

  let fieldsRaw = r["fields"].getStr
  if fieldsRaw.len > 0:
    try:
      result.fields = fieldsFromJson(parseJson(fieldsRaw))
    except CatchableError:
      raise newException(ValueError, "failed to unmarshal FieldsList value " & fieldsRaw)
  else:
    result.fields = @[]

  let indexesRaw = r["indexes"].getStr
  if indexesRaw.len > 0:
    try:
      let idxNode = parseJson(indexesRaw)
      if idxNode.kind == JArray:
        for e in idxNode.elems:
          if e.kind == JString: result.indexes.add e.str
    except CatchableError:
      raise newException(ValueError, "failed to unmarshal indexes value " & indexesRaw)

  proc optCol(col: string): Option[string] =
    let v = r[col]
    if v.kind == dvNull: none(string) else: some(v.getStr)

  result.listRule = optCol("listRule")
  result.viewRule = optCol("viewRule")
  result.createRule = optCol("createRule")
  result.updateRule = optCol("updateRule")
  result.deleteRule = optCol("deleteRule")

  let optionsRaw = r["options"].getStr
  var options = newJObject()
  if optionsRaw.len > 0:
    try:
      let parsed = parseJson(optionsRaw)
      if parsed.kind == JObject: options = parsed
    except CatchableError:
      options = newJObject()

  case result.kind
  of CollectionTypeView:
    if options.hasKey("viewQuery") and options["viewQuery"].kind == JString:
      result.viewQuery = options["viewQuery"].str
  of CollectionTypeAuth:
    result.authRule = parseOptString(options, "authRule", none(string))
    result.manageRule = parseOptString(options, "manageRule", none(string))
    result.authOptions = newJObject()
    for k in AuthOptionKeys:
      if options.hasKey(k):
        result.authOptions[k] = options[k].copy()
    normalizeAuthOptionsObject(result)
  else:
    discard

proc collectionToDbParams*(c: Collection): Params =
  let fieldsJson = $fieldsToJson(c.fields)
  let indexesJson = $makeStringArray(c.indexes)
  let optionsJson = $collectionToDbOptions(c)
  proc ruleVal(o: Option[string]): DbValue =
    if o.isSome: dbValue(o.get) else: DbValue(kind: dvNull)
  result = @[
    ("id", dbValue(c.id)),
    ("system", dbValue(c.system)),
    ("type", dbValue(c.kind)),
    ("name", dbValue(c.name)),
    ("fields", dbValue(fieldsJson)),
    ("indexes", dbValue(indexesJson)),
    ("listRule", ruleVal(c.listRule)),
    ("viewRule", ruleVal(c.viewRule)),
    ("createRule", ruleVal(c.createRule)),
    ("updateRule", ruleVal(c.updateRule)),
    ("deleteRule", ruleVal(c.deleteRule)),
    ("options", dbValue(optionsJson)),
    ("created", dbValue(c.created)),
    ("updated", dbValue(c.updated))
  ]

# ---------------------------------------------------------------------------
# Auth option accessors

proc tokenDuration*(c: Collection, tokenName: string): int64 =
  if c.isNil or c.authOptions.isNil or c.authOptions.kind != JObject: return 0
  let cfg = objNode(c.authOptions, tokenName)
  if cfg.isNil: return 0
  intVal(cfg, "duration", 0)

proc tokenSecret*(c: Collection, tokenName: string): string =
  if c.isNil or c.authOptions.isNil or c.authOptions.kind != JObject: return ""
  let cfg = objNode(c.authOptions, tokenName)
  if cfg.isNil: return ""
  strVal(cfg, "secret")

proc passwordAuthEnabled*(c: Collection): bool =
  if c.isNil or not c.isAuth or c.authOptions.isNil: return false
  boolVal(objNode(c.authOptions, "passwordAuth"), "enabled", false)

proc identityFields*(c: Collection): seq[string] =
  if c.isNil or not c.isAuth or c.authOptions.isNil: return @[]
  let pa = objNode(c.authOptions, "passwordAuth")
  if pa.isNil: return @[]
  stringSeq(pa.getOrDefault("identityFields"))

proc otpEnabled*(c: Collection): bool =
  if c.isNil or not c.isAuth or c.authOptions.isNil: return false
  boolVal(objNode(c.authOptions, "otp"), "enabled", false)

proc mfaEnabled*(c: Collection): bool =
  if c.isNil or not c.isAuth or c.authOptions.isNil: return false
  boolVal(objNode(c.authOptions, "mfa"), "enabled", false)

proc oauth2Enabled*(c: Collection): bool =
  if c.isNil or not c.isAuth or c.authOptions.isNil: return false
  boolVal(objNode(c.authOptions, "oauth2"), "enabled", false)

# ---------------------------------------------------------------------------
# Validation

proc dbHasCollectionId(app: App, id: string): bool =
  if app.isNil or app.db.isNil: return false
  try:
    result = app.db.queryOne(
      "SELECT 1 FROM `_collections` WHERE id = ? LIMIT 1", dbValue(id)).isSome
  except CatchableError:
    result = false

proc clearGeneratedCollectionId*(c: Collection) =
  if not c.isNil:
    generatedCollectionIds.del(cast[pointer](c))

proc updateGeneratedIdIfExists*(app: App, c: Collection) =
  ## Recomputes the autogenerated `pbc_<crc32>` id for a new collection
  ## (appending a collision suffix if needed) and updates its index names.
  if c.isNil:
    return
  let key = cast[pointer](c)
  if c.created.len > 0:
    generatedCollectionIds.del(key)
    return
  if not generatedCollectionIds.hasKey(key):
    return
  let oldId = generatedCollectionIds[key]
  if c.id.len == 0 or c.id != oldId:
    return
  var newId = collectionChecksumId(c.kind, c.name)
  var suffix = 2
  while dbHasCollectionId(app, newId) and suffix < 1000:
    newId = collectionChecksumId(c.kind, c.name) & $suffix
    inc suffix
  if newId == oldId:
    return
  for i in 0 ..< c.indexes.len:
    var parsed = parseIndex(c.indexes[i])
    let original = parsed.indexName
    parsed.indexName = parsed.indexName.replace(oldId, newId)
    if parsed.indexName != original:
      let built = parsed.build
      if built.len > 0:
        c.indexes[i] = built
  c.id = newId

proc setGeneratedCollectionId*(c: Collection, id: string) =
  if not c.isNil and c.created.len == 0:
    generatedCollectionIds[cast[pointer](c)] = id

proc dbCollectionNameExists(app: App, name: string, excludeId: string): bool =
  if name.len == 0: return false
  if app.isNil or app.db.isNil: return false
  try:
    let row = app.db.queryOne(
      "SELECT COUNT(*) AS cnt FROM `_collections` WHERE LOWER(`name`) = ? AND `id` != ?",
      dbValue(name.toLowerAscii), dbValue(excludeId))
    result = row.isSome and row.get["cnt"].getInt == 0
  except CatchableError:
    result = true

proc isCollectionNameUnique*(app: App, name: string, excludeId = ""): bool =
  if name.len == 0: return false
  if app.isNil or app.db.isNil: return true
  result = true
  try:
    let row = app.db.queryOne(
      "SELECT COUNT(*) AS cnt FROM `_collections` WHERE LOWER(`name`) = ? AND `id` != ?",
      dbValue(name.toLowerAscii), dbValue(excludeId))
    if row.isSome:
      result = row.get["cnt"].getInt == 0
  except CatchableError:
    result = true

proc dbHasTable(app: App, tableName: string): bool =
  if app.isNil or app.db.isNil or tableName.len == 0: return false
  try:
    result = app.db.queryOne(
      "SELECT 1 FROM sqlite_schema WHERE type IN ('table','view') AND LOWER(name) = LOWER(?) LIMIT 1",
      dbValue(tableName)).isSome
  except CatchableError:
    result = false

proc validateRuleExpr(app: App, c: Collection, rule: string): JsonNode =
  if rule.len == 0: return nil
  var groups: seq[ExprGroup]
  try:
    groups = fexpr.parse(rule)
  except ValueError as e:
    return fieldError("validation_invalid_rule", sentenize("Invalid rule. Raw error: " & e.msg))

  proc validFieldName(name: string): bool =
    if name.len == 0: return false
    if name[0] == '@': return true
    if name in ["true", "false", "null"]: return true
    if name in ["collectionId", "collectionName", "expand", "id"]: return true
    let first = name.split('.')[0]
    if first in ["collectionId", "collectionName", "expand", "id"]: return true
    for f in c.fields:
      if f.name.toLowerAscii == first.toLowerAscii:
        return true
    false

  proc validateToken(tok: Token): string =
    if tok.kind == tkIdentifier:
      if not validFieldName(tok.literal):
        return "unknown field \"" & tok.literal & "\""
    elif tok.kind == tkFunction:
      for a in tok.args:
        if a.kind == tkIdentifier and a.literal.len > 0 and a.literal[0] != '@':
          if not validFieldName(a.literal):
            return "unknown field \"" & a.literal & "\""
    return ""

  proc walk(gs: seq[ExprGroup]): string =
    for g in gs:
      if g.kind == ekGroup:
        let err = walk(g.items)
        if err.len > 0: return err
      else:
        var err = validateToken(g.left)
        if err.len > 0: return err
        err = validateToken(g.right)
        if err.len > 0: return err
    ""

  let err = walk(groups)
  if err.len > 0:
    return fieldError("validation_invalid_rule", sentenize("Invalid rule. Raw error: " & err))
  nil

proc optChanged(newOpt, oldOpt: Option[string]): bool =
  if newOpt.isNone and oldOpt.isNone: false
  elif newOpt.isSome and oldOpt.isSome: newOpt.get != oldOpt.get
  else: true

proc sysRuleError(orig: Collection, origIsNew: bool, oldOpt, newOpt: Option[string]): JsonNode =
  if origIsNew or orig.isNil or not orig.system: return nil
  if optChanged(newOpt, oldOpt):
    return fieldError("validation_collection_system_rule_change",
      "System collection API rule cannot be changed.")
  nil

proc checkUniqueCollectionName(app: App, c: Collection, original: Collection, origIsNew: bool): JsonNode =
  let excludeId = if not original.isNil: original.id else: ""
  if not isCollectionNameUnique(app, c.name, excludeId):
    return fieldError("validation_collection_name_exists",
      "Collection name must be unique (case insensitive).")
  if dbHasCollectionId(app, c.name):
    return fieldError("validation_collection_name_id_duplicate",
      "The name must not match an existing collection id.")
  let origName = if not original.isNil: original.name else: ""
  if (origIsNew or origName != c.name) and isCollectionNameUnique(app, c.name) and
     dbHasTable(app, c.name):
    return fieldError("validation_collection_name_invalid",
      "The name shouldn't match with an existing internal table.")
  nil

proc checkFieldDuplicates(c: Collection): JsonNode =
  var ids = initHashSet[string]()
  var names = initHashSet[string]()
  for i, f in c.fields:
    if ids.contains(f.id):
      var errs = newJObject()
      errs["id"] = fieldError("validation_duplicated_field_id",
        sentenize("Duplicated or invalid field id " & goQuote(f.id)))
      var outer = newJObject()
      outer[$i] = errs
      return outer
    let lower = f.name.toLowerAscii
    if names.contains(lower):
      var errs = newJObject()
      errs["name"] = fieldError("validation_duplicated_field_name",
        sentenize("Duplicated or invalid field name " & f.name),
        %*{"fieldName": f.name})
      var outer = newJObject()
      outer[$i] = errs
      return outer
    ids.incl f.id
    names.incl lower
  nil

proc checkMinFields(c: Collection): JsonNode =
  if c.fields.len == 0:
    return fieldError("validation_required", "Cannot be blank.")
  let idFld = c.getField(FieldNameId)
  if not (idFld of TextField) or not TextField(idFld).primaryKey:
    return fieldError("validation_missing_primary_key",
      "Missing or invalid \"id\" PK field.")
  if c.isAuth:
    let pw = c.getField(FieldNamePassword)
    if not (pw of PasswordField):
      return fieldError("validation_missing_password_field",
        "System \"password\" field is required.")
    if not pw.hidden or not pw.system:
      var e = newJObject()
      e[FieldNamePassword] = fieldError("validation_must_be_system_and_hidden",
        "The field must be marked as \"System\" and \"Hidden\".")
      return e
    let tk = c.getField(FieldNameTokenKey)
    if not (tk of TextField):
      return fieldError("validation_missing_tokenKey_field",
        "System \"tokenKey\" field is required.")
    if not tk.hidden or not tk.system:
      var e = newJObject()
      e[FieldNameTokenKey] = fieldError("validation_must_be_system_and_hidden",
        "The field must be marked as \"System\" and \"Hidden\".")
      return e
    let em = c.getField(FieldNameEmail)
    if not (em of EmailField):
      return fieldError("validation_missing_email_field",
        "System \"email\" field is required.")
    if not em.system:
      var e = newJObject()
      e[FieldNameEmail] = fieldError("validation_must_be_system",
        "The field must be marked as \"System\".")
      return e
    let ev = c.getField(FieldNameEmailVisibility)
    if not (ev of BoolField):
      return fieldError("validation_missing_emailVisibility_field",
        "System \"emailVisibility\" field is required.")
    if not ev.system:
      var e = newJObject()
      e[FieldNameEmailVisibility] = fieldError("validation_must_be_system",
        "The field must be marked as \"System\".")
      return e
    let vf = c.getField(FieldNameVerified)
    if not (vf of BoolField):
      return fieldError("validation_missing_verified_field",
        "System \"verified\" field is required.")
    if not vf.system:
      var e = newJObject()
      e[FieldNameVerified] = fieldError("validation_must_be_system",
        "The field must be marked as \"System\".")
      return e
  nil

proc validateFields(app: App, c: Collection, original: Collection, origIsNew: bool): JsonNode =
  let dup = checkFieldDuplicates(c)
  if not dup.isNil: return dup

  let minErr = checkMinFields(c)
  if not minErr.isNil: return minErr

  if not c.isView:
    if not origIsNew and not original.isNil:
      for oldField in original.fields:
        if not oldField.system: continue
        let newField = c.getFieldById(oldField.id)
        if newField.isNil or newField.name != oldField.name:
          return fieldError("validation_system_field_change",
            "System fields cannot be deleted or renamed.")

    # field type changes
    var typeErrs = newJObject()
    if not origIsNew and not original.isNil:
      for i, field in c.fields:
        let oldField = original.getFieldById(field.id)
        if not oldField.isNil and oldField.typeName != field.typeName:
          typeErrs[$i] = fieldError("validation_field_type_change",
            "Field type cannot be changed.")
    if typeErrs.fields.len > 0:
      return typeErrs

  if c.isAuth:
    var reservedErrs = newJObject()
    for i, field in c.fields:
      if field.name in ["passwordConfirm", "oldPassword"]:
        var e = newJObject()
        e["name"] = fieldError("validation_reserved_field_name",
          "The field name is reserved and cannot be used.")
        reservedErrs[$i] = e
    if reservedErrs.fields.len > 0:
      return reservedErrs

  var fieldErrs = newJObject()
  for i, field in c.fields:
    let e = field.validateSettings(app, c)
    if not e.isNil and (e.kind != JObject or e.fields.len > 0):
      fieldErrs[$i] = e
  if fieldErrs.fields.len > 0:
    return fieldErrs
  nil

proc validateIndexes(app: App, c: Collection, original: Collection, origIsNew: bool): JsonNode =
  if c.isView and c.indexes.len > 0:
    return fieldError("validation_indexes_not_supported",
      "View collections don't support indexes.")

  var duplicatedNames = initHashSet[string]()
  var duplicatedDefs = initHashSet[string]()
  let oldName = if not original.isNil: original.name else: ""
  let newName = c.name

  for i, rawIndex in c.indexes:
    var parsed = parseIndex(rawIndex)
    parsed.tableName = "validator"
    if not parsed.isValid:
      var outer = newJObject()
      outer[$i] = fieldError("validation_invalid_index_expression",
        "Invalid CREATE INDEX expression.")
      return outer
    let lowerName = parsed.indexName.toLowerAscii
    if duplicatedNames.contains(lowerName):
      var outer = newJObject()
      outer[$i] = fieldError("validation_duplicated_index_name",
        "The index name already exists.")
      return outer
    duplicatedNames.incl lowerName

    var usedTbl = ""
    if not app.isNil and not app.db.isNil:
      try:
        let row = app.db.queryOne(
          "SELECT tbl_name FROM sqlite_master WHERE type='index' AND " &
          "LOWER(tbl_name) != LOWER(?) AND LOWER(tbl_name) != LOWER(?) AND " &
          "LOWER(name) = LOWER(?) LIMIT 1",
          dbValue(oldName), dbValue(newName), dbValue(parsed.indexName))
        if row.isSome: usedTbl = row.get["tbl_name"].getStr
      except CatchableError:
        discard
    if usedTbl.len > 0:
      var outer = newJObject()
      outer[$i] = fieldError("validation_existing_index_name",
        "The index name is already used in " & usedTbl & " collection.",
        %*{"usedTableName": usedTbl})
      return outer

    parsed.schemaName = "validator"
    parsed.indexName = "validator"
    let def = parsed.build
    if duplicatedDefs.contains(def):
      var outer = newJObject()
      outer[$i] = fieldError("validation_duplicated_index_definition",
        "The index definition already exists.")
      return outer
    duplicatedDefs.incl def

  if not origIsNew and not original.isNil:
    for oldIndex in original.indexes:
      var oldParsed = parseIndex(oldIndex)
      if not oldParsed.unique: continue
      for i in 0 ..< oldParsed.columns.len:
        oldParsed.columns[i].collate = ""
        oldParsed.columns[i].sort = ""
      let oldStr = oldParsed.build
      var matchedSystemField = false
      block columnsLoop:
        for column in oldParsed.columns:
          for f in original.fields:
            if not f.system or column.name.toLowerAscii != f.name.toLowerAscii:
              continue
            var hasMatch = false
            for newIndex in c.indexes:
              var newParsed = parseIndex(newIndex)
              newParsed.schemaName = oldParsed.schemaName
              newParsed.indexName = oldParsed.indexName
              newParsed.tableName = oldParsed.tableName
              newParsed.where = oldParsed.where
              for k in 0 ..< newParsed.columns.len:
                newParsed.columns[k].collate = ""
                newParsed.columns[k].sort = ""
              if oldStr == newParsed.build:
                hasMatch = true
                break
            if not hasMatch:
              return fieldError("validation_invalid_unique_system_field_index",
                "Unique index definition on system fields (" & f.name &
                ") is invalid or missing.", %*{"fieldName": f.name})
            matchedSystemField = true
            break columnsLoop
      discard matchedSystemField

  if c.isAuth:
    for name in [FieldNameTokenKey, FieldNameEmail]:
      if not findSingleColumnUniqueIndex(c.indexes, name).found:
        return fieldError("validation_missing_required_unique_index",
          "Missing required unique index for field \"" & name & "\".",
          %*{"fieldName": name})

  nil

proc addObjErr(parent: JsonNode, key: string, err: JsonNode) =
  if err.isNil: return
  if not parent.hasKey(key) or parent[key].kind != JObject:
    parent[key] = newJObject()
  let dst = parent[key]
  if err.kind == JObject:
    for k, v in err.pairs:
      dst[k] = v
  else:
    parent[key] = err

proc validateEmailTemplate(tpl: JsonNode, subjectKey = "subject", bodyKey = "body"): JsonNode =
  var errs = newJObject()
  if strVal(tpl, "subject").len == 0:
    errs[subjectKey] = fieldError("validation_required", "Cannot be blank.")
  if strVal(tpl, "body").len == 0:
    errs[bodyKey] = fieldError("validation_required", "Cannot be blank.")
  if errs.fields.len == 0: nil else: errs

proc validUrlSimple(s: string): bool =
  if s.len == 0: return true
  let lower = s.toLowerAscii
  if not (lower.startsWith("http://") or lower.startsWith("https://")): return false
  for c in s:
    if c in {' ', '\t', '\r', '\n'}: return false
  let idx = s.find("://")
  if idx < 0: return false
  let rest = s[idx + 3 .. ^1]
  if rest.len == 0 or rest[0] == '/': return false
  true

proc validateAuthOptions(app: App, c: Collection, original: Collection, origIsNew: bool): JsonNode =
  result = newJObject()
  if not c.isAuth: return
  let opts = if c.authOptions.isNil: newJObject() else: c.authOptions

  # --- struct-level validation (mirrors collectionAuthOptions.validate) ---

  # authRule
  let origAuthRule = if not original.isNil: original.authRule else: none(string)
  var authRuleErr: JsonNode = nil
  if c.authRule.isSome and c.authRule.get.len > 0:
    authRuleErr = validateRuleExpr(app, c, c.authRule.get)
  if authRuleErr.isNil:
    authRuleErr = sysRuleError(original, origIsNew, origAuthRule, c.authRule)
  if not authRuleErr.isNil:
    result["authRule"] = authRuleErr

  # manageRule
  let origManageRule = if not original.isNil: original.manageRule else: none(string)
  var manageErr: JsonNode = nil
  if c.manageRule.isSome:
    if c.manageRule.get.len == 0:
      manageErr = fieldError("validation_nil_or_not_empty_required", "Cannot be blank.")
    else:
      manageErr = validateRuleExpr(app, c, c.manageRule.get)
  if manageErr.isNil:
    manageErr = sysRuleError(original, origIsNew, origManageRule, c.manageRule)
  if not manageErr.isNil:
    result["manageRule"] = manageErr

  # authAlert
  let alert = objNode(opts, "authAlert")
  let alertTpl = objNode(alert, "emailTemplate")
  let alertErr = validateEmailTemplate(alertTpl)
  if not alertErr.isNil:
    var wrapper = newJObject()
    wrapper["emailTemplate"] = alertErr
    result["authAlert"] = wrapper

  # passwordAuth: only required check at struct level
  let pa = objNode(opts, "passwordAuth")
  let paEnabled = boolVal(pa, "enabled", false)
  var cleanedIdentity: seq[string] = @[]
  if paEnabled:
    let identity = stringSeq(if pa.isNil: nil else: pa.getOrDefault("identityFields"))
    for name in identity:
      if name.len > 0 and name notin cleanedIdentity: cleanedIdentity.add name
    if cleanedIdentity.len == 0:
      var wrapper = newJObject()
      wrapper["identityFields"] = fieldError("validation_required", "Cannot be blank.")
      result["passwordAuth"] = wrapper

  # oauth2
  let o2 = objNode(opts, "oauth2")
  let o2Enabled = boolVal(o2, "enabled", false)
  if o2Enabled:
    let provs = if o2.isNil: nil else: o2.getOrDefault("providers")
    var provErrs = newJObject()
    var seen = initHashSet[string]()
    if not provs.isNil and provs.kind == JArray:
      for i, p in provs.elems:
        if p.kind != JObject: continue
        var perr = newJObject()
        let name = strVal(p, "name")
        if name.len > 0 and seen.contains(name):
          perr["name"] = fieldError("validation_duplicated_provider",
            "The provider " & name & " is already registered.",
            %*{"name": name})
        elif name.len > 0:
          seen.incl name
        if name.len == 0:
          perr["name"] = fieldError("validation_required", "Cannot be blank.")
        elif name notin KnownOAuth2Providers:
          perr["name"] = fieldError("validation_missing_provider",
            "Invalid or missing provider with name " & name & ".",
            %*{"name": name})
        if strVal(p, "clientId").len == 0:
          perr["clientId"] = fieldError("validation_required", "Cannot be blank.")
        if strVal(p, "clientSecret").len == 0:
          perr["clientSecret"] = fieldError("validation_required", "Cannot be blank.")
        for uk in ["authURL", "tokenURL", "userInfoURL"]:
          let uv = strVal(p, uk)
          if uv.len > 0 and not validUrlSimple(uv):
            perr[uk] = fieldError("validation_is_url", "Must be a valid URL.")
        if perr.fields.len > 0:
          provErrs[$i] = perr
    if provErrs.fields.len > 0:
      var wrapper = newJObject()
      wrapper["providers"] = provErrs
      result["oauth2"] = wrapper

  # otp
  let otp = objNode(opts, "otp")
  let otpEnabled = boolVal(otp, "enabled", false)
  var otpErrs = newJObject()
  if otpEnabled:
    let dur = intVal(otp, "duration", 0)
    if dur == 0:
      otpErrs["duration"] = fieldError("validation_required", "Cannot be blank.")
    elif dur < 10:
      otpErrs["duration"] = fieldError("validation_min_greater_equal_than_required",
        "Must be no less than 10.", %*{"threshold": 10})
    elif dur > 86400:
      otpErrs["duration"] = fieldError("validation_max_less_equal_than_required",
        "Must be no greater than 86400.", %*{"threshold": 86400})
    let length = intVal(otp, "length", 0)
    if length == 0:
      otpErrs["length"] = fieldError("validation_required", "Cannot be blank.")
    elif length < 4:
      otpErrs["length"] = fieldError("validation_min_greater_equal_than_required",
        "Must be no less than 4.", %*{"threshold": 4})
  let otpTplErr = validateEmailTemplate(objNode(otp, "emailTemplate"))
  if not otpTplErr.isNil:
    otpErrs["emailTemplate"] = otpTplErr
  if otpErrs.fields.len > 0:
    result["otp"] = otpErrs

  # mfa (struct-level only validates duration)
  let mfa = objNode(opts, "mfa")
  let mfaEnabled = boolVal(mfa, "enabled", false)
  var mfaErrs = newJObject()
  if mfaEnabled:
    let dur = intVal(mfa, "duration", 0)
    if dur == 0:
      mfaErrs["duration"] = fieldError("validation_required", "Cannot be blank.")
    elif dur < 10:
      mfaErrs["duration"] = fieldError("validation_min_greater_equal_than_required",
        "Must be no less than 10.", %*{"threshold": 10})
    elif dur > 86400:
      mfaErrs["duration"] = fieldError("validation_max_less_equal_than_required",
        "Must be no greater than 86400.", %*{"threshold": 86400})
  if mfaErrs.fields.len > 0:
    result["mfa"] = mfaErrs

  # tokens
  for tokenName in TokenConfigNames:
    let cfg = objNode(opts, tokenName)
    var terr = newJObject()
    let secret = strVal(cfg, "secret")
    let dur = intVal(cfg, "duration", 0)
    if secret.len == 0:
      terr["secret"] = fieldError("validation_required", "Cannot be blank.")
    elif secret.len < 30 or secret.len > 255:
      terr["secret"] = fieldError("validation_length_out_of_range",
        "The length must be between 30 and 255.", %*{"min": 30, "max": 255})
    if dur == 0:
      terr["duration"] = fieldError("validation_required", "Cannot be blank.")
    elif dur < 10:
      terr["duration"] = fieldError("validation_min_greater_equal_than_required",
        "Must be no less than 10.", %*{"threshold": 10})
    elif dur > 94670856:
      terr["duration"] = fieldError("validation_max_less_equal_than_required",
        "Must be no greater than 94670856.", %*{"threshold": 94670856})
    if terr.fields.len > 0:
      result[tokenName] = terr

  # static email templates
  for name in ["verificationTemplate", "resetPasswordTemplate", "confirmEmailChangeTemplate"]:
    let terr = validateEmailTemplate(objNode(opts, name))
    if not terr.isNil:
      result[name] = terr

  # Go returns early on any struct-level validation error
  if result.fields.len > 0:
    return result

  # extra MFA checks (only after struct-level validation succeeded)
  if mfaEnabled:
    var authsEnabled = 0
    if paEnabled: inc authsEnabled
    if o2Enabled: inc authsEnabled
    if otpEnabled: inc authsEnabled
    if authsEnabled < 2:
      result["mfa"] = %*{"enabled": fieldError("validation_mfa_not_enough_auths",
        "MFA requires at least 2 auth methods to be enabled.")}
      return result
    let rule = strVal(mfa, "rule")
    if rule.len > 0:
      let rerr = validateRuleExpr(app, c, rule)
      if not rerr.isNil:
        result["mfa"] = %*{"rule": rerr}
        return result
      if not origIsNew and not original.isNil and original.system:
        let oldRule = objNode(original.authOptions, "mfa")
        if strVal(oldRule, "rule") != rule:
          result["mfa"] = %*{"rule": fieldError(
            "validation_collection_system_rule_change",
            "System collection API rule cannot be changed.")}
          return result

  # extra passwordAuth identity fields checks
  if paEnabled:
    var paErr: JsonNode = nil
    for name in cleanedIdentity:
      if c.getField(name).isNil:
        paErr = fieldError("validation_missing_field",
          sentenize("Invalid or missing field " & name), %*{"fieldName": name})
        break
      if not findSingleColumnUniqueIndex(c.indexes, name).found:
        paErr = fieldError("validation_missing_unique_constraint",
          "The field " & name & " doesn't have a UNIQUE constraint.",
          %*{"fieldName": name})
        break
    if not paErr.isNil:
      result["passwordAuth"] = %*{"identityFields": paErr}
      return result

proc validateCollection*(app: App, c: Collection, original: Collection) =
  ## Validates a collection; raises ValidationError with PB error codes.
  if c.isNil:
    raise newValidationError(fieldError("validation_required", "Cannot be blank."))

  var orig = original
  if orig.isNil and c.created.len > 0 and not app.isNil and not app.db.isNil:
    try:
      let row = app.db.queryOne(
        "SELECT * FROM `_collections` WHERE id = ? LIMIT 1", dbValue(c.id))
      if row.isSome:
        orig = collectionFromRow(row.get)
    except CatchableError:
      discard
  let origIsNew = orig.isNil or orig.created.len == 0

  if origIsNew:
    updateGeneratedIdIfExists(app, c)

  if c.isView:
    try:
      c.fields = inferViewFields(app, c.viewQuery)
    except CatchableError:
      c.fields = @[]
  else:
    # emulate FieldsList.Add semantics for fields added directly to the seq
    var materialized: seq[Field] = @[]
    for f in c.fields:
      if f.isNil: continue
      if f.id.len == 0:
        addFieldToList(materialized, f)
      else:
        materialized.add f
    c.fields = materialized

  var errors = newJObject()

  # id
  if origIsNew:
    if c.id.len == 0:
      errors["id"] = fieldError("validation_required", "Cannot be blank.")
    elif c.id.len > 100:
      errors["id"] = fieldError("validation_length_out_of_range",
        "The length must be between 1 and 100.", %*{"min": 1, "max": 100})
    elif not isWord(c.id):
      errors["id"] = fieldError("validation_match_invalid", "Must be in a valid format.")
    elif dbHasCollectionId(app, c.id):
      errors["id"] = fieldError("validation_invalid_or_existing_id",
        "The model id is invalid or already exists.")
  else:
    if c.id.len == 0:
      errors["id"] = fieldError("validation_required", "Cannot be blank.")
    elif c.id != orig.id:
      errors["id"] = fieldError("validation_values_mismatch", "Values don't match.")

  # system
  if not origIsNew and not orig.isNil and c.system != orig.system:
    errors["system"] = fieldError("validation_collection_system_flag_change",
      "System collection state cannot be changed.")

  # type
  if c.kind.len == 0:
    errors["type"] = fieldError("validation_required", "Cannot be blank.")
  elif c.kind notin [CollectionTypeBase, CollectionTypeAuth, CollectionTypeView]:
    errors["type"] = fieldError("validation_in_invalid", "Must be in list.")
  elif not origIsNew and not orig.isNil and c.kind != orig.kind:
    errors["type"] = fieldError("validation_collection_type_change",
      "Collection type cannot be changed.")

  # name
  if c.name.len == 0:
    errors["name"] = fieldError("validation_required", "Cannot be blank.")
  elif c.name.len > 255:
    errors["name"] = fieldError("validation_length_out_of_range",
      "The length must be between 1 and 255.", %*{"min": 1, "max": 255})
  elif "_via_" in c.name.toLowerAscii:
    errors["name"] = fieldError("validation_found_via",
      "The value cannot contain \"_via_\".")
  elif not isWord(c.name):
    errors["name"] = fieldError("validation_match_invalid", "Must be in a valid format.")
  elif not origIsNew and not orig.isNil and orig.system and c.name != orig.name:
    errors["name"] = fieldError("validation_collection_system_name_change",
      "System collection name cannot be changed.")
  else:
    let uniqErr = checkUniqueCollectionName(app, c, orig, origIsNew)
    if not uniqErr.isNil:
      errors["name"] = uniqErr

  # fields
  let fieldsErr = validateFields(app, c, if orig.isNil: newCollection(c.kind, "") else: orig, origIsNew)
  if not fieldsErr.isNil:
    errors["fields"] = fieldsErr

  # rules
  proc checkRuleField(key: string, opt: Option[string], oldOpt: Option[string], isViewForbidden: bool) =
    if isViewForbidden and opt.isSome:
      errors[key] = fieldError("validation_nil", "Must be blank.")
      return
    if opt.isSome and opt.get.len > 0:
      let rerr = validateRuleExpr(app, c, opt.get)
      if not rerr.isNil:
        errors[key] = rerr
        return
    let sErr = sysRuleError(orig, origIsNew, oldOpt, opt)
    if not sErr.isNil:
      errors[key] = sErr

  checkRuleField("listRule", c.listRule, if not orig.isNil: orig.listRule else: none(string), false)
  checkRuleField("viewRule", c.viewRule, if not orig.isNil: orig.viewRule else: none(string), false)
  checkRuleField("createRule", c.createRule, if not orig.isNil: orig.createRule else: none(string), c.isView)
  checkRuleField("updateRule", c.updateRule, if not orig.isNil: orig.updateRule else: none(string), c.isView)
  checkRuleField("deleteRule", c.deleteRule, if not orig.isNil: orig.deleteRule else: none(string), c.isView)

  # indexes
  let idxErr = validateIndexes(app, c, if orig.isNil: newCollection(c.kind, "") else: orig, origIsNew)
  if not idxErr.isNil:
    errors["indexes"] = idxErr

  # type options
  if c.isView:
    if c.viewQuery.len == 0:
      errors["viewQuery"] = fieldError("validation_required", "Cannot be blank.")
    else:
      try:
        validateViewQuery(app, c.viewQuery)
      except CatchableError as e:
        var raw = e.msg
        if raw.len > 500: raw = raw[0 ..< 500]
        errors["viewQuery"] = fieldError("validation_invalid_view_query",
          sentenize("Invalid query - " & raw))

  if c.isAuth:
    let optErrs = validateAuthOptions(app, c, if orig.isNil: newCollection(c.kind, "") else: orig, origIsNew)
    if not optErrs.isNil and optErrs.kind == JObject:
      for k, v in optErrs.pairs:
        if not errors.hasKey(k):
          errors[k] = v

  if errors.fields.len > 0:
    raise newValidationError(errors)
