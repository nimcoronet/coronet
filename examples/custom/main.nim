## Example: Coronet used as a library, with a typed-collections DSL
## declaration, a custom route, a record hook, a cron job and a migration.
## Build:  nim c -r examples/custom/main.nim serve
import std/[json, strutils]
import coronet, coronet/dsl

# Declared once in Nim: creates/migrates the collection and generates the
# typed Post record plus find/save/delete helpers.
collection posts, base:
  title:     text(required = true, max = 200)
  slug:      text
  published: bool
  listRule = ""
  viewRule = ""

let app = newApp(AppConfig(dataDir: "tmp/example_data"))

# A custom route, registered once the routes are being set up.
app.onServe.bindFn(proc (e: ServeEvent) =
  e.router.get("/api/hello/{name}", proc (r: RequestEvent) =
    r.json(200, %*{"message": "Hello " & r.pathParam("name")}))
  e.next())

# Untyped record hook: fill a "slug" field from "title" before any "posts"
# record is created.
app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
  if e.record.getString("slug").len == 0:
    e.record.set("slug", %e.record.getString("title").toLowerAscii.replace(" ", "-"))
  e.next())

# A cron job (standard 5-field expression).
app.cron.add("hello", "*/5 * * * *", proc () =
  echo "five minutes passed")

app.runCli()
