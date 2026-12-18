## Realtime SSE API (port of PocketBase `apis/realtime.go` and
## `tools/subscriptions/*`).
##
## GET  /api/realtime          - opens an SSE stream and registers a client.
## POST /api/realtime          - replaces a client's subscriptions/auth state.
## Record create/update/delete - broadcast to matching subscriptions.
##
## The broker keeps clients in `app.realtimeClients`. Each client has a
## pending frame queue (`client.pending`) that is flushed by its SSE stream
## loop. This keeps the broker fully testable without sockets.

import std/[json, tables, strutils, uri, times, asyncdispatch, asyncnet,
            options, algorithm, math]
import ../core/[types, request, collections_db, collections, records, fields,
                resolver]
import ../tools/[security, inflector, picker]
import ./helpers

export types

const
  RealtimeClientAuthKey* = "auth"
  RealtimeClientIPKey* = "pbRealtimeClientIP"
  DefaultIdleTimeoutMs* = 5 * 60 * 1000
  DefaultMaxTimeoutMs* = 30 * 60 * 1000
  StreamPollMs = 20
  StreamChunkSize = 64 * 1024

# ---------------------------------------------------------------------------
# Client helpers

proc newRealtimeClient*(): RealtimeClient =
  result = RealtimeClient(
    id: randomString(40),
    auth: nil,
    sock: nil,
    closed: false,
    lastActive: epochTime(),
    pending: @[],
    context: initTable[string, JsonNode](),
  )
  result.subscriptions = initTable[string, JsonNode]()

proc sameAuth*(a, b: Record): bool =
  if a.isNil:
    return b.isNil
  if b.isNil:
    return false
  if a.collection.isNil or b.collection.isNil:
    return false
  a.id == b.id and a.collection.id == b.collection.id

proc isSuperuserAuth*(r: Record): bool =
  not r.isNil and r.isSuperuser()

# ---------------------------------------------------------------------------
# Subscription strings / options

proc jsonValueToString(n: JsonNode): string =
  if n.isNil:
    return ""
  case n.kind
  of JString: n.str
  of JInt: $n.getBiggestInt()
  of JFloat:
    if n.fnum == trunc(n.fnum) and abs(n.fnum) < 1.0e15:
      $int64(n.fnum)
    else:
      $n.fnum
  of JBool: (if n.bval: "true" else: "false")
  of JNull: ""
  else: ""

proc emptySubscriptionOptions(): JsonNode =
  result = newJObject()
  result["query"] = newJObject()
  result["headers"] = newJObject()

proc parseRealtimeSubscriptionOptions*(sub: string): JsonNode =
  ## Parses the `?options=<json>` query parameter of a subscription topic.
  ## Result is always `{"query": {...}, "headers": {...}}` with string values
  ## and snake_cased header keys.
  result = emptySubscriptionOptions()
  let qIdx = sub.find('?')
  if qIdx < 0:
    return
  let rawQuery = sub[qIdx + 1 .. ^1]
  if rawQuery.len == 0:
    return

  var rawOptions = ""
  for (k, v) in decodeQuery(rawQuery):
    if k == "options":
      rawOptions = v
      break
  if rawOptions.len == 0:
    return

  var parsed: JsonNode
  try:
    parsed = parseJson(rawOptions)
  except CatchableError:
    return
  if parsed.isNil or parsed.kind != JObject:
    return

  let queryNode = parsed.getOrDefault("query")
  if not queryNode.isNil and queryNode.kind == JObject:
    for k, v in queryNode.pairs:
      result["query"][k] = newJString(jsonValueToString(v))

  let headersNode = parsed.getOrDefault("headers")
  if not headersNode.isNil and headersNode.kind == JObject:
    for k, v in headersNode.pairs:
      result["headers"][snakecase(k)] = newJString(jsonValueToString(v))

proc subscribeRealtimeClient*(client: RealtimeClient, subscriptions: seq[string]) =
  ## Adds subscriptions to a client (empty strings ignored).
  if client.isNil:
    return
  for sub in subscriptions:
    if sub.len == 0:
      continue
    client.subscriptions[sub] = parseRealtimeSubscriptionOptions(sub)

proc replaceRealtimeSubscriptions*(client: RealtimeClient,
                                   subscriptions: seq[string]) =
  if client.isNil:
    return
  client.subscriptions.clear()
  subscribeRealtimeClient(client, subscriptions)

proc subscriptionOptionsQuery(options: JsonNode): JsonNode =
  if options != nil and options.kind == JObject:
    let q = options.getOrDefault("query")
    if not q.isNil and q.kind == JObject:
      return q
  newJObject()

proc subscriptionOptionsHeaders(options: JsonNode): JsonNode =
  if options != nil and options.kind == JObject:
    let h = options.getOrDefault("headers")
    if not h.isNil and h.kind == JObject:
      return h
  newJObject()

proc queryStringValue(query: JsonNode, key: string): string =
  if query.isNil or query.kind != JObject:
    return ""
  let v = query.getOrDefault(key)
  if not v.isNil and v.kind == JString:
    v.str
  elif v.isNil:
    ""
  else:
    jsonValueToString(v)

# ---------------------------------------------------------------------------
# Broker registration

proc registerRealtimeClient*(app: App, client: RealtimeClient) =
  if app.isNil or client.isNil:
    return
  client.closed = false
  app.realtimeClients[client.id] = client

proc unregisterRealtimeClient*(app: App, client: RealtimeClient) =
  if client.isNil:
    return
  client.closed = true
  if app.isNil:
    return
  if app.realtimeClients.hasKey(client.id):
    let cur = app.realtimeClients[client.id]
    if cur == client:
      app.realtimeClients.del(client.id)

# ---------------------------------------------------------------------------
# Message delivery

proc formatSseFrame(clientId, eventName, data: string): string =
  result = "id:" & clientId & "\n" &
           "event:" & eventName & "\n" &
           "data:" & data & "\n\n"

proc queueRealtimeMessage*(app: App, client: RealtimeClient,
                           name, data: string): bool =
  ## Fires `onRealtimeMessageSend` and queues the resulting SSE frame in
  ## `client.pending`. Returns false when a hook raised an error.
  if client.isNil or client.closed:
    return false
  let ev = RealtimeMessageEvent(app: app, client: client, name: name, data: data)
  try:
    if app.onRealtimeMessageSend.isNil:
      client.pending.add(formatSseFrame(client.id, ev.name, ev.data))
      client.lastActive = epochTime()
    else:
      app.onRealtimeMessageSend.trigger(ev, proc (me: RealtimeMessageEvent) =
        client.pending.add(formatSseFrame(client.id, me.name, me.data))
        client.lastActive = epochTime())
    result = true
  except CatchableError:
    result = false

# ---------------------------------------------------------------------------
# Record expansion (minimal local implementation while core/expand is absent)

proc isSuperuserInfo(info: RequestInfo): bool =
  info != nil and isSuperuserAuth(info.auth)

proc canAccessWithInfo(app: App, rec: Record, info: RequestInfo,
                       rule: Option[string]): bool =
  if isSuperuserInfo(info):
    return true
  if rule.isNone:
    return false
  if rule.get.len == 0:
    return true
  if rec.isNil or rec.collection.isNil:
    return false
  try:
    recordMatchesRule(app, rec.collection, rec.id, rule.get, info)
  except CatchableError:
    false

proc expandRealtimeRecord(app: App, rec: Record, info: RequestInfo,
                          paths: seq[string], depth: int): JsonNode =
  result = newJObject()
  if depth >= 6 or rec.isNil or rec.collection.isNil or paths.len == 0:
    return

  var orderedTops: seq[string] = @[]
  var grouped = initTable[string, seq[string]]()
  for rawPath in paths:
    let path = rawPath.strip
    if path.len == 0:
      continue
    let dot = path.find('.')
    let top = if dot >= 0: path[0 ..< dot] else: path
    let rest = if dot >= 0: path[dot + 1 .. ^1] else: ""
    if top.len == 0:
      continue
    if not grouped.hasKey(top):
      grouped[top] = @[]
      orderedTops.add top
    if rest.len > 0:
      grouped[top].add rest

  let infoCopy = RequestInfo(
    httpMethod: if info != nil: info.httpMethod else: "GET",
    context: "expand",
    query: if info != nil: info.query else: newJObject(),
    headers: if info != nil: info.headers else: newJObject(),
    body: if info != nil: info.body else: newJObject(),
    auth: if info != nil: info.auth else: nil,
  )

  for top in orderedTops:
    let field = rec.collection.getField(top)
    if field.isNil or not (field of RelationField):
      continue
    let rel = RelationField(field)
    let targetColl = findCollection(app, rel.collectionId)
    if targetColl.isNil:
      continue
    if not isSuperuserInfo(infoCopy) and rel.hidden:
      continue

    let ids = rec.getStrings(rel.name)
    var vals: seq[JsonNode] = @[]
    for id in ids:
      if id.len == 0:
        continue
      let target = findRecordById(app, targetColl.id, id)
      if target.isNil:
        continue
      if not isSuperuserInfo(infoCopy) and
         not canAccessWithInfo(app, target, infoCopy, targetColl.viewRule):
        continue
      let nestedPaths = grouped[top]
      if nestedPaths.len > 0:
        let nested = expandRealtimeRecord(app, target, infoCopy, nestedPaths,
                                          depth + 1)
        if nested.len > 0:
          target.expand = nested
      vals.add recordToJson(target, showHidden = isSuperuserInfo(infoCopy))

    if rel.isMultiple():
      if vals.len > 0:
        var arr = newJArray()
        for v in vals:
          arr.add v
        result[top] = arr
    elif vals.len > 0:
      result[top] = vals[0]

# ---------------------------------------------------------------------------
# Broadcasting

proc freshRecord(rec: Record): Record =
  result = newRecord(rec.collection)
  if rec.data != nil and rec.data.kind == JObject:
    for f in rec.collection.fields:
      if f.isNil:
        continue
      if rec.data.hasKey(f.name):
        result.data[f.name] = rec.data[f.name].copy()
  result.isNew = false
  result.original = nil
  result.expand = nil
  result.customData = nil

proc checkSuperuserOnlyQuery(query: JsonNode, info: RequestInfo): bool =
  ## Mirrors `checkForSuperuserOnlyRuleFields` for subscription options.
  if isSuperuserInfo(info):
    return true
  if query.isNil or query.kind != JObject:
    return true
  for param in ["filter", "sort"]:
    let v = query.getOrDefault(param)
    if not v.isNil and v.kind == JString:
      if "@collection." in v.str or "@request." in v.str:
        return false
  true

proc ruleForSubscription(collection: Collection, recordId, baseTopic: string,
                         matched: var bool): Option[string] =
  matched = true
  let cName = collection.name
  let cId = collection.id
  if baseTopic == cName & "/" & recordId or
     baseTopic == cId & "/" & recordId:
    return collection.viewRule
  if baseTopic == cName & "/*" or baseTopic == cId & "/*":
    return collection.listRule
  # deprecated collection-wide topic
  if baseTopic == cName or baseTopic == cId:
    return collection.listRule
  matched = false
  none(string)

proc dryCacheKey(action: string, record: Record): string =
  if record.isNil or record.collection.isNil: return ""
  action & "/" & record.collection.name & "/" & record.id

proc appendDryCacheMessage(client: RealtimeClient, key, name, data: string) =
  if client.isNil or key.len == 0: return
  var list: JsonNode
  if client.context.hasKey(key) and not client.context[key].isNil and
     client.context[key].kind == JArray:
    list = client.context[key]
  else:
    list = newJArray()
  var item = newJObject()
  item["name"] = newJString(name)
  item["data"] = newJString(data)
  list.add item
  client.context[key] = list

proc broadcastRealtimeDryCache(app: App, key: string) =
  if app.isNil or key.len == 0: return
  for client in app.realtimeClients.values:
    if client.isNil or client.closed: continue
    if not client.context.hasKey(key): continue
    let cached = client.context[key]
    client.context.del(key)
    if cached.isNil or cached.kind != JArray: continue
    for item in cached.elems:
      if item.isNil or item.kind != JObject: continue
      let nameNode = item.getOrDefault("name")
      let dataNode = item.getOrDefault("data")
      if nameNode.isNil or nameNode.kind != JString: continue
      let data = if not dataNode.isNil and dataNode.kind == JString: dataNode.str else: ""
      discard queueRealtimeMessage(app, client, nameNode.str, data)

proc unsetRealtimeDryCache(app: App, key: string) =
  if app.isNil or key.len == 0: return
  for client in app.realtimeClients.values:
    if client.isNil: continue
    if client.context.hasKey(key):
      client.context.del(key)

proc broadcastRecord*(app: App, action: string, record: Record,
                       dryCache = false, accessCheckApp: App = nil) =
  ## Broadcasts a record create/update/delete to matching client subscriptions.
  ## When `dryCache` is true the matching messages are cached on each client
  ## context under the `delete/<table>/<id>` key so they can be sent after the
  ## delete transaction completes (mirroring PocketBase's delete dry cache).
  if app.isNil or record.isNil or record.collection.isNil:
    return
  if app.realtimeClients.len == 0:
    return
  let collection = record.collection
  let checkApp = if accessCheckApp.isNil: app else: accessCheckApp
  let cacheKey = if dryCache: dryCacheKey(action, record) else: ""

  # snapshot clients, sorted for deterministic delivery
  var clientIds: seq[string] = @[]
  for cid in app.realtimeClients.keys:
    clientIds.add cid
  clientIds.sort()

  for cid in clientIds:
    if not app.realtimeClients.hasKey(cid):
      continue
    let client = app.realtimeClients[cid]
    if client.isNil or client.closed:
      continue

    var subKeys: seq[string] = @[]
    for s in client.subscriptions.keys:
      subKeys.add s
    subKeys.sort()

    for sub in subKeys:
      let options = client.subscriptions[sub]
      let qIdx = sub.find('?')
      let baseTopic = if qIdx >= 0: sub[0 ..< qIdx] else: sub

      var matched = false
      let rule = ruleForSubscription(collection, record.id, baseTopic, matched)
      if not matched:
        continue

      let query = subscriptionOptionsQuery(options)
      let headers = subscriptionOptionsHeaders(options)
      let requestInfo = RequestInfo(
        httpMethod: "GET",
        context: RequestContextRealtime,
        query: query,
        headers: headers,
        body: newJObject(),
        auth: client.auth,
      )

      try:
        if not canAccessWithInfo(checkApp, record, requestInfo, rule):
          continue

        let filter = queryStringValue(query, "filter")
        if filter.len > 0:
          if not checkSuperuserOnlyQuery(query, requestInfo):
            continue
          let matchedFilter =
            try:
              recordMatchesRule(checkApp, collection, record.id, filter, requestInfo,
                                allowHiddenFields = isSuperuserInfo(requestInfo))
            except CatchableError:
              false
          if not matchedFilter:
            continue

        let cleanRecord = freshRecord(record)

        # trigger enrich hooks (and expansion/email visibility in the finalizer)
        let enrichEv = RecordEnrichEvent(app: app, record: cleanRecord,
                                         requestInfo: requestInfo)
        app.onRecordEnrich.trigger(enrichEv, proc (ee: RecordEnrichEvent) =
          let a = if ee.app != nil: ee.app else: app
          let rec2 = if ee.record != nil: ee.record else: cleanRecord
          let info2 = if ee.requestInfo != nil: ee.requestInfo else: requestInfo
          let rawExpand = queryStringValue(info2.query, "expand")
          if rawExpand.len > 0:
            var expands: seq[string] = @[]
            for part in rawExpand.split(','):
              let p = part.strip
              if p.len > 0:
                expands.add p
            if expands.len > 0:
              let ex = expandRealtimeRecord(a, rec2, info2, expands, 0)
              if ex.len > 0:
                rec2.expand = ex
          if collection.isAuth():
            if sameAuth(client.auth, rec2) or
               canAccessWithInfo(checkApp, rec2, info2, collection.manageRule):
              rec2.ignoreEmailVisibility = true
        )
        let recordOut = if enrichEv.record != nil: enrichEv.record else: cleanRecord
        let showHidden = isSuperuserInfo(requestInfo)
        var recordJson = recordToJson(recordOut, showHidden)

        let rawFields = queryStringValue(query, "fields")
        if rawFields.len > 0:
          try:
            recordJson = pickFields(recordJson, rawFields)
          except CatchableError:
            discard

        var payload = newJObject()
        payload["record"] = recordJson
        payload["action"] = newJString(action)

        if dryCache:
          appendDryCacheMessage(client, cacheKey, sub, $payload)
        else:
          discard queueRealtimeMessage(app, client, sub, $payload)
      except CatchableError:
        continue

# ---------------------------------------------------------------------------
# Auth state maintenance

proc updateClientsAuth(app: App, authRecord: Record)
proc unsetClientsAuthByRecord(app: App, authRecord: Record)
proc unsetClientsAuthByCollection(app: App, collection: Collection)

proc updateClientsAuth(app: App, authRecord: Record) =
  if app.isNil or authRecord.isNil or authRecord.collection.isNil:
    return
  for client in app.realtimeClients.values:
    if client.auth.isNil or client.auth.collection.isNil:
      continue
    if client.auth.id == authRecord.id and
       client.auth.collection.id == authRecord.collection.id:
      if client.auth.tokenKey() != authRecord.tokenKey():
        client.auth = nil
      else:
        client.auth = authRecord

proc unsetClientsAuthByRecord(app: App, authRecord: Record) =
  if app.isNil or authRecord.isNil or authRecord.collection.isNil:
    return
  for client in app.realtimeClients.values:
    if client.auth.isNil or client.auth.collection.isNil:
      continue
    if client.auth.id == authRecord.id and
       (client.auth.collection.name == authRecord.collection.name or
        client.auth.collection.id == authRecord.collection.id):
      client.auth = nil

proc unsetClientsAuthByCollection(app: App, collection: Collection) =
  if app.isNil or collection.isNil:
    return
  for client in app.realtimeClients.values:
    if client.auth.isNil or client.auth.collection.isNil:
      continue
    if client.auth.collection.name == collection.name or
       client.auth.collection.id == collection.id:
      client.auth = nil

proc oldCollectionAuthSecret(app: App, collectionId: string): string =
  if app.isNil or app.db.isNil or collectionId.len == 0:
    return ""
  try:
    let row = app.db.queryOne(
      "SELECT * FROM `_collections` WHERE `id` = ? LIMIT 1", dbValue(collectionId))
    if row.isSome:
      let c = collectionFromRow(row.get)
      return c.tokenSecret("authToken")
  except CatchableError:
    discard
  ""

# ---------------------------------------------------------------------------
# Hook binding

proc bindRealtimeEvents(app: App) =
  # reset client auth on auth collection token secret change
  app.onCollectionUpdate.bind(HookHandler[CollectionEvent](
    priority: -99,
    fn: proc (ev: CollectionEvent) =
      if ev.collection.isNil or not ev.collection.isAuth:
        ev.next()
        return
      let oldSecret = oldCollectionAuthSecret(ev.app, ev.collection.id)
      ev.next()
      let newSecret = ev.collection.tokenSecret("authToken")
      if oldSecret != newSecret:
        unsetClientsAuthByCollection(ev.app, ev.collection)
  ))

  # unset client auth on auth collection delete
  app.onCollectionAfterDeleteSuccess.bind(HookHandler[CollectionEvent](
    priority: -99,
    fn: proc (ev: CollectionEvent) =
      if not ev.collection.isNil and ev.collection.isAuth:
        unsetClientsAuthByCollection(ev.app, ev.collection)
      ev.next()
  ))

  # update auth records on record update (auth state + broadcast)
  app.onRecordAfterUpdateSuccess.bind(HookHandler[RecordEvent](
    priority: -99,
    fn: proc (ev: RecordEvent) =
      try:
        if not ev.record.isNil and not ev.record.collection.isNil and
           ev.record.collection.isAuth:
          updateClientsAuth(ev.app, ev.record)
        broadcastRecord(ev.app, "update", ev.record)
      except CatchableError:
        discard
      ev.next()
  ))

  # delete: resolve matching clients and cache messages before the row is
  # removed, so rule/filter checks can still query the record (PB OnModelDelete)
  app.onRecordDelete.bind(HookHandler[RecordEvent](
    priority: 99,
    fn: proc (ev: RecordEvent) =
      try:
        if not ev.record.isNil and not ev.record.collection.isNil:
          broadcastRecord(ev.app, "delete", ev.record, dryCache = true)
      except CatchableError:
        discard
      ev.next()
  ))

  # delete: send the dry cached messages once the delete transaction commits
  app.onRecordAfterDeleteSuccess.bind(HookHandler[RecordEvent](
    priority: -99,
    fn: proc (ev: RecordEvent) =
      try:
        if not ev.record.isNil and not ev.record.collection.isNil:
          if ev.record.collection.isAuth:
            unsetClientsAuthByRecord(ev.app, ev.record)
          broadcastRealtimeDryCache(ev.app, dryCacheKey("delete", ev.record))
      except CatchableError:
        discard
      ev.next()
  ))

  # delete failure: discard any dry cached delete messages
  app.onRecordAfterDeleteError.bind(HookHandler[RecordErrorEvent](
    priority: -99,
    fn: proc (ev: RecordErrorEvent) =
      try:
        if not ev.record.isNil and not ev.record.collection.isNil:
          unsetRealtimeDryCache(ev.app, dryCacheKey("delete", ev.record))
      except CatchableError:
        discard
      ev.next()
  ))

  # broadcast create
  app.onRecordAfterCreateSuccess.bind(HookHandler[RecordEvent](
    priority: -99,
    fn: proc (ev: RecordEvent) =
      try:
        broadcastRecord(ev.app, "create", ev.record)
      except CatchableError:
        discard
      ev.next()
  ))

# ---------------------------------------------------------------------------
# SSE streaming

proc streamRealtimeClient(app: App, client: RealtimeClient, sock: AsyncSocket,
                          idleTimeoutMs: int): Future[void] {.async.} =
  client.sock = sock
  let startTime = epochTime()
  var lastActive = startTime
  var readFut: Future[string] = nil
  try:
    while not client.closed and not sock.isClosed:
      var sentAny = false
      while client.pending.len > 0 and not client.closed:
        let frame = client.pending[0]
        client.pending.delete(0)
        await sock.send(frame)
        sentAny = true
        lastActive = epochTime()
      discard sentAny

      if readFut.isNil:
        readFut = sock.recv(1)
      await sleepAsync(StreamPollMs)

      if not readFut.isNil and readFut.finished:
        var disconnected = false
        try:
          let data = readFut.read()
          if data.len == 0:
            disconnected = true
        except CatchableError:
          disconnected = true
        readFut = nil
        if disconnected:
          break

      let now = epochTime()
      if now - lastActive > float(idleTimeoutMs) / 1000.0:
        break
      if now - startTime > float(DefaultMaxTimeoutMs) / 1000.0:
        break
  except CatchableError:
    discard
  finally:
    readFut = nil
    client.sock = nil
    unregisterRealtimeClient(app, client)

# ---------------------------------------------------------------------------
# HTTP handlers

proc realtimeConnect(e: RequestEvent) =
  e.response.headers["Content-Type"] = "text/event-stream"
  e.response.headers["Cache-Control"] = "no-store"
  e.response.headers["X-Accel-Buffering"] = "no"

  let client = newRealtimeClient()
  client.context[RealtimeClientIPKey] = newJString(realIp(e))

  let connectEvent = inherit(e, RealtimeConnectRequestEvent(
    client: client,
    idleTimeoutMs: DefaultIdleTimeoutMs,
  ))

  e.app.onRealtimeConnectRequest.trigger(connectEvent,
    proc (ce: RealtimeConnectRequestEvent) =
      let app = if ce.app != nil: ce.app else: e.app
      let cl = if ce.client != nil: ce.client else: client
      let idleMs = if ce.idleTimeoutMs > 0: ce.idleTimeoutMs
                   else: DefaultIdleTimeoutMs

      registerRealtimeClient(app, cl)

      let connectData = "{\"clientId\":\"" & cl.id & "\"}"
      let connectOk = queueRealtimeMessage(app, cl, "PB_CONNECT", connectData)
      if not connectOk:
        unregisterRealtimeClient(app, cl)

      let appRef = app
      let clientRef = cl
      let ok = connectOk
      let idle = idleMs
      ce.response.status = 200
      ce.response.headers["Content-Type"] = "text/event-stream"
      ce.response.headers["Cache-Control"] = "no-store"
      ce.response.headers["X-Accel-Buffering"] = "no"
      ce.response.stream = proc (sock: AsyncSocket): Future[void]
                              {.closure, gcsafe.} =
        if not ok:
          unregisterRealtimeClient(appRef, clientRef)
          result = newFuture[void]("realtime closed")
          result.complete()
          return
        result = streamRealtimeClient(appRef, clientRef, sock, idle)
      ce.response.written = true
  )

proc validateSubscribeForm(e: RequestEvent,
                           clientId: var string,
                           subs: var seq[string]) =
  var body: JsonNode
  try:
    body = e.body
  except ApiError:
    raise badRequestError()

  if body.isNil or body.kind != JObject:
    raise badRequestError()

  clientId = ""
  subs = @[]
  let cidNode = body.getOrDefault("clientId")
  if not cidNode.isNil and cidNode.kind != JNull:
    if cidNode.kind != JString:
      raise badRequestError()
    clientId = cidNode.str

  let subsNode = body.getOrDefault("subscriptions")
  if not subsNode.isNil and subsNode.kind != JNull:
    if subsNode.kind != JArray:
      raise badRequestError()
    for item in subsNode.elems:
      if item.isNil or item.kind != JString:
        raise badRequestError()
      subs.add item.str

  var errs = newJObject()
  if clientId.len == 0:
    errs["clientId"] = fieldError("validation_required", "Cannot be blank.")
  elif clientId.len > 255:
    errs["clientId"] = fieldError("validation_length_out_of_range",
      "The length must be between 1 and 255.", %*{"min": 1, "max": 255})

  if subs.len > 1000:
    errs["subscriptions"] = fieldError("validation_length_too_long",
      "The length must be no more than 1000.", %*{"min": 0, "max": 1000})
  else:
    var subErrs = newJObject()
    for i, s in subs:
      if s.len > 2500:
        subErrs[$i] = fieldError("validation_length_too_long",
          "The length must be no more than 2500.", %*{"min": 0, "max": 2500})
    if subErrs.len > 0:
      errs["subscriptions"] = subErrs

  if errs.len > 0:
    raise badRequestError("Something went wrong while processing your request.",
                          errs)

proc realtimeSetSubscriptions(e: RequestEvent) =
  var clientId = ""
  var subs: seq[string] = @[]
  validateSubscribeForm(e, clientId, subs)

  if not e.app.realtimeClients.hasKey(clientId):
    raise notFoundError("Missing or invalid client id.")
  let client = e.app.realtimeClients[clientId]
  if client.isNil:
    raise notFoundError("Missing or invalid client id.")

  if not client.auth.isNil and not sameAuth(client.auth, e.auth):
    raise forbiddenError(
      "The current and the previous request authorization don't match.")

  let ev = inherit(e, RealtimeSubscribeRequestEvent(
    client: client,
    subscriptions: subs,
  ))
  e.app.onRealtimeSubscribeRequest.trigger(ev,
    proc (se: RealtimeSubscribeRequestEvent) =
      se.client.auth = se.auth
      replaceRealtimeSubscriptions(se.client, se.subscriptions)
      se.noContent(204)
  )

# ---------------------------------------------------------------------------
# Registration

proc bindRealtimeApi*(app: App, api: RouterGroup[RequestEvent]) =
  ## Registers the `/api/realtime` routes on the `/api` group and binds the
  ## realtime record/collection hooks.
  let sub = api.group("/realtime")
  let getRoute = sub.get("", realtimeConnect)
  getRoute.bindMw(Middleware[RequestEvent](
    id: "pbSkipSuccessActivityLogRealtime",
    priority: 0,
    fn: proc (e: RequestEvent) =
      e.store["__skipSuccessActivityLogger"] = %true
      e.next()
  ))
  sub.post("", realtimeSetSubscriptions)

  if not app.store.hasKey("__nimbaseRealtimeEventsBound"):
    app.store["__nimbaseRealtimeEventsBound"] = %true
    bindRealtimeEvents(app)
