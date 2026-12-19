## Application settings model, defaults, validation and persistence.
##
## Mirrors PocketBase `core/settings_model.go` and `core/settings_query.go`.
## The stored JSON lives in the `_params` table under the id `"settings"`.

import std/[json, os, strutils, net]
import types
import ../tools/[security, datetime, cron, inflector, hook]

const
  ParamsTable = "_params"
  ParamsKeySettings = "settings"
  MaxSafeJSONInt = 9007199254740991'i64

# ---------------------------------------------------------------------------
# JSON helpers

proc cloneJson(n: JsonNode): JsonNode =
  if n.isNil: nil else: n.copy()

proc mergeDeep(base, override: JsonNode): JsonNode =
  ## Deep merge for JSON objects (arrays and scalars are replaced).
  if override.isNil:
    return cloneJson(base)
  if base.isNil:
    return override.copy()
  if base.kind == JObject and override.kind == JObject:
    result = base.copy()
    for k, v in override.pairs:
      if result.hasKey(k) and result[k].kind == JObject and v.kind == JObject:
        result[k] = mergeDeep(result[k], v)
      else:
        result[k] = v.copy()
  else:
    result = override.copy()

proc asObj(n: JsonNode): JsonNode =
  if n.isNil or n.kind != JObject:
    newJObject()
  else:
    n

proc field(n: JsonNode, key: string): JsonNode =
  if n.isNil or n.kind != JObject:
    return nil
  n.getOrDefault(key)

proc strVal(n: JsonNode, default = ""): string =
  if n != nil and n.kind == JString: n.str else: default

proc boolVal(n: JsonNode, default = false): bool =
  if n != nil and n.kind == JBool: n.bval else: default

proc intVal(n: JsonNode, default: int64 = 0): int64 =
  if n.isNil:
    return default
  case n.kind
  of JInt: n.getBiggestInt().int64
  of JFloat: int64(n.getFloat())
  else: default

proc putError(obj: JsonNode, key: string, code, message: string,
              params: JsonNode = nil) =
  obj[key] = fieldError(code, message, params)

# ---------------------------------------------------------------------------
# Defaults

proc defaultRateLimitRules(): JsonNode =
  result = newJArray()
  result.add(%*{"label": "*:auth", "audience": "", "duration": 3, "maxRequests": 2})
  result.add(%*{"label": "*:create", "audience": "", "duration": 5, "maxRequests": 20})
  result.add(%*{"label": "/api/batch", "audience": "", "duration": 1, "maxRequests": 3})
  result.add(%*{"label": "/api/", "audience": "", "duration": 10, "maxRequests": 300})

proc defaultS3Config(): JsonNode =
  %*{
    "enabled": false,
    "bucket": "",
    "region": "",
    "endpoint": "",
    "accessKey": "",
    "secret": "",
    "forcePathStyle": false
  }

proc defaultSettings*(): JsonNode =
  ## Full PocketBase settings shape with the default values.
  result = %*{
    "superuserIPs": [],
    "smtp": {
      "enabled": false,
      "port": 587,
      "host": "smtp.example.com",
      "username": "",
      "password": "",
      "authMethod": "",
      "tls": false,
      "localName": ""
    },
    "backups": {
      "cron": "",
      "cronMaxKeep": 3,
      "s3": defaultS3Config()
    },
    "s3": defaultS3Config(),
    "meta": {
      "accentColor": "#1055c9",
      "appName": "Acme",
      "appURL": "http://localhost:8090",
      "senderName": "Support",
      "senderAddress": "support@example.com",
      "hideControls": false
    },
    "rateLimits": {
      "rules": defaultRateLimitRules(),
      "excludedIPs": [],
      "enabled": false
    },
    "trustedProxy": {
      "headers": [],
      "useLeftmostIP": false
    },
    "llms": {
      # NimBase extension (not in PocketBase): serve /llm.txt
      "enabled": true
    },
    "batch": {
      "enabled": false,
      "maxRequests": 50,
      "timeout": 3,
      "maxBodySize": 0
    },
    "logs": {
      "maxDataSize": 0,
      "maxDays": 5,
      "minLevel": 0,
      "logIP": true,
      "logAuthId": false
    }
  }

# ---------------------------------------------------------------------------
# Validation helpers

proc reqError(): JsonNode = fieldError("validation_required", "Cannot be blank.")

proc isHexColor(s: string): bool =
  # govalidator.IsHexcolor default pattern: ^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$
  # Combined with Length(7,7) in settings validation this effectively requires
  # a leading '#' followed by 6 hex digits, but accept any exact hex color too.
  var v = s
  if v.startsWith("#"):
    v = v[1..^1]
  if v.len != 3 and v.len != 6:
    return false
  for c in v:
    if c notin {'0'..'9', 'a'..'f', 'A'..'F'}:
      return false
  true

proc isValidDnsName(s: string): bool =
  if s.len == 0 or s.len > 253:
    return false
  var v = s
  if v.endsWith("."):
    v = v[0 ..< v.len - 1]
  if v.len == 0:
    return false
  for label in v.split('.'):
    if label.len == 0 or label.len > 63:
      return false
    for i, c in label:
      if i == 0:
        if c notin {'a'..'z', 'A'..'Z', '0'..'9', '_'}:
          return false
      else:
        if c notin {'a'..'z', 'A'..'Z', '0'..'9', '_', '-'}:
          return false
  true

proc isValidHost(s: string): bool =
  if s.len == 0:
    return false
  if isIpAddress(s):
    return true
  isValidDnsName(s)

proc isValidUrl(s: string): bool =
  ## Approximates govalidator.IsURL (used by ozzo validation `is.URL`).
  if s.len == 0 or s.len > 2083 or s.startsWith("."):
    return false
  for c in s:
    if c in {' ', '\t', '\n', '\r'}:
      return false

  var value = s
  let hasSchemeSep = "://" in value
  if ':' in value and not hasSchemeSep:
    # govalidator allows host:port without scheme by prepending http://
    value = "http://" & value
  elif not hasSchemeSep and not value.contains('.'):
    # scheme-less values must look like a host with a dot (e.g. example.com)
    return false

  let sep = value.find("://")
  if sep >= 0:
    let scheme = value[0 ..< sep].toLowerAscii
    if scheme notin ["http", "https", "ftp", "tcp", "udp", "ws", "wss"]:
      return false
    var rest = value[sep + 3 .. ^1]
    var hostEnd = rest.len
    for i, c in rest:
      if c in {'/', '?', '#'}:
        hostEnd = i
        break
    var authority = rest[0 ..< hostEnd]
    if authority.len == 0:
      return false
    let atIdx = authority.rfind('@')
    if atIdx >= 0:
      authority = authority[atIdx + 1 .. ^1]
    if authority.len == 0:
      return false

    if authority.startsWith("["):
      let close = authority.find(']')
      if close < 0:
        return false
      let ipPart = authority[1 ..< close]
      if not isIpAddress(ipPart):
        return false
      let tail = if close + 1 < authority.len: authority[close + 1 .. ^1] else: ""
      if tail.len > 0:
        if tail[0] != ':' or not tail[1..^1].allCharsInSet({'0'..'9'}):
          return false
      return true

    var host = authority
    let colon = authority.rfind(':')
    if colon >= 0:
      host = authority[0 ..< colon]
      let port = authority[colon + 1 .. ^1]
      if port.len == 0 or not port.allCharsInSet({'0'..'9'}):
        return false
      let p = try: parseBiggestInt(port) except ValueError: -1
      if p < 0 or p > 65535:
        return false
    return isValidHost(host)

  # no scheme (plain host or host:port) — must contain a dot to be a URL-ish host
  var host = value
  let colon = value.rfind(':')
  if colon >= 0:
    host = value[0 ..< colon]
    let port = value[colon + 1 .. ^1]
    if port.len == 0 or not port.allCharsInSet({'0'..'9'}):
      return false
    let p = try: parseBiggestInt(port) except ValueError: -1
    if p < 0 or p > 65535:
      return false
  if not host.contains('.'):
    return false
  isValidHost(host)

proc isValidEmail(s: string): bool =
  if s.len == 0:
    return true
  let at = s.rfind('@')
  if at <= 0 or at == s.len - 1:
    return false
  if s.find('@') != at:
    return false
  let localPart = s[0 ..< at]
  let domainPart = s[at + 1 .. ^1]
  if localPart.len > 64 or localPart.startsWith(".") or localPart.endsWith(".") or ".." in localPart:
    return false
  const allowedLocal = {'a'..'z', 'A'..'Z', '0'..'9', '!', '#', '$', '%', '&', '\'', '*',
                        '+', '-', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '.'}
  for c in localPart:
    if c notin allowedLocal:
      return false
  if domainPart.len == 0 or not domainPart.contains('.'):
    return false
  if domainPart.startsWith(".") or domainPart.endsWith(".") or ".." in domainPart:
    return false
  isValidDnsName(domainPart)

proc isValidIPOrSubnet(s: string): bool =
  if s.len == 0:
    return true
  if isIpAddress(s):
    return true
  let slash = s.find('/')
  if slash <= 0 or slash == s.len - 1:
    return false
  if s.find('/', slash + 1) >= 0:
    return false
  let ipPart = s[0 ..< slash]
  let prefixPart = s[slash + 1 .. ^1]
  if not isIpAddress(ipPart):
    return false
  if not prefixPart.allCharsInSet({'0'..'9'}):
    return false
  let prefix = try: parseBiggestInt(prefixPart) except ValueError: -1
  let maxPrefix = if ':' in ipPart: 128 else: 32
  prefix >= 0 and prefix <= maxPrefix

proc validateLength(s: string, mn, mx: int, errors: JsonNode, key: string): bool =
  ## Applies ozzo validation.Length semantics for strings and stores an error
  ## in `errors[key]` when invalid. Returns true when valid.
  if s.len == 0:
    return true
  var bad = false
  if mn > 0 and s.len < mn or mx > 0 and s.len > mx or mn == 0 and mx == 0 and s.len > 0:
    bad = true
  if not bad:
    return true
  let lengthParams = %*{"min": mn, "max": mx}
  if mn == 0 and mx > 0:
    putError(errors, key, "validation_length_too_long",
      "The length must be no more than " & $mx & ".", lengthParams)
  elif mn > 0 and mx == 0:
    putError(errors, key, "validation_length_too_short",
      "The length must be no less than " & $mn & ".", lengthParams)
  elif mn > 0 and mx > 0:
    if mn == mx:
      putError(errors, key, "validation_length_invalid",
        "The length must be exactly " & $mn & ".", lengthParams)
    else:
      putError(errors, key, "validation_length_out_of_range",
        "The length must be between " & $mn & " and " & $mx & ".", lengthParams)
  else:
    putError(errors, key, "validation_length_empty_required",
      "The value must be empty.", lengthParams)
  false

proc checkMin(v: int64, threshold: int64, errors: JsonNode, key: string): bool =
  if v == 0:
    return true
  if v < threshold:
    putError(errors, key, "validation_min_greater_equal_than_required",
      "Must be no less than " & $threshold & ".", %*{"threshold": threshold})
    return false
  true

proc checkMax(v: int64, threshold: int64, errors: JsonNode, key: string): bool =
  if v == 0:
    return true
  if v > threshold:
    putError(errors, key, "validation_max_less_equal_than_required",
      "Must be no greater than " & $threshold & ".", %*{"threshold": threshold})
    return false
  true

proc checkRequiredString(v: string, errors: JsonNode, key: string): bool =
  if v.len == 0:
    putError(errors, key, "validation_required", "Cannot be blank.")
    return false
  true

proc checkRequiredInt(v: int64, errors: JsonNode, key: string): bool =
  if v == 0:
    putError(errors, key, "validation_required", "Cannot be blank.")
    return false
  true

# ---------------------------------------------------------------------------
# Config validation

proc validateS3Config(cfg: JsonNode, errors: JsonNode) =
  let enabled = boolVal(field(cfg, "enabled"))
  let endpoint = strVal(field(cfg, "endpoint"))
  # Go: is.URL then When(enabled, Required)
  if endpoint.len > 0 and not isValidUrl(endpoint):
    putError(errors, "endpoint", "validation_is_url", "Must be a valid URL.")
  elif enabled and endpoint.len == 0:
    putError(errors, "endpoint", "validation_required", "Cannot be blank.")

  for key in ["bucket", "region", "accessKey", "secret"]:
    let v = strVal(field(cfg, key))
    if enabled and v.len == 0:
      putError(errors, key, "validation_required", "Cannot be blank.")

proc validateMeta(cfg: JsonNode, errors: JsonNode) =
  let accent = strVal(field(cfg, "accentColor"))
  var accentOk = true
  if accent.len > 0:
    accentOk = validateLength(accent, 7, 7, errors, "accentColor")
    if accentOk and not isHexColor(accent):
      putError(errors, "accentColor", "validation_is_hex_color",
        "Must be a valid hexadecimal color code.")
      accentOk = false
  discard accentOk

  let appName = strVal(field(cfg, "appName"))
  if not checkRequiredString(appName, errors, "appName"):
    discard
  else:
    discard validateLength(appName, 1, 255, errors, "appName")

  let appURL = strVal(field(cfg, "appURL"))
  if appURL.len == 0:
    putError(errors, "appURL", "validation_required", "Cannot be blank.")
  elif not isValidUrl(appURL):
    putError(errors, "appURL", "validation_is_url", "Must be a valid URL.")

  let senderName = strVal(field(cfg, "senderName"))
  if checkRequiredString(senderName, errors, "senderName"):
    discard validateLength(senderName, 1, 255, errors, "senderName")

  # Go: is.EmailFormat then Required
  let senderAddress = strVal(field(cfg, "senderAddress"))
  if senderAddress.len > 0 and not isValidEmail(senderAddress):
    putError(errors, "senderAddress", "validation_is_email",
      "Must be a valid email address.")
  elif senderAddress.len == 0:
    putError(errors, "senderAddress", "validation_required", "Cannot be blank.")

proc validateLogs(cfg: JsonNode, errors: JsonNode) =
  let maxDataSize = intVal(field(cfg, "maxDataSize"))
  if checkMin(maxDataSize, 0, errors, "maxDataSize"):
    discard checkMax(maxDataSize, MaxSafeJSONInt, errors, "maxDataSize")

  let maxDays = intVal(field(cfg, "maxDays"))
  if checkMin(maxDays, 0, errors, "maxDays"):
    discard checkMax(maxDays, MaxSafeJSONInt, errors, "maxDays")

  let minLevel = intVal(field(cfg, "minLevel"))
  discard checkMax(minLevel, MaxSafeJSONInt, errors, "minLevel")

proc validateSmtp(cfg: JsonNode, errors: JsonNode) =
  let enabled = boolVal(field(cfg, "enabled"))
  let host = strVal(field(cfg, "host"))
  if enabled and host.len == 0:
    putError(errors, "host", "validation_required", "Cannot be blank.")
  elif host.len > 0 and not isValidHost(host):
    putError(errors, "host", "validation_is_host",
      "Must be a valid IP address or DNS name.")

  let port = intVal(field(cfg, "port"))
  if enabled and port == 0:
    putError(errors, "port", "validation_required", "Cannot be blank.")
  else:
    discard checkMin(port, 0, errors, "port")

  let authMethod = strVal(field(cfg, "authMethod"))
  if authMethod.len > 0 and authMethod notin ["LOGIN", "PLAIN"]:
    putError(errors, "authMethod", "validation_in_invalid", "Must be a valid value.")

  let localName = strVal(field(cfg, "localName"))
  if localName.len > 0 and not isValidHost(localName):
    putError(errors, "localName", "validation_is_host",
      "Must be a valid IP address or DNS name.")

proc validateBackups(cfg: JsonNode, errors: JsonNode) =
  let cronExpr = strVal(field(cfg, "cron"))
  if cronExpr.len > 0:
    try:
      discard parseCron(cronExpr)
    except ValueError as e:
      putError(errors, "cron", "validation_invalid_cron", sentenize(e.msg))

  let cronMaxKeep = intVal(field(cfg, "cronMaxKeep"))
  if cronExpr.len > 0 and cronMaxKeep == 0:
    putError(errors, "cronMaxKeep", "validation_required", "Cannot be blank.")
  else:
    discard checkMin(cronMaxKeep, 1, errors, "cronMaxKeep")

  let s3Errors = newJObject()
  validateS3Config(asObj(field(cfg, "s3")), s3Errors)
  if s3Errors.len > 0:
    errors["s3"] = s3Errors

proc validateBatch(cfg: JsonNode, errors: JsonNode) =
  let enabled = boolVal(field(cfg, "enabled"))

  let maxRequests = intVal(field(cfg, "maxRequests"))
  if enabled and maxRequests == 0:
    putError(errors, "maxRequests", "validation_required", "Cannot be blank.")
  else:
    discard checkMin(maxRequests, 0, errors, "maxRequests")

  let timeout = intVal(field(cfg, "timeout"))
  if enabled and timeout == 0:
    putError(errors, "timeout", "validation_required", "Cannot be blank.")
  else:
    discard checkMin(timeout, 0, errors, "timeout")

  let maxBodySize = intVal(field(cfg, "maxBodySize"))
  discard checkMin(maxBodySize, 0, errors, "maxBodySize")

proc isValidRateLimitLabel(s: string): bool =
  ## Matches `^(\w+\ /[\w\/-]*|\/[\w\/-]*|^\w+\:\w+|\*\:\w+|\w+)$`.
  if s.len == 0:
    return false
  let wordChars = {'a'..'z', 'A'..'Z', '0'..'9', '_'}
  if ' ' in s:
    let parts = s.split(' ')
    if parts.len != 2:
      return false
    if parts[0].len == 0:
      return false
    for c in parts[0]:
      if c notin wordChars: return false
    if parts[1].len == 0 or parts[1][0] != '/': return false
    for c in parts[1]:
      if c notin wordChars and c notin {'/', '-'}: return false
    return true
  if s[0] == '/':
    for c in s:
      if c notin wordChars and c notin {'/', '-'}: return false
    return true
  if ':' in s:
    let parts = s.split(':')
    if parts.len != 2: return false
    if parts[0] != "*":
      if parts[0].len == 0: return false
      for c in parts[0]:
        if c notin wordChars: return false
    if parts[1].len == 0: return false
    for c in parts[1]:
      if c notin wordChars: return false
    return true
  for c in s:
    if c notin wordChars: return false
  true

proc validateRateLimitRule(rule: JsonNode): JsonNode =
  result = newJObject()
  let r = asObj(rule)

  let label = strVal(field(r, "label"))
  if label.len == 0:
    putError(result, "label", "validation_required", "Cannot be blank.")
  elif not isValidRateLimitLabel(label):
    putError(result, "label", "validation_match_invalid", "Must be in a valid format.")

  let maxRequests = intVal(field(r, "maxRequests"))
  if maxRequests == 0:
    putError(result, "maxRequests", "validation_required", "Cannot be blank.")
  else:
    discard checkMin(maxRequests, 1, result, "maxRequests")

  let duration = intVal(field(r, "duration"))
  if duration == 0:
    putError(result, "duration", "validation_required", "Cannot be blank.")
  else:
    discard checkMin(duration, 1, result, "duration")

  let audience = strVal(field(r, "audience"))
  if audience.len > 0 and audience notin ["@guest", "@auth"]:
    putError(result, "audience", "validation_in_invalid", "Must be a valid value.")

proc validateRateLimits(cfg: JsonNode, errors: JsonNode) =
  let enabled = boolVal(field(cfg, "enabled"))
  let rulesNode = field(cfg, "rules")
  let rules = if rulesNode != nil and rulesNode.kind == JArray: rulesNode else: newJArray()

  if enabled and rules.len == 0:
    putError(errors, "rules", "validation_required", "Cannot be blank.")
  else:
    # checkUniqueRuleLabel — conflicting label+audience keys are detected before
    # individual rule field validation (matching ozzo's rule ordering).
    var existing: seq[string]
    var conflictErr: JsonNode = nil
    for i in 0 ..< rules.len:
      let r = asObj(rules[i])
      let label = strVal(field(r, "label"))
      let audience = strVal(field(r, "audience"))
      let fullKey = label & "@@" & audience
      var conflicts = false
      for key in existing:
        if key.startsWith(fullKey) or fullKey.startsWith(key):
          conflicts = true
          break
      if conflicts:
        conflictErr = newJObject()
        let labelErr = newJObject()
        labelErr["label"] = fieldError("validation_conflicting_rate_limit_rule",
          "Rate limit rule configuration with label " & label &
          " already exists or conflicts with another rule.",
          %*{"label": label})
        conflictErr[$i] = labelErr
        break
      existing.add(fullKey)
    if not conflictErr.isNil:
      errors["rules"] = conflictErr
    else:
      var ruleErrors = newJObject()
      for i in 0 ..< rules.len:
        let re = validateRateLimitRule(rules[i])
        if re.len > 0:
          ruleErrors[$i] = re
      if ruleErrors.len > 0:
        errors["rules"] = ruleErrors

  let excludedNode = field(cfg, "excludedIPs")
  if excludedNode != nil and excludedNode.kind == JArray:
    var excludedErrors = newJObject()
    for i in 0 ..< excludedNode.len:
      var e: JsonNode = nil
      let s = strVal(excludedNode[i])
      if s.len == 0:
        e = reqError()
      elif not isValidIPOrSubnet(s):
        e = fieldError("validation_invlaid_ip_or_subnet", "Invalid IP or CIDR subnet.")
      if not e.isNil:
        excludedErrors[$i] = e
    if excludedErrors.len > 0:
      errors["excludedIPs"] = excludedErrors

# ---------------------------------------------------------------------------
# Public validation

proc validateSettings*(s: JsonNode) =
  ## Validates the settings JSON. Missing keys are filled from the defaults
  ## (mirroring validation of a partially submitted settings object).
  ## Raises `ValidationError` with nested field errors.
  let full = mergeDeep(defaultSettings(), if s.isNil: newJObject() else: s)
  let errors = newJObject()

  # superuserIPs
  let ips = field(full, "superuserIPs")
  if ips != nil and ips.kind == JArray:
    var ipErrors = newJObject()
    for i in 0 ..< ips.len:
      var e: JsonNode = nil
      let v = strVal(ips[i])
      if v.len == 0:
        e = reqError()
      elif not isValidIPOrSubnet(v):
        e = fieldError("validation_invlaid_ip_or_subnet", "Invalid IP or CIDR subnet.")
      if not e.isNil:
        ipErrors[$i] = e
    if ipErrors.len > 0:
      errors["superuserIPs"] = ipErrors

  let metaErrors = newJObject()
  validateMeta(asObj(field(full, "meta")), metaErrors)
  if metaErrors.len > 0:
    errors["meta"] = metaErrors

  let logsErrors = newJObject()
  validateLogs(asObj(field(full, "logs")), logsErrors)
  if logsErrors.len > 0:
    errors["logs"] = logsErrors

  let smtpErrors = newJObject()
  validateSmtp(asObj(field(full, "smtp")), smtpErrors)
  if smtpErrors.len > 0:
    errors["smtp"] = smtpErrors

  let s3Errors = newJObject()
  validateS3Config(asObj(field(full, "s3")), s3Errors)
  if s3Errors.len > 0:
    errors["s3"] = s3Errors

  let backupsErrors = newJObject()
  validateBackups(asObj(field(full, "backups")), backupsErrors)
  if backupsErrors.len > 0:
    errors["backups"] = backupsErrors

  let batchErrors = newJObject()
  validateBatch(asObj(field(full, "batch")), batchErrors)
  if batchErrors.len > 0:
    errors["batch"] = batchErrors

  let rateErrors = newJObject()
  validateRateLimits(asObj(field(full, "rateLimits")), rateErrors)
  if rateErrors.len > 0:
    errors["rateLimits"] = rateErrors

  # trustedProxy has no validation rules

  if errors.len > 0:
    raise newValidationError(errors)

# ---------------------------------------------------------------------------
# Masking / persistence

proc redactedSettings*(s: JsonNode): JsonNode =
  ## Deep copy of the settings with secrets removed, like PocketBase's
  ## `Settings.MarshalJSON` (used by GET/PATCH `/api/settings`).
  if s.isNil or s.kind != JObject:
    return newJObject()
  result = s.copy()
  let smtp = result.getOrDefault("smtp")
  if not smtp.isNil and smtp.kind == JObject:
    smtp.delete("password")
  let s3 = result.getOrDefault("s3")
  if not s3.isNil and s3.kind == JObject:
    s3.delete("secret")
  let backups = result.getOrDefault("backups")
  if not backups.isNil and backups.kind == JObject:
    let backupsS3 = backups.getOrDefault("s3")
    if not backupsS3.isNil and backupsS3.kind == JObject:
      backupsS3.delete("secret")

proc storageReady(s: JsonNode): JsonNode =
  ## Prepares a settings copy for DB persistence: secrets use `omitempty` in
  ## PocketBase, so empty S3 secrets are omitted.
  result = s.copy()
  let s3 = result.getOrDefault("s3")
  if not s3.isNil and s3.kind == JObject:
    if strVal(s3.getOrDefault("secret")).len == 0:
      s3.delete("secret")
  let backups = result.getOrDefault("backups")
  if not backups.isNil and backups.kind == JObject:
    let backupsS3 = backups.getOrDefault("s3")
    if not backupsS3.isNil and backupsS3.kind == JObject:
      if strVal(backupsS3.getOrDefault("secret")).len == 0:
        backupsS3.delete("secret")

proc encryptionKeyFor(app: App): string =
  if app.isNil or app.config.encryptionEnv.len == 0:
    return ""
  getEnv(app.config.encryptionEnv)

proc saveSettings*(app: App, s: JsonNode) =
  ## Validates, persists (optionally encrypted) and assigns `app.settings`.
  validateSettings(s)
  let stored = storageReady(s)
  let encoded = $stored
  var valueToStore = encoded
  let key = encryptionKeyFor(app)
  if key.len > 0:
    valueToStore = encrypt(encoded, key)

  let now = $nowPb()
  let existing = app.db.queryOne(
    "SELECT id FROM " & quoteIdent(ParamsTable) & " WHERE id = :id",
    @[("id", dbValue(ParamsKeySettings))])

  if existing.isSome:
    discard app.db.exec(
      "UPDATE " & quoteIdent(ParamsTable) &
      " SET value = :value, updated = :updated WHERE id = :id",
      @[("value", dbValue(valueToStore)),
        ("updated", dbValue(now)),
        ("id", dbValue(ParamsKeySettings))])
  else:
    discard app.db.exec(
      "INSERT INTO " & quoteIdent(ParamsTable) &
      " (id, value, created, updated) VALUES (:id, :value, :created, :updated)",
      @[("id", dbValue(ParamsKeySettings)),
        ("value", dbValue(valueToStore)),
        ("created", dbValue(now)),
        ("updated", dbValue(now))])

  let saved = s.copy()
  let assign = proc (e: SettingsReloadEvent) = e.app.settings = saved
  if app.onSettingsReload.isNil:
    assign(SettingsReloadEvent(app: app))
  else:
    app.onSettingsReload.trigger(SettingsReloadEvent(app: app), assign)

proc loadSettings*(app: App) =
  ## Loads the settings from `_params` id `"settings"`. If missing, the current
  ## app settings (or defaults) are persisted. Stored values are merged over the
  ## defaults; encrypted values are decrypted using the configured env key.
  let row = app.db.queryOne(
    "SELECT value FROM " & quoteIdent(ParamsTable) & " WHERE id = :id",
    @[("id", dbValue(ParamsKeySettings))])

  if row.isNone:
    if app.settings.isNil or app.settings.kind != JObject:
      app.settings = defaultSettings()
    saveSettings(app, app.settings)
    return

  let raw = row.get["value"].getStr
  var parsed: JsonNode = nil
  var plainErr = false
  try:
    parsed = parseJson(raw)
  except CatchableError:
    plainErr = true

  if plainErr:
    let key = encryptionKeyFor(app)
    if key.len == 0:
      raise newException(ValueError,
        "invalid settings db data or missing encryption key \"" &
        (if app.isNil: "" else: app.config.encryptionEnv) & "\"")
    let decrypted = decrypt(raw, key)
    parsed = parseJson(decrypted)

  if parsed.isNil or parsed.kind != JObject:
    raise newException(ValueError, "invalid settings db data")
  let loaded = mergeDeep(defaultSettings(), parsed)
  let assign = proc (e: SettingsReloadEvent) = e.app.settings = loaded
  if app.onSettingsReload.isNil:
    assign(SettingsReloadEvent(app: app))
  else:
    app.onSettingsReload.trigger(SettingsReloadEvent(app: app), assign)
