## Settings REST API (port of PocketBase `apis/settings.go`).
##
## All routes require a superuser auth record. Responses always use the
## redacted settings shape (secrets omitted).

import std/[json, strutils, times]
import regex
import ../core/[types, request, filesystem]
from ../core/settings import saveSettings, redactedSettings
from ../core/collections_db import findCollection
from ../tools/security import pseudorandomString
from ../tools/ecdsa import EcPrivateKey, parseEcPrivateKeyPem, signJwtES256

export request

# ---------------------------------------------------------------------------
# Local helpers
# ---------------------------------------------------------------------------

proc inherit[T: RequestEvent](e: RequestEvent, ev: T): T =
  ev.app = e.app
  ev.request = e.request
  ev.response = e.response
  ev.auth = e.auth
  ev.bodyData = e.bodyData
  ev.bodyFiles = e.bodyFiles
  ev.parsedBodyFlag = e.parsedBodyFlag
  ev.store = e.store
  ev

proc requireSuperuser(e: RequestEvent) =
  if e.auth.isNil:
    raise newApiError(401, "The request requires valid record authorization token.")
  if not e.auth.isSuperuser:
    raise newApiError(403, "The authorized record is not allowed to perform this action.")
  e.next()

proc cloneSettingsObj(app: App): JsonNode =
  if app.settings.isNil or app.settings.kind != JObject:
    newJObject()
  else:
    app.settings.copy()

proc mergeDeepJson(base, patch: JsonNode): JsonNode =
  if patch.isNil:
    return if base.isNil: newJObject() else: base.copy()
  if base.isNil or base.kind != JObject or patch.kind != JObject:
    return patch.copy()
  result = base.copy()
  for k, v in patch.pairs:
    if result.hasKey(k) and result[k].kind == JObject and v.kind == JObject:
      result[k] = mergeDeepJson(result[k], v)
    else:
      result[k] = v.copy()

proc saveSettingsResponse(app: App): JsonNode =
  if app.settings.isNil:
    newJObject()
  else:
    redactedSettings(app.settings)

proc isValidEmail(s: string): bool =
  if s.len == 0 or s.len > 320: return false
  let at = s.rfind('@')
  if at <= 0 or at == s.len - 1: return false
  if s.find('@') != at: return false
  let local = s[0 ..< at]
  let domain = s[at + 1 .. ^1]
  if local.len > 64 or local.startsWith(".") or local.endsWith(".") or ".." in local:
    return false
  const allowedLocal = {'a'..'z', 'A'..'Z', '0'..'9', '!', '#', '$', '%', '&', '\'',
                        '*', '+', '-', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '.'}
  for c in local:
    if c notin allowedLocal: return false
  if domain.len == 0 or '.' notin domain or domain.startsWith(".") or
     domain.endsWith(".") or ".." in domain:
    return false
  for c in domain:
    if c notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '.'}: return false
  true

proc isObj(n: JsonNode): bool = not n.isNil and n.kind == JObject

# ---------------------------------------------------------------------------
# Pluggable test hooks (wired to real S3 / SMTP implementations later).
#
# Both proc vars return an empty string on success, or a raw error message
# that is wrapped into the PocketBase-style 400 response. The defaults make
# the endpoints fail with a 400 "not configured" error.
# ---------------------------------------------------------------------------

type
  SettingsTestS3Proc* = proc (app: App, config: JsonNode): string {.closure.}
  SettingsTestEmailProc* = proc (app: App, body: JsonNode): string {.closure.}

proc s3CfgStr(cfg: JsonNode, key: string): string =
  if cfg.isNil or cfg.kind != JObject: return ""
  let n = cfg.getOrDefault(key)
  if not n.isNil and n.kind == JString: n.str else: ""

proc s3CfgBool(cfg: JsonNode, key: string): bool =
  if cfg.isNil or cfg.kind != JObject: return false
  let n = cfg.getOrDefault(key)
  if not n.isNil and n.kind == JBool: n.bval else: false

proc defaultTestS3(app: App, config: JsonNode): string =
  ## Port of `forms/test_s3_filesystem.go`: upload a test file and then
  ## delete it together with its prefix (exercises list + delete).
  var fsys: FileSystem
  try:
    fsys = newS3FileSystem(
      s3CfgStr(config, "bucket"),
      s3CfgStr(config, "region"),
      s3CfgStr(config, "endpoint"),
      s3CfgStr(config, "accessKey"),
      s3CfgStr(config, "secret"),
      s3CfgBool(config, "forcePathStyle"),
    )
  except CatchableError as err:
    return "failed to initialize the S3 filesystem: " & err.msg

  let testPrefix = "pb_settings_test_" & pseudorandomString(5)
  let testFileKey = testPrefix & "/test.txt"
  try:
    fsys.upload("test", testFileKey)
  except CatchableError as err:
    return "failed to upload a test file: " & err.msg
  try:
    fsys.deletePrefix(testPrefix)
  except CatchableError as err:
    return "failed to delete a test file: " & err.msg

var testS3Impl*: SettingsTestS3Proc = defaultTestS3

var testEmailImpl*: SettingsTestEmailProc = proc (app: App, body: JsonNode): string =
  "SMTP is not configured."

# ---------------------------------------------------------------------------
# Handlers
# ---------------------------------------------------------------------------

proc settingsList(e: RequestEvent) =
  let clone = cloneSettingsObj(e.app)
  let ev = inherit(e, SettingsRequestEvent(
    oldSettings: clone.copy(), newSettings: clone))
  e.app.onSettingsListRequest.trigger(ev, proc (ev: SettingsRequestEvent) =
    let outNode = if ev.newSettings.isNil: newJObject()
                  else: redactedSettings(ev.newSettings)
    e.json(200, outNode))

proc settingsSet(e: RequestEvent) =
  let oldClone = cloneSettingsObj(e.app)
  let newClone = cloneSettingsObj(e.app)

  var body: JsonNode
  try:
    body = e.body
  except ApiError:
    raise badRequestError("An error occurred while loading the submitted data.")

  let merged = mergeDeepJson(newClone, body)
  let ev = inherit(e, SettingsRequestEvent(
    oldSettings: oldClone, newSettings: merged))

  e.app.onSettingsUpdateRequest.trigger(ev, proc (ev: SettingsRequestEvent) =
    try:
      saveSettings(e.app, ev.newSettings)
    except ValidationError as ve:
      raise badRequestError(
        "An error occurred while saving the new settings.", ve.errors)
    except CatchableError:
      raise badRequestError("An error occurred while saving the new settings.")
    e.json(200, saveSettingsResponse(e.app)))

proc settingsTestS3(e: RequestEvent) =
  var body: JsonNode
  try:
    body = e.body
  except ApiError:
    raise badRequestError("An error occurred while loading the submitted data.")

  var fsName = ""
  if body.hasKey("filesystem"):
    let n = body["filesystem"]
    case n.kind
    of JString: fsName = n.str
    of JNull: fsName = ""
    else:
      raise badRequestError("An error occurred while loading the submitted data.")

  var errs = newJObject()
  if fsName.len == 0:
    errs["filesystem"] = fieldError("validation_required", "Cannot be blank.")
  elif fsName notin ["storage", "backups"]:
    errs["filesystem"] = fieldError("validation_in_invalid", "Must be a valid value.")
  if errs.len > 0:
    raise badRequestError("Failed to test the S3 filesystem.", errs)

  var cfg: JsonNode = nil
  if fsName == "backups":
    if isObj(e.app.settings) and e.app.settings.hasKey("backups") and
       isObj(e.app.settings["backups"]):
      cfg = e.app.settings["backups"].getOrDefault("s3")
  else:
    if isObj(e.app.settings):
      cfg = e.app.settings.getOrDefault("s3")
  let enabled = isObj(cfg) and cfg.hasKey("enabled") and cfg["enabled"].kind == JBool and
                cfg["enabled"].bval
  if not enabled:
    raise badRequestError(
      "Failed to test the S3 filesystem. Raw error: \nS3 storage filesystem is not enabled.")

  var rawErr = ""
  try:
    rawErr = testS3Impl(e.app, cfg)
  except ApiError:
    raise
  except CatchableError as err:
    rawErr = err.msg
  if rawErr.len > 0:
    raise badRequestError("Failed to test the S3 filesystem. Raw error: \n" & rawErr)
  e.noContent(204)

proc settingsTestEmail(e: RequestEvent) =
  var body: JsonNode
  try:
    body = e.body
  except ApiError:
    raise badRequestError("An error occurred while loading the submitted data.")

  proc getStrField(key: string): string =
    if not body.hasKey(key): return ""
    let n = body[key]
    case n.kind
    of JString: n.str
    of JNull: ""
    else: ""

  for key in ["email", "template", "collection"]:
    if body.hasKey(key) and body[key].kind notin {JString, JNull}:
      raise badRequestError("An error occurred while loading the submitted data.")

  let email = getStrField("email")
  let templateName = getStrField("template")
  let collection = getStrField("collection")

  var errs = newJObject()

  if collection.len > 0:
    if collection.len > 255:
      errs["collection"] = fieldError("validation_length_out_of_range",
        "The length must be between 1 and 255.", %*{"min": 1, "max": 255})
    else:
      let c = findCollection(e.app, collection)
      if c.isNil or not c.isAuth:
        errs["collection"] = fieldError("validation_invalid_auth_collection",
          "Must be a valid auth collection id or name.")

  if email.len == 0:
    errs["email"] = fieldError("validation_required", "Cannot be blank.")
  elif email.len > 255:
    errs["email"] = fieldError("validation_length_out_of_range",
      "The length must be between 1 and 255.", %*{"min": 1, "max": 255})
  elif not isValidEmail(email):
    errs["email"] = fieldError("validation_is_email",
      "Must be a valid email address.")

  if templateName.len == 0:
    errs["template"] = fieldError("validation_required", "Cannot be blank.")
  elif templateName notin ["verification", "password-reset", "email-change", "otp", "login-alert"]:
    errs["template"] = fieldError("validation_in_invalid", "Must be a valid value.")

  if errs.len > 0:
    raise badRequestError("Failed to send the test email.", errs)

  var rawErr = ""
  try:
    rawErr = testEmailImpl(e.app, body)
  except ApiError:
    raise
  except CatchableError as err:
    rawErr = err.msg
  if rawErr.len > 0:
    raise badRequestError("Failed to send the test email. Raw error: \n" & rawErr)
  e.noContent(204)

# ---------------------------------------------------------------------------
# Apple client secret (port of forms/apple_client_secret_create.go)
# ---------------------------------------------------------------------------

const ApplePrivateKeyRegex = re2"(?m)-----BEGIN PRIVATE KEY----[\s\S]+-----END PRIVATE KEY-----"

proc appleSecretBindError(): ref ApiError =
  badRequestError("An error occurred while loading the submitted data.")

proc settingsAppleSecret(e: RequestEvent) =
  var body: JsonNode
  try:
    body = e.body
  except ApiError:
    raise appleSecretBindError()

  # Go's BindBody: wrong JSON types fail the whole bind; form bodies carry
  # everything as strings, and Go's form decoder converts them leniently.
  let ct = e.contentType()
  let isFormBody = ct == "multipart/form-data" or
                   ct == "application/x-www-form-urlencoded"

  proc strField(key: string): string =
    if not body.hasKey(key) or body[key].kind == JNull:
      return ""
    if body[key].kind == JString:
      return body[key].str
    raise appleSecretBindError()

  proc intField(key: string): int64 =
    if not body.hasKey(key) or body[key].kind == JNull:
      return 0
    let n = body[key]
    if n.kind == JInt:
      return n.getInt
    if isFormBody and n.kind == JString:
      try:
        return parseInt(n.str).int64
      except ValueError:
        raise appleSecretBindError()
    raise appleSecretBindError()

  let clientId = strField("clientId")
  let teamId = strField("teamId")
  let keyId = strField("keyId")
  let privateKey = strField("privateKey")
  let duration = intField("duration")

  # ozzo-validation: first failing rule per field wins; the errors map is
  # marshalled with sorted keys, so assemble `data` alphabetically.
  var eClientId, eTeamId, eKeyId, ePrivateKey, eDuration: JsonNode = nil

  if clientId.len == 0:
    eClientId = fieldError("validation_required", "Cannot be blank.")

  if teamId.len == 0:
    eTeamId = fieldError("validation_required", "Cannot be blank.")
  elif teamId.len != 10:
    eTeamId = fieldError("validation_length_invalid",
      "The length must be exactly 10.", %*{"max": 10, "min": 10})

  if keyId.len == 0:
    eKeyId = fieldError("validation_required", "Cannot be blank.")
  elif keyId.len != 10:
    eKeyId = fieldError("validation_length_invalid",
      "The length must be exactly 10.", %*{"max": 10, "min": 10})

  if privateKey.len == 0:
    ePrivateKey = fieldError("validation_required", "Cannot be blank.")
  elif not contains(privateKey, ApplePrivateKeyRegex):
    ePrivateKey = fieldError("validation_match_invalid", "Must be in a valid format.")

  if duration == 0:
    eDuration = fieldError("validation_required", "Cannot be blank.")
  elif duration < 1:
    eDuration = fieldError("validation_min_greater_equal_than_required",
      "Must be no less than 1.", %*{"threshold": 1})
  elif duration > 15777000:
    eDuration = fieldError("validation_max_less_equal_than_required",
      "Must be no greater than 15777000.", %*{"threshold": 15777000})

  # (kept alphabetical below: the errors map is assembled in sorted order)
  var errs = newJObject()
  if not eClientId.isNil: errs["clientId"] = eClientId
  if not eDuration.isNil: errs["duration"] = eDuration
  if not eKeyId.isNil: errs["keyId"] = eKeyId
  if not ePrivateKey.isNil: errs["privateKey"] = ePrivateKey
  if not eTeamId.isNil: errs["teamId"] = eTeamId
  if errs.len > 0:
    raise badRequestError("Invalid client secret data.", errs)

  # The regex passed but the key must still parse as a P-256 private key.
  var key: EcPrivateKey
  try:
    key = parseEcPrivateKeyPem(privateKey.strip())
  except ValueError as err:
    raise badRequestError("Failed to generate client secret. Raw error: \n" & err.msg)
  except CatchableError as err:
    raise badRequestError("Failed to generate client secret. Raw error: \n" & err.msg)

  # golang-jwt v5 marshals RegisteredClaims in struct order (iss, sub, aud,
  # exp, iat) and the map header sorted (alg, kid, typ); the reference server
  # produces exactly this key order.
  let now = getTime().toUnix()
  let header = %*{"alg": "ES256", "kid": keyId, "typ": "JWT"}
  var claims = newJObject()
  claims["iss"] = %teamId
  claims["sub"] = %clientId
  var aud = newJArray()
  aud.add %"https://appleid.apple.com"
  claims["aud"] = aud
  claims["exp"] = %(now + duration)
  claims["iat"] = %now

  e.json(200, %*{"secret": signJwtES256(header, claims, key)})

# ---------------------------------------------------------------------------
# Registration
# ---------------------------------------------------------------------------

proc bindSettingsApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/settings` routes on the `/api` group.
  let group = api.group("/settings")
  group.bindMw(Middleware[RequestEvent](
    id: "coronetRequireSuperuserAuthSettings",
    priority: 0,
    fn: requireSuperuser))
  group.get("", settingsList)
  group.patch("", settingsSet)
  group.post("/test/s3", settingsTestS3)
  group.post("/test/email", settingsTestEmail)
  group.post("/apple/generate-client-secret", settingsAppleSecret)
