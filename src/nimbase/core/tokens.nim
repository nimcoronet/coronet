## Record JWT tokens (auth, static auth, verification, password reset,
## email change and file access tokens) and token lookup/verification.
##
## Mirrors PocketBase `core/record_tokens.go` and `FindAuthRecordByToken`
## from `core/record_query.go`.

import std/[json, tables, options]
import types
import ../tools/security

# ---------------------------------------------------------------------------
# Helpers

proc recordStr(r: Record, key: string, default = ""): string =
  if r.isNil or r.data.isNil or r.data.kind != JObject:
    return default
  let n = r.data.getOrDefault(key)
  if not n.isNil and n.kind == JString: n.str else: default

proc jsonInt64(n: JsonNode): int64 =
  if n.isNil:
    return 0
  case n.kind
  of JInt: n.getBiggestInt().int64
  of JFloat: int64(n.getFloat())
  else: 0

proc tokenConfig(c: Collection, tokenName: string): tuple[secret: string, duration: int64] =
  ## Reads `<tokenName>.secret` and `<tokenName>.duration` from the collection
  ## auth options. Returns empty values when absent.
  result = ("", 0'i64)
  if c.isNil or c.authOptions.isNil or c.authOptions.kind != JObject:
    return
  let cfg = c.authOptions.getOrDefault(tokenName)
  if cfg.isNil or cfg.kind != JObject:
    return
  let secretNode = cfg.getOrDefault("secret")
  if not secretNode.isNil and secretNode.kind == JString:
    result.secret = secretNode.str
  result.duration = jsonInt64(cfg.getOrDefault("duration"))

proc signRecordToken(app: App, r: Record, tokenName, tokenType: string,
                     durationSecs: int64, extra: JsonNode): string =
  discard app
  if r.isNil or r.collection.isNil or not r.collection.isAuth():
    raise newException(ValueError, "not an auth collection record")
  let cfg = tokenConfig(r.collection, tokenName)
  let key = recordStr(r, "tokenKey") & cfg.secret
  if key.len == 0:
    raise newException(ValueError, "missing or invalid signing key")

  var claims = newJObject()
  claims["type"] = %tokenType
  claims["id"] = %r.id
  claims["collectionId"] = %r.collection.id
  if not extra.isNil and extra.kind == JObject:
    for k, v in extra.pairs:
      claims[k] = v.copy()

  let duration = if durationSecs <= 0: cfg.duration else: durationSecs
  result = newJwt(claims, key, duration)

# ---------------------------------------------------------------------------
# Token creators

proc newAuthToken*(app: App, r: Record): string =
  ## Regular refreshable auth token.
  result = signRecordToken(app, r, "authToken", TokenTypeAuth, 0,
    %*{"refreshable": true})

proc newStaticAuthToken*(app: App, r: Record, durationSecs: int64): string =
  ## Non-refreshable auth token with custom duration; zero/negative duration
  ## falls back to the collection `authToken.duration`.
  result = signRecordToken(app, r, "authToken", TokenTypeAuth, durationSecs,
    %*{"refreshable": false})

proc newVerificationToken*(app: App, r: Record): string =
  result = signRecordToken(app, r, "verificationToken", TokenTypeVerification, 0,
    %*{"email": recordStr(r, "email")})

proc newPasswordResetToken*(app: App, r: Record): string =
  result = signRecordToken(app, r, "passwordResetToken", TokenTypePasswordReset, 0,
    %*{"email": recordStr(r, "email")})

proc newEmailChangeToken*(app: App, r: Record, newEmail: string): string =
  result = signRecordToken(app, r, "emailChangeToken", TokenTypeEmailChange, 0,
    %*{"email": recordStr(r, "email"), "newEmail": newEmail})

proc newFileToken*(app: App, r: Record): string =
  result = signRecordToken(app, r, "fileToken", TokenTypeFile, 0, nil)

# ---------------------------------------------------------------------------
# Token lookup / verification

proc loadRecordRaw(app: App, c: Collection, id: string): Record =
  ## Minimal raw record loader used by `findRecordByToken`.
  ##
  ## NOTE: this is intentionally a simple `SELECT *` query so tokens.nim can
  ## work without importing core/records.nim; it can be swapped with the richer
  ## record loader once records.nim is wired in.
  if app.isNil or app.db.isNil or c.isNil:
    return nil
  let row = app.db.queryOne(
    "SELECT * FROM " & quoteIdent(c.name) & " WHERE " & quoteIdent("id") & " = :id",
    @[("id", dbValue(id))])
  if row.isNone:
    return nil
  let data = row.get.toJsonObject()
  result = Record(collection: c, data: data, original: data.copy(), isNew: false)

proc findRecordByToken*(app: App, token: string, tokenTypes: varargs[string]): Record =
  ## Finds and verifies the auth record associated with the provided JWT.
  ## Returns nil when the token is missing, malformed, expired, for a different
  ## token type, signed with the wrong key, or the record/collection is missing.
  if token.len == 0:
    return nil

  var claims: JsonNode
  try:
    claims = parseUnverifiedJwt(token)
  except CatchableError:
    return nil
  if claims.isNil or claims.kind != JObject:
    return nil

  let idNode = claims.getOrDefault("id")
  let collectionIdNode = claims.getOrDefault("collectionId")
  let typeNode = claims.getOrDefault("type")
  if idNode.isNil or idNode.kind != JString or idNode.str.len == 0 or
     collectionIdNode.isNil or collectionIdNode.kind != JString or collectionIdNode.str.len == 0 or
     typeNode.isNil or typeNode.kind != JString or typeNode.str.len == 0:
    return nil

  let id = idNode.str
  let collectionId = collectionIdNode.str
  let tokenType = typeNode.str

  if tokenTypes.len > 0:
    var allowed = false
    for t in tokenTypes:
      if t == tokenType:
        allowed = true
        break
    if not allowed:
      return nil

  if app.isNil or not app.collectionsById.hasKey(collectionId):
    return nil
  let collection = app.collectionsById[collectionId]
  if collection.isNil or not collection.isAuth():
    return nil

  var secret = ""
  case tokenType
  of TokenTypeAuth:
    secret = tokenConfig(collection, "authToken").secret
  of TokenTypeFile:
    secret = tokenConfig(collection, "fileToken").secret
  of TokenTypeVerification:
    secret = tokenConfig(collection, "verificationToken").secret
  of TokenTypePasswordReset:
    secret = tokenConfig(collection, "passwordResetToken").secret
  of TokenTypeEmailChange:
    secret = tokenConfig(collection, "emailChangeToken").secret
  else:
    return nil

  let record = loadRecordRaw(app, collection, id)
  if record.isNil:
    return nil

  let signingKey = recordStr(record, "tokenKey") & secret
  try:
    discard parseJwt(token, signingKey)
  except CatchableError:
    return nil

  result = record
