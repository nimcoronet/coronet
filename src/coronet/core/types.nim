## Core object types shared by every Coronet module.
##
## All core types live here to avoid circular imports. Behaviour lives in the
## sibling modules (fields.nim, collections.nim, records.nim, app.nim, ...).

import std/[json, options, tables, asyncnet, asyncdispatch, httpcore]
import ../db/sqlite
import ../tools/[hook, router, cron, multipart]

export json, options, tables, httpcore, hook, router, sqlite, multipart

const
  # Collection types
  CollectionTypeBase* = "base"
  CollectionTypeAuth* = "auth"
  CollectionTypeView* = "view"

  # Field type names (as used in the JSON "type" key)
  FieldTypeText* = "text"
  FieldTypeNumber* = "number"
  FieldTypeBool* = "bool"
  FieldTypeEmail* = "email"
  FieldTypeUrl* = "url"
  FieldTypeEditor* = "editor"
  FieldTypeDate* = "date"
  FieldTypeAutodate* = "autodate"
  FieldTypeSelect* = "select"
  FieldTypeJson* = "json"
  FieldTypeFile* = "file"
  FieldTypeRelation* = "relation"
  FieldTypePassword* = "password"
  FieldTypeGeoPoint* = "geoPoint"

  # Well known field names
  FieldNameId* = "id"
  FieldNameCollectionId* = "collectionId"
  FieldNameCollectionName* = "collectionName"
  FieldNameExpand* = "expand"
  FieldNameEmail* = "email"
  FieldNameEmailVisibility* = "emailVisibility"
  FieldNameVerified* = "verified"
  FieldNameTokenKey* = "tokenKey"
  FieldNamePassword* = "password"
  FieldNameCreated* = "created"
  FieldNameUpdated* = "updated"

  # System collection names
  CollectionNameSuperusers* = "_superusers"
  CollectionNameExternalAuths* = "_externalAuths"
  CollectionNameMFAs* = "_mfas"
  CollectionNameOTPs* = "_otps"
  CollectionNameAuthOrigins* = "_authOrigins"

  # Token types (the "type" JWT claim)
  TokenTypeAuth* = "auth"
  TokenTypeFile* = "file"
  TokenTypeVerification* = "verification"
  TokenTypePasswordReset* = "passwordReset"
  TokenTypeEmailChange* = "emailChange"

  # Request contexts (@request.context)
  RequestContextDefault* = "default"
  RequestContextOAuth2* = "oauth2"
  RequestContextOTP* = "otp"
  RequestContextPassword* = "password"
  RequestContextRealtime* = "realtime"
  RequestContextProtectedFile* = "protectedFile"

type
  # ---------------------------------------------------------------- errors
  ApiError* = object of CatchableError
    ## Converted by the server to {"status": status, "message": msg, "data": data}.
    status*: int
    data*: JsonNode           ## JObject; for validation errors: {"field": {"code": "...", "message": "..."}}

  ValidationError* = object of CatchableError
    ## Field/collection validation failure. `errors` maps field name (or dotted path)
    ## to {"code": "validation_xxx", "message": "..."} (possibly nested objects).
    ## Converted to a 400 ApiError "Failed to validate..." by the API layer.
    errors*: JsonNode

  # ---------------------------------------------------------------- fields
  Field* = ref object of RootObj
    ## Base of every field type. Concrete types below; behaviour via methods in fields.nim.
    id*: string
    name*: string
    system*: bool
    hidden*: bool
    presentable*: bool
    help*: string             ## extra text explaining the field (admin UI)
    required*: bool           ## not used by autodate/bool semantics differ, see fields.nim

  TextField* = ref object of Field
    min*: int                 ## min length (0 = no limit)
    max*: int                 ## max length (0 = default 5000)
    pattern*: string          ## regex the value must match (if non-empty)
    autogeneratePattern*: string  ## random-by-regex pattern for empty values on create
    primaryKey*: bool

  NumberField* = ref object of Field
    min*: Option[float]
    max*: Option[float]
    onlyInt*: bool

  BoolField* = ref object of Field

  EmailField* = ref object of Field
    exceptDomains*: seq[string]
    onlyDomains*: seq[string]

  UrlField* = ref object of Field
    exceptDomains*: seq[string]
    onlyDomains*: seq[string]

  EditorField* = ref object of Field
    maxSize*: int             ## bytes, 0 = default 5MB
    convertURLs*: bool

  DateField* = ref object of Field
    min*: string              ## PB datetime string or ""
    max*: string

  AutodateField* = ref object of Field
    onCreate*: bool
    onUpdate*: bool

  SelectField* = ref object of Field
    values*: seq[string]
    maxSelect*: int           ## <= 1 single (string), > 1 multiple (array)

  JsonField* = ref object of Field
    maxSize*: int             ## bytes, 0 = default 1MB

  FileField* = ref object of Field
    maxSize*: int             ## bytes per file, 0 = default 5MB
    maxSelect*: int           ## <= 1 single, > 1 multiple
    mimeTypes*: seq[string]
    thumbs*: seq[string]
    protected*: bool

  RelationField* = ref object of Field
    collectionId*: string
    cascadeDelete*: bool
    minSelect*: int
    maxSelect*: int           ## <= 1 single, > 1 multiple

  PasswordField* = ref object of Field
    pattern*: string
    min*: int
    max*: int
    cost*: int                ## bcrypt cost, 0 = default 10

  GeoPointField* = ref object of Field

  # ---------------------------------------------------------------- collections
  Collection* = ref object
    id*: string
    name*: string
    kind*: string             ## CollectionTypeBase / Auth / View ("type" in JSON)
    system*: bool
    fields*: seq[Field]
    indexes*: seq[string]
    listRule*, viewRule*, createRule*, updateRule*, deleteRule*: Option[string]
    created*, updated*: string   ## PB datetime strings
    # view collections
    viewQuery*: string
    # auth collections
    authRule*, manageRule*: Option[string]
    authOptions*: JsonNode
      ## JObject with keys (all always present after normalisation, defaults filled):
      ## authAlert, oauth2, passwordAuth, mfa, otp, authToken, passwordResetToken,
      ## emailChangeToken, verificationToken, fileToken, verificationTemplate,
      ## resetPasswordTemplate, confirmEmailChangeTemplate.
      ## Same shape as the PocketBase collection JSON (see docs/pocketbase-ref/03).

  # ---------------------------------------------------------------- records
  Record* = ref object
    collection*: Collection
    data*: JsonNode           ## JObject: field name -> normalised value (all collection fields present)
    original*: JsonNode       ## JObject snapshot of `data` when loaded/last saved (nil for new records)
    expand*: JsonNode         ## JObject: relation field name -> Record JSON or array (nil = none)
    isNew*: bool
    ignoreEmailVisibility*: bool   ## when true, `email` is serialised even if emailVisibility=false
    customVisibility*: Table[string, bool]  ## per-field override of hidden (e.g. via withCustomData)
    customData*: JsonNode     ## extra keys exported with the record (JObject or nil)
    newFiles*: Table[string, seq[UploadedFile]]  ## pending uploads per file field (names already generated)
    deletedFiles*: Table[string, seq[string]]    ## files to delete from storage after a successful save
    plainPassword*: string    ## last plain password set (for validation only; never persisted)
    passwordChanged*: bool

  # ---------------------------------------------------------------- models
  ModelKind* = enum
    mkRecord, mkCollection
  Model* = object
    ## Generic model wrapper used by `ModelEvent` hooks. A plain value object
    ## with `kind` plus the matching ref (`record` or `collection`); the refs
    ## are shared with the operation, so mutating them (e.g.
    ## `e.model.record.set(...)` or `e.model.collection.fields`) propagates.
    ## Set only the field matching `kind`; the other is nil.
    kind*: ModelKind
    record*: Record
    collection*: Collection

  # ---------------------------------------------------------------- http
  Request* = ref object
    httpMethod*: string       ## upper case "GET", ...
    path*: string             ## raw path without query string
    rawQuery*: string
    query*: seq[(string, string)]  ## decoded query params, in order
    headers*: HttpHeaders
    body*: string
    remoteIp*: string         ## direct socket peer
    realIp*: string           ## after trusted proxy header processing
    pathParams*: seq[(string, string)]
    host*: string
    scheme*: string           ## "http" / "https"
    basePath*: string         ## stripped tenant prefix ("/t/acme"); "" when none

  StreamProc* = proc (sock: AsyncSocket): Future[void] {.closure, gcsafe.}

  Response* = ref object
    status*: int              ## 0 = not written yet
    headers*: HttpHeaders
    body*: string
    stream*: StreamProc       ## when set, server sends status+headers then awaits stream(sock)
    written*: bool

  RequestInfo* = ref object
    ## Data exposed to API rules as @request.*
    httpMethod*: string
    context*: string          ## RequestContext*
    query*: JsonNode          ## JObject string -> string
    headers*: JsonNode        ## JObject, keys lower-cased with '-' replaced by '_'
    body*: JsonNode           ## JObject (parsed json or form values; files as filenames)
    auth*: Record             ## nil for guests

  RealtimeClient* = ref object
    id*: string
    auth*: Record
    subscriptions*: Table[string, JsonNode]  ## subscription -> options {"query": {...}, "headers": {...}}
    sock*: AsyncSocket
    closed*: bool
    lastActive*: float        ## epochTime()
    pending*: seq[string]     ## queued SSE frames
    context*: Table[string, JsonNode]

  # ---------------------------------------------------------------- storage
  FileSystem* = ref object of RootObj
    ## Abstract file storage; LocalFileSystem in core/filesystem.nim. Methods there.

  # ---------------------------------------------------------------- mail
  MailMessage* = object
    fromName*, fromAddress*: string
    to*: seq[(string, string)]    ## (name, address)
    bcc*, cc*: seq[(string, string)]
    subject*: string
    html*: string
    text*: string
    headers*: seq[(string, string)]
    attachments*: seq[UploadedFile]

  # ---------------------------------------------------------------- events
  BootstrapEvent* = ref object of HookEvent
    app*: App
  ServeEvent* = ref object of HookEvent
    app*: App
    router*: Router[RequestEvent]
    address*: string
  TerminateEvent* = ref object of HookEvent
    app*: App
    isRestart*: bool
  SettingsReloadEvent* = ref object of HookEvent
    ## Fired every time `app.settings` is (re)loaded or saved.
    app*: App

  BackupEvent* = ref object of HookEvent
    ## OnBackupCreate / OnBackupRestore event. `name` is the backup filename
    ## (empty on create means autogenerate); `exclude` lists top-level data-dir
    ## entries skipped by create (backup/exclude defaults) or restore (move).
    ## Handlers may modify both fields before `e.next()`.
    app*: App
    name*: string
    exclude*: seq[string]

  ModelEvent* = ref object of HookEvent
    ## Generic model hook event (see `Model`). For records `model.kind ==
    ## mkRecord` and `model.record` is the same Record ref as `RecordEvent`;
    ## for collections `model.kind == mkCollection` and `model.collection` is
    ## the same Collection ref as `CollectionEvent`. Tags are the record's
    ## collection id/name or `"_collections"` for collections.
    app*: App
    model*: Model
    requestInfo*: RequestInfo   ## record events only; nil outside a request / for collections
  ModelErrorEvent* = ref object of ModelEvent
    error*: ref CatchableError

  RecordEvent* = ref object of HookEvent
    app*: App
    record*: Record
    requestInfo*: RequestInfo   ## nil when not triggered from a request
  RecordErrorEvent* = ref object of RecordEvent
    error*: ref Exception
  RecordEnrichEvent* = ref object of HookEvent
    app*: App
    record*: Record
    requestInfo*: RequestInfo

  CollectionEvent* = ref object of HookEvent
    app*: App
    collection*: Collection
  CollectionErrorEvent* = ref object of CollectionEvent
    error*: ref Exception

  MailerEvent* = ref object of HookEvent
    app*: App
    message*: MailMessage
  MailerRecordEvent* = ref object of MailerEvent
    record*: Record
    meta*: JsonNode

  RequestEvent* = ref object of HookEvent
    app*: App
    request*: Request
    response*: Response
    auth*: Record                 ## authenticated record (nil = guest)
    parsedBody: bool
    bodyData*: JsonNode           ## parsed body (json object or form values), lazily set
    bodyFiles*: seq[UploadedFile] ## multipart files, lazily set
    store*: Table[string, JsonNode]

  RecordRequestEvent* = ref object of RequestEvent
    collection*: Collection
    record*: Record
  RecordsListRequestEvent* = ref object of RequestEvent
    collection*: Collection
    records*: seq[Record]
    result*: JsonNode             ## {"page","perPage","totalItems","totalPages","items"}
  RecordAuthRequestEvent* = ref object of RequestEvent
    collection*: Collection
    record*: Record
    token*: string
    meta*: JsonNode
    authMethod*: string           ## "password", "oauth2", "otp", "refresh", "impersonate", ...
  RecordAuthFlowRequestEvent* = ref object of RequestEvent
    ## Used by request/confirm verification, password reset, email change, otp request,
    ## auth-with-password (data holds identity, password...), oauth2 (data holds provider...).
    collection*: Collection
    record*: Record
    data*: JsonNode
  CollectionRequestEvent* = ref object of RequestEvent
    collection*: Collection
  CollectionsListRequestEvent* = ref object of RequestEvent
    collections*: seq[Collection]
    result*: JsonNode
  SettingsRequestEvent* = ref object of RequestEvent
    oldSettings*: JsonNode
    newSettings*: JsonNode
  FileTokenRequestEvent* = ref object of RequestEvent
    record*: Record               ## the auth record the token is for
    token*: string                ## handlers may replace it
  FileDownloadRequestEvent* = ref object of RequestEvent
    collection*: Collection
    record*: Record
    fileField*: FileField
    servedPath*: string
    servedName*: string
  RealtimeConnectRequestEvent* = ref object of RequestEvent
    client*: RealtimeClient
    idleTimeoutMs*: int
  RealtimeSubscribeRequestEvent* = ref object of RequestEvent
    client*: RealtimeClient
    subscriptions*: seq[string]
  RealtimeMessageEvent* = ref object of HookEvent
    app*: App
    client*: RealtimeClient
    name*: string                 ## SSE event name (subscription)
    data*: string                 ## serialized payload
  BatchRequestEvent* = ref object of RequestEvent
    batch*: JsonNode

  # ---------------------------------------------------------------- app
  LogEntry* = object
    level*: int                   ## -4 debug, 0 info, 4 warn, 8 error
    message*: string
    data*: JsonNode

  AppConfig* = object
    dataDir*: string              ## default "data"
    isDev*: bool
    encryptionEnv*: string        ## env var name holding a 32 char settings encryption key
    queryTimeoutMs*: int
    hideStartBanner*: bool
    sqliteCacheKb*: int            ## per-connection SQLite page cache in KiB; 0 = DefaultPragmas

  App* = ref object
    config*: AppConfig
    db*: DbConn                   ## data.db
    auxDb*: DbConn                ## auxiliary.db (logs)
    settings*: JsonNode           ## full settings object (PB shape), defaults filled
    collectionsById*: Table[string, Collection]
    collectionsByName*: Table[string, Collection]   ## key: lower-cased name
    router*: Router[RequestEvent]
    cron*: Cron
    store*: Table[string, JsonNode]                ## free-form app level store
    filesystem*: FileSystem
    realtimeClients*: OrderedTable[string, RealtimeClient]
    bootstrapped*: bool
    pendingLogs*: seq[LogEntry]
    mailQueue*: seq[MailMessage]
    anonymousAuth*: Table[string, int]
      ## Coronet extension (not in PocketBase): anonymous auth config,
      ## keyed by auth collection name or id -> retention days
      ## (0 = no cleanup). Set through `enableAnonymousAuth`
      ## (apis/records_anonymous.nim) or the `--anonymousAuth` CLI flag.

    # lifecycle hooks
    onBootstrap*: Hook[BootstrapEvent]
    onServe*: Hook[ServeEvent]
    onTerminate*: Hook[TerminateEvent]
    onSettingsReload*: Hook[SettingsReloadEvent]
    onBackupCreate*: Hook[BackupEvent]
    onBackupRestore*: Hook[BackupEvent]

    # generic model hooks (record events tagged by collection id/name;
    # collection events tagged "_collections")
    onModelValidate*: Hook[ModelEvent]
    onModelCreate*: Hook[ModelEvent]
    onModelCreateExecute*: Hook[ModelEvent]
    onModelAfterCreateSuccess*: Hook[ModelEvent]
    onModelAfterCreateError*: Hook[ModelErrorEvent]
    onModelUpdate*: Hook[ModelEvent]
    onModelUpdateExecute*: Hook[ModelEvent]
    onModelAfterUpdateSuccess*: Hook[ModelEvent]
    onModelAfterUpdateError*: Hook[ModelErrorEvent]
    onModelDelete*: Hook[ModelEvent]
    onModelDeleteExecute*: Hook[ModelEvent]
    onModelAfterDeleteSuccess*: Hook[ModelEvent]
    onModelAfterDeleteError*: Hook[ModelErrorEvent]

    # record model hooks (tags: collection id and name)
    onRecordEnrich*: Hook[RecordEnrichEvent]
    onRecordValidate*: Hook[RecordEvent]
    onRecordCreate*: Hook[RecordEvent]
    onRecordCreateExecute*: Hook[RecordEvent]
    onRecordAfterCreateSuccess*: Hook[RecordEvent]
    onRecordAfterCreateError*: Hook[RecordErrorEvent]
    onRecordUpdate*: Hook[RecordEvent]
    onRecordUpdateExecute*: Hook[RecordEvent]
    onRecordAfterUpdateSuccess*: Hook[RecordEvent]
    onRecordAfterUpdateError*: Hook[RecordErrorEvent]
    onRecordDelete*: Hook[RecordEvent]
    onRecordDeleteExecute*: Hook[RecordEvent]
    onRecordAfterDeleteSuccess*: Hook[RecordEvent]
    onRecordAfterDeleteError*: Hook[RecordErrorEvent]

    # collection model hooks (tags: collection id and name)
    onCollectionValidate*: Hook[CollectionEvent]
    onCollectionCreate*: Hook[CollectionEvent]
    onCollectionAfterCreateSuccess*: Hook[CollectionEvent]
    onCollectionUpdate*: Hook[CollectionEvent]
    onCollectionAfterUpdateSuccess*: Hook[CollectionEvent]
    onCollectionDelete*: Hook[CollectionEvent]
    onCollectionAfterDeleteSuccess*: Hook[CollectionEvent]

    # mailer hooks
    onMailerSend*: Hook[MailerEvent]
    onMailerRecordAuthAlertSend*: Hook[MailerRecordEvent]
    onMailerRecordPasswordResetSend*: Hook[MailerRecordEvent]
    onMailerRecordVerificationSend*: Hook[MailerRecordEvent]
    onMailerRecordEmailChangeSend*: Hook[MailerRecordEvent]
    onMailerRecordOTPSend*: Hook[MailerRecordEvent]

    # realtime hooks
    onRealtimeConnectRequest*: Hook[RealtimeConnectRequestEvent]
    onRealtimeSubscribeRequest*: Hook[RealtimeSubscribeRequestEvent]
    onRealtimeMessageSend*: Hook[RealtimeMessageEvent]

    # request hooks (record ones tagged by collection id and name)
    onRecordsListRequest*: Hook[RecordsListRequestEvent]
    onRecordViewRequest*: Hook[RecordRequestEvent]
    onRecordCreateRequest*: Hook[RecordRequestEvent]
    onRecordUpdateRequest*: Hook[RecordRequestEvent]
    onRecordDeleteRequest*: Hook[RecordRequestEvent]
    onRecordAuthRequest*: Hook[RecordAuthRequestEvent]
    onRecordAuthWithPasswordRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordAuthWithOAuth2Request*: Hook[RecordAuthFlowRequestEvent]
    onRecordAuthWithOTPRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordAuthRefreshRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordRequestOTPRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordRequestPasswordResetRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordConfirmPasswordResetRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordRequestVerificationRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordConfirmVerificationRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordRequestEmailChangeRequest*: Hook[RecordAuthFlowRequestEvent]
    onRecordConfirmEmailChangeRequest*: Hook[RecordAuthFlowRequestEvent]
    onCollectionsListRequest*: Hook[CollectionsListRequestEvent]
    onCollectionViewRequest*: Hook[CollectionRequestEvent]
    onCollectionCreateRequest*: Hook[CollectionRequestEvent]
    onCollectionUpdateRequest*: Hook[CollectionRequestEvent]
    onCollectionDeleteRequest*: Hook[CollectionRequestEvent]
    onSettingsListRequest*: Hook[SettingsRequestEvent]
    onSettingsUpdateRequest*: Hook[SettingsRequestEvent]
    onFileDownloadRequest*: Hook[FileDownloadRequestEvent]
    onFileTokenRequest*: Hook[FileTokenRequestEvent]
    onBatchRequest*: Hook[BatchRequestEvent]

# ---------------------------------------------------------------- tags (for TaggedHook)

proc tags*(e: ModelEvent): seq[string] =
  if e.model.kind == mkRecord:
    if e.model.record != nil and e.model.record.collection != nil:
      result = @[e.model.record.collection.id, e.model.record.collection.name]
  else:
    result = @["_collections"]
proc tags*(e: RecordEvent): seq[string] =
  if e.record != nil and e.record.collection != nil:
    result = @[e.record.collection.id, e.record.collection.name]
proc tags*(e: RecordEnrichEvent): seq[string] =
  if e.record != nil and e.record.collection != nil:
    result = @[e.record.collection.id, e.record.collection.name]
proc tags*(e: CollectionEvent): seq[string] =
  if e.collection != nil: result = @[e.collection.id, e.collection.name]
proc tags*(e: MailerRecordEvent): seq[string] =
  if e.record != nil and e.record.collection != nil:
    result = @[e.record.collection.id, e.record.collection.name]
proc tags*(e: RecordRequestEvent): seq[string] =
  if e.collection != nil: result = @[e.collection.id, e.collection.name]
proc tags*(e: RecordsListRequestEvent): seq[string] =
  if e.collection != nil: result = @[e.collection.id, e.collection.name]
proc tags*(e: RecordAuthRequestEvent): seq[string] =
  if e.collection != nil: result = @[e.collection.id, e.collection.name]
proc tags*(e: RecordAuthFlowRequestEvent): seq[string] =
  if e.collection != nil: result = @[e.collection.id, e.collection.name]
proc tags*(e: FileTokenRequestEvent): seq[string] =
  if e.record != nil and e.record.collection != nil:
    result = @[e.record.collection.id, e.record.collection.name]
proc tags*(e: FileDownloadRequestEvent): seq[string] =
  if e.collection != nil: result = @[e.collection.id, e.collection.name]

# ---------------------------------------------------------------- error helpers

proc newApiError*(status: int, message: string, data: JsonNode = nil): ref ApiError =
  result = newException(ApiError, message)
  result.status = status
  result.data = if data.isNil: newJObject() else: data

proc badRequestError*(message = "Something went wrong while processing your request.", data: JsonNode = nil): ref ApiError =
  newApiError(400, message, data)
proc unauthorizedError*(message = "The request requires valid record authorization token.", data: JsonNode = nil): ref ApiError =
  newApiError(401, message, data)
proc forbiddenError*(message = "The authorized record is not allowed to perform this action.", data: JsonNode = nil): ref ApiError =
  newApiError(403, message, data)
proc notFoundError*(message = "The requested resource wasn't found.", data: JsonNode = nil): ref ApiError =
  newApiError(404, message, data)
proc tooManyRequestsError*(message = "Too Many Requests.", data: JsonNode = nil): ref ApiError =
  newApiError(429, message, data)
proc internalError*(message = "Something went wrong while processing your request.", data: JsonNode = nil): ref ApiError =
  newApiError(500, message, data)

proc newValidationError*(errors: JsonNode): ref ValidationError =
  result = newException(ValidationError, "Failed to validate.")
  result.errors = errors
proc fieldError*(code, message: string, params: JsonNode = nil): JsonNode =
  result = %*{"code": code, "message": message}
  if not params.isNil:
    result["params"] = params
proc newValidationError*(field, code, message: string,
                         params: JsonNode = nil): ref ValidationError =
  var errs = newJObject()
  errs[field] = fieldError(code, message, params)
  newValidationError(errs)

# ---------------------------------------------------------------- small accessors

proc isAuth*(c: Collection): bool {.inline.} = c.kind == CollectionTypeAuth
proc isView*(c: Collection): bool {.inline.} = c.kind == CollectionTypeView
proc isBase*(c: Collection): bool {.inline.} = c.kind == CollectionTypeBase
proc isSuperusers*(c: Collection): bool {.inline.} = c.name == CollectionNameSuperusers

proc getField*(c: Collection, name: string): Field =
  ## Field by name (case sensitive) or nil.
  for f in c.fields:
    if f.name == name: return f
proc getFieldById*(c: Collection, id: string): Field =
  for f in c.fields:
    if f.id == id: return f

proc id*(r: Record): string =
  if r.data != nil and r.data.hasKey("id") and r.data["id"].kind == JString: r.data["id"].str else: ""

proc isSuperuser*(r: Record): bool =
  r != nil and r.collection != nil and r.collection.name == CollectionNameSuperusers

proc newRequestEventBase*(app: App, req: Request, res: Response): RequestEvent =
  RequestEvent(app: app, request: req, response: res)

proc parsedBodyFlag*(e: RequestEvent): bool = e.parsedBody
proc `parsedBodyFlag=`*(e: RequestEvent, v: bool) = e.parsedBody = v
