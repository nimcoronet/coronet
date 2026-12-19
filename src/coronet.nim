## Coronet — a PocketBase compatible backend usable as a Nim library.
##
## .. code-block:: nim
##   import coronet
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

import coronet/core/[types, app, fields, collections, collections_db, records, resolver,
                     tokens, settings, logs, migrations, request, mails, filesystem]
import coronet/apis/[base, server, middlewares, helpers, records_anonymous]
import coronet/tenants
import coronet/tenants_control
import coronet/cli
import coronet/tools/[security, datetime, cron, hook, router, mailer]

export types, app, fields, collections, collections_db, records, resolver, tokens,
       settings, logs, migrations, request, mails, filesystem
export base, server, middlewares, helpers, records_anonymous, tenants,
       tenants_control, cli, security, datetime, cron, hook, router, mailer
