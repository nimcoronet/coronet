## NimBase — a PocketBase compatible backend usable as a Nim library.
##
## .. code-block:: nim
##   import nimbase
##
##   let app = newApp(AppConfig(dataDir: "data"))
##
##   # custom route
##   discard app.router.get("/hello/{name}", proc (e: RequestEvent) =
##     e.json(200, %*{"message": "Hello " & e.pathParam("name")}))
##
##   # hook into record creation of the "posts" collection
##   discard app.onRecordCreate.tagged("posts").bindFn(proc (e: RecordEvent) =
##     e.record.set("slug", %e.record.getString("title").toLowerAscii)
##     e.next())
##
##   app.runCli()   # or: app.serve(defaultServeConfig())

import nimbase/core/[types, app, fields, collections, collections_db, records, resolver,
                     tokens, settings, logs, migrations, request, mails, filesystem]
import nimbase/apis/[base, server, middlewares, helpers]
import nimbase/cli
import nimbase/tools/[security, datetime, cron, hook, router, mailer]

export types, app, fields, collections, collections_db, records, resolver, tokens,
       settings, logs, migrations, request, mails, filesystem
export base, server, middlewares, helpers, cli, security, datetime, cron, hook, router, mailer
