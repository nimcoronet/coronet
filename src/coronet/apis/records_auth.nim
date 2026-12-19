## Record authentication API routes.
##
## Port of PocketBase `apis/record_auth*.go`, `apis/record_helpers.go`,
## `core/mfa_*`, `core/otp_*`, `core/auth_origin_*`, `core/external_auth_*`
## and the OAuth2 provider flow used by the admin/API layer.

import std/[json, strutils, options, tables, times, unicode, math, algorithm, os, asyncdispatch]
import std/httpclient as httpclient
import regex
import ../core/[types, request, records, collections, collections_db, fields,
                resolver, tokens, mails, logs, expand]
import ../tools/[security, datetime, dbindex, multipart]
import ./helpers
import ./realtime
import ./collections as collectionsApi

const
  MFAMethodPassword* = "password"
  MFAMethodOAuth2* = "oauth2"
  MFAMethodOTP* = "otp"
  MaxAuthOrigins = 5
  DefaultInstallerEmail = "__pbinstaller@example.com"
  EmailPattern = r"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$"

# ---------------------------------------------------------------------------
# Small JSON / string helpers

proc jstr(node: JsonNode, key: string, default = ""): string =
  if node.isNil or node.kind != JObject: return default
  let v = node.getOrDefault(key)
  if v.isNil or v.kind == JNull: return default
  case v.kind
  of JString: v.str
  of JInt: $v.getBiggestInt()
  of JFloat: $v.getFloat()
  of JBool: (if v.bval: "true" else: "false")
  else: default

proc jbool(node: JsonNode, key: string, default = false): bool =
  if node.isNil or node.kind != JObject: return default
  let v = node.getOrDefault(key)
  if v.isNil: return default
  case v.kind
  of JBool: v.bval
  of JString:
    let s = v.str.toLowerAscii
    s == "true" or s == "1"
  of JInt: v.getBiggestInt() != 0
  else: default

proc jint(node: JsonNode, key: string, default = 0'i64): int64 =
  if node.isNil or node.kind != JObject: return default
  let v = node.getOrDefault(key)
  if v.isNil or v.kind == JNull: return default
  case v.kind
  of JInt: v.getBiggestInt().int64
  of JFloat: int64(v.getFloat())
  of JString:
    try: parseBiggestInt(v.str).int64
    except ValueError: default
  else: default

proc boolValue(n: JsonNode): bool =
  if n.isNil: return false
  case n.kind
  of JBool: n.bval
  of JString:
    let s = n.str.toLowerAscii
    s in ["true", "1", "t", "yes"]
  of JInt: n.getBiggestInt() != 0
  else: false

proc isEmail(s: string): bool =
  if s.len == 0 or s.len > 320 or ".." in s: return false
  try:
    match(s, re2(EmailPattern))
  except RegexError:
    false

proc htmlEscape(s: string): string = mails.htmlEscape(s)

proc generateRecordId(): string =
  randomStringWithAlphabet(15, "abcdefghijklmnopqrstuvwxyz0123456789")

proc setAuthContext(e: RequestEvent, ctx: string) =
  e.store["__pbInfoContext"] = newJString(ctx)

proc makeRequestInfo(e: RequestEvent): RequestInfo =
  result = e.requestInfo()
  if e.store.hasKey("__pbInfoContext"):
    let n = e.store["__pbInfoContext"]
    if n.kind == JString:
      result.context = n.str

proc headerValue(e: RequestEvent, name: string): string =
  if e.isNil or e.request.isNil or e.request.headers.isNil: return ""
  # all comma-split values, joined back (see request.header)
  seq[string](e.request.headers.getOrDefault(name)).join(", ")

# ---------------------------------------------------------------------------
# Collection auth option accessors

proc optSection(c: Collection, key: string): JsonNode =
  if c.isNil or c.authOptions.isNil or c.authOptions.kind != JObject:
    return nil
  let n = c.authOptions.getOrDefault(key)
  if n.isNil or n.kind != JObject: nil else: n

proc secBool(c: Collection, section, key: string, default: bool): bool =
  let s = optSection(c, section)
  if s.isNil: return default
  if not s.hasKey(key): return default
  jbool(s, key, default)

proc secInt(c: Collection, section, key: string, default: int64): int64 =
  let s = optSection(c, section)
  if s.isNil: return default
  jint(s, key, default)

proc secStr(c: Collection, section, key: string, default = ""): string =
  let s = optSection(c, section)
  if s.isNil: return default
  jstr(s, key, default)

proc passwordAuthEnabled(c: Collection): bool =
  secBool(c, "passwordAuth", "enabled", true)

proc identityFields(c: Collection): seq[string] =
  result = @[]
  let s = optSection(c, "passwordAuth")
  if s.isNil:
    result = @["email"]
    return
  let arr = s.getOrDefault("identityFields")
  if arr.isNil or arr.kind != JArray:
    result = @["email"]
    return
  for item in arr.elems:
    if item.kind == JString: result.add item.str
  if result.len == 0 and not s.hasKey("identityFields"):
    result = @["email"]

proc otpEnabled(c: Collection): bool = secBool(c, "otp", "enabled", false)
proc otpDuration(c: Collection): int64 = secInt(c, "otp", "duration", 180)
proc otpLength(c: Collection): int = int(secInt(c, "otp", "length", 8))
proc mfaEnabled(c: Collection): bool = secBool(c, "mfa", "enabled", false)
proc mfaDuration(c: Collection): int64 = secInt(c, "mfa", "duration", 600)
proc mfaRule(c: Collection): string = secStr(c, "mfa", "rule", "")
proc oauth2Enabled(c: Collection): bool = secBool(c, "oauth2", "enabled", false)
proc authAlertEnabled(c: Collection): bool =
  secBool(c, "authAlert", "enabled", true)

proc oauth2MappedField(c: Collection, key: string): string =
  let s = optSection(c, "oauth2")
  if s.isNil: return ""
  let mapped = s.getOrDefault("mappedFields")
  if mapped.isNil or mapped.kind != JObject: return ""
  jstr(mapped, key)

proc oauth2ProviderConfigs(c: Collection): seq[JsonNode] =
  result = @[]
  let s = optSection(c, "oauth2")
  if s.isNil: return
  let arr = s.getOrDefault("providers")
  if arr.isNil or arr.kind != JArray: return
  for p in arr.elems:
    if p.kind == JObject:
      result.add p

proc oauth2ProviderConfig(c: Collection, name: string): JsonNode =
  if name.len == 0: return nil
  for p in oauth2ProviderConfigs(c):
    if jstr(p, "name") == name:
      return p
  nil

# ---------------------------------------------------------------------------
# OAuth2 providers

type
  OAuth2ProviderDefaults = object
    name, displayName, authURL, tokenURL, userInfoURL: string
    pkce: bool
    scopes: string

  OAuth2Provider* = object
    name*, displayName*, authURL*, tokenURL*, userInfoURL*: string
    clientId*, clientSecret*, redirectURL*: string
    scopes*: seq[string]
    pkce*: bool
    extra*: JsonNode

  OAuth2Token* = object
    accessToken*, refreshToken*, tokenType*, idToken*: string
    expiry*: string

  OAuth2User* = object
    id*, name*, username*, avatarURL*, email*, accessToken*, refreshToken*,
      expiry*: string
    rawUser*: JsonNode

  OAuth2TokenFetcher* = proc (provider: OAuth2Provider, code,
                              codeVerifier: string): OAuth2Token {.closure.}
  OAuth2UserFetcher* = proc (provider: OAuth2Provider,
                             token: OAuth2Token): OAuth2User {.closure.}

var oauth2FetchToken*: OAuth2TokenFetcher = nil
  ## Replaceable hook for tests/custom providers (defaults to real HTTP).
var oauth2FetchUser*: OAuth2UserFetcher = nil
  ## Replaceable hook for tests/custom providers (defaults to real HTTP).

const OAuth2ProviderDefaultsTable: array[32, OAuth2ProviderDefaults] = [
  OAuth2ProviderDefaults(name: "apple", displayName: "Apple", pkce: true,
    scopes: "name email",
    authURL: "https://appleid.apple.com/auth/authorize",
    tokenURL: "https://appleid.apple.com/auth/token", userInfoURL: ""),
  OAuth2ProviderDefaults(name: "google", displayName: "Google", pkce: true,
    scopes: "https://www.googleapis.com/auth/userinfo.profile https://www.googleapis.com/auth/userinfo.email",
    authURL: "https://accounts.google.com/o/oauth2/v2/auth",
    tokenURL: "https://oauth2.googleapis.com/token",
    userInfoURL: "https://www.googleapis.com/oauth2/v3/userinfo"),
  OAuth2ProviderDefaults(name: "microsoft", displayName: "Microsoft", pkce: true,
    scopes: "User.Read",
    authURL: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
    tokenURL: "https://login.microsoftonline.com/common/oauth2/v2.0/token",
    userInfoURL: "https://graph.microsoft.com/v1.0/me"),
  OAuth2ProviderDefaults(name: "yandex", displayName: "Yandex", pkce: true,
    scopes: "login:email login:avatar login:info",
    authURL: "https://oauth.yandex.com/authorize",
    tokenURL: "https://oauth.yandex.com/token",
    userInfoURL: "https://login.yandex.ru/info"),
  OAuth2ProviderDefaults(name: "facebook", displayName: "Facebook", pkce: true,
    scopes: "email",
    authURL: "https://www.facebook.com/v3.2/dialog/oauth",
    tokenURL: "https://graph.facebook.com/v3.2/oauth/access_token",
    userInfoURL: "https://graph.facebook.com/me?fields=name,email,picture.type(large)"),
  OAuth2ProviderDefaults(name: "instagram2", displayName: "Instagram", pkce: true,
    scopes: "instagram_business_basic",
    authURL: "https://www.instagram.com/oauth/authorize",
    tokenURL: "https://api.instagram.com/oauth/access_token",
    userInfoURL: "https://graph.instagram.com/me?fields=id,username,account_type,user_id,name,profile_picture_url,followers_count,follows_count,media_count"),
  OAuth2ProviderDefaults(name: "github", displayName: "GitHub", pkce: true,
    scopes: "read:user user:email",
    authURL: "https://github.com/login/oauth/authorize",
    tokenURL: "https://github.com/login/oauth/access_token",
    userInfoURL: "https://api.github.com/user"),
  OAuth2ProviderDefaults(name: "gitlab", displayName: "GitLab", pkce: true,
    scopes: "read_user",
    authURL: "https://gitlab.com/oauth/authorize",
    tokenURL: "https://gitlab.com/oauth/token",
    userInfoURL: "https://gitlab.com/api/v4/user"),
  OAuth2ProviderDefaults(name: "bitbucket", displayName: "Bitbucket", pkce: false,
    scopes: "account",
    authURL: "https://bitbucket.org/site/oauth2/authorize",
    tokenURL: "https://bitbucket.org/site/oauth2/access_token",
    userInfoURL: "https://api.bitbucket.org/2.0/user"),
  OAuth2ProviderDefaults(name: "gitee", displayName: "Gitee", pkce: true,
    scopes: "user_info emails",
    authURL: "https://gitee.com/oauth/authorize",
    tokenURL: "https://gitee.com/oauth/token",
    userInfoURL: "https://gitee.com/api/v5/user"),
  OAuth2ProviderDefaults(name: "gitea", displayName: "Gitea/Forgejo", pkce: true,
    scopes: "read:user user:email",
    authURL: "https://gitea.com/login/oauth/authorize",
    tokenURL: "https://gitea.com/login/oauth/access_token",
    userInfoURL: "https://gitea.com/api/v1/user"),
  OAuth2ProviderDefaults(name: "discord", displayName: "Discord", pkce: true,
    scopes: "identify email",
    authURL: "https://discord.com/api/oauth2/authorize",
    tokenURL: "https://discord.com/api/oauth2/token",
    userInfoURL: "https://discord.com/api/users/@me"),
  OAuth2ProviderDefaults(name: "twitter", displayName: "X/Twitter", pkce: true,
    scopes: "users.read users.email tweet.read",
    authURL: "https://x.com/i/oauth2/authorize",
    tokenURL: "https://api.x.com/2/oauth2/token",
    userInfoURL: "https://api.x.com/2/users/me?user.fields=id,name,username,profile_image_url,confirmed_email"),
  OAuth2ProviderDefaults(name: "kakao", displayName: "Kakao", pkce: true,
    scopes: "account_email profile_nickname profile_image",
    authURL: "https://kauth.kakao.com/oauth/authorize",
    tokenURL: "https://kauth.kakao.com/oauth/token",
    userInfoURL: "https://kapi.kakao.com/v2/user/me"),
  OAuth2ProviderDefaults(name: "vk", displayName: "ВКонтакте", pkce: false,
    scopes: "email",
    authURL: "https://oauth.vk.com/authorize",
    tokenURL: "https://oauth.vk.com/access_token",
    userInfoURL: "https://api.vk.com/method/users.get?fields=photo_max,screen_name&v=5.131"),
  OAuth2ProviderDefaults(name: "linear", displayName: "Linear", pkce: false,
    scopes: "read",
    authURL: "https://linear.app/oauth/authorize",
    tokenURL: "https://api.linear.app/oauth/token",
    userInfoURL: "https://api.linear.app/graphql"),
  OAuth2ProviderDefaults(name: "notion", displayName: "Notion", pkce: true,
    scopes: "",
    authURL: "https://api.notion.com/v1/oauth/authorize",
    tokenURL: "https://api.notion.com/v1/oauth/token",
    userInfoURL: "https://api.notion.com/v1/users/me"),
  OAuth2ProviderDefaults(name: "monday", displayName: "monday.com", pkce: true,
    scopes: "me:read",
    authURL: "https://auth.monday.com/oauth2/authorize",
    tokenURL: "https://auth.monday.com/oauth2/token",
    userInfoURL: "https://api.monday.com/v2"),
  OAuth2ProviderDefaults(name: "lark", displayName: "Lark", pkce: true,
    scopes: "",
    authURL: "https://accounts.feishu.cn/open-apis/authen/v1/authorize",
    tokenURL: "https://open.feishu.cn/open-apis/authen/v2/oauth/token",
    userInfoURL: "https://open.feishu.cn/open-apis/authen/v1/user_info"),
  OAuth2ProviderDefaults(name: "box", displayName: "Box", pkce: true,
    scopes: "root_readonly",
    authURL: "https://account.box.com/api/oauth2/authorize",
    tokenURL: "https://api.box.com/oauth2/token",
    userInfoURL: "https://api.box.com/2.0/users/me"),
  OAuth2ProviderDefaults(name: "spotify", displayName: "Spotify", pkce: true,
    scopes: "user-read-private",
    authURL: "https://accounts.spotify.com/authorize",
    tokenURL: "https://accounts.spotify.com/api/token",
    userInfoURL: "https://api.spotify.com/v1/me"),
  OAuth2ProviderDefaults(name: "trakt", displayName: "Trakt", pkce: true,
    scopes: "",
    authURL: "https://trakt.tv/oauth/authorize",
    tokenURL: "https://api.trakt.tv/oauth/token",
    userInfoURL: "https://api.trakt.tv/users/settings"),
  OAuth2ProviderDefaults(name: "twitch", displayName: "Twitch", pkce: true,
    scopes: "user:read:email",
    authURL: "https://id.twitch.tv/oauth2/authorize",
    tokenURL: "https://id.twitch.tv/oauth2/token",
    userInfoURL: "https://api.twitch.tv/helix/users"),
  OAuth2ProviderDefaults(name: "patreon", displayName: "Patreon", pkce: true,
    scopes: "identity identity[email]",
    authURL: "https://www.patreon.com/oauth2/authorize",
    tokenURL: "https://www.patreon.com/api/oauth2/token",
    userInfoURL: "https://www.patreon.com/api/oauth2/v2/identity?fields%5Buser%5D=full_name,email,vanity,image_url,is_email_verified"),
  OAuth2ProviderDefaults(name: "strava", displayName: "Strava", pkce: true,
    scopes: "profile:read_all",
    authURL: "https://www.strava.com/oauth/authorize",
    tokenURL: "https://www.strava.com/api/v3/oauth/token",
    userInfoURL: "https://www.strava.com/api/v3/athlete"),
  OAuth2ProviderDefaults(name: "wakatime", displayName: "WakaTime", pkce: true,
    scopes: "email",
    authURL: "https://wakatime.com/oauth/authorize",
    tokenURL: "https://wakatime.com/oauth/token",
    userInfoURL: "https://wakatime.com/api/v1/users/current"),
  OAuth2ProviderDefaults(name: "livechat", displayName: "LiveChat", pkce: true,
    scopes: "",
    authURL: "https://accounts.livechat.com/",
    tokenURL: "https://accounts.livechat.com/token",
    userInfoURL: "https://accounts.livechat.com/v2/accounts/me"),
  OAuth2ProviderDefaults(name: "mailcow", displayName: "mailcow", pkce: true,
    scopes: "profile",
    authURL: "", tokenURL: "", userInfoURL: ""),
  OAuth2ProviderDefaults(name: "planningcenter", displayName: "Planning Center",
    pkce: true, scopes: "people",
    authURL: "https://api.planningcenteronline.com/oauth/authorize",
    tokenURL: "https://api.planningcenteronline.com/oauth/token",
    userInfoURL: "https://api.planningcenteronline.com/people/v2/me"),
  OAuth2ProviderDefaults(name: "oidc", displayName: "OIDC", pkce: true,
    scopes: "openid email profile",
    authURL: "", tokenURL: "", userInfoURL: ""),
  OAuth2ProviderDefaults(name: "oidc2", displayName: "OIDC", pkce: true,
    scopes: "openid email profile",
    authURL: "", tokenURL: "", userInfoURL: ""),
  OAuth2ProviderDefaults(name: "oidc3", displayName: "OIDC", pkce: true,
    scopes: "openid email profile",
    authURL: "", tokenURL: "", userInfoURL: ""),
]

proc findProviderDefaults(name: string): tuple[found: bool,
    defaults: OAuth2ProviderDefaults] =
  for d in OAuth2ProviderDefaultsTable:
    if d.name == name:
      return (true, d)
  (false, OAuth2ProviderDefaults())

proc splitScopes(s: string): seq[string] =
  result = @[]
  for part in s.split(' '):
    if part.len > 0: result.add part

proc defaultProviderFor(name: string): OAuth2Provider =
  let (found, def) = findProviderDefaults(name)
  if not found:
    raise newException(ValueError, "missing provider " & name)
  result.name = def.name
  result.displayName = def.displayName
  result.authURL = def.authURL
  result.tokenURL = def.tokenURL
  result.userInfoURL = def.userInfoURL
  result.pkce = def.pkce
  result.scopes = splitScopes(def.scopes)
  result.extra = newJObject()

proc initProvider(cfg: JsonNode): OAuth2Provider =
  if cfg.isNil or cfg.kind != JObject:
    raise newException(ValueError, "missing provider config")
  let name = jstr(cfg, "name")
  result = defaultProviderFor(name)
  let dname = jstr(cfg, "displayName")
  if dname.len > 0: result.displayName = dname
  let cid = jstr(cfg, "clientId")
  if cid.len > 0: result.clientId = cid
  let csec = jstr(cfg, "clientSecret")
  if csec.len > 0: result.clientSecret = csec
  let au = jstr(cfg, "authURL")
  if au.len > 0: result.authURL = au
  let tu = jstr(cfg, "tokenURL")
  if tu.len > 0: result.tokenURL = tu
  let ui = jstr(cfg, "userInfoURL")
  if ui.len > 0: result.userInfoURL = ui
  if cfg.hasKey("pkce") and not cfg["pkce"].isNil and cfg["pkce"].kind == JBool:
    result.pkce = cfg["pkce"].bval
  if cfg.hasKey("extra") and not cfg["extra"].isNil and cfg["extra"].kind == JObject:
    result.extra = cfg["extra"].copy()
  if result.displayName.len == 0:
    result.displayName = result.name

proc providerLogo(name: string): string =
  try:
    let arr = parseJson(collectionsApi.OAuth2ProvidersJson)
    if arr.kind == JArray:
      for p in arr.elems:
        if p.kind == JObject and jstr(p, "name") == name:
          return jstr(p, "logo")
  except CatchableError:
    discard
  ""

proc urlQueryEscape(s: string): string =
  const hex = "0123456789ABCDEF"
  for ch in s:
    if (ch >= 'A' and ch <= 'Z') or (ch >= 'a' and ch <= 'z') or
       (ch >= '0' and ch <= '9') or ch in {'-', '_', '.', '~'}:
      result.add ch
    elif ch == ' ':
      result.add '+'
    else:
      result.add '%'
      result.add hex[(ord(ch) shr 4) and 0xF]
      result.add hex[ord(ch) and 0xF]

proc buildAuthURL*(p: OAuth2Provider, state: string,
                   extraParams: seq[(string, string)] = @[]): string =
  var params = initOrderedTable[string, string]()
  params["client_id"] = p.clientId
  params["response_type"] = "code"
  if p.scopes.len > 0:
    params["scope"] = p.scopes.join(" ")
  params["state"] = state
  for (k, v) in extraParams:
    params[k] = v
  var keys: seq[string] = @[]
  for k in params.keys: keys.add k
  keys.sort()
  var q = ""
  for k in keys:
    if q.len > 0: q.add '&'
    q.add urlQueryEscape(k) & "=" & urlQueryEscape(params[k])
  let sep = if '?' in p.authURL: "&" else: "?"
  p.authURL & sep & q & "&redirect_uri="

proc sha256Raw(s: string): string =
  let hex = security.sha256(s)
  result = newString(hex.len div 2)
  for i in 0 ..< result.len:
    result[i] = char(parseHexInt(hex[i * 2 .. i * 2 + 1]))

proc s256Challenge(verifier: string): string =
  base64UrlEncode(sha256Raw(verifier), pad = false)

proc jsonStringValue(raw: JsonNode, keys: openArray[string]): string =
  if raw.isNil or raw.kind != JObject: return ""
  for k in keys:
    if raw.hasKey(k):
      let v = raw[k]
      if v.isNil or v.kind == JNull: continue
      case v.kind
      of JString:
        if v.str.len > 0: return v.str
      of JInt: return $v.getBiggestInt()
      of JFloat: return $v.getFloat()
      of JBool: return (if v.bval: "true" else: "false")
      else: discard
  ""

proc parseFormBody(s: string): seq[(string, string)] =
  result = @[]
  try:
    result = parseUrlEncoded(s)
  except CatchableError:
    discard

proc defaultFetchToken(provider: OAuth2Provider, code,
                       codeVerifier: string): OAuth2Token =
  var params: seq[(string, string)] = @[
    ("grant_type", "authorization_code"),
    ("code", code),
    ("client_id", provider.clientId),
    ("client_secret", provider.clientSecret),
  ]
  if provider.redirectURL.len > 0:
    params.add(("redirect_uri", provider.redirectURL))
  if provider.pkce:
    params.add(("code_verifier", codeVerifier))
  var body = ""
  for (k, v) in params:
    if body.len > 0: body.add '&'
    body.add urlQueryEscape(k) & "=" & urlQueryEscape(v)
  let client = httpclient.newHttpClient(timeout = 30000)
  defer: client.close()
  client.headers = newHttpHeaders()
  client.headers["Content-Type"] = "application/x-www-form-urlencoded"
  client.headers["Accept"] = "application/json"
  let resp = client.postContent(provider.tokenURL, body)
  var obj: JsonNode = nil
  try:
    let parsed = parseJson(resp)
    if parsed.kind == JObject: obj = parsed
  except CatchableError:
    discard
  if obj.isNil:
    var o = newJObject()
    for (k, v) in parseFormBody(resp):
      o[k] = newJString(v)
    obj = o
  result.accessToken = jsonStringValue(obj, ["access_token"])
  if result.accessToken.len == 0:
    raise newException(ValueError, "missing OAuth2 access token")
  result.refreshToken = jsonStringValue(obj, ["refresh_token"])
  result.tokenType = jsonStringValue(obj, ["token_type"])
  result.idToken = jsonStringValue(obj, ["id_token"])
  let expiresIn = jint(obj, "expires_in", 0)
  if expiresIn > 0:
    result.expiry = $datetime.fromUnix(getTime().toUnix + expiresIn)

proc userFromClaims(claims: JsonNode, raw: JsonNode, token: OAuth2Token,
                    provider: OAuth2Provider): OAuth2User =
  result.id = jsonStringValue(claims, ["sub", "id", "user_id"])
  result.name = jsonStringValue(claims, ["name", "display_name"])
  if result.name.len == 0:
    let first = jsonStringValue(claims, ["given_name"])
    let last = jsonStringValue(claims, ["family_name"])
    if first.len > 0 or last.len > 0:
      result.name = (first & " " & last).strip()
  result.username = jsonStringValue(claims, ["preferred_username", "username", "login"])
  result.avatarURL = jsonStringValue(claims, ["picture", "avatar_url", "avatarURL"])
  let emailVerified = claims.getOrDefault("email_verified")
  let emailOk = emailVerified.isNil or emailVerified.kind == JNull or
                boolValue(emailVerified)
  if emailOk:
    result.email = jsonStringValue(claims, ["email", "confirmed_email"])
  result.accessToken = token.accessToken
  result.refreshToken = token.refreshToken
  result.expiry = token.expiry
  result.rawUser = if raw.isNil or raw.kind == JNull: newJObject() else: raw

proc defaultFetchUser(provider: OAuth2Provider,
                      token: OAuth2Token): OAuth2User =
  var raw = newJObject()
  var claims = newJObject()
  if provider.name == "apple" and token.idToken.len > 0:
    try:
      claims = parseUnverifiedJwt(token.idToken)
    except CatchableError:
      claims = newJObject()
    raw = claims
    result = userFromClaims(claims, raw, token, provider)
    return
  if provider.userInfoURL.len == 0:
    if token.idToken.len > 0:
      try:
        claims = parseUnverifiedJwt(token.idToken)
      except CatchableError:
        claims = newJObject()
      raw = claims
      result = userFromClaims(claims, raw, token, provider)
      return
    raise newException(ValueError, "missing OAuth2 user info url")
  let client = httpclient.newHttpClient(timeout = 30000)
  defer: client.close()
  client.headers = newHttpHeaders()
  client.headers["Authorization"] = "Bearer " & token.accessToken
  client.headers["Accept"] = "application/json"
  if provider.name == "notion":
    client.headers["Notion-Version"] = "2022-06-28"
  let resp = client.getContent(provider.userInfoURL)
  let parsed = parseJson(resp)
  if parsed.kind == JObject: raw = parsed
  else: raw = %*{"data": parsed}
  result.id = jsonStringValue(raw, ["id", "sub", "user_id", "account_id", "uuid"])
  result.name = jsonStringValue(raw, ["name", "display_name", "displayName", "full_name", "login", "username"])
  if result.name.len == 0:
    let first = jsonStringValue(raw, ["given_name", "first_name"])
    let last = jsonStringValue(raw, ["family_name", "last_name"])
    if first.len > 0 or last.len > 0:
      result.name = (first & " " & last).strip()
  result.username = jsonStringValue(raw, ["username", "login", "preferred_username", "screen_name", "nickname"])
  result.avatarURL = jsonStringValue(raw, ["picture", "avatar_url", "avatar", "profile_image_url", "image_url"])
  if result.avatarURL.len == 0 and raw.kind == JObject and raw.hasKey("picture"):
    let pp = raw["picture"]
    if pp.kind == JObject:
      let data = pp.getOrDefault("data")
      if data != nil and data.kind == JObject:
        result.avatarURL = jsonStringValue(data, ["url"])
  let ev = raw.getOrDefault("email_verified")
  if ev.isNil or ev.kind == JNull or boolValue(ev):
    result.email = jsonStringValue(raw, ["email", "confirmed_email", "mail", "userPrincipalName", "user_principal_name"])
  result.accessToken = token.accessToken
  result.refreshToken = token.refreshToken
  result.expiry = token.expiry
  result.rawUser = raw

proc fetchOAuth2Token(provider: OAuth2Provider, code,
                      codeVerifier: string): OAuth2Token =
  if oauth2FetchToken != nil:
    return oauth2FetchToken(provider, code, codeVerifier)
  defaultFetchToken(provider, code, codeVerifier)

proc fetchOAuth2User(provider: OAuth2Provider,
                     token: OAuth2Token): OAuth2User =
  if oauth2FetchUser != nil:
    return oauth2FetchUser(provider, token)
  defaultFetchUser(provider, token)

proc userToJson(u: OAuth2User): JsonNode =
  result = newJObject()
  result["expiry"] = newJString(u.expiry)
  result["rawUser"] = if u.rawUser.isNil or u.rawUser.kind != JObject: newJObject() else: u.rawUser.copy()
  result["id"] = newJString(u.id)
  result["name"] = newJString(u.name)
  result["username"] = newJString(u.username)
  result["avatarURL"] = newJString(u.avatarURL)
  result["accessToken"] = newJString(u.accessToken)
  result["refreshToken"] = newJString(u.refreshToken)
  result["email"] = newJString(u.email)
  result["avatarUrl"] = newJString(u.avatarURL)

proc userFromJson(n: JsonNode, fallback: OAuth2User): OAuth2User =
  if n.isNil or n.kind != JObject:
    return fallback
  result = fallback
  result.id = jstr(n, "id", result.id)
  result.name = jstr(n, "name", result.name)
  result.username = jstr(n, "username", result.username)
  result.avatarURL = jstr(n, "avatarURL", jstr(n, "avatarUrl", result.avatarURL))
  result.email = jstr(n, "email", result.email)
  result.accessToken = jstr(n, "accessToken", result.accessToken)
  result.refreshToken = jstr(n, "refreshToken", result.refreshToken)
  result.expiry = jstr(n, "expiry", result.expiry)
  let raw = n.getOrDefault("rawUser")
  if not raw.isNil and raw.kind == JObject:
    result.rawUser = raw.copy()

# ---------------------------------------------------------------------------
# Rate limiting (collection route labels + hardcoded OTP/confirm limits)

proc settingsRateLimits(app: App): JsonNode =
  if app.isNil or app.settings.isNil or app.settings.kind != JObject:
    return nil
  app.settings.getOrDefault("rateLimits")

proc skipRateLimit(e: RequestEvent): bool =
  if not e.auth.isNil and e.auth.isSuperuser(): return true
  let rl = settingsRateLimits(e.app)
  if rl.isNil or rl.kind != JObject: return true
  if not jbool(rl, "enabled", false): return true
  let excludedNode = rl.getOrDefault("excludedIPs")
  if not excludedNode.isNil and excludedNode.kind == JArray:
    var excluded: seq[string] = @[]
    for item in excludedNode.elems:
      if item.kind == JString: excluded.add item.str
    if excluded.len > 0 and isIPInList(excluded, realIp(e)):
      return true
  false

proc audienceAllowed(ruleAudience: string, isAuth: bool): bool =
  if ruleAudience.len == 0: return true
  if ruleAudience == "@guest": return not isAuth
  if ruleAudience == "@auth": return isAuth
  false

proc findRateLimitRule(app: App, labels: seq[string],
                       isAuth: bool): JsonNode =
  let rl = settingsRateLimits(app)
  if rl.isNil or rl.kind != JObject: return nil
  let rules = rl.getOrDefault("rules")
  if rules.isNil or rules.kind != JArray: return nil
  var prefixRules: seq[JsonNode] = @[]
  for i, label in labels:
    for rule in rules.elems:
      if rule.kind != JObject: continue
      let ruleLabel = jstr(rule, "label")
      let ruleAud = jstr(rule, "audience")
      if ruleLabel == label and audienceAllowed(ruleAud, isAuth):
        return rule
      if i == 0 and ruleLabel.endsWith("/"):
        prefixRules.add rule
    if prefixRules.len > 0:
      for rule in prefixRules:
        let ruleLabel = jstr(rule, "label")
        let ruleAud = jstr(rule, "audience")
        if (label & "/").startsWith(ruleLabel) and audienceAllowed(ruleAud, isAuth):
          return rule
  nil

proc consumeRateLimit(app: App, rtId: string, maxReq, duration: int64,
                      key: string): bool =
  const storeKey = "__pbRateLimiters__"
  if not app.store.hasKey(storeKey) or
     app.store[storeKey].isNil or app.store[storeKey].kind != JObject:
    app.store[storeKey] = newJObject()
  let all = app.store[storeKey]
  if not all.hasKey(rtId) or all[rtId].kind != JObject:
    all[rtId] = %*{"maxRequests": maxReq, "duration": duration,
                   "clients": newJObject()}
  let lim = all[rtId]
  if not lim.hasKey("clients") or lim["clients"].kind != JObject:
    lim["clients"] = newJObject()
  let clients = lim["clients"]
  if not clients.hasKey(key) or clients[key].kind != JObject:
    clients[key] = %*{"available": 0, "start": 0}
  let cl = clients[key]
  let nowUnix = getTime().toUnix()
  let start = if cl.hasKey("start"): cl["start"].getBiggestInt() else: 0
  let limDuration = if lim.hasKey("duration"): jint(lim, "duration", duration) else: duration
  let limMax = if lim.hasKey("maxRequests"): jint(lim, "maxRequests", maxReq) else: maxReq
  var available = if cl.hasKey("available"): int(cl["available"].getBiggestInt()) else: 0
  if nowUnix - start >= limDuration:
    available = int(limMax)
    cl["start"] = newJInt(BiggestInt(nowUnix))
  if available > 0:
    cl["available"] = newJInt(BiggestInt(available - 1))
    return true
  cl["available"] = newJInt(BiggestInt(available))
  false

proc checkRateRule(e: RequestEvent, rtId: string, rule: JsonNode) =
  let aud = jstr(rule, "audience")
  if not audienceAllowed(aud, not e.auth.isNil):
    return
  let maxReq = jint(rule, "maxRequests", 0)
  let duration = jint(rule, "duration", 1)
  if not consumeRateLimit(e.app, rtId, maxReq, duration, realIp(e)):
    raise tooManyRequestsError("Too Many Requests.", newJObject())

proc checkHardRateLimit(e: RequestEvent, rtId: string, maxReq, duration: int64) =
  if not consumeRateLimit(e.app, rtId, maxReq, duration, realIp(e)):
    raise tooManyRequestsError("Too Many Requests.", newJObject())

proc collectionRateLimitMw*(baseTags: seq[string],
                            routePattern: string): Middleware[RequestEvent] =
  ## PocketBase `collectionPathRateLimit`: checks the `<collection>:<tag>` and
  ## `*:<tag>` rate-limit labels (then the route labels) for the `{collection}`
  ## path param. Also used by the files API (`file` tag).
  result = Middleware[RequestEvent](
    id: "pbRateLimit",
    priority: -1000,
    fn: proc (e: RequestEvent) =
      let c = findCollection(e.app, e.pathParam("collection"))
      if c.isNil:
        raise notFoundError("Missing or invalid collection context.")
      if not skipRateLimit(e):
        var labels: seq[string] = @[]
        var rtId = c.id & routePattern
        for tag in baseTags:
          rtId.add tag
          labels.add c.name & ":" & tag
        for tag in baseTags:
          labels.add "*:" & tag
        labels.add(e.request.httpMethod & " " & e.request.path)
        labels.add e.request.path
        let rule = findRateLimitRule(e.app, labels, not e.auth.isNil)
        if not rule.isNil:
          let aud = jstr(rule, "audience")
          checkRateRule(e, rtId & aud, rule)
      e.next()
  )

proc requireSameCollectionContextAuthMw*(): Middleware[RequestEvent] =
  result = Middleware[RequestEvent](
    id: "pbRequireSameCollectionContextAuth",
    priority: 0,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        raise unauthorizedError("The request requires valid record authorization token.")
      let c = findCollection(e.app, e.pathParam("collection"))
      if c.isNil or e.auth.collection.isNil or e.auth.collection.id != c.id:
        let name = if not e.auth.collection.isNil: e.auth.collection.name else: ""
        raise forbiddenError("The request requires auth record from " & name & " collection.")
      e.next()
  )

proc requireSuperuserAuthMw(): Middleware[RequestEvent] =
  result = Middleware[RequestEvent](
    id: "pbRequireSuperuserAuth",
    priority: 0,
    fn: proc (e: RequestEvent) =
      if e.auth.isNil:
        raise unauthorizedError("The request requires valid record authorization token.")
      if not e.auth.isSuperuser():
        raise forbiddenError("The authorized record is not allowed to perform this action.")
      e.next()
  )

proc skipSuccessActivityLogMw(): Middleware[RequestEvent] =
  result = Middleware[RequestEvent](
    id: "pbSkipSuccessActivityLog",
    priority: 0,
    fn: proc (e: RequestEvent) =
      e.store["__skipSuccessActivityLogger"] = newJBool(true)
      e.next()
  )

# ---------------------------------------------------------------------------
# Validation helpers

proc addFieldErr(errs: JsonNode, field, code, message: string,
                 params: JsonNode = nil) =
  errs[field] = fieldError(code, message, params)

proc requiredField(errs: JsonNode, field, value: string): bool =
  if value.len == 0:
    addFieldErr(errs, field, "validation_required", "Cannot be blank.")
    return false
  true

proc lengthField(errs: JsonNode, field, value: string, mn, mx: int): bool =
  let l = runeLen(value)
  if l < mn or l > mx:
    addFieldErr(errs, field, "validation_length_out_of_range",
      "The length must be between " & $mn & " and " & $mx & ".",
      %*{"max": mx, "min": mn})
    return false
  true

proc emailField(errs: JsonNode, field, value: string) =
  if not isEmail(value):
    addFieldErr(errs, field, "validation_is_email",
      "Must be a valid email address.")

proc raiseValidation(errs: JsonNode, message = "An error occurred while validating the submitted data.") =
  if not errs.isNil and errs.len > 0:
    raise badRequestError(message, errs)

proc bindBody(e: RequestEvent,
              loadMsg = "An error occurred while loading the submitted data."): JsonNode =
  try:
    result = e.body
  except CatchableError:
    raise badRequestError(loadMsg, newJObject())
  if result.isNil or result.kind != JObject:
    result = newJObject()

proc bindBodyForm(e: RequestEvent,
                  loadMsg = "An error occurred while loading the submitted data."): JsonNode =
  try:
    result = e.body
  except CatchableError:
    raise badRequestError(loadMsg, newJObject())
  if result.isNil or result.kind != JObject:
    result = newJObject()

# ---------------------------------------------------------------------------
# Finders / system collection helpers

proc findAuthCollection*(e: RequestEvent): Collection =
  let c = findCollection(e.app, e.pathParam("collection"))
  if c.isNil or not c.isAuth():
    raise notFoundError("Missing or invalid auth collection context.")
  c

proc singleColumnUniqueIndex(c: Collection, field: string):
    tuple[index: Index, found: bool] =
  findSingleColumnUniqueIndex(c.indexes, field)

proc findRecordByIdentityField(app: App, c: Collection, field,
                               value: string): Record =
  if field notin identityFields(c):
    raise newException(ValueError, "invalid identity field " & field)
  let (index, ok) = findSingleColumnUniqueIndex(c.indexes, field)
  if not ok:
    raise internalError()
  var sql = "SELECT * FROM " & quoteIdent(c.name) & " WHERE " &
            quoteIdent(field) & " = ?"
  let collate = if index.columns.len > 0: index.columns[0].collate else: ""
  if collate.cmpIgnoreCase("nocase") == 0:
    sql.add " COLLATE NOCASE"
  sql.add " LIMIT 1"
  let row = app.db.queryOne(sql, dbValue(value))
  if row.isNone: return nil
  recordFromRow(c, row.get)

proc findRecordByEmailRaw*(app: App, c: Collection, email: string): Record =
  if app.isNil or app.db.isNil or c.isNil or not c.isAuth(): return nil
  try:
    let row = app.db.queryOne(
      "SELECT * FROM " & quoteIdent(c.name) & " WHERE " &
      quoteIdent(FieldNameEmail) & " = ? COLLATE NOCASE LIMIT 1",
      dbValue(email))
    if row.isNone: return nil
    recordFromRow(c, row.get)
  except CatchableError:
    nil

proc findSystemRecord(app: App, collectionName, id: string): Record =
  let c = findCollection(app, collectionName)
  if c.isNil or app.db.isNil: return nil
  let row = app.db.queryOne(
    "SELECT * FROM " & quoteIdent(c.name) & " WHERE " &
    quoteIdent(FieldNameId) & " = ? LIMIT 1", dbValue(id))
  if row.isNone: return nil
  recordFromRow(c, row.get)

proc listSystemRecords(app: App, collectionName, collRef, recRef: string): seq[Record] =
  result = @[]
  let c = findCollection(app, collectionName)
  if c.isNil or app.db.isNil: return
  let rows = app.db.query(
    "SELECT * FROM " & quoteIdent(c.name) &
    " WHERE collectionRef = :c AND recordRef = :r ORDER BY created DESC",
    @[("c", dbValue(collRef)), ("r", dbValue(recRef))])
  for row in rows:
    result.add recordFromRow(c, row)

proc deleteAllSystemRecords(app: App, collectionName, collRef, recRef: string) =
  let c = findCollection(app, collectionName)
  if c.isNil or app.db.isNil: return
  let rows = app.db.query(
    "SELECT * FROM " & quoteIdent(c.name) &
    " WHERE collectionRef = :c AND recordRef = :r",
    @[("c", dbValue(collRef)), ("r", dbValue(recRef))])
  for row in rows:
    let rec = recordFromRow(c, row)
    try:
      deleteRecord(app, rec)
    except CatchableError as ex:
      app.logWarn("Failed to delete " & collectionName & " record",
                  %*{"error": ex.msg})

proc deleteAllSystemRecordsByCollection(app: App, collectionName, collRef: string) =
  let c = findCollection(app, collectionName)
  if c.isNil or app.db.isNil: return
  let rows = app.db.query(
    "SELECT * FROM " & quoteIdent(c.name) & " WHERE collectionRef = :c",
    @[("c", dbValue(collRef))])
  for row in rows:
    let rec = recordFromRow(c, row)
    try:
      deleteRecord(app, rec)
    except CatchableError as ex:
      app.logWarn("Failed to delete " & collectionName & " record",
                  %*{"error": ex.msg})

proc hasExpired(rec: Record, maxElapsedSecs: int64): bool =
  if rec.isNil: return true
  let s = rec.getString("created")
  if s.len == 0: return true
  try:
    let d = parsePbDate(s)
    if not d.isSet: return true
    let nowD = nowPb()
    (nowD.toUnix - d.toUnix) > maxElapsedSecs
  except CatchableError:
    true

proc setRandomPassword(rec: Record) =
  if rec.isNil: return
  rec.setPassword(randomString(30))
  refreshTokenKey(rec)

proc allExternalAuthsByRecord(app: App, rec: Record): seq[Record] =
  listSystemRecords(app, CollectionNameExternalAuths, rec.collection.id, rec.id)

proc findFirstExternalAuth(app: App, collId, provider, providerId: string): Record =
  let c = findCollection(app, CollectionNameExternalAuths)
  if c.isNil or app.db.isNil: return nil
  let row = app.db.queryOne(
    "SELECT * FROM " & quoteIdent(c.name) &
    " WHERE providerId != '' AND collectionRef = :c AND provider = :p AND providerId = :pid" &
    " ORDER BY created DESC LIMIT 1",
    @[("c", dbValue(collId)), ("p", dbValue(provider)), ("pid", dbValue(providerId))])
  if row.isNone: return nil
  recordFromRow(c, row.get)

# ---------------------------------------------------------------------------
# Auth response pipeline, MFA, auth origins

proc expandAuthRecord(app: App, e: RequestEvent, rec: Record,
                      info: RequestInfo) =
  let expandParam = e.queryParam("expand").strip()
  if expandParam.len == 0: return
  let expandInfo = RequestInfo(
    httpMethod: info.httpMethod,
    context: "expand",
    query: info.query,
    headers: info.headers,
    body: info.body,
    auth: info.auth,
  )
  let fetchFunc = proc (relField: RelationField,
                        relIds: seq[string]): seq[Record] =
    result = @[]
    let relColl = findCollection(app, relField.collectionId)
    if relColl.isNil: return
    let recs = findRecordsByIds(app, relColl.id, relIds)
    for rr in recs:
      if not info.isNil and not info.auth.isNil and info.auth.isSuperuser():
        result.add rr
        continue
      if relField.hidden: continue
      if relColl.viewRule.isNone: continue
      if canAccessRecord(app, rr, expandInfo, relColl.viewRule):
        result.add rr
  discard expandRecord(app, rec, expandParam.split(','), fetchFunc)

proc authAlert(e: RequestEvent, authRecord: Record) =
  let ip = realIp(e)
  var userAgent = headerValue(e, "User-Agent")
  if userAgent.len > 200:
    userAgent = userAgent[0 ..< 200] & "..."
  let fingerprint = security.md5(ip & userAgent)
  let alertInfo = $nowPb() & " - " & ip & " " & userAgent

  let originsColl = findCollection(e.app, CollectionNameAuthOrigins)
  if originsColl.isNil: return
  let origins = listSystemRecords(e.app, CollectionNameAuthOrigins,
                                  authRecord.collection.id, authRecord.id)
  let isFirstLogin = origins.len == 0
  var current: Record = nil
  for origin in origins:
    if origin.getString("fingerprint") == fingerprint:
      current = origin
      break
  if current.isNil:
    current = newRecord(originsColl)
    current.set("collectionRef", newJString(authRecord.collection.id))
    current.set("recordRef", newJString(authRecord.id))
    current.set("fingerprint", newJString(fingerprint))

  if not isFirstLogin and current.isNew and authRecord.email().len > 0:
    sendRecordAuthAlert(e.app, authRecord, alertInfo)

  if current.isNew and origins.len >= MaxAuthOrigins:
    if origins.len - 1 >= MaxAuthOrigins - 1:
      for i in countdown(origins.len - 1, MaxAuthOrigins - 1):
        try:
          deleteRecord(e.app, origins[i])
        except CatchableError as ex:
          e.app.logWarn("Failed to delete old AuthOrigin record", %*{"error": ex.msg})

  saveRecord(e.app, current)

proc wantsMFA(e: RequestEvent, authRecord: Record): bool =
  let rule = mfaRule(authRecord.collection)
  if rule.len == 0: return true
  let info = makeRequestInfo(e)
  try:
    discard buildRuleFilter(e.app, authRecord.collection, rule, info)
    recordMatchesRule(e.app, authRecord.collection, authRecord.id, rule, info)
  except CatchableError:
    raise badRequestError("Failed to authenticate.", newJObject())

proc checkMFA(e: RequestEvent, authRecord: Record,
              currentAuthMethod: string): string =
  if not mfaEnabled(authRecord.collection) or currentAuthMethod.len == 0:
    return ""
  if not wantsMFA(e, authRecord):
    return ""
  var mfaId = e.queryParam("mfaId")
  if mfaId.len == 0:
    var body: JsonNode
    try:
      body = e.body
    except CatchableError:
      raise badRequestError("Failed to read MFA Id", newJObject())
    mfaId = jstr(body, "mfaId")

  if mfaId.len == 0:
    let mfaColl = findCollection(e.app, CollectionNameMFAs)
    if mfaColl.isNil:
      raise internalError("Failed to create MFA record")
    let mfa = newRecord(mfaColl)
    mfa.set("collectionRef", newJString(authRecord.collection.id))
    mfa.set("recordRef", newJString(authRecord.id))
    mfa.set("method", newJString(currentAuthMethod))
    try:
      saveRecord(e.app, mfa)
    except CatchableError as ex:
      if ex of ApiError: raise ex
      raise internalError("Failed to create MFA record")
    return mfa.id

  let mfa = findSystemRecord(e.app, CollectionNameMFAs, mfaId)
  if mfa.isNil or hasExpired(mfa, mfaDuration(authRecord.collection)):
    if not mfa.isNil:
      try:
        deleteRecord(e.app, mfa)
      except CatchableError as ex:
        e.app.logWarn("Failed to delete expired MFA record", %*{"error": ex.msg})
    raise badRequestError("Invalid or expired MFA session.", newJObject())
  if mfa.getString("recordRef") != authRecord.id or
     mfa.getString("collectionRef") != authRecord.collection.id:
    raise badRequestError("Invalid MFA session.", newJObject())
  if mfa.getString("method") == currentAuthMethod:
    raise badRequestError("A different authentication method is required.",
                          newJObject())
  try:
    deleteRecord(e.app, mfa)
  except CatchableError as ex:
    e.app.logWarn("Failed to delete expired MFA record", %*{"error": ex.msg})
  ""

proc recordAuthResponse*(e: RequestEvent, authRecord: Record, token: string,
                         authMethod: string, meta: JsonNode) =
  if authRecord.isSuperuser():
    var allowedIPs: seq[string] = @[]
    if not e.app.settings.isNil and e.app.settings.kind == JObject:
      let sn = e.app.settings.getOrDefault("superuserIPs")
      if not sn.isNil and sn.kind == JArray:
        for item in sn.elems:
          if item.kind == JString: allowedIPs.add item.str
    if allowedIPs.len > 0 and not isIPInList(allowedIPs, realIp(e)):
      raise forbiddenError("You are not allowed to perform this request.", newJObject())

  let originalInfo = makeRequestInfo(e)
  if not canAccessRecord(e.app, authRecord, originalInfo, authRecord.collection.authRule):
    raise forbiddenError(
      "The request doesn't satisfy the collection requirements to authenticate.",
      newJObject())

  let ev = inherit(e, RecordAuthRequestEvent(
    app: e.app,
    collection: authRecord.collection,
    record: authRecord,
    token: token,
    meta: meta,
    authMethod: authMethod,
  ))

  e.app.onRecordAuthRequest.trigger(ev, proc (ev: RecordAuthRequestEvent) =
    if not ev.response.isNil and ev.response.written:
      return
    let mfaId = checkMFA(ev, ev.record, ev.authMethod)
    if mfaId.len > 0:
      ev.json(401, %*{"mfaId": mfaId})
      return

    let info = RequestInfo(
      httpMethod: originalInfo.httpMethod,
      context: originalInfo.context,
      query: originalInfo.query,
      headers: originalInfo.headers,
      body: originalInfo.body,
      auth: ev.record,
    )
    let enrichEv = RecordEnrichEvent(app: ev.app, record: ev.record,
                                     requestInfo: info)
    ev.app.onRecordEnrich.trigger(enrichEv, proc (enr: RecordEnrichEvent) =
      if enr.record.isNil: return
      if enr.record.isSuperuser():
        for f in enr.record.collection.fields:
          if not f.isNil and f.name notin [FieldNamePassword, FieldNameTokenKey]:
            enr.record.customVisibility[f.name] = true
      enr.record.ignoreEmailVisibility = true
      expandAuthRecord(ev.app, ev, enr.record, info)
    )
    if not enrichEv.record.isNil:
      ev.record = enrichEv.record

    if ev.authMethod.len > 0 and authAlertEnabled(ev.record.collection):
      try:
        authAlert(ev, ev.record)
      except CatchableError as ex:
        ev.app.logWarn("Failed to send login alert", %*{"error": ex.msg})

    var res = newJObject()
    if not ev.meta.isNil:
      res["meta"] = ev.meta.copy()
    res["record"] = recordToJson(ev.record)
    res["token"] = newJString(ev.token)
    ev.json(200, res)
  )

proc recordAuthResponse*(e: RequestEvent, authRecord: Record,
                         authMethod: string, meta: JsonNode) =
  var token = ""
  try:
    token = newAuthToken(e.app, authRecord)
  except CatchableError as ex:
    raise internalError("Failed to create auth token.")
  recordAuthResponse(e, authRecord, token, authMethod, meta)

# ---------------------------------------------------------------------------
# System cleanup hooks

proc jsonToStringLocal(n: JsonNode): string =
  if n.isNil or n.kind == JNull: ""
  elif n.kind == JString: n.str
  else: ""

proc registerAuthSystemHooks(app: App) =
  if app.store.hasKey("__coronetAuthSystemHooks"):
    return
  app.store["__coronetAuthSystemHooks"] = newJBool(true)

  discard app.onRecordCreateExecute.tagged(CollectionNameSuperusers).bind(
    HookHandler[RecordEvent](
      id: "pbSuperusersRecordSaveExec",
      priority: -99,
      fn: proc (e: RecordEvent) =
        if not e.record.isNil:
          e.record.set("verified", newJBool(true))
        let wasNew = not e.record.isNil and e.record.isNew
        e.next()
        if wasNew and not e.record.isNil and
           e.record.email() != DefaultInstallerEmail:
          let installer = findRecordByEmailRaw(e.app,
            findCollection(e.app, CollectionNameSuperusers),
            DefaultInstallerEmail)
          if not installer.isNil:
            try:
              deleteRecord(e.app, installer)
            except CatchableError:
              discard
    ))

  discard app.onRecordUpdateExecute.tagged(CollectionNameSuperusers).bind(
    HookHandler[RecordEvent](
      id: "pbSuperusersRecordSaveExecUpdate",
      priority: -99,
      fn: proc (e: RecordEvent) =
        if not e.record.isNil:
          e.record.set("verified", newJBool(true))
        e.next()
    ))

  discard app.onRecordDelete.tagged(CollectionNameSuperusers).bind(
    HookHandler[RecordEvent](
      id: "pbSuperusersRecordDelete",
      priority: -99,
      fn: proc (e: RecordEvent) =
        let c = findCollection(e.app, CollectionNameSuperusers)
        var total = 0
        if not c.isNil and not e.app.db.isNil:
          total = int(e.app.db.scalar(
            "SELECT COUNT(*) FROM " & quoteIdent(c.name)).getInt)
        if total == 1:
          raise badRequestError("You can't delete the only existing superuser",
                                newJObject())
        e.next()
    ))

  discard app.onRecordUpdateExecute.bind(
    HookHandler[RecordEvent](
      id: "coronetAuthRecordCleanup",
      priority: 0,
      fn: proc (e: RecordEvent) =
        let rec = e.record
        if rec.isNil or rec.collection.isNil or not rec.collection.isAuth():
          e.next()
          return
        let orig = rec.original
        let oldPass = if not orig.isNil and orig.kind == JObject:
            jsonToStringLocal(orig.getOrDefault(FieldNamePassword)) else: ""
        let oldTokenKey = if not orig.isNil and orig.kind == JObject:
            jsonToStringLocal(orig.getOrDefault(FieldNameTokenKey)) else: ""
        let oldVerified = if not orig.isNil and orig.kind == JObject:
            boolValue(orig.getOrDefault(FieldNameVerified)) else: false
        let wasNew = rec.isNew or orig.isNil

        if not wasNew and not oldVerified and rec.verified():
          let exts = allExternalAuthsByRecord(e.app, rec)
          if exts.len > 0:
            for x in exts:
              try:
                deleteRecord(e.app, x)
              except CatchableError:
                discard
            refreshTokenKey(rec)

        e.next()

        let newPass = jsonToStringLocal(rec.get(FieldNamePassword))
        let newTokenKey = rec.tokenKey()
        if not wasNew and oldTokenKey != newTokenKey:
          deleteAllSystemRecords(e.app, CollectionNameOTPs,
                                 rec.collection.id, rec.id)
        if not wasNew and oldPass != newPass:
          deleteAllSystemRecords(e.app, CollectionNameMFAs,
                                 rec.collection.id, rec.id)
          deleteAllSystemRecords(e.app, CollectionNameAuthOrigins,
                                 rec.collection.id, rec.id)
    ))

  discard app.onRecordDeleteExecute.bind(
    HookHandler[RecordEvent](
      id: "coronetAuthRecordCascadeDelete",
      priority: 99,
      fn: proc (e: RecordEvent) =
        let rec = e.record
        if not rec.isNil and not rec.collection.isNil and rec.collection.isAuth():
          for cn in [CollectionNameOTPs, CollectionNameMFAs,
                     CollectionNameAuthOrigins, CollectionNameExternalAuths]:
            deleteAllSystemRecords(e.app, cn, rec.collection.id, rec.id)
        e.next()
    ))

# ---------------------------------------------------------------------------
# Auth handlers

proc recordAuthMethods(e: RequestEvent) =
  let collection = findAuthCollection(e)
  let pwEnabled = passwordAuthEnabled(collection)
  var identFields: seq[string] = @[]
  if pwEnabled:
    identFields = identityFields(collection)

  var passwordNode = newJObject()
  var identArr = newJArray()
  for f in identFields: identArr.add newJString(f)
  passwordNode["identityFields"] = identArr
  passwordNode["enabled"] = newJBool(pwEnabled)

  let o2Enabled = oauth2Enabled(collection)
  var o2Node = newJObject()
  var providersArr = newJArray()
  var legacyArr = newJArray()
  if o2Enabled:
    for cfg in oauth2ProviderConfigs(collection):
      var provider: OAuth2Provider
      try:
        provider = initProvider(cfg)
      except CatchableError:
        continue
      var info = newJObject()
      info["name"] = newJString(jstr(cfg, "name"))
      info["displayName"] = newJString(
        if provider.displayName.len > 0: provider.displayName else: jstr(cfg, "name"))
      info["logo"] = newJString(providerLogo(jstr(cfg, "name")))
      info["state"] = newJString(randomString(30))
      var urlOpts: seq[(string, string)] = @[]
      if jstr(cfg, "name") == "apple":
        urlOpts.add(("response_mode", "form_post"))
      if provider.pkce:
        let verifier = randomString(43)
        let challenge = s256Challenge(verifier)
        info["codeVerifier"] = newJString(verifier)
        info["codeChallenge"] = newJString(challenge)
        info["codeChallengeMethod"] = newJString("S256")
        urlOpts.add(("code_challenge", challenge))
        urlOpts.add(("code_challenge_method", "S256"))
      else:
        info["codeVerifier"] = newJString("")
        info["codeChallenge"] = newJString("")
        info["codeChallengeMethod"] = newJString("")
      let authUrl = buildAuthURL(provider, jstr(info, "state"), urlOpts)
      info["authURL"] = newJString(authUrl)
      info["authUrl"] = newJString(authUrl)
      providersArr.add info.copy()
      var legacy = info.copy()
      legacy["logo"] = newJString("")
      legacyArr.add legacy
  o2Node["providers"] = providersArr
  o2Node["enabled"] = newJBool(o2Enabled)

  let otpEn = otpEnabled(collection)
  let mfaEn = mfaEnabled(collection)
  var otpNode = newJObject()
  otpNode["enabled"] = newJBool(otpEn)
  otpNode["duration"] = newJInt(if otpEn: BiggestInt(otpDuration(collection)) else: 0)
  var mfaNode = newJObject()
  mfaNode["enabled"] = newJBool(mfaEn)
  mfaNode["duration"] = newJInt(if mfaEn: BiggestInt(mfaDuration(collection)) else: 0)

  var result = newJObject()
  result["password"] = passwordNode
  result["oauth2"] = o2Node
  result["mfa"] = mfaNode
  result["otp"] = otpNode
  result["authProviders"] = legacyArr
  let containsEmail = pwEnabled and ("email" in identFields)
  let containsUsername = pwEnabled and ("username" in identFields)
  result["usernamePassword"] = newJBool(containsUsername)
  result["emailPassword"] = newJBool(containsEmail)
  e.json(200, result)

proc recordAuthWithPassword(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not passwordAuthEnabled(collection):
    raise forbiddenError(
      "The collection is not configured to allow password authentication.",
      newJObject())
  let body = bindBody(e)
  let identity = jstr(body, "identity")
  let password = jstr(body, "password")
  let identityField = jstr(body, "identityField")

  var errs = newJObject()
  if requiredField(errs, "identity", identity):
    discard lengthField(errs, "identity", identity, 1, 255)
  if requiredField(errs, "password", password):
    discard lengthField(errs, "password", password, 1, 255)
  if identityField.len > 0:
    if not lengthField(errs, "identityField", identityField, 1, 255):
      discard
    elif identityField notin identityFields(collection):
      addFieldErr(errs, "identityField", "validation_in_invalid",
                  "Must be a valid value.")
  raiseValidation(errs)

  setAuthContext(e, RequestContextPassword)

  var foundRecord: Record = nil
  var foundErr: ref CatchableError = nil
  if identityField.len > 0:
    try:
      foundRecord = findRecordByIdentityField(e.app, collection, identityField, identity)
    except CatchableError as ex:
      foundErr = ex
  else:
    var fields = identityFields(collection)
    if fields.len > 1 and fields[0] != FieldNameEmail:
      var ordered: seq[string] = @[]
      if FieldNameEmail in fields: ordered.add FieldNameEmail
      for f in fields:
        if f != FieldNameEmail: ordered.add f
      fields = ordered
    for name in fields:
      if name == FieldNameEmail and not isEmail(identity):
        continue
      try:
        foundRecord = findRecordByIdentityField(e.app, collection, name, identity)
        foundErr = nil
      except CatchableError as ex:
        foundRecord = nil
        foundErr = ex
      if not foundErr.isNil:
        break
      if not foundRecord.isNil:
        break

  if not foundErr.isNil:
    if foundErr of ApiError: raise foundErr
    raise internalError()

  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app,
    collection: collection,
    record: foundRecord,
    data: %*{"identity": identity, "password": password,
             "identityField": identityField},
  ))

  e.app.onRecordAuthWithPasswordRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    let pwd = jstr(ev.data, "password", password)
    if ev.record.isNil or not ev.record.validatePassword(pwd):
      if ev.record.isNil:
        try:
          let anyRecs = findRecordsByFilter(ev.app, collection, "", "", 1, 0)
          if anyRecs.len > 0:
            discard anyRecs[0].validatePassword("")
        except CatchableError:
          discard
      raise badRequestError("Failed to authenticate.", newJObject())
    recordAuthResponse(ev, ev.record, MFAMethodPassword, nil)
  )

proc authTokenFromRequest(e: RequestEvent): string =
  let token = headerValue(e, "Authorization")
  if token.len > 7 and token[0 .. 6].cmpIgnoreCase("Bearer ") == 0:
    return token[7 .. ^1]
  token

proc recordAuthRefresh(e: RequestEvent) =
  let record = e.auth
  if record.isNil:
    raise notFoundError("Missing auth record context.")
  let collection = record.collection
  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record, data: newJObject()))
  e.app.onRecordAuthRefreshRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    var token = authTokenFromRequest(ev)
    var claims: JsonNode = nil
    try:
      claims = parseUnverifiedJwt(token)
    except CatchableError:
      claims = newJObject()
    if not claims.isNil and claims.kind == JObject and claims.hasKey("refreshable") and
       boolValue(claims["refreshable"]):
      try:
        token = newAuthToken(ev.app, ev.record)
      except CatchableError:
        raise internalError("Failed to refresh auth token.")
    recordAuthResponse(ev, ev.record, token, "", nil)
  )

proc recordAuthImpersonate(e: RequestEvent) =
  if not e.isSuperuserAuth():
    raise forbiddenError("You are not allowed to perform this request.", newJObject())
  let collection = findAuthCollection(e)
  let record = findRecordById(e.app, collection.id, e.pathParam("id"))
  if record.isNil:
    raise notFoundError()
  let body = bindBody(e)
  var duration: int64 = 0
  let dnode = if body.hasKey("duration"): body["duration"] else: nil
  if not dnode.isNil and dnode.kind != JNull:
    case dnode.kind
    of JInt: duration = dnode.getBiggestInt().int64
    of JFloat: duration = int64(dnode.getFloat())
    of JString:
      try:
        duration = parseBiggestInt(dnode.str).int64
      except ValueError:
        raise badRequestError("An error occurred while loading the submitted data.",
                              newJObject())
    else:
      raise badRequestError("An error occurred while loading the submitted data.",
                            newJObject())
  if duration < 0:
    var errs = newJObject()
    addFieldErr(errs, "duration", "validation_min_greater_equal_than_required",
                "Must be no less than 0.", %*{"threshold": 0})
    raise badRequestError("An error occurred while validating the submitted data.", errs)
  var token = ""
  try:
    token = newStaticAuthToken(e.app, record, duration)
  except CatchableError:
    raise internalError("Failed to generate static auth token")
  recordAuthResponse(e, record, token, "", nil)

proc recordRequestOTP(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not otpEnabled(collection):
    raise forbiddenError("The collection is not configured to allow OTP authentication.",
                         newJObject())
  let body = bindBody(e)
  let email = jstr(body, "email")
  var errs = newJObject()
  if requiredField(errs, "email", email):
    if lengthField(errs, "email", email, 1, 255):
      emailField(errs, "email", email)
  raiseValidation(errs)

  let record = findRecordByEmailRaw(e.app, collection, email)
  let otpPassword = randomStringWithAlphabet(otpLength(collection), "1234567890")
  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record,
    data: %*{"email": email, "password": otpPassword},
  ))

  e.app.onRecordRequestOTPRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    if ev.record.isNil:
      ev.json(200, %*{"otpId": generateRecordId()})
      return

    var otp: Record = nil
    if not ev.app.config.isDev:
      let otps = listSystemRecords(ev.app, CollectionNameOTPs,
                                   ev.record.collection.id, ev.record.id)
      var totalRecent = 0
      for existing in otps:
        if not hasExpired(existing, otpDuration(collection)):
          inc totalRecent
        if totalRecent > 9:
          otp = otps[0]
          break

    if otp.isNil:
      let otpColl = findCollection(ev.app, CollectionNameOTPs)
      if otpColl.isNil:
        raise internalError()
      otp = newRecord(otpColl)
      otp.set("collectionRef", newJString(ev.record.collection.id))
      otp.set("recordRef", newJString(ev.record.id))
      let evPwd = jstr(ev.data, "password", otpPassword)
      otp.setPassword(evPwd)
      try:
        saveRecord(ev.app, otp)
      except CatchableError as ex:
        if ex of ApiError: raise ex
        raise internalError()
      try:
        sendRecordOTP(ev.app, ev.record, otp.id, evPwd)
      except CatchableError as ex:
        ev.app.logError("Failed to send OTP email", %*{"error": ex.msg})
        try:
          deleteRecord(ev.app, otp)
        except CatchableError:
          discard

    ev.json(200, %*{"otpId": otp.id})
  )

proc recordAuthWithOTP(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not otpEnabled(collection):
    raise forbiddenError("The collection is not configured to allow OTP authentication.",
                         newJObject())
  let body = bindBody(e)
  let otpId = jstr(body, "otpId")
  let password = jstr(body, "password")
  var errs = newJObject()
  if requiredField(errs, "otpId", otpId):
    discard lengthField(errs, "otpId", otpId, 1, 255)
  if requiredField(errs, "password", password):
    discard lengthField(errs, "password", password, 1, 71)
  raiseValidation(errs)

  setAuthContext(e, RequestContextOTP)

  let otp = findSystemRecord(e.app, CollectionNameOTPs, otpId)
  if otp.isNil:
    raise badRequestError("Invalid or expired OTP", newJObject())
  if otp.getString("collectionRef") != collection.id:
    raise badRequestError("Invalid or expired OTP", newJObject())
  if hasExpired(otp, otpDuration(collection)):
    raise badRequestError("Invalid or expired OTP", newJObject())
  let record = findRecordById(e.app, otp.getString("collectionRef"),
                              otp.getString("recordRef"))
  if record.isNil:
    raise badRequestError("Invalid or expired OTP", newJObject())

  if not consumeRateLimit(e.app, "@pb_otp_" & record.id, 5, 180, realIp(e)):
    raise tooManyRequestsError(
      "Too many attempts, please try again later with a new OTP.", newJObject())

  if not otp.validatePassword(password):
    raise badRequestError("Invalid or expired OTP", newJObject())

  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record,
    data: %*{"otpId": otpId, "password": password},
  ))
  e.app.onRecordAuthWithOTPRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    let otpSentTo = otp.getString("sentTo")
    try:
      deleteRecord(ev.app, otp)
    except CatchableError as ex:
      ev.app.logError("Failed to delete used OTP", %*{"error": ex.msg})

    if not ev.record.verified() and otpSentTo.len > 0 and
       ev.record.email() == otpSentTo:
      ev.record.set("verified", newJBool(true))
      if not mfaEnabled(ev.record.collection):
        setRandomPassword(ev.record)
      try:
        saveRecord(ev.app, ev.record)
      except CatchableError as ex:
        ev.app.logError("Failed to update record verified state after successful OTP validation",
                        %*{"error": ex.msg})

    recordAuthResponse(ev, ev.record, MFAMethodOTP, nil)
  )

proc getVerificationResendKey(record: Record): string =
  "@limitVerificationEmail_" & record.collection.id & record.id

proc getPasswordResetResendKey(record: Record): string =
  "@limitPasswordResetEmail_" & record.collection.id & record.id

const
  ResendThrottleSeconds* = 120
  ResendExpiryStoreField = "__expiresAt"

proc resendKeyActive*(app: App, key: string): bool =
  ## PocketBase stores the resend key in app.Store() and removes it after
  ## 2 minutes via time.AfterFunc. Coronet keeps the expiry timestamp in the
  ## stored value and drops expired keys lazily on access.
  if app.isNil or not app.store.hasKey(key):
    return false
  let v = app.store[key]
  if not v.isNil and v.kind == JObject and v.hasKey(ResendExpiryStoreField):
    let exp = v[ResendExpiryStoreField].getFloat()
    if epochTime() >= exp:
      app.store.del(key)
      return false
  true

proc setResendThrottle*(app: App, key: string,
                        ttlSeconds: float = float(ResendThrottleSeconds)) =
  if app.isNil: return
  var v = newJObject()
  v[ResendExpiryStoreField] = newJFloat(epochTime() + ttlSeconds)
  app.store[key] = v
  # Mirror PocketBase's time.AfterFunc(2*time.Minute, Remove): the lazy
  # expiry in resendKeyActive() handles sync callers, while the timer removes
  # the key in the running server event loop even without further requests.
  if ttlSeconds > 0:
    let appRef = app
    let keyRef = key
    try:
      addTimer(max(1, int(ttlSeconds * 1000.0)), true,
        proc (fd: AsyncFD): bool {.gcsafe.} =
          discard fd
          {.cast(gcsafe).}:
            if not appRef.isNil and appRef.store.hasKey(keyRef):
              appRef.store.del(keyRef)
          true)
    except CatchableError:
      discard

proc recordRequestVerification(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if collection.isSuperusers():
    raise badRequestError("All superusers are verified by default.", newJObject())
  let body = bindBody(e)
  let email = jstr(body, "email")
  var errs = newJObject()
  if requiredField(errs, "email", email):
    if lengthField(errs, "email", email, 1, 255):
      emailField(errs, "email", email)
  raiseValidation(errs)

  let record = findRecordByEmailRaw(e.app, collection, email)
  if record.isNil:
    e.noContent(204)
    return
  let resendKey = getVerificationResendKey(record)
  if not record.verified() and resendKeyActive(e.app, resendKey):
    e.noContent(204)
    return

  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record, data: newJObject()))
  e.app.onRecordRequestVerificationRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    if ev.record.verified():
      ev.noContent(204)
      return
    try:
      sendRecordVerification(ev.app, ev.record)
    except CatchableError as ex:
      ev.app.logError("Failed to send verification email", %*{"error": ex.msg})
    setResendThrottle(ev.app, resendKey)
    ev.noContent(204)
  )

proc tokenClaims(token: string): JsonNode =
  try:
    result = parseUnverifiedJwt(token)
  except CatchableError:
    result = newJObject()
  if result.isNil or result.kind != JObject:
    result = newJObject()

proc recordConfirmVerification(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if collection.isSuperusers():
    raise badRequestError("All superusers are verified by default.", newJObject())
  let body = bindBody(e)
  let token = jstr(body, "token")
  var errs = newJObject()
  if requiredField(errs, "token", token):
    let claims = tokenClaims(token)
    let email = jstr(claims, "email")
    let record = findRecordByToken(e.app, token, TokenTypeVerification)
    if email.len == 0:
      addFieldErr(errs, "token", "validation_invalid_token_claims",
                  "Missing email token claim.")
    elif record.isNil:
      addFieldErr(errs, "token", "validation_invalid_token",
                  "Invalid or expired token.")
    elif record.collection.id != collection.id:
      addFieldErr(errs, "token", "validation_token_collection_mismatch",
                  "The provided token is for different auth collection.")
    elif record.email() != email:
      addFieldErr(errs, "token", "validation_token_email_mismatch",
                  "The record email doesn't match with the requested token claims.")
  raiseValidation(errs)

  let record = findRecordByToken(e.app, token, TokenTypeVerification)
  if record.isNil:
    raise badRequestError("Invalid or expired verification token.", newJObject())
  let wasVerified = record.verified()
  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record, data: newJObject()))
  e.app.onRecordConfirmVerificationRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    if not wasVerified:
      ev.record.set("verified", newJBool(true))
      if not passwordAuthEnabled(ev.record.collection):
        setRandomPassword(ev.record)
      try:
        saveRecord(ev.app, ev.record)
      except ValidationError:
        raise
      except CatchableError as ex:
        if ex of ApiError: raise ex
        raise badRequestError("An error occurred while saving the verified state.",
                              newJObject())
    let key = getVerificationResendKey(ev.record)
    if ev.app.store.hasKey(key):
      ev.app.store.del(key)
    ev.noContent(204)
  )

proc recordRequestPasswordReset(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not passwordAuthEnabled(collection):
    raise badRequestError(
      "The collection is not configured to allow password authentication.",
      newJObject())
  let body = bindBody(e)
  let email = jstr(body, "email")
  var errs = newJObject()
  if requiredField(errs, "email", email):
    if lengthField(errs, "email", email, 1, 255):
      emailField(errs, "email", email)
  raiseValidation(errs)

  let record = findRecordByEmailRaw(e.app, collection, email)
  if record.isNil:
    e.noContent(204)
    return
  let resendKey = getPasswordResetResendKey(record)
  if resendKeyActive(e.app, resendKey):
    e.noContent(204)
    return

  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record, data: newJObject()))
  e.app.onRecordRequestPasswordResetRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    try:
      sendRecordPasswordReset(ev.app, ev.record)
      setResendThrottle(ev.app, resendKey)
    except CatchableError as ex:
      ev.app.logError("Failed to send password reset email", %*{"error": ex.msg})
    ev.noContent(204)
  )

proc recordConfirmPasswordReset(e: RequestEvent) =
  let collection = findAuthCollection(e)
  let body = bindBody(e)
  let token = jstr(body, "token")
  let password = jstr(body, "password")
  let passwordConfirm = jstr(body, "passwordConfirm")
  var minLen = 1
  let pf = collection.getField(FieldNamePassword)
  if pf of PasswordField and PasswordField(pf).min > 0:
    minLen = PasswordField(pf).min
  var errs = newJObject()
  if requiredField(errs, "token", token):
    let record = findRecordByToken(e.app, token, TokenTypePasswordReset)
    if record.isNil:
      addFieldErr(errs, "token", "validation_invalid_token",
                  "Invalid or expired token.")
    elif record.collection.id != collection.id:
      addFieldErr(errs, "token", "validation_token_collection_mismatch",
                  "The provided token is for different auth collection.")
  if requiredField(errs, "password", password):
    discard lengthField(errs, "password", password, minLen, 255)
  if requiredField(errs, "passwordConfirm", passwordConfirm):
    if passwordConfirm != password:
      addFieldErr(errs, "passwordConfirm", "validation_values_mismatch",
                  "Values don't match.")
  raiseValidation(errs)

  let authRecord = findRecordByToken(e.app, token, TokenTypePasswordReset)
  if authRecord.isNil:
    raise badRequestError("Invalid or expired password reset token.", newJObject())
  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: authRecord,
    data: %*{"token": token, "password": password}))
  e.app.onRecordConfirmPasswordResetRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    ev.record.setPassword(password)
    if not ev.record.verified():
      let claims = tokenClaims(token)
      if jstr(claims, "email") == ev.record.email():
        ev.record.set("verified", newJBool(true))
    try:
      saveRecord(ev.app, ev.record)
    except ValidationError:
      raise
    except CatchableError as ex:
      if ex of ApiError: raise ex
      raise badRequestError("Failed to set new password.", newJObject())
    let key = getPasswordResetResendKey(ev.record)
    if ev.app.store.hasKey(key):
      ev.app.store.del(key)
    ev.noContent(204)
  )

proc checkUniqueEmail(app: App, collection: Collection, record: Record,
                      newEmail: string): bool =
  let found = findRecordByEmailRaw(app, collection, newEmail)
  if not found.isNil and found.id != record.id:
    return false
  true

proc recordRequestEmailChange(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if collection.isSuperusers():
    raise badRequestError("All superusers can change their emails directly.",
                          newJObject())
  let record = e.auth
  if record.isNil:
    raise unauthorizedError("The request requires valid auth record.", newJObject())
  let body = bindBody(e)
  let newEmail = jstr(body, "newEmail")
  var errs = newJObject()
  if requiredField(errs, "newEmail", newEmail):
    if lengthField(errs, "newEmail", newEmail, 1, 255):
      if not isEmail(newEmail):
        addFieldErr(errs, "newEmail", "validation_is_email",
                    "Must be a valid email address.")
      elif newEmail == record.email():
        addFieldErr(errs, "newEmail", "validation_not_in_invalid",
                    "Must not be in list.")
      elif not checkUniqueEmail(e.app, collection, record, newEmail):
        addFieldErr(errs, "newEmail", "validation_invalid_new_email",
                    "Invalid new email address.")
  raiseValidation(errs)

  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: record,
    data: %*{"newEmail": newEmail}))
  e.app.onRecordRequestEmailChangeRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    try:
      let email = jstr(ev.data, "newEmail", newEmail)
      sendRecordChangeEmail(ev.app, ev.record, email)
    except ApiError:
      raise
    except ValidationError:
      raise
    except CatchableError as ex:
      raise badRequestError("Failed to request email change.", newJObject())
    ev.noContent(204)
  )

proc parseEmailChangeToken(app: App, collection: Collection, token: string):
    tuple[record: Record, newEmail: string, errCode: string, errMsg: string] =
  let claims = tokenClaims(token)
  let newEmail = jstr(claims, "newEmail")
  if newEmail.len == 0:
    return (nil, "", "validation_invalid_token_payload",
            "Invalid token payload - newEmail must be set.")
  let authRecord = findRecordByToken(app, token, TokenTypeEmailChange)
  if authRecord.isNil:
    return (nil, "", "validation_invalid_token", "Invalid or expired token.")
  if authRecord.collection.id != collection.id:
    return (nil, "", "validation_token_collection_mismatch",
            "The provided token is for different auth collection.")
  let found = findRecordByEmailRaw(app, collection, newEmail)
  if not found.isNil:
    return (nil, "", "validation_invalid_token_email",
            "The new email address is invalid.")
  (authRecord, newEmail, "", "")

proc recordConfirmEmailChange(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if collection.isSuperusers():
    raise badRequestError("All superusers can change their emails directly.",
                          newJObject())
  let body = bindBody(e)
  let token = jstr(body, "token")
  let password = jstr(body, "password")
  var errs = newJObject()
  if requiredField(errs, "token", token):
    let (rec, _, code, msg) = parseEmailChangeToken(e.app, collection, token)
    if code.len > 0:
      addFieldErr(errs, "token", code, msg)
  if requiredField(errs, "password", password):
    if lengthField(errs, "password", password, 1, 100):
      let (rec, _, _, _) = parseEmailChangeToken(e.app, collection, token)
      if rec.isNil or not rec.validatePassword(password):
        addFieldErr(errs, "password", "validation_invalid_password",
                    "Missing or invalid auth record password.")
  raiseValidation(errs)

  let parsed = parseEmailChangeToken(e.app, collection, token)
  if parsed.errCode.len > 0 or parsed.record.isNil:
    raise badRequestError("Invalid or expired token.", newJObject())
  let authRecord = parsed.record
  let newEmail = parsed.newEmail
  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: authRecord,
    data: %*{"newEmail": newEmail}))
  e.app.onRecordConfirmEmailChangeRequest.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    let email = jstr(ev.data, "newEmail", newEmail)
    ev.record.set("email", newJString(email))
    ev.record.set("verified", newJBool(true))
    try:
      saveRecord(ev.app, ev.record)
    except ValidationError:
      raise
    except CatchableError as ex:
      if ex of ApiError: raise ex
      raise badRequestError("Failed to confirm email change.", newJObject())
    ev.noContent(204)
  )

# ---------------------------------------------------------------------------
# OAuth2 auth + redirect

proc oldCanAssignUsername(app: App, collection: Collection,
                          username: string): bool =
  let mapped = oauth2MappedField(collection, "username")
  if mapped.len == 0: return false
  let field = getField(collection, mapped)
  if field.isNil: return false
  if field of TextField:
    let dummy = newRecord(collection)
    dummy.data[mapped] = newJString(username)
    let err = field.validateValue(app, dummy)
    if not err.isNil: return false
  let (idx, hasUnique) = findSingleColumnUniqueIndex(collection.indexes, mapped)
  if hasUnique:
    var sql = "SELECT 1 FROM " & quoteIdent(collection.name) & " WHERE " &
              quoteIdent(mapped) & " = ?"
    let collate = if idx.columns.len > 0: idx.columns[0].collate else: ""
    if collate.cmpIgnoreCase("nocase") == 0:
      sql.add " COLLATE NOCASE"
    sql.add " LIMIT 1"
    try:
      if app.db.queryOne(sql, dbValue(username)).isSome:
        return false
    except CatchableError:
      discard
  true

proc oauth2Submit(ev: RecordAuthFlowRequestEvent, optExternalAuthIn: Record,
                  user: OAuth2User) =
  var optExternalAuth = optExternalAuthIn
  let app = ev.app
  let collection = ev.collection
  if ev.record.isNil:
    if collection.isSuperusers():
      raise newException(ValueError,
        "superusers are not allowed to sign-up with OAuth2")
    var payload: JsonNode
    let cd = if not ev.data.isNil and ev.data.kind == JObject:
      ev.data.getOrDefault("createData") else: nil
    if not cd.isNil and cd.kind == JObject:
      payload = cd.copy()
    else:
      payload = newJObject()
    let emailNode = payload.getOrDefault(FieldNameEmail)
    if emailNode.isNil or emailNode.kind != JString or emailNode.str.len == 0:
      payload[FieldNameEmail] = newJString(user.email)
    let mappedId = oauth2MappedField(collection, "id")
    if mappedId.len > 0 and not payload.hasKey(mappedId):
      payload[mappedId] = newJString(user.id)
    let mappedName = oauth2MappedField(collection, "name")
    if mappedName.len > 0 and not payload.hasKey(mappedName):
      payload[mappedName] = newJString(user.name)
    let mappedUsername = oauth2MappedField(collection, "username")
    if mappedUsername.len > 0 and not payload.hasKey(mappedUsername) and
       oldCanAssignUsername(app, collection, user.username):
      payload[mappedUsername] = newJString(user.username)
    let mappedAvatar = oauth2MappedField(collection, "avatarURL")
    if mappedAvatar.len > 0 and not payload.hasKey(mappedAvatar) and
       user.avatarURL.len > 0:
      let mappedField = getField(collection, mappedAvatar)
      if mappedField != nil and mappedField of FileField:
        # Avatar file download is intentionally skipped; assign URL only.
        discard
      else:
        payload[mappedAvatar] = newJString(user.avatarURL)

    let created = newRecord(collection)
    if not payload.hasKey(FieldNamePassword):
      created.setPassword(randomString(30))
    for k, v in payload.fields:
      created.set(k, v.copy())
    saveRecord(app, created)
    ev.record = created
    if ev.record.email() == user.email and not ev.record.verified():
      ev.record.set("verified", newJBool(true))
      saveRecord(app, ev.record)
  else:
    var needUpdate = false
    let isLoggedAuthRecord = not ev.auth.isNil and
      ev.auth.id == ev.record.id and
      not ev.auth.collection.isNil and
      ev.auth.collection.id == ev.record.collection.id
    if not isLoggedAuthRecord and not ev.record.verified():
      needUpdate = true
      setRandomPassword(ev.record)
    if not ev.record.verified():
      deleteAllSystemRecords(app, CollectionNameExternalAuths,
                             ev.record.collection.id, ev.record.id)
      optExternalAuth = nil
    if ev.record.email().len == 0 and user.email.len > 0:
      needUpdate = true
      ev.record.set("email", newJString(user.email))
    if not ev.record.verified() and
       (ev.record.email().len == 0 or ev.record.email() == user.email):
      needUpdate = true
      ev.record.set("verified", newJBool(true))
    if needUpdate:
      saveRecord(app, ev.record)

  if optExternalAuth.isNil:
    let extColl = findCollection(app, CollectionNameExternalAuths)
    if extColl.isNil:
      raise newException(ValueError, "missing externalAuths collection")
    let ext = newRecord(extColl)
    ext.set("collectionRef", newJString(ev.record.collection.id))
    ext.set("recordRef", newJString(ev.record.id))
    ext.set("provider", newJString(jstr(ev.data, "providerName")))
    ext.set("providerId", newJString(user.id))
    try:
      saveRecord(app, ext)
    except CatchableError as ex:
      raise newException(ValueError, "failed to save linked rel: " & ex.msg)

proc recordAuthWithOAuth2(e: RequestEvent) =
  let collection = findAuthCollection(e)
  if not oauth2Enabled(collection):
    raise forbiddenError(
      "The collection is not configured to allow OAuth2 authentication.",
      newJObject())
  var fallbackAuthRecord: Record = nil
  if not e.auth.isNil and not e.auth.collection.isNil and
     e.auth.collection.id == collection.id:
    fallbackAuthRecord = e.auth
  setAuthContext(e, RequestContextOAuth2)
  let body = bindBody(e)
  let providerName = jstr(body, "provider")
  let code = jstr(body, "code")
  let codeVerifier = jstr(body, "codeVerifier")
  var redirectURL = jstr(body, "redirectURL")
  let redirectURLLegacy = jstr(body, "redirectUrl")
  if redirectURL.len == 0 and redirectURLLegacy.len > 0:
    redirectURL = redirectURLLegacy
  var createData: JsonNode = nil
  if body.hasKey("createData"):
    let cd = body["createData"]
    if not cd.isNil and cd.kind == JObject:
      createData = cd.copy()
    elif cd.isNil or cd.kind == JNull:
      createData = newJObject()
    else:
      raise badRequestError("An error occurred while loading the submitted data.",
                            newJObject())

  const loadMsg = "An error occurred while loading the submitted data."
  var errs = newJObject()
  if providerName.len == 0:
    addFieldErr(errs, "provider", "validation_required", "Cannot be blank.")
  elif runeLen(providerName) > 100:
    addFieldErr(errs, "provider", "validation_length_out_of_range",
      "The length must be between 0 and 100.", %*{"max": 100, "min": 0})
  else:
    let cfg = oauth2ProviderConfig(collection, providerName)
    if cfg.isNil:
      addFieldErr(errs, "provider", "validation_invalid_provider",
        "Provider with name " & providerName & " is missing or is not enabled.",
        %*{"name": providerName})
  if code.len == 0:
    addFieldErr(errs, "code", "validation_required", "Cannot be blank.")
  if errs.len > 0:
    raise badRequestError(loadMsg, errs)

  let cfg = oauth2ProviderConfig(collection, providerName)
  if cfg.isNil:
    raise internalError("Missing or invalid provider config.")
  var provider: OAuth2Provider
  try:
    provider = initProvider(cfg)
  except CatchableError as ex:
    raise internalError("Failed to init provider " & providerName)
  provider.redirectURL = redirectURL

  var token: OAuth2Token
  try:
    token = fetchOAuth2Token(provider, code,
      if provider.pkce: codeVerifier else: "")
  except ApiError:
    raise
  except CatchableError:
    raise badRequestError("Failed to fetch OAuth2 token.", newJObject())
  var user: OAuth2User
  try:
    user = fetchOAuth2User(provider, token)
  except ApiError:
    raise
  except CatchableError:
    raise badRequestError("Failed to fetch OAuth2 user.", newJObject())

  if providerName == "apple" and user.name.len == 0:
    let nameKey = "@redirect_name_" & code
    if e.app.store.hasKey(nameKey):
      let n = e.app.store[nameKey]
      if n.kind == JString:
        user.name = n.str
      e.app.store.del(nameKey)

  var authRecord: Record = nil
  let externalAuthRel = findFirstExternalAuth(e.app, collection.id,
                                              providerName, user.id)
  if not externalAuthRel.isNil:
    authRecord = findRecordById(e.app, collection.id,
                                externalAuthRel.getString("recordRef"))
    if authRecord.isNil:
      raise notFoundError()
  elif not fallbackAuthRecord.isNil:
    authRecord = fallbackAuthRecord
  elif user.email.len > 0:
    authRecord = findRecordByEmailRaw(e.app, collection, user.email)

  var evData = newJObject()
  evData["provider"] = newJString(providerName)
  evData["providerName"] = newJString(providerName)
  evData["code"] = newJString(code)
  evData["codeVerifier"] = newJString(codeVerifier)
  evData["redirectURL"] = newJString(redirectURL)
  evData["createData"] = if createData.isNil: newJObject() else: createData
  evData["oauth2User"] = userToJson(user)
  evData["isNewRecord"] = newJBool(authRecord.isNil)

  let ev = inherit(e, RecordAuthFlowRequestEvent(
    app: e.app, collection: collection, record: authRecord, data: evData))
  let providerCfg = provider
  let fetchedUser = user

  e.app.onRecordAuthWithOAuth2Request.trigger(ev, proc (ev: RecordAuthFlowRequestEvent) =
    let curUser = userFromJson(
      if not ev.data.isNil and ev.data.kind == JObject:
        ev.data.getOrDefault("oauth2User") else: nil, fetchedUser)
    try:
      oauth2Submit(ev, externalAuthRel, curUser)
    except ValidationError:
      raise
    except ApiError:
      raise
    except CatchableError:
      raise badRequestError("Failed to authenticate.", newJObject())
    var meta = userToJson(curUser)
    let isNewNode = if not ev.data.isNil and ev.data.kind == JObject:
      ev.data.getOrDefault("isNewRecord") else: nil
    let isNew = if not isNewNode.isNil and isNewNode.kind == JBool:
      isNewNode.bval
    else:
      false
    meta["isNew"] = newJBool(isNew)
    recordAuthResponse(ev, ev.record, MFAMethodOAuth2, meta)
  )

# --- redirect handlers -----------------------------------------------------

const
  OAuth2SubscriptionTopic = "@oauth2"
  OAuth2RedirectNamePrefix = "@redirect_name_"

const
  nimbaseUiDir {.strdefine.} = ""   ## deprecated alias of coronetUiDir
  coronetUiDir {.strdefine.} =
    if nimbaseUiDir.len > 0: nimbaseUiDir
    else: currentSourcePath().parentDir / ".." / "ui_dist"

proc findOAuth2IndexCss(dir: string): string {.compileTime.} =
  when defined(coronetNoUi) or defined(nimbaseNoUi):
    return ""
  else:
    if not dirExists(dir): return ""
    var matches: seq[string] = @[]
    for path in walkDirRec(dir, relative = true):
      let rel = path.replace('\\', '/')
      if rel.startsWith("assets/index") and rel.endsWith(".css") and
         '/' notin rel["assets/".len .. ^1]:
        matches.add rel
    if matches.len != 1: return ""
    return "/_/" & matches[0]

const OAuth2IndexCSS = findOAuth2IndexCss(coronetUiDir)

type
  OAuth2RedirectData = object
    state*, code*, error*, appleUser*: string

proc redirectDataToJson(d: OAuth2RedirectData): JsonNode =
  result = newJObject()
  result["state"] = newJString(d.state)
  result["code"] = newJString(d.code)
  if d.error.len > 0:
    result["error"] = newJString(d.error)

proc redirectDataFromJson(n: JsonNode): OAuth2RedirectData =
  if n.isNil or n.kind != JObject: return
  result.state = jstr(n, "state")
  result.code = jstr(n, "code")
  result.error = jstr(n, "error")
  result.appleUser = jstr(n, "user")

proc findRealtimeClient(app: App, id: string): RealtimeClient =
  if app.isNil or id.len == 0: return nil
  if app.realtimeClients.hasKey(id):
    return app.realtimeClients[id]
  for k, c in app.realtimeClients.pairs:
    if not c.isNil and c.id == id:
      return c
  nil

proc hasSubscription(client: RealtimeClient, sub: string): bool =
  not client.isNil and client.subscriptions.hasKey(sub)

proc unsubscribe(client: RealtimeClient, sub: string) =
  if client.isNil: return
  if client.subscriptions.hasKey(sub):
    client.subscriptions.del(sub)

proc clientContextGet(client: RealtimeClient, key: string): JsonNode =
  if client.isNil: return nil
  if client.context.hasKey(key): client.context[key] else: nil

proc clientContextSet(client: RealtimeClient, key: string, val: JsonNode) =
  if client.isNil: return
  client.context[key] = val

proc clientContextDel(client: RealtimeClient, key: string) =
  if client.isNil: return
  if client.context.hasKey(key): client.context.del(key)

proc oauth2SystemPage(title, bodyHtml: string): string =
  ## Mirrors PocketBase apis/internal/systemui layout.html and templates.
  result = "<!DOCTYPE html>\n<html>\n<head>\n" &
    "    <meta charset=\"utf-8\">\n" &
    "    <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n" &
    "    <title>" & htmlEscape(title) & "</title>\n\n" &
    "    \n    \n"
  if OAuth2IndexCSS.len > 0:
    result.add "    <link rel=\"stylesheet\" type=\"text/css\" href=\"" &
      OAuth2IndexCSS & "\">\n    \n"
  result.add "</head>\n<body>\n    " & bodyHtml & "\n</body>\n</html>\n"

proc oauth2FailureRedirect(e: RequestEvent) =
  let body = "\n<div class=\"wrapper p-base txt-center\">\n" &
    "    <h3>Authentication failed</h3>\n" &
    "    <main class=\"m-t-base txt-lg\">\n" &
    "        <p>You can close this window and go back to the app to try again.</p>\n" &
    "    </main>\n    <script>window.close()</script>\n</div>\n"
  e.html(400, oauth2SystemPage("Authentication failed", body))

proc oauth2SuccessRedirect(e: RequestEvent) =
  let body = "\n<div class=\"wrapper p-base txt-center\">\n" &
    "    <h3>Authentication completed</h3>\n" &
    "    <main class=\"m-t-base txt-lg\">\n" &
    "        <p>You can close this window and go back to the app.</p>\n" &
    "    </main>\n    <script>window.close()</script>\n</div>\n"
  e.html(200, oauth2SystemPage("Authentication completed", body))

proc oauth2ConfirmationRedirect(e: RequestEvent, state, key,
                                connectionIP, redirectIP: string) =
  let body = "\n<div class=\"wrapper p-base txt-center\">\n" &
    "    <h3>Confirm authentication</h3>\n\n" &
    "    <main class=\"m-t-base txt-lg\">\n" &
    "        <p>We need an extra confirmation to ensure that it was you who initiated the request.</p>\n" &
    "        <p>The client IP (<strong>" & htmlEscape(connectionIP) &
      "</strong>) that started the authentication is different from the one that was just authorized (<strong>" &
      htmlEscape(redirectIP) & "</strong>).</p>\n" &
    "        <p><strong>If you don't recognize the above IP addresses, please cancel the authentication.</strong></p>\n" &
    "    </main>\n\n" &
    "    <form action=\"" & htmlEscape(e.request.basePath) &
      "/api/oauth2-redirect/confirm\" method=\"POST\" class=\"wrapper sm m-t-base\">\n" &
    "        <input type=\"hidden\" name=\"state\" value=\"" & htmlEscape(state) & "\">\n" &
    "        <div><button type=\"submit\" name=\"key\" value=\"" & htmlEscape(key) &
      "\" class=\"btn lg block\">Confirm authentication</button></div>\n" &
    "        <br>\n" &
    "        <div><button type=\"submit\" class=\"btn lg block transparent danger\">Cancel authentication</button></div>\n" &
    "    </nav>\n</div>\n"
  e.html(200, oauth2SystemPage("Confirm authentication", body))

proc parseAndStoreAppleRedirectName(app: App, nameKey,
                                    serializedNameData: string) =
  if serializedNameData.len == 0: return
  if nameKey.len > 1000:
    raise newException(ValueError, "nameKey is too large")
  let obj = parseJson(serializedNameData)
  if obj.kind != JObject: return
  let nameNode = obj.getOrDefault("name")
  if nameNode.isNil or nameNode.kind != JObject: return
  let first = jstr(nameNode, "firstName")
  let last = jstr(nameNode, "lastName")
  var fullName = first & " " & last
  if fullName.len > 150:
    fullName = fullName[0 ..< 150]
  fullName = fullName.strip()
  if fullName.len == 0: return
  app.store[nameKey] = newJString(fullName)

proc endOAuth2RedirectClient(e: RequestEvent, client: RealtimeClient,
                             data: OAuth2RedirectData) =
  let encoded = $redirectDataToJson(data)
  discard queueRealtimeMessage(e.app, client, OAuth2SubscriptionTopic, encoded)
  unsubscribe(client, OAuth2SubscriptionTopic)
  if data.error.len > 0 or data.code.len == 0:
    oauth2FailureRedirect(e)
  else:
    oauth2SuccessRedirect(e)

proc oauth2RedirectHandler(e: RequestEvent) =
  var data = OAuth2RedirectData()
  if e.request.httpMethod.toUpperAscii == "POST":
    try:
      let body = e.body
      data.state = jstr(body, "state")
      data.code = jstr(body, "code")
      data.error = jstr(body, "error")
      data.appleUser = jstr(body, "user")
    except CatchableError:
      oauth2FailureRedirect(e)
      return
  else:
    data.state = e.queryParam("state")
    data.code = e.queryParam("code")
    data.error = e.queryParam("error")
  if data.state.len == 0:
    oauth2FailureRedirect(e)
    return
  let client = findRealtimeClient(e.app, data.state)
  if client.isNil or client.closed or not hasSubscription(client, OAuth2SubscriptionTopic):
    oauth2FailureRedirect(e)
    return
  if data.code.len > 0 and data.error.len == 0:
    if data.appleUser.len > 0:
      try:
        parseAndStoreAppleRedirectName(e.app,
          OAuth2RedirectNamePrefix & data.code, data.appleUser)
      except CatchableError as ex:
        e.app.logWarn("Failed to parse and load Apple Redirect name data",
                      %*{"error": ex.msg})
    let connNode = clientContextGet(client, RealtimeClientIPKey)
    let connectionIP = if not connNode.isNil and connNode.kind == JString:
      connNode.str else: ""
    if connectionIP.len > 0 and realIp(e) != connectionIP:
      let key = randomString(50)
      clientContextSet(client, key, redirectDataToJson(data))
      oauth2ConfirmationRedirect(e, data.state, key, connectionIP, realIp(e))
      return
  endOAuth2RedirectClient(e, client, data)

proc oauth2RedirectConfirmHandler(e: RequestEvent) =
  var state = ""
  var key = ""
  try:
    let body = e.body
    state = jstr(body, "state")
    key = jstr(body, "key")
  except CatchableError:
    oauth2FailureRedirect(e)
    return
  let client = findRealtimeClient(e.app, state)
  if client.isNil or client.closed or not hasSubscription(client, OAuth2SubscriptionTopic):
    oauth2FailureRedirect(e)
    return
  var clientData = OAuth2RedirectData()
  clientData.state = state
  if not consumeRateLimit(e.app, "@pb_oauth2_confirm_" & state, 3, 180, realIp(e)):
    clientData.error = "Too many attempts, please try again later."
    endOAuth2RedirectClient(e, client, clientData)
    return
  if key.len == 0:
    clientData.error = "Cancelled authentication."
  else:
    let stored = clientContextGet(client, key)
    if not stored.isNil:
      clientData = redirectDataFromJson(stored)
      clientData.state = state
    else:
      clientData.error = "Missing or invalid OAuth2 client data."
  endOAuth2RedirectClient(e, client, clientData)

# ---------------------------------------------------------------------------
# Route registration

proc bindRecordAuthApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the record auth + OAuth2 routes on the `/api` group.
  registerAuthSystemHooks(app)

  discard api.get("/oauth2-redirect", oauth2RedirectHandler).bindMw(
    skipSuccessActivityLogMw())
  discard api.post("/oauth2-redirect", oauth2RedirectHandler).bindMw(
    skipSuccessActivityLogMw())
  api.post("/oauth2-redirect/confirm", oauth2RedirectConfirmHandler)

  let sub = api.group("/collections/{collection}")

  discard sub.get("/auth-methods", recordAuthMethods).bindMw(
    collectionRateLimitMw(@["listAuthMethods"],
      "/collections/{collection}/auth-methods"))

  discard sub.post("/auth-refresh", recordAuthRefresh).bindMw(
    collectionRateLimitMw(@["authRefresh"],
      "/collections/{collection}/auth-refresh")).bindMw(
    requireSameCollectionContextAuthMw())

  discard sub.post("/auth-with-password", recordAuthWithPassword).bindMw(
    collectionRateLimitMw(@["authWithPassword", "auth"],
      "/collections/{collection}/auth-with-password"))

  discard sub.post("/auth-with-oauth2", recordAuthWithOAuth2).bindMw(
    collectionRateLimitMw(@["authWithOAuth2", "auth"],
      "/collections/{collection}/auth-with-oauth2"))

  discard sub.post("/request-otp", recordRequestOTP).bindMw(
    collectionRateLimitMw(@["requestOTP"],
      "/collections/{collection}/request-otp"))

  discard sub.post("/auth-with-otp", recordAuthWithOTP).bindMw(
    collectionRateLimitMw(@["authWithOTP", "auth"],
      "/collections/{collection}/auth-with-otp"))

  discard sub.post("/request-password-reset", recordRequestPasswordReset).bindMw(
    collectionRateLimitMw(@["requestPasswordReset"],
      "/collections/{collection}/request-password-reset"))

  discard sub.post("/confirm-password-reset", recordConfirmPasswordReset).bindMw(
    collectionRateLimitMw(@["confirmPasswordReset"],
      "/collections/{collection}/confirm-password-reset"))

  discard sub.post("/request-verification", recordRequestVerification).bindMw(
    collectionRateLimitMw(@["requestVerification"],
      "/collections/{collection}/request-verification"))

  discard sub.post("/confirm-verification", recordConfirmVerification).bindMw(
    collectionRateLimitMw(@["confirmVerification"],
      "/collections/{collection}/confirm-verification"))

  discard sub.post("/request-email-change", recordRequestEmailChange).bindMw(
    collectionRateLimitMw(@["requestEmailChange"],
      "/collections/{collection}/request-email-change")).bindMw(
    requireSameCollectionContextAuthMw())

  discard sub.post("/confirm-email-change", recordConfirmEmailChange).bindMw(
    collectionRateLimitMw(@["confirmEmailChange"],
      "/collections/{collection}/confirm-email-change"))

  discard sub.post("/impersonate/{id}", recordAuthImpersonate).bindMw(
    requireSuperuserAuthMw())

proc bindRecordsAuthApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Backwards-compatible alias (matches the module name).
  bindRecordAuthApi(app, api)
