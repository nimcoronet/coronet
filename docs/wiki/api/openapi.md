# OpenAPI document

Source: `src/coronet/apis/openapi.nim`, `src/coronet/core/fields.nim`, `src/coronet/core/collections_db.nim`

Coronet can describe the API of the running app as an OpenAPI 3.1 document at
`GET /api/openapi.json`. This is a Coronet-only, additive feature (PocketBase has
no built-in OpenAPI endpoint): it does not change any existing endpoint or
response shape. The document is generated from the app's actual collections,
fields and auth options when requested, so it always matches the current data
model.

The generator lives in `coronet/apis/openapi.nim`. `bindOpenApi(app, api)`
registers the route on the `/api` group; the standard route registration binds
it there, so `coronet serve` exposes the endpoint automatically. Library users
with a custom router can bind it themselves:

```nim
import coronet
import coronet/apis/openapi

app.onServe.bindFn(proc (e: ServeEvent) =
  let api = e.router.group("/api")
  bindOpenApi(e.app, api)
  e.next())
```

## Access control

By default the endpoint is **superuser only**, matching the other superuser
routes:

| Request | Status | Body |
|---|---|---|
| No authentication | `401` | `{"status":401,"message":"The request requires valid record authorization token.","data":{}}` |
| Regular auth record token | `403` | `{"status":403,"message":"The authorized record is not allowed to perform this action.","data":{}}` |
| Superuser token | `200` | `Content-Type: application/json`, the OpenAPI document |

`Authorization` accepts the superuser token with or without the `Bearer `
prefix, like every other endpoint.

### Making the document public

For CI docs generation, public API portals or local development, library users
can serve the document without authentication. Set the app-level store flag:

```nim
import coronet/apis/openapi

setOpenApiPublic(app, true)       # shorthand for:
# app.store["coronet.openapi.public"] = %true

# Switch it back to superuser-only access at runtime:
setOpenApiPublic(app, false)
```

The toggle is an in-memory `App.store` flag (key `"coronet.openapi.public"`,
value `true`/`false`, a `JsonNode` boolean); it is evaluated on every request, so
it can be changed on the fly. Set it from an `onServe` or `onBootstrap` hook, or
from your embedding code after `newApp`. The helper is exported from
`coronet/apis/openapi`; `openApiPublic(app)` reads the current state. With the
flag enabled, guests receive `200` with the same JSON document; `/api/openapi.json`
itself is still listed in the document's `paths`.

## What the document describes

The document has `openapi: "3.1.0"`, an `info` block (`title` from
`settings.meta.appName` + `" API"`, version `1.0.0`), a `servers` entry (the
request host/scheme when fetched over HTTP, or `baseUrl` when calling
`buildOpenApi(app, baseUrl)` directly), and `components`.

### Per-collection record endpoints

For every non-system collection the document describes the records API at
concrete paths `/api/collections/<collection>/records`:

| Operation | Path | Notes |
|---|---|---|
| list | `GET /api/collections/<collection>/records` | query params `page`, `perPage`, `sort`, `filter`, `expand`, `fields`, `skipTotal`; `200` paginated envelope `{page, perPage, totalItems, totalPages, items}` |
| view | `GET /api/collections/<collection>/records/{id}` | `{id}` path parameter, optional `expand`/`fields`, `200` record |
| create | `POST /api/collections/<collection>/records` | JSON body and, when the collection has file fields, `multipart/form-data` |
| update | `PATCH /api/collections/<collection>/records/{id}` | same body content types as create |
| delete | `DELETE /api/collections/<collection>/records/{id}` | `204` |

View collections (`type: "view"`) only get **list** and **view**. System
collections are not described as record endpoints; system auth collections
such as `_superusers` only contribute their auth endpoints.

### Component schemas derived from fields

Each collection gets component schemas under `components.schemas`:

- `<collection>Record` — the response object: `id`, `collectionId`,
  `collectionName`, an optional `expand`, and the collection's readable fields.
- `<collection>CreateRequest` and `<collection>UpdateRequest` — request bodies
  (the update schema has no required fields). `id` is optional, and system
  `tokenKey`/autodate fields are omitted.
- `<collection>AuthResponse` — for auth collections, `{token, record}`.

The field type mapping uses the field definitions in
`src/coronet/core/fields.nim` (`typeName`, `isMultiple`, field classes):

| Field type | OpenAPI schema |
|---|---|
| `text`, `editor`, `email`, `url` | `string` (`email` adds `format: email`, `url` adds `format: uri`) |
| `number` | `number` (numeric min/max when configured, `x-pocketbase-onlyInt` for integer-only fields) |
| `bool` | `boolean` |
| `date`, `autodate` | `string`, `format: date-time`, `x-pocketbase-format: "2006-01-02 15:04:05.000Z"` |
| `select` (single) | `string` with `enum` of the allowed values |
| `select` (multi) | `array` of `string` with `enum` items |
| `json` | any JSON value (schema with a description and no `type`) |
| `file` (single) | `string` in JSON; `string`/`binary` in `multipart/form-data` |
| `file` (multi) | `array` of `string`; array of `string`/`binary` in multipart |
| `relation` (single/multi) | `string` / `array` of `string` (plus `x-relation-collection-id`) |
| `geoPoint` | `object` with required numeric `lon` and `lat` |
| `password` | `string` with `format: password` and `writeOnly: true` in requests |

Read responses **exclude hidden fields and password fields**; request schemas
include writable hidden fields and the write-only password field. Every field
property also carries `x-field-type` and, when configured, `x-pocketbase-required`.
The `Error` schema is `{status: integer, message: string, data: object}`; every
error response references it (`#/components/schemas/Error`).

### API rules

Every record operation carries the relevant rule in an `x-coronet-rules`
extension (for example `{"listRule": "published = true"}` on list, or
`{"deleteRule": null}` on delete). The same rule is written in plain text in the
operation description:

- `null` → `null = superuser only.`
- `""` → `"" = public.`
- a filter expression → the expression in backticks.

Auth response operations carry the collection's `authRule` in `x-coronet-rules`
and the description too.

### Auth endpoints

For each auth collection (including `_superusers`) the document adds the
endpoints enabled by its `authOptions`:

- `GET .../auth-methods` (always);
- `POST .../auth-with-password` when `passwordAuth.enabled` (the request schema
  lists the configured `identityFields` in the description and in
  `x-identity-fields`; `identityField` has an enum of those fields);
- `POST .../auth-refresh`;
- `POST .../request-otp` and `POST .../auth-with-otp` when `otp.enabled`;
- `POST .../auth-with-oauth2` when `oauth2.enabled`;
- `POST .../request-password-reset` and `.../confirm-password-reset` when
  `passwordAuth.enabled`;
- `.../request-verification`, `.../confirm-verification`,
  `.../request-email-change`, `.../confirm-email-change` for non-superuser auth
  collections;
- `POST .../impersonate/{id}` (superuser only).

When anonymous auth is enabled for a collection (`app.anonymousAuth`, see
[Anonymous auth](../concepts/anonymous-auth.md)), the Coronet-only
`POST .../auth-anonymous` and `POST .../upgrade-anonymous` endpoints are added
as well. `AuthMethods` is a shared response schema for `auth-methods`.

### Shared endpoints

The document also covers the shared API:

- `GET`/`HEAD /api/health` with the health response shape;
- Files: `POST /api/files/token` (auth required) and
  `GET /api/files/{collection}/{recordId}/{filename}` with `token`, `thumb` and
  `download` query parameters (`200`/`206` binary response);
- Realtime: `GET /api/realtime` described as a `text/event-stream` SSE stream
  and `POST /api/realtime` with `clientId`/`subscriptions`;
- `POST /api/batch`;
- `GET /api/openapi.json` itself;
- Superuser-only administration APIs, described compactly with the `apiKey`
  security requirement: collections (CRUD, import, truncate, scaffolds, OAuth2
  providers, dry-run view), settings (get/patch, test S3/email, Apple client
  secret), logs, backups, crons and the SQL console.

### Security scheme

`components.securitySchemes.apiKey` is an `apiKey` scheme in the `Authorization`
header (`name: "Authorization"`, `in: "header"`). Operations that need
authentication carry `security: [{"apiKey": []}]`. Public record/auth operations
omit the security requirement.

## Using the document

The generator function is also available for library code:

```nim
import coronet
import coronet/apis/openapi

let app = newApp(AppConfig(dataDir: "data"))
app.bootstrap()
let doc = buildOpenApi(app, "https://api.example.com")
writeFile("openapi.json", $doc)
```

### With Swagger UI

Save the document and point Swagger UI at it:

```bash
# superuser token (raw token works in the Authorization header)
curl -s http://127.0.0.1:8090/api/openapi.json \
  -H "Authorization: Bearer $SUPERUSER_TOKEN" -o openapi.json

# or enable public access first, then no header is needed:
#   setOpenApiPublic(app, true)
#   curl -s http://127.0.0.1:8090/api/openapi.json -o openapi.json

docker run --rm -p 8081:8080 \
  -e SWAGGER_JSON=/spec/openapi.json \
  -v "$PWD/openapi.json:/spec/openapi.json:ro" \
  swaggerapi/swagger-ui
```

Open `http://127.0.0.1:8081`, use **Authorize** to paste a token into the
`Authorization` header (the scheme accepts the raw token or `Bearer <token>`),
and try record/auth operations against the server (use the `servers` URL to
point Swagger UI at the running instance). Swagger Editor or Postman can import
the same JSON file.

### With code generators

The JSON is standard OpenAPI 3.1, so any OpenAPI generator works once you have
saved it:

```bash
curl -s http://127.0.0.1:8090/api/openapi.json -o openapi.json
openapi-generator-cli generate -i openapi.json -g typescript-fetch -o client/
# or: npx @openapitools/openapi-generator-cli generate ...
# or: npx openapi-typescript openapi.json -o client.d.ts
```

Because component keys are named after the collections (`<collection>Record`,
`<collection>CreateRequest`), generated clients have predictable model names.
For app models with a closer PocketBase JS SDK fit (including
`TypedPocketBase`), see [Client type generation](../library/typegen.md).

## API

```nim
const OpenApiVersion* = "3.1.0"
const OpenApiPublicStoreKey* = "coronet.openapi.public"

proc buildOpenApi*(app: App, baseUrl = ""): JsonNode
proc bindOpenApi*(app: App, api: RouterGroup[RequestEvent])
proc setOpenApiPublic*(app: App, value: bool)
proc openApiPublic*(app: App): bool
```

- `buildOpenApi` builds the document for the app's current collections and
  settings; pass `baseUrl` to set `servers[0].url` (when empty it is `"/"`).
- `bindOpenApi` registers `GET /api/openapi.json` on the supplied group and
  applies the access middleware (`401` guest, `403` non-superuser, or public
  when enabled).
- `setOpenApiPublic` / `openApiPublic` set and read the
  `app.store["coronet.openapi.public"]` flag.

## See also

- [HTTP API overview](overview.md)
- [Records](records.md)
- [Record auth](auth.md)
- [API rules](../concepts/api-rules.md)
- [Anonymous auth](../concepts/anonymous-auth.md)
- [Client type generation](../library/typegen.md)
- [Embedding Coronet](../library/embedding.md)
