## Health API (port of PocketBase `apis/health.go`).

import std/json
import ../core/[types, request]
import ./helpers

proc healthCheck(e: RequestEvent) =
  var data = newJObject()

  if e.isSuperuserAuth():
    data["canBackup"] = %(not e.app.store.hasKey("@activeBackup"))
    data["realIP"] = %realIp(e)

    var headersToCheck: seq[string] = @[]
    if not e.app.settings.isNil and e.app.settings.kind == JObject:
      let tp = e.app.settings.getOrDefault("trustedProxy")
      if not tp.isNil and tp.kind == JObject:
        let hs = tp.getOrDefault("headers")
        if not hs.isNil and hs.kind == JArray:
          for item in hs:
            if not item.isNil and item.kind == JString:
              headersToCheck.add item.str
    headersToCheck.add "CF-Connecting-IP"
    headersToCheck.add "Fly-Client-IP"
    headersToCheck.add "X-Forwarded-For"

    var possibleProxyHeader = ""
    for h in headersToCheck:
      if e.header(h).len > 0:
        possibleProxyHeader = h
        break
    data["possibleProxyHeader"] = %possibleProxyHeader

  var resp = newJObject()
  resp["message"] = %"API is healthy."
  resp["code"] = %200
  resp["data"] = data
  e.json(200, resp)

proc bindHealthApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers GET and HEAD `/api/health` on the `/api` route group.
  discard app
  api.get("/health", healthCheck)
  api.head("/health", healthCheck)
