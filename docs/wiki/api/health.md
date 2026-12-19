# Health

Source: `src/coronet/apis/health.nim`, `src/coronet/apis/helpers.nim`, `src/coronet/apis/middlewares.nim`

`GET /api/health` and `HEAD /api/health` report API liveness. The endpoint
requires no authentication; authenticated superusers receive additional
diagnostic fields.

## GET /api/health

### Authentication

None required. A valid superuser `Authorization` header adds diagnostic fields
to `data`; a regular auth record receives the same response as a guest.

### Request parameters

None. Request bodies are ignored. `?fields=` (global 2xx JSON picker) is
applied to the response.

### Response

Always `200 OK`, `Content-Type: application/json`, with keys `message`,
`code`, `data`:

Guest or non-superuser authenticated record (`data` is always an object,
`{}`):

```json
{"message":"API is healthy.","code":200,"data":{}}
```

Captured superuser response (valid `_superusers` token, no trusted proxy
headers):

```json
{"message":"API is healthy.","code":200,"data":{"canBackup":true,"realIP":"127.0.0.1","possibleProxyHeader":""}}
```

Superuser `data` fields:

| Field | Type | Meaning |
|---|---|---|
| `canBackup` | bool | `true` when app store does **not** contain `"@activeBackup"` (inverse of the active backup/restore marker). |
| `realIP` | string | `realIp(e)`: resolves the client IP using `settings.trustedProxy.headers` in order (each header's last value, comma-split; leftmost valid IP if `useLeftmostIP` is true, otherwise rightmost valid IP; IPv6 expanded), falling back to the direct socket peer IP. |
| `possibleProxyHeader` | string | First header with a non-empty value among `settings.trustedProxy.headers` in configured order, then `CF-Connecting-IP`, `Fly-Client-IP`, `X-Forwarded-For`; `""` if none. The configured/listed header name is returned as checked. |

The handler computes `data` only when `e.isSuperuserAuth()` is true (the auth
record's collection is `_superusers`). Successful health requests are logged
by the activity logger.

### Errors

| Status | Message | When |
|---|---|---|
| 401 | `Missing or invalid authentication.` | An `Authorization` header is present but invalid/expired/wrong-type (global `rejectUnknownToken` runs before the handler). |
| 403 | `You are not allowed to perform this request.` | Valid superuser auth from an IP outside `settings.superuserIPs` (global `superuserIPsWhitelist`). |
| 429 | `Too Many Requests.` | Global rate limit matched. |

The handler itself does not fail; a guest with no Authorization header gets
`200` (unless rejected by the global rate limiter when enabled). Captured
invalid-token response:

```json
{"data":{},"message":"Missing or invalid authentication.","status":401}
```

### Hooks

None. No request or app hooks are triggered.

## HEAD /api/health

Registered explicitly with the same handler. Returns the same status (`200`)
and headers as GET, including `Content-Type: application/json` and
`Content-Length: 50` (length of the guest JSON body), with no body. Captured:

```http
HTTP/1.1 200 OK
x-frame-options: SAMEORIGIN
vary: Origin
content-length: 50
cross-origin-opener-policy: same-origin
x-content-type-options: nosniff
content-type: application/json
x-xss-protection: 1; mode=block
```

For a superuser HEAD request the handler computes the same superuser JSON so
`Content-Length` reflects that body length, while the server omits the body.
HEAD errors follow the GET error table.

## Examples

```bash
# guest
curl -s http://127.0.0.1:8441/api/health

# superuser
curl -s http://127.0.0.1:8441/api/health \
  -H "Authorization: Bearer $SUPERUSER_TOKEN"

# HEAD
curl -sI http://127.0.0.1:8441/api/health
```

```js
import PocketBase from 'pocketbase';
const pb = new PocketBase('http://127.0.0.1:8441');
const health = await pb.health.check();
// { message: 'API is healthy.', code: 200, data: { ... } }
```

## See also

- [API overview](overview.md)
- [Configuration and the data directory](../getting-started/configuration.md)
- [Backups](backups.md)
- [Deployment](../getting-started/deployment.md)
- [Coronet wiki](../Home.md)
