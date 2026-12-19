# Quickstart

Source: `src/coronet/cli.nim`, `src/coronet/apis/base.nim`, `src/coronet/apis/records_auth.nim`, `src/coronet/apis/records_crud.nim`, `src/coronet/apis/collections.nim`, `src/coronet/apis/health.nim`, `src/coronet/apis/admin_ui.nim`

This page takes a fresh checkout to a running Coronet server with a superuser, a collection,
records, and API calls from `curl` and the official `pocketbase` JavaScript SDK.

## 1. Build and start

```sh
nimble install -d
nimble release
```

Then create a superuser and start the server:

```sh
./coronet superuser upsert admin@example.com 'a-strong-password'
./coronet serve
```

`superuser upsert` bootstraps the data directory if needed and saves the superuser. The default
data directory is `data/` and the default listen address is `127.0.0.1:8090`. `serve` prints:

```
Coronet server started at http://127.0.0.1:8090
├─ REST API:  http://127.0.0.1:8090/api/
└─ Dashboard: http://127.0.0.1:8090/_/
```

The superuser password must satisfy the `_superusers` collection's password validation (minimum 8
characters; the installer UI recommends at least 10). Use a different data directory or port with
`./coronet serve --dir=/path/to/data --http=127.0.0.1:8090`; remember that flag values are attached
with `=` or `:` (see [Command line](cli.md)).

### First-run installer instead of the CLI

If there is no real superuser yet, `serve` also prints an installer URL:

```
(!) Launch the URL below in the browser to create your first superuser account:
http://127.0.0.1:8090/_/#/pbinstall/<token>
```

Opening it shows the dashboard's setup page, which creates the first superuser (it can also upload
and restore a backup). The URL contains a short-lived auth token for a temporary
`__pbinstaller@example.com` superuser and expires after 30 minutes. Once a real superuser is created,
the temporary record is deleted. This flow requires an embedded admin UI; see
[Configuration and the data directory](configuration.md#installer-url-flow) for details.

## 2. Check the API

```sh
curl http://127.0.0.1:8090/api/health
```

```json
{"message":"API is healthy.","code":200,"data":{}}
```

The dashboard is at `http://127.0.0.1:8090/_/` and all REST routes are under `/api/` (overview in
[HTTP API overview](../api/overview.md)).

## 3. REST flow with curl

Authenticate as the superuser (`jq` is used below to extract the token):

```sh
TOKEN=$(curl -s -X POST \
  -H 'Content-Type: application/json' \
  -d '{"identity":"admin@example.com","password":"a-strong-password"}' \
  http://127.0.0.1:8090/api/collections/_superusers/auth-with-password \
  | jq -r .token)
```

Create a `posts` collection. An empty string rule (`""`) allows public access; `null` (the default
when omitted) locks the operation to superusers. The `created`/`updated` autodate fields are declared
explicitly here so sorting by `-created` works:

```sh
curl -s -X POST \
  -H "Authorization: $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{
    "name": "posts",
    "type": "base",
    "fields": [
      {"name": "title", "type": "text", "required": true},
      {"name": "published", "type": "bool"},
      {"name": "created", "type": "autodate", "onCreate": true, "onUpdate": false},
      {"name": "updated", "type": "autodate", "onCreate": true, "onUpdate": true}
    ],
    "listRule": "",
    "viewRule": ""
  }' \
  http://127.0.0.1:8090/api/collections
```

Create a record (the superuser token bypasses the locked `createRule`):

```sh
curl -s -X POST \
  -H "Authorization: $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"title":"Hello","published":true}' \
  http://127.0.0.1:8090/api/collections/posts/records
```

List and filter records publicly:

```sh
curl -s --get \
  --data-urlencode 'filter=published = true' \
  --data-urlencode 'sort=-created' \
  http://127.0.0.1:8090/api/collections/posts/records
```

The response is the paginated shape:

```json
{
  "items": [
    {
      "collectionId": "pbc_1125843985",
      "collectionName": "posts",
      "id": "o577hbbiuxg777y",
      "title": "Hello",
      "published": true,
      "created": "2026-12-18 18:06:05.306Z",
      "updated": "2026-12-18 18:06:05.306Z"
    }
  ],
  "page": 1,
  "perPage": 30,
  "totalItems": 1,
  "totalPages": 1
}
```

See [Filter syntax](../concepts/filter-syntax.md), [Records](../api/records.md) and
[API rules](../concepts/api-rules.md) for parameters, pagination and rule semantics.

## 4. JavaScript SDK

With `pocketbase` installed in your project (`npm install pocketbase`), the same collection works
with the official SDK (use an ES module file or `"type": "module"`):

```js
import PocketBase from 'pocketbase'

const pb = new PocketBase('http://127.0.0.1:8090')

await pb.collection('_superusers').authWithPassword('admin@example.com', 'a-strong-password')

const created = await pb.collection('posts').create({ title: 'From SDK', published: true })
const posts = await pb.collection('posts').getList(1, 20, { filter: 'published = true' })
console.log(created.id, posts.totalItems)
```

Real-time subscriptions use `pb.collection('posts').subscribe('*', (e) => ...)`; see
[Realtime](../api/realtime.md).

## 5. Using it as a Nim library

The same binary is a Nim library. A complete minimal program:

```nim
import coronet

let app = newApp(AppConfig(dataDir: "data"))
app.runCli()
```

This behaves like `src/coronet_main.nim`. You can add custom routes, hooks or cron jobs before
`app.runCli()`, or start the server directly with `app.serve(defaultServeConfig())`; see
[Embedding Coronet](../library/embedding.md). The repository also contains a larger example with a
typed-collection DSL declaration in `examples/custom/main.nim`.

## Next steps

- [Command line](cli.md): every command and flag.
- [Configuration and the data directory](configuration.md): `data.db`, `auxiliary.db`, storage,
  backups, encryption and the installer flow.
- [Collections](../concepts/collections.md), [Fields](../concepts/fields.md),
  [Records](../concepts/records.md) and [Authentication](../concepts/authentication.md).
- [Admin dashboard](../admin-ui/overview.md).

## See also

- [Installation and building](installation.md)
- [Command line](cli.md)
- [Configuration and the data directory](configuration.md)
- [Deployment](deployment.md)
- [HTTP API overview](../api/overview.md)
- [Collections](../concepts/collections.md)
- [Records](../concepts/records.md)
- [Embedding Coronet](../library/embedding.md)
