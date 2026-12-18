# 06 — Core App, Hooks, Router, CLI & Go Library Reference

Source snapshot: `tmp/pocketbase` @ `2b49b9b1d555e43ff827ba6d94f4d42fedd9589b` (2026-12-15, `fixed grammar`), plus `tmp/dbx`. All citations are relative to the repository root.

This document covers the non-API-data-plane core: `pocketbase.go`, `core/base.go`, `core/app.go`, `core/events.go`, `core/db*.go`, migrations, hooks, router, CLI, embedding, mailer, and the small utility packages used by them. Endpoint-specific details are in the other `docs/pocketbase-ref/*` documents.

---

## 1. Application Core Architecture

### 1.1 Layer map

| Layer | Type / Entry | Purpose | Source |
|---|---|---|---|
| Launcher | `pocketbase.PocketBase` | Embeds `core.App`; owns Cobra `RootCmd`, CLI flags, start/execute lifecycle | `tmp/pocketbase/pocketbase.go:33-44` |
| Config | `pocketbase.Config` | Defaults for data dir, dev mode, encryption env, query timeout, DB pools, custom `DBConnect` | `tmp/pocketbase/pocketbase.go:47-63` |
| App contract | `core.App` | Large interface implemented by `BaseApp` and exposed by `PocketBase` | `tmp/pocketbase/core/app.go:20-1577` |
| App implementation | `core.BaseApp` | Holds DB builders, settings, store, cron, subscriptions broker, logger, hooks | `tmp/pocketbase/core/base.go:204-219`, `:225-260` |
| DTOs / events | `core.*Event` | All hook event payloads | `tmp/pocketbase/core/events.go:86-645`, `tmp/pocketbase/core/event_request.go:19-197`, `tmp/pocketbase/core/event_request_batch.go:10-33` |
| HTTP router | `tools/router` | Thin generic wrapper over Go `http.ServeMux`; groups, middleware hooks, response helpers, error normalization | `tmp/pocketbase/tools/router/router.go:45-340` |
| Default API router | `apis.NewRouter` / `apis.Serve` | Registers default middlewares and API/UI routes; starts HTTP(S) server and autocert | `tmp/pocketbase/apis/base.go:19-58`, `tmp/pocketbase/apis/serve.go:61-304` |
| Hooks | `tools/hook` | Generic priority-ordered hook chains + tagged hooks | `tmp/pocketbase/tools/hook/hook.go:10-178`, `tagged.go:20-84` |
| Store | `tools/store` | Concurrent-safe in-memory generic map with copy-on-read/write helpers | `tmp/pocketbase/tools/store/store.go:11-271` |
| Routine | `tools/routine` | Panic-safe goroutines / wrapped functions | `tmp/pocketbase/tools/routine/routine.go:11-52` |
| Mailer | `tools/mailer`, `mails` | SMTP/Sendmail clients, message model, auth-record email helpers/templates | `tmp/pocketbase/tools/mailer/*.go`, `tmp/pocketbase/mails/*.go` |

`pocketbase.NewWithConfig` constructs `PocketBase.RootCmd`, then eagerly parses global flags from `os.Args` **before** constructing `core.NewBaseApp`; the parsed `--dir`, `--encryptionEnv`, `--dev`, `--queryTimeout` therefore become the app config (`tmp/pocketbase/pocketbase.go:88-163`, `:219-249`).

`pocketbase.go` blank-imports `ganigeorgiev.com/pocketbase/pocketbase/migrations`, so importing the root package registers all system migrations and default app collections (`tmp/pocketbase/pocketbase.go:21`).

### 1.2 Complete `core.App` interface (all methods, grouped)

Signatures below are exact as declared in `tmp/pocketbase/core/app.go`. Custom structs are expected to embed `core.BaseApp` rather than implement `App` from scratch (`tmp/pocketbase/core/app.go:20-27`).

#### Lifecycle / context / services

| Method | Notes / behavior | Source |
|---|---|---|
| `UnsafeWithoutHooks() App` | Shallow copy with all hook handlers reset to empty (not even base system hooks). Data-integrity hazard. | `app.go:29-34`, `base.go:383-390` |
| `WithContext(ctx context.Context) App` | Shallow copy whose DB builders attach `ctx` to all newly created queries; if a DB pair is the same transaction builder, preserved. | `app.go:36-57`, `base.go:418-438` |
| `Context() context.Context` | Default is `baseAppCtx = context.WithValue(context.Background(), "pbBaseApp", true)`. | `app.go:59-60`, `base.go:53-56`, `:393-395` |
| `Logger() *slog.Logger` | Falls back to `slog.Default()` before bootstrap. | `app.go:62-65`, `base.go:443-449` |
| `IsBootstrapped() bool` | True iff both data and aux concurrent DB builders are non-nil. | `app.go:67-69`, `base.go:466-468` |
| `IsTransactional() bool` | True iff `TxInfo() != nil`. | `app.go:71-72`, `base.go:460-462` |
| `TxInfo() *TxAppInfo` | Transaction context; `OnComplete(fn func(txErr error) error)`. | `app.go:74-78`, `db_tx.go:71-112` |
| `Bootstrap() error` | Triggers `OnBootstrap`; default callback calls `ClearBootstrap`, creates data dir, opens DBs, logger, system migrations, reloads collections and settings, removes `.pb_temp_to_delete`. Warns if `OnBootstrap` returns nil but app still unbootstrapped (missing `e.Next()`). | `app.go:80-84`, `base.go:474-526` |
| `ClearBootstrap() error` | Triggers `OnBootstrapClear`; default callback closes all 4 DB builders and nils them. No-op if not bootstrapped. | `app.go:86-90`, `base.go:537-577` |
| `ResetBootstrapState() error` | Deprecated alias for `ClearBootstrap()`. | `app.go:92-93`, `base.go:529-531` |
| `DataDir() string` | Configured data directory path. | `app.go:95-96`, `base.go:678-680` |
| `EncryptionEnv() string` | Name of env var holding optional 32-char settings encryption key. | `app.go:98-100`, `base.go:684-686` |
| `IsDev() bool` | Dev prints logs/SQL and stacks to stderr, mail previews, etc. | `app.go:102-105`, `base.go:691-693` |
| `Settings() *Settings` | Current in-memory settings. | `app.go:107-108`, `base.go:696-698` |
| `Store() *store.Store[string, any]` | App runtime singleton store; e.g. `pbAppCachedCollections`, `@activeBackup`. | `app.go:110-111`, `base.go:701-703` |
| `Cron() *cron.Cron` | App cron scheduler. | `app.go:113-114`, `base.go:706-708` |
| `SubscriptionsBroker() *subscriptions.Broker` | Realtime SSE subscription broker. | `app.go:116-117`, `base.go:711-713` |
| `NewMailClient() mailer.Mailer` | SMTP client if `Settings().SMTP.Enabled`, else `Sendmail`; attaches internal `OnSend` hook bridging `OnMailerSend`. | `app.go:119-121`, `base.go:717-804` |
| `NewFilesystem() (*filesystem.System, error)` | Local `{dataDir}/storage` or S3 per `Settings().S3`; context = app context; attaches internal FS hooks if present. Caller must `Close()`. | `app.go:123-129`, `base.go:812-860` |
| `NewBackupsFilesystem() (*filesystem.System, error)` | Local `{dataDir}/backups` or S3 per `Settings().Backups.S3`; caller must `Close()`. | `app.go:131-136`, `base.go:867-888` |
| `ReloadSettings() error` | Reads `_params` id=`settings`, triggers `OnSettingsReload`; if missing persists current settings. | `app.go:138-139`, `settings_query.go:26-50` |
| `CreateBackup(name string) error` | Triggers `OnBackupCreate`; zip of data dir via `VACUUM INTO`; uploads to backups filesystem. | `app.go:141-147`, `backup_create.go:66-132` |
| `RestoreBackup(name string) error` | Triggers `OnBackupRestore`; extracts, swaps dirs, restarts process (UNIX only). | `app.go:149-159`, `backup_restore.go:49-192` |
| `Restart() error` | Triggers `OnTerminate{IsRestart:true}`, clears bootstrap, `execve`; not supported on Windows; rebootstrap deferred on exec failure. | `app.go:161-164`, `base.go:893-919` |
| `RunSystemMigrations() error` | Runs `MigrationsRunner(app, SystemMigrations).Up()`. | `app.go:166-167`, `base.go:922-925` |
| `RunAppMigrations() error` | Runs runner with `AppMigrations`. | `app.go:169-170`, `base.go:928-931` |
| `RunAllMigrations() error` | Copies both lists into one list and runs `Up()`. | `app.go:172-174`, `base.go:935-941` |

#### DB / SQL helpers

| Method | Notes | Source |
|---|---|---|
| `DB() dbx.Builder` | Smart builder for `data.db`: `Select`/`NewQuery` SELECT or WITH go to concurrent pool; writes go to nonconcurrent pool. In transaction both are the same `dbx.Tx`. | `app.go:180-188`, `base.go:587-597`, `db_builder.go:19-165` |
| `ConcurrentDB() dbx.Builder` | `data.db` concurrent pool (default max open 120 / idle 15). | `app.go:190-199`, `base.go:608-610` |
| `NonconcurrentDB() dbx.Builder` | `data.db` single-connection pool (max open/idle 1). | `app.go:201-213`, `base.go:624-626` |
| `AuxDB() dbx.Builder` | Smart builder for `auxiliary.db` (same routing rule). | `app.go:215-223`, `base.go:636-646` |
| `AuxConcurrentDB() dbx.Builder` | `auxiliary.db` concurrent pool (default 20 / 3). | `app.go:225-234`, `base.go:657-659` |
| `AuxNonconcurrentDB() dbx.Builder` | `auxiliary.db` single-connection pool. | `app.go:236-248`, `base.go:673-675` |
| `HasTable(tableName string) bool` | Case-insensitive lookup of table or view in `sqlite_schema`. | `app.go:250-252`, `db_table.go:100-102`, `:110-121` |
| `AuxHasTable(tableName string) bool` | Same on aux DB. | `app.go:254-256`, `db_table.go:106-108` |
| `TableColumns(tableName string) ([]string, error)` | Runs `SELECT name FROM PRAGMA_TABLE_INFO({:tableName})`. | `app.go:258-259`, `db_table.go:11-19` |
| `TableInfo(tableName string) ([]*TableInfoRow, error)` | `SELECT * FROM PRAGMA_TABLE_INFO(...)`; errors `empty table info probably due to invalid or missing table <name>` if empty. | `app.go:261-262`, `db_table.go:21-51` |
| `TableIndexes(tableName string) (map[string]string, error)` | Queries `sqlite_master` type=`index`, `tbl_name=...`, `sql is not null`; map name→SQL. No error on missing table. | `app.go:264-267`, `db_table.go:56-81` |
| `DeleteTable(dangerousTableName string) error` | `DROP TABLE IF EXISTS {{name}}`. | `app.go:269-275`, `db_table.go:89-96` |
| `DeleteView(dangerousViewName string) error` | Drops view (see `core/view.go`). | `app.go:277-283` |
| `SaveView(dangerousViewName string, dangerousSelectQuery string) error` | Creates/updates persistent SQL view. | `app.go:285-289` |
| `CreateViewFields(dangerousSelectQuery string) (FieldsList, error)` | Infers fields from view query; requires an `id` column; wildcard `*` unsupported. | `app.go:291-299` |
| `DryRunView(dangerousSelectQuery string, sampleSize int) (*DryRunViewResult, error)` | Temporary view sample. | `app.go:301-308` |
| `FindRecordByViewFile(viewCollectionModelOrIdentifier any, fileFieldName string, filename string) (*Record, error)` | Resolve source record for a view file. | `app.go:310-311` |
| `Vacuum() error` | `VACUUM` on data nonconcurrent DB. | `app.go:313-314`, `db_table.go:123-126` |
| `AuxVacuum() error` | `VACUUM` on aux nonconcurrent DB. | `app.go:316-317`, `db_table.go:128-137` |

#### Model persistence / transactions

| Method | Notes | Source |
|---|---|---|
| `ModelQuery(model Model) *dbx.SelectQuery` | `SELECT {{table}}.* FROM \`table\`` using `ConcurrentDB`; attaches lock-retry exec hook. | `app.go:321-323`, `db.go:64-85` |
| `AuxModelQuery(model Model) *dbx.SelectQuery` | Same on `AuxConcurrentDB`. | `app.go:325-327`, `db.go:70-74` |
| `Delete(model Model) error` | Hooked delete from data DB. | `app.go:329-330`, `db.go:87-159` |
| `AuxDelete(model Model) error` | Hooked delete from aux DB. | `app.go:332-333`, `db.go:92-95` |
| `Save(model Model) error` | Create/update with validation (via `Model.IsNew()`). | `app.go:335-338`, `db.go:164-166`, `:215-396` |
| `SaveNoValidate(model Model) error` | Skips `Validate`/validation hooks; still fires create/update/execute/after hooks. | `app.go:340-343`, `db.go:171-173`, `:223-396` |
| `AuxSave(model Model) error` | Save to auxiliary DB with validation. | `app.go:345-348`, `db.go:178-180` |
| `AuxSaveNoValidate(model Model) error` | Save to auxiliary DB without validation. | `app.go:350-353`, `db.go:185-187` |
| `Validate(model Model) error` | PreValidate → `OnModelValidate` (with PostValidate inside default chain). | `app.go:355-356`, `db.go:190-211` |
| `RunInTransaction(fn func(txApp App) error) error` | Nested-safe data DB transaction; on existing tx just calls `fn(app)`. | `app.go:358-361`, `db_tx.go:11-49` |
| `AuxRunInTransaction(fn func(txApp App) error) error` | Same for aux DB. | `app.go:363-366`, `db_tx.go:18-49` |

#### Logs (auxiliary DB)

| Method | Notes | Source |
|---|---|---|
| `LogQuery() *dbx.SelectQuery` | Probably `AuxModelQuery(&Log{})` (see `log_query.go`). | `app.go:370-371` |
| `FindLogById(id string) (*Log, error)` | `id` equality, limit 1. | `app.go:373-374`, `log_query.go:16-29` |
| `LogsStats(expr dbx.Expression) ([]*LogsStatsItem, error)` | `count(id) as total, strftime('%Y-%m-%d %H:00:00', created) as date`, group by `date`. | `app.go:376-377`, `log_query.go:48-69` |
| `CountLogs(exprs ...dbx.Expression) (int64, error)` | `count(*)` with optional exprs. | `app.go:379-380`, `log_query.go:31-46` |
| `DeleteOldLogs(createdBefore time.Time) error` | Plain `DELETE` on `_logs` where `created <= UTC(DefaultDateLayout)`; **no model hooks**. | `app.go:382-383`, `log_query.go:71-83` |

#### Collections

| Method | Notes | Source |
|---|---|---|
| `CollectionQuery() *dbx.SelectQuery` | `ModelQuery(&Collection{})`. | `app.go:387-388`, `collection_query.go:18-20` |
| `FindAllCollections(collectionTypes ...string) ([]*Collection, error)` | Optional type `IN`; ordered `rowid ASC`. | `app.go:390-398`, `collection_query.go:29-45` |
| `ReloadCachedCollections() error` | Loads all collections into app store key `pbAppCachedCollections` (`StoreKeyCachedCollections`). | `app.go:400-401`, `collection_query.go:16`, `:50-58` |
| `FindCollectionByNameOrId(nameOrId string) (*Collection, error)` | SQL `id = {:id} OR LOWER(name) = {:name}` limit 1. | `app.go:403-404`, `collection_query.go:61-78` |
| `FindCachedCollectionByNameOrId(nameOrId string) (*Collection, error)` | Cache lookup case-insensitive name or exact id; falls back to DB if cache nil; returns `sql.ErrNoRows`. Read-only. | `app.go:406-426`, `collection_query.go:90-107` |
| `FindCollectionReferences(collection *Collection, excludeIds ...string) (map[*Collection][]Field, error)` | Relation-field references. | `app.go:428-434` |
| `FindCachedCollectionReferences(...)` | Same using cache. | `app.go:436-453`, `collection_query.go:144-181` |
| `IsCollectionNameUnique(name string, excludeIds ...string) bool` | Case-insensitive count; empty name false. | `app.go:455-460`, `collection_query.go:183-204` |
| `TruncateCollection(collection *Collection) error` | Deletes all records in one transaction, triggering cascade/file hooks. | `app.go:462-469` |
| `ImportCollections(toImport []map[string]any, deleteMissing bool) error` | Single transaction import; if `deleteMissing`, deletes all non-system collections/schema fields absent from import. | `app.go:471-478` |
| `ImportCollectionsByMarshaledJSON(rawSliceOfMaps []byte, deleteMissing bool) error` | JSON variant. | `app.go:480-482` |
| `SyncRecordTableSchema(newCollection *Collection, oldCollection *Collection) error` | Applies record table changes; called automatically on collection create/update/delete. | `app.go:484-490` |

#### Auth-related record proxy queries

| Area | Methods | Source |
|---|---|---|
| ExternalAuth | `FindAllExternalAuthsByRecord(authRecord *Record)`, `FindAllExternalAuthsByCollection(collection *Collection)`, `FindFirstExternalAuthByExpr(expr dbx.Expression)`, `DeleteAllExternalAuthsByRecord(authRecord *Record)` | `app.go:494-509` |
| MFA | `FindAllMFAsByRecord`, `FindAllMFAsByCollection`, `FindMFAById`, `DeleteAllMFAsByRecord`, `DeleteExpiredMFAs` | `app.go:513-528` |
| OTP | `FindAllOTPsByRecord`, `FindAllOTPsByCollection`, `FindOTPById`, `DeleteAllOTPsByRecord`, `DeleteExpiredOTPs` | `app.go:532-547` |
| AuthOrigin | `FindAllAuthOriginsByRecord` (DESC), `FindAllAuthOriginsByCollection` (DESC), `FindAuthOriginById`, `FindAuthOriginByRecordAndFingerprint`, `DeleteAllAuthOriginsByRecord` | `app.go:551-567` |

#### Records / access

| Method | Notes | Source |
|---|---|---|
| `RecordQuery(collectionModelOrIdentifier any) *dbx.SelectQuery` | Collection can be `*Collection`, id, or name; unknown collection yields query with cancelled context that fails on execute. | `app.go:571-576` |
| `FindRecordById(collectionModelOrIdentifier any, recordId string, optFilters ...func(q *dbx.SelectQuery) error) (*Record, error)` | Limit 1; applies optional query filters. | `app.go:578-579`, `record_query.go:211-242` |
| `FindRecordsByIds(... recordIds []string, optFilters ...) ([]*Record, error)` | `IN` ids; empty slice if none. | `app.go:581-583`, `record_query.go:246-279` |
| `FindAllRecords(collectionModelOrIdentifier any, exprs ...dbx.Expression) ([]*Record, error)` | All matching expressions or all records. | `app.go:585-600` |
| `FindFirstRecordByData(collectionModelOrIdentifier any, key string, value any) (*Record, error)` | First key/value match. | `app.go:602-604` |
| `FindRecordsByFilter(collectionModelOrIdentifier any, filter string, sort string, limit int, offset int, params ...dbx.Params) ([]*Record, error)` | Web-API filter/sort syntax; `limit <= 0` means no limit; `offset > 0` added; `sort` like `-created,title`. | `app.go:606-639`, `record_query.go:366-431` |
| `FindFirstRecordByFilter(collectionModelOrIdentifier any, filter string, params ...dbx.Params) (*Record, error)` | No match returns `sql.ErrNoRows`. | `app.go:641-655`, `record_query.go:443-458` |
| `CountRecords(collectionModelOrIdentifier any, exprs ...dbx.Expression) (int64, error)` | `count(*)`. | `app.go:657-658`, `record_query.go:461-475` |
| `FindAuthRecordByToken(token string, validTypes ...string) (*Record, error)` | JWT with required claims; optional token-type filter. | `app.go:660-666`, `record_query.go:477-503` |
| `FindAuthRecordByEmail(collectionModelOrIdentifier any, email string) (*Record, error)` | Auth collection email lookup. | `app.go:668-671` |
| `CanAccessRecord(record *Record, requestInfo *RequestInfo, accessRule *string) (bool, error)` | Superuser bypass; returns false on invalid rule/DB error. | `app.go:673-691` |
| `ExpandRecord(record *Record, expands []string, optFetchFunc ExpandFetchFunc) map[string]error` | Returns map of failed expands → error. | `app.go:693-699` |
| `ExpandRecords(records []*Record, expands []string, optFetchFunc ExpandFetchFunc) map[string]error` | Batch variant. | `app.go:701-707` |

#### All hook accessor methods (returns `*hook.Hook[T]` or `*hook.TaggedHook[T]`)

See §5 for event fields, firing conditions, tags, and built-in handler IDs/priorities.

**App/lifecycle hooks** (`tmp/pocketbase/core/app.go:713-741`):
`OnBootstrap() *Hook[BootstrapEvent]`, `OnBootstrapClear() *Hook[BootstrapEvent]`, `OnServe() *Hook[ServeEvent]`, `OnTerminate() *Hook[TerminateEvent]`, `OnBackupCreate() *Hook[BackupEvent]`, `OnBackupRestore() *Hook[BackupEvent]`.

**Model hooks** (all take `tags ...string`, return `TaggedHook`; `tmp/pocketbase/core/app.go:747-990`):
`OnModelValidate`, `OnModelCreate`, `OnModelCreateExecute`, `OnModelAfterCreateSuccess`, `OnModelAfterCreateError`, `OnModelUpdate`, `OnModelUpdateExecute`, `OnModelAfterUpdateSuccess`, `OnModelAfterUpdateError`, `OnModelDelete`, `OnModelDeleteExecute`, `OnModelAfterDeleteSuccess`, `OnModelAfterDeleteError`.
Note `OnModelUpdateExecute` is backed by private field `hooks.onModelUpdateWrite` (`base.go:993-995`; initialized at `base.go:280`).

**Record proxy hooks** (tagged by collection id/name; `tmp/pocketbase/core/app.go:996-1115`):
`OnRecordEnrich`, `OnRecordValidate`, `OnRecordCreate`, `OnRecordCreateExecute`, `OnRecordAfterCreateSuccess`, `OnRecordAfterCreateError`, `OnRecordUpdate`, `OnRecordUpdateExecute`, `OnRecordAfterUpdateSuccess`, `OnRecordAfterUpdateError`, `OnRecordDelete`, `OnRecordDeleteExecute`, `OnRecordAfterDeleteSuccess`, `OnRecordAfterDeleteError`.

**Collection proxy hooks** (tagged by collection id/name; `tmp/pocketbase/core/app.go:1118-1216`):
`OnCollectionValidate`, `OnCollectionCreate`, `OnCollectionCreateExecute`, `OnCollectionAfterCreateSuccess`, `OnCollectionAfterCreateError`, `OnCollectionUpdate`, `OnCollectionUpdateExecute`, `OnCollectionAfterUpdateSuccess`, `OnCollectionAfterUpdateError`, `OnCollectionDelete`, `OnCollectionDeleteExecute`, `OnCollectionAfterDeleteSuccess`, `OnCollectionAfterDeleteError`.

**Mailer hooks** (`tmp/pocketbase/core/app.go:1219-1271`):
`OnMailerSend() *Hook[MailerEvent]`; tagged: `OnMailerRecordAuthAlertSend`, `OnMailerRecordPasswordResetSend`, `OnMailerRecordVerificationSend`, `OnMailerRecordEmailChangeSend`, `OnMailerRecordOTPSend` (all `TaggedHook[MailerRecordEvent]`).
(Comments still say "Before" for password reset/verification but method names are as listed.)

**Internal filesystem hooks** (unexported; `app.go:1274-1285`): `onFilesystemNewWriter()`, `onFilesystemDelete()`.

**Realtime hooks** (`app.go:1288-1302`): `OnRealtimeConnectRequest`, `OnRealtimeMessageSend`, `OnRealtimeSubscribeRequest`.

**Settings hooks** (`app.go:1305-1323`): `OnSettingsListRequest`, `OnSettingsUpdateRequest`, `OnSettingsReload`.

**File hooks** (`app.go:1326-1340`): `OnFileDownloadRequest(tags ...string)`, `OnFileTokenRequest(tags ...string)`.

**Record auth API hooks** (all tagged; `app.go:1343-1476`):
`OnRecordAuthRequest`, `OnRecordAuthWithPasswordRequest`, `OnRecordAuthWithOAuth2Request`, `OnRecordAuthRefreshRequest`, `OnRecordRequestPasswordResetRequest`, `OnRecordConfirmPasswordResetRequest`, `OnRecordRequestVerificationRequest`, `OnRecordConfirmVerificationRequest`, `OnRecordRequestEmailChangeRequest`, `OnRecordConfirmEmailChangeRequest`, `OnRecordRequestOTPRequest`, `OnRecordAuthWithOTPRequest`.

**Record CRUD API hooks** (tagged; `app.go:1479-1528`):
`OnRecordsListRequest`, `OnRecordViewRequest`, `OnRecordCreateRequest`, `OnRecordUpdateRequest`, `OnRecordDeleteRequest`.

**Collection API hooks** (untagged; `app.go:1531-1567`):
`OnCollectionsListRequest`, `OnCollectionViewRequest`, `OnCollectionCreateRequest`, `OnCollectionUpdateRequest`, `OnCollectionDeleteRequest`, `OnCollectionsImportRequest`.

**Batch API hook** (untagged; `app.go:1570-1577`): `OnBatchRequest`.

### 1.3 `BaseAppConfig`, defaults and environment constants

`core.BaseAppConfig` fields (`tmp/pocketbase/core/base.go:67-78`):
`DBConnect DBConnectFunc`, `DataDir`, `EncryptionEnv`, `QueryTimeout time.Duration`, `DataMaxOpenConns`, `DataMaxIdleConns`, `AuxMaxOpenConns`, `AuxMaxIdleConns`, `IsDev`.

Defaults applied in `NewBaseApp` (`base.go:225-260`) and constants (`base.go:33-51`):

| Constant | Value |
|---|---|
| `DefaultDataMaxOpenConns` | `120` |
| `DefaultDataMaxIdleConns` | `15` |
| `DefaultAuxMaxOpenConns` | `20` |
| `DefaultAuxMaxIdleConns` | `3` |
| `DefaultQueryTimeout` | `30s` |
| `LocalStorageDirName` | `"storage"` |
| `LocalBackupsDirName` | `"backups"` |
| `LocalAutocertCacheDirName` | `".autocert_cache"` |
| `LocalNotifyDirName` | `".notify"` |
| `LocalTempDirName` | `".pb_temp_to_delete"` |
| private `lostFoundDirName` | `"lost+found"` |
| private `dataDBFilename` | `"data.db"` |
| private `auxDBFilename` | `"auxiliary.db"` |

`DefaultDBConnect` is selected by build tag:
- `!no_default_driver`: opens `modernc.org/sqlite` via `dbx.Open("sqlite", dbPath+pragmas)` (`core/db_connect.go:1-22`).
- `no_default_driver`: panics `"DBConnect config option must be set when the no_default_driver tag is used!"` (`core/db_connect_nodefaultdriver.go:1-9`).

Default settings (`core/settings_model.go:144-187`) notable values: meta appName `"Acme"`, appURL `"http://localhost:8090"`, accentColor `"#1055c9"`, sender `Support <support@example.com>`; logs MaxDays `5`, LogIP true; SMTP host `smtp.example.com`, port `587`, disabled; backups CronMaxKeep `3`; batch disabled, maxRequests 50, timeout 3; rate limits disabled with default rules (`*:auth` 2/3s, `*:create` 20/5s, `/api/batch` 3/1s, `/api/` 300/10s).

### 1.4 Exact bootstrap / clear / termination sequence

`BaseApp.Bootstrap()` (`core/base.go:474-526`), inside `OnBootstrap` hook trigger with a fallback one-off callback at end of the chain:

1. `ClearBootstrap()` (releases prior bootstrap if any).
2. `os.MkdirAll(app.DataDir(), os.ModePerm)`.
3. `initDataDB()` — open concurrent data pool then nonconcurrent data pool.
4. `initAuxDB()` — open concurrent aux pool then nonconcurrent aux pool.
5. `initLogger()` — install `slog` batch handler + ticker goroutine, flush-before-clear hook, settings-reload hook, logs cleanup cron job.
6. `RunSystemMigrations()` — `migrations` package system migrations against app DBs.
7. `ReloadCachedCollections()`.
8. `ReloadSettings()`.
9. `os.RemoveAll(dataDir/.pb_temp_to_delete)` (errors ignored).
10. After hook trigger: if `err == nil && !IsBootstrapped()`, logs warning: `"OnBootstrap hook didn't fail but the app is still not bootstrapped - maybe missing e.Next()?"` (`base.go:519-523`).

Additional built-in `OnBootstrap` hooks registered during `NewBaseApp`:
- `registerCollectionHooks`: priority `99`, runs after `e.Next()`, calls `ReloadCachedCollections`, error `failed to load collections cache: %w` (`collection_model.go:333-347`).
- `registerAutobackupHooks`: after `e.Next()`, loads/registers cron job `__pbAutoBackup__` from `Settings().Backups.Cron` (`backup.go:117-125`).
- `registerNotifyWatcherHooks`: priority `-998`, after `e.Next()` initializes fsnotify watcher on `{dataDir}/.notify` (`notify_watcher.go:29-49`).
- `pocketbase.NewWithConfig`: `OnBootstrap` hook id `pbModerncDepsCheck` (`ModerncDepsCheckHookId`): after `e.Next()`, spawns `routine.FireAndForget(checkModerncDeps(app))` which warns if linked modernc deps differ from expected sqlite `v1.64.0` / libc `v1.80.1` (`pocketbase.go:145-160`, `modernc_versions_check.go:15-87`).

`ClearBootstrap()` (`base.go:537-577`): no-op if `!IsBootstrapped()`. Triggers `OnBootstrapClear` with one-off callback that closes each unwrapped DB builder if it implements `Close() error`, nils all four builders, joins close errors. Built-in `OnBootstrapClear` hooks:
- `__pbCronStop__` (priority 999): `app.Cron().Stop()` (`base.go:1517-1524`).
- `__pbAppLoggerFlushBeforeStop__` (priority -999): flush queued logs, stop ticker/goroutine (`base.go:1665-1685`).

`PocketBase.Execute()` (`pocketbase.go:180-215`):
- If `!skipBootstrap()`, call `Bootstrap()`; return error on failure.
- Register OS signals `os.Interrupt`, `syscall.SIGTERM`; run `RootCmd.Execute()` in goroutine wrapped by `routine.SafeWrap`; wait for signal or command completion.
- Always trigger `OnTerminate` with `TerminateEvent{App: pb}` and one-off callback returning `errors.Join(e.App.ClearBootstrap(), execErr)` (so normal command exit also clears bootstrap).
- `skipBootstrap()` returns true if: already bootstrapped; `RootCmd.Find(os.Args[1:])` errors (unknown command); or any arg is `-h`, `--help`, `-v`, `--version` and the resolved command does not define that flag name/shorthand itself (`pocketbase.go:251-292`).

`Restart()` (`base.go:893-919`): errors `"restart is not supported on windows"` on Windows; triggers `OnTerminate{IsRestart:true}`; default callback clears bootstrap, defers rebootstrap on exec failure, then `execve(execPath, os.Args, os.Environ())`. `execve` = `syscall.Exec` on non-wasm (`core/syscall.go:1-12`); wasm stub (`core/syscall_wasm.go`).

---

## 2. Data Directory Layout & File Names

Created lazily by `os.MkdirAll(DataDir, os.ModePerm)` during bootstrap (`base.go:484-487`).

| Path (relative to data dir) | Kind | Notes / source |
|---|---|---|
| `data.db` | SQLite | Main DB: `_params`, `_collections`, all collection record tables/views, `_migrations` (`base.go:49`, `base.go:1329-1365`). Also WAL sidecars `data.db-wal`, `data.db-shm` managed by SQLite. |
| `auxiliary.db` | SQLite | Auxiliary DB: `_logs` and runtime/log data (`base.go:50`, `base.go:1391-1418`). Renamed from `aux` because reserved on Windows (`base.go:1392-1393`). |
| `storage/` | dir | Local record files (`LocalStorageDirName`); created on demand by `NewFilesystem` via `filesystem.NewLocal` (`base.go:812-826`, `filesystem.go:84-98`). |
| `backups/` | dir | Local backups (`LocalBackupsDirName`); each backup has zip + `.attrs` sidecar in tests (`base.go:867-880`, `backup_test.go:48-80`). |
| `.autocert_cache/` | dir | Autocert certificate cache (`serve.go:134-138`). |
| `.notify/` | dir | Cross-instance synchronization watcher dir (`notify_watcher.go:19-126`); files `settings@<random10>` / `collections@<random10>` written then removed to notify other instances. |
| `.pb_temp_to_delete/` | dir | Deleted on every bootstrap (`base.go:514`); used for temp backup zip (`backup_create.go:95-103`), restore extraction and old data dir (`backup_restore.go:68-86`, `:142-156`). |
| `lost+found` | dir | Excluded from backups/restore if present (`base.go:47`, `backup_create.go:80-86`, `backup_restore.go:60-61`). |

Backup zip root expected contents in tests: `storage`, `data.db`, `auxiliary.db` (plus e.g. `.gitignore` if present in data dir) (`backup_test.go:114-149`). Backup zip excludes defaults: `backups`, `.pb_temp_to_delete`, `.notify`, `.autocert_cache`, `lost+found` (`backup_create.go:76-86`); restore excludes `backups`, `.pb_temp_to_delete`, `.autocert_cache`, `lost+found` (`backup_restore.go:57-61`).

Generated auto backup name: `pb_backup_<snakecase(appName, max50)>_<UTC yyyymmddHHMMSS>.zip` (`backup.go:16-29`); cron auto prefix `@auto_pb_backup_` (`backup.go:43-45`). `CreateBackup` persists the zip under `e.Name` (extension not enforced) to backups FS; test shows `custom` + `custom.attrs` on local filesystem (`backup_test.go:38-64`).

Active backup guard: store key `StoreKeyActiveBackup = "@activeBackup"`; concurrent Create/Restore returns `"try again later - another backup/restore operation has already been started"` (`backup.go:12-14`, `backup_create.go:66-72`, `backup_restore.go:49-55`).

---

## 3. Database Layer

### 3.1 SQLite DSN pragmas (exact)

`core.DefaultDBConnect` (`tmp/pocketbase/core/db_connect.go:10-21`):

```
?_pragma=busy_timeout(10000)&_pragma=journal_mode(WAL)&_pragma=journal_size_limit(200000000)&_pragma=synchronous(NORMAL)&_pragma=foreign_keys(ON)&_pragma=temp_store(MEMORY)&_pragma=cache_size(-32000)&_defensive=1
```

`busy_timeout` is deliberately first so connections block on busy before WAL mode is set (`db_connect.go:11-14`). Driver is `modernc.org/sqlite` imported blank (`db_connect.go:7`, `go.mod:3` requires Go 1.27).

Additional SQL used by core:
- Periodic optimization cron `__pbDBOptimize__`, schedule `0 0 * * *`: `PRAGMA wal_checkpoint(TRUNCATE)` on data and aux nonconcurrent DBs, then `PRAGMA optimize` on data nonconcurrent (`base.go:1526-1541`).
- Logs cleanup cron `__pbLogsCleanup__`, `0 */6 * * *`: delete old logs, every ≥50,000 deleted rows `AuxVacuum()` (`VACUUM`), then `PRAGMA wal_checkpoint(TRUNCATE)` on aux (`base.go:1732-1766`).
- Backup: `VACUUM INTO {:path}` on `app.ConcurrentDB()` for `data.db` and `AuxConcurrentDB()` for `auxiliary.db`; then best-effort `PRAGMA wal_checkpoint(TRUNCATE)` on both nonconcurrent DBs (`backup_create.go:201-278`).
- Vacuum helpers execute plain `VACUUM` (`db_table.go:123-137`).

### 3.2 Connection pools

`initDataDB()` (`base.go:1329-1365`) and `initAuxDB()` (`base.go:1391-1418`) each call `DBConnect(dbPath)` **twice** (separate pools to same file):

| Pool | MaxOpen | MaxIdle | ConnMaxIdleTime | Source |
|---|---|---|---|---|
| Data concurrent | `DataMaxOpenConns` (default 120) | `DataMaxIdleConns` (default 15) | 3 min | `base.go:1332-1339` |
| Data nonconcurrent | 1 | 1 | 3 min | `base.go:1341-1348` |
| Aux concurrent | `AuxMaxOpenConns` (default 20) | `AuxMaxIdleConns` (default 3) | 3 min | `base.go:1396-1403` |
| Aux nonconcurrent | 1 | 1 | 3 min | `base.go:1405-1412` |

Each builder receives `WithContext(app.Context())` (`base.go:1336`, `:1345`, `:1400`, `:1409`).

In dev mode, both data pools set `QueryLogFunc`/`ExecLogFunc` printing `color.HiBlack("[%.2fms] %v\n", t.Milliseconds(), normalizeSQLLog(sql))`; aux pools do not get SQL log funcs here (`base.go:1350-1359`, `:1367-1389`). `normalizeSQLLog` converts `[[t.c]]`/`{{t}}`/placeholders to backticked SQL and `<nil>` to `NULL` for display only.

### 3.3 `dualDBBuilder` routing rules

`BaseApp.DB()` returns `&dualDBBuilder{concurrentDB, nonconcurrentDB}` unless both pointers are equal (transaction or unbootstrapped), in which case returns `concurrentDB` directly (`base.go:587-597`). `AuxDB()` analogous (`base.go:636-646`).

`dualDBBuilder` methods (`core/db_builder.go:19-165`):

| Operation | Routed to |
|---|---|
| `Select(...)`, `NewQuery(sql)` where trimmed SQL starts case-insensitively with `SELECT` or `WITH`, `Quote*`, `GeneratePlaceholder`, `QueryBuilder`, `Unwrap` | concurrent DB |
| `Model`, `Insert`, `Upsert`, `Update`, `Delete`, `CreateTable`, `RenameTable`, `DropTable`, `TruncateTable`, `AddColumn`, `DropColumn`, `RenameColumn`, `AlterColumn`, `AddPrimaryKey`, `DropPrimaryKey`, `AddForeignKey`, `DropForeignKey`, `CreateIndex`, `CreateUniqueIndex`, `DropIndex`, any other `NewQuery` | nonconcurrent DB |

Whitespace trimming handles ASCII and Unicode leading whitespace (`db_builder.go:154-192`). Test verifies `SELECT`/`WITH` on concurrent; DDL/DML on nonconcurrent; inside `RunInTransaction` everything goes through the same transaction builder (`base_test.go:609-683`, `:685-759`).

`contextDBBuilder` wraps every builder method to attach `WithContext(ctx)` to newly created queries; `Unwrap` is inherited from embedded builder (so `db_tx.go` sees `*dbx.Tx` through it; see test `base_test.go:130-158` and `db_context_builder.go:17-130`).

`ModelQuery(model)` SQL: `SELECT {{table}}.* FROM \`table\`` built on `ConcurrentDB`; `AuxModelQuery` on `AuxConcurrentDB`; adds `WithBuildHook` attaching `execLockRetry(app, defaultMaxLockRetries)` (`db.go:64-85`; test expected SQL `SELECT {{_collections}}.* FROM \`_collections\`` at `db_test.go:48`).

### 3.4 Query timeout and SQLite lock retries

`core/db_retry.go`:
- `defaultRetryIntervals = []int{50, 100, 150, 200, 300, 400, 500, 700, 1000}` ms; `defaultMaxLockRetries = 12` (`db_retry.go:14-18`).
- `baseLockRetry(op, maxRetries)`: starts `attempt = 1`; executes op; if err string contains `"database is locked"` or `"table is locked"` **and** `attempt <= maxRetries`, sleeps `getDefaultRetryInterval(attempt)` (array indexed directly; index 1=100ms; out-of-range/negative => last entry 1000ms), increments attempt and retries. Other errors return immediately (`db_retry.go:44-71`; tests `db_retry_test.go:11-68`).
- `execLockRetry(app, maxRetries)` (for `ModelQuery` and record queries): if query context is nil or exactly `baseAppCtx`, creates `context.WithTimeout(app.Context(), app.config.QueryTimeout)` and restores original context after; runs operation under `baseLockRetry`; any non-`sql.ErrNoRows` final error is wrapped `fmt.Errorf("%w; failed query: %s", execErr, q.SQL())` (`db_retry.go:20-42`; timeout tests `db_retry_test.go:70-132`).
- `Save`/`Delete` DB writes use `baseLockRetry` directly around INSERT/UPDATE/DELETE (`db.go:118-124`, `:247-269`, `:341-361`).

### 3.5 Transactions and `TxAppInfo`

`RunInTransaction` / `AuxRunInTransaction` call `runInTransaction` (`core/db_tx.go:25-49`):
- If the nonconcurrent builder unwraps to `*dbx.Tx`: execute `fn(app)` directly (nested transaction, no savepoint).
- If it unwraps to `*dbx.DB`: call `db.TransactionalContext(app.Context(), nil, func(tx *dbx.Tx) error { txApp = app.createTxApp(tx, isForAuxDB); return fn(txApp) })`. Behavior of `TransactionalContext` (`tmp/dbx/db.go:230-260`): `BeginTx(ctx, nil)`, commit on nil error, rollback on error, rollback+repanic on panic, joins rollback error via `dbx.Errors`.
- `createTxApp` shallow-copies `BaseApp`; for aux tx sets both `auxConcurrentDB` and `auxNonconcurrentDB` to the same context-wrapped tx; for data tx sets both data builders to same tx. Sets `txInfo = &TxAppInfo{parent: app, isForAuxDB: ...}` (`db_tx.go:51-69`).
- After `TransactionalContext` finishes, `txApp.txInfo.runAfterFuncs(txErr)` runs all callbacks registered via `OnComplete`; callback errors are joined with `txErr`. `runAfterFuncs` returns `fmt.Errorf("transaction afterFunc errors: %w", errors.Join(errs...))` if any (`db_tx.go:37-45`, `:71-112`).
- `rows affected` not used for migration counts; drivers may not support it (`base.go:1727-1731`).

Model hook transaction semantics (`db.go:138-156`, `:292-310`, `:375-393`; tests `db_tx_test.go:51-247`):
- Before/execute hooks run immediately inside tx.
- After success/error hooks are registered via `app.txInfo.OnComplete(...)` and run only after commit/rollback. If previous parent tx exists in `txInfo.parent`, event `App` is replaced with parent app; after hooks run with non-transactional app (`db_tx_test.go:170-195`).
- On rollback: `OnModelAfterCreateError` receives `Error = txErr` and model is `MarkAsNew()` reset; update/delete error similarly with txErr. On commit: corresponding `After*Success` hook event triggered.
- Hooks may start their own transactions by reassigning `e.App = txApp`; after hook sees non-transactional app and valid DB (`db_tx_test.go:249-413`).

### 3.6 Model interface, base ID, Save/Validate/Delete ordering

`core.Model` (`core/db_model.go:3-13`): `TableName() string`, `PK() any`, `LastSavedPK() any`, `IsNew() bool`, `MarkAsNew()`, `MarkAsNotNew()`.
`BaseModel` embeds `Id string` with tags `db:"id" json:"id" form:"id" xml:"id"` and `lastSavedPK string`; `IsNew() = lastSavedPK == ""`; `MarkAsNotNew()` sets `lastSavedPK = Id`; `PostScan()` calls `MarkAsNotNew()` (`db_model.go:15-59`).
Default IDs: length `15`, alphabet `"abcdefghijklmnopqrstuvwxyz0123456789"`, `DefaultIdRegex = ^\w+$`, generated via `security.PseudorandomStringWithAlphabet` (`db.go:18-29`, `:53-57`; test `db_test.go:12-29`).

Optional interfaces (`db.go:31-51`):
- `DBExporter { DBExport(app App) (map[string]any, error) }`
- `PreValidator { PreValidate(app App) error }`
- `PostValidator { PostValidate(app App) error }`

`App.Validate(model)` (`db.go:189-211`):
1. If `PreValidator`: call `PreValidate(app)`; error returned directly.
2. Trigger `OnModelValidate` with `ModelEvent{App, Type:"validate", Model}`; in default one-off handler, if `PostValidator`, call `PostValidate(e.App)` then `e.Next()`.

`App.Save(model)` chooses create if `model.IsNew()` else update (`db.go:215-221`):

**Create** (`db.go:223-315`):
1. Trigger `OnModelCreate` (pre-validation/pre-insert; handlers before `e.Next()` see new model).
2. If validations enabled (`Save`, `AuxSave`), call `e.App.Validate(e.Model)`.
3. Trigger `OnModelCreateExecute`; default handler obtains `NonconcurrentDB`/`AuxNonconcurrentDB`; if `DBExporter`, calls `DBExport`, adds `id` if absent, errors `"empty primary key is not allowed when using the DBExporter interface"` if empty, then `Insert(table, data)`; else `db.Model(model).Insert()`.
4. `e.Model.MarkAsNotNew()` after successful insert.
5. Error path: `event.Model.MarkAsNew()`, trigger `OnModelAfterCreateError` with `ModelErrorEvent{ModelEvent: event, Error: saveErr}` (App reset to original app); joins after-hook error via `errors.Join`. Return.
6. Success: if non-transactional trigger `OnModelAfterCreateSuccess`; if in tx defer to `TxInfo.OnComplete` as in §3.5.

**Update** (`db.go:317-396`):
1. Trigger `OnModelUpdate`.
2. Optional validation.
3. Trigger `OnModelUpdateExecute`; `DBExporter` path errors `"primary key change is not allowed"` if `data["id"] != LastSavedPK()`, then `UPDATE table SET ... WHERE id = LastSavedPK`; else `db.Model(model).Update()`.
4. Error path triggers `OnModelAfterUpdateError` (joins hook error); success path `OnModelAfterUpdateSuccess` immediate or deferred in tx.

**Delete** (`db.go:97-159`):
1. Trigger `OnModelDelete`.
2. Default handler checks `pk := cast.ToString(e.Model.LastSavedPK())`; if empty returns error `"the model can be deleted only if it is existing and has a non-empty primary key"`.
3. Trigger `OnModelDeleteExecute`; executes `DELETE FROM table WHERE id = pk` on nonconcurrent data/aux DB with lock retry.
4. Error path triggers `OnModelAfterDeleteError`; success `OnModelAfterDeleteSuccess` (specific note: on tx complete, if `txInfo.parent != nil`, event.App = parent; if txErr then AfterDeleteError else AfterDeleteSuccess).

`dbx.ModelQuery.Insert()` inserts all public fields (excluding empty auto-inc int PK and filled via `LastInsertId`); `Update()` updates all non-PK public fields with `WHERE pk`; `Delete()` `WHERE pk` (`tmp/dbx/model_query.go:62-174`; `tmp/dbx/builder.go:146-271`). SQL quoting for SQLite uses backticks (`tmp/dbx/builder_sqlite.go:97-113`), params `?` (`tmp/dbx/builder.go:146-149`), placeholders `{:name}`, table `{{name}}`, column `[[name]]` (`tmp/dbx/db.go:299-322`).

`DeleteOldLogs` bypasses model hooks (`log_query.go:71-83`).

### 3.7 Built-in collection/record/settings system hooks (ordering)

Collection save/delete system hooks (`core/collection_model.go`):
- `OnCollectionValidate` id `__pbCollectionSystemHook__`, priority `99` (`:274-279`).
- `OnCollectionCreate`/`OnCollectionUpdate` id `__pbCollectionSystemHook__`, priority `-99`, `onCollectionSave`: default type `base`; init default checksum id if new (`pbc_` + crc32(type+name)), set created/updated timestamps, rebuild fields list + init default fields, auth OAuth2 mapped fields cleanup, regenerate checksum id if auto and conflicts, normalize index table names (`:275-288`, `:801-845`).
- `OnCollectionCreateExecute`/`OnCollectionUpdateExecute` id `__pbCollectionSystemHook__`, priority `99`, `onCollectionSaveExecute`: defer `ReloadCachedCollections`; for update loads cached old collection and rotates `AuthToken.Secret` when `AuthRule` changes; inside transaction updates/creates view or record table, normalizes view id, calls `e.Next()` to persist `_collections` (`:289-305`, `:847-1030`).
- `OnCollectionDeleteExecute` priority `99`, `onCollectionDeleteExecute`: rejects system collections with error `[<name>] system collections cannot be deleted`; defer cache reload; unless `disableIntegrityChecks`, checks references (error `[<name>] failed to delete due to existing relation references: <names>`); inside tx deletes view/table, resaves views with changed fields for dependency check, calls `e.Next()` (`:301-305`, `:687-744`).
- `OnCollectionAfterCreateError`/`UpdateError`/`DeleteError` priority `-99`: reload cached collections and log warning on failure, then `e.Next()` (`:309-330`).
- `OnCollectionCreate`/`Update`/`Delete` proxy model hooks are mapped to `OnModel*` via `__pbCollectionSystemHook__` wrapper priority `-99` (`collection_model.go:33-272`).

Record proxy hooks (`core/record_model.go:54-385`): every model event maps to matching `OnRecord*` hook at priority `-99` (same `Type`; syncs App/Type and Error between model and record events). System record hooks:
- `OnRecordValidate` priority `99`: calls field interceptors then `onRecordValidate` which validates each collection field via `f.ValidateValue`, returns `validation.Errors` keyed by field name if any, else `e.Next()` (`record_model.go:1412-1426`, binding around `:310-327`).
- `OnRecordCreate` priority `-99`: field interceptors action create then `e.Next()`.
- `OnRecordCreateExecute` priority `99`: field interceptors then `onRecordSaveExecute` (auth tokenKey refresh on password/email change; cross-auth-collection id uniqueness check error `validation_invalid_auth_id` / `"Invalid or duplicated auth record id."`; calls `e.Next()`, normalizes unique index errors with `validators.NormalizeUniqueIndexError`) (`record_model.go:1428-1473`).
- Update execute same (priority `99`); Delete execute `onRecordDeleteExecute` resolves refs, runs tx delete then cascade deletes (`:1475-1500`); delete on view records errors `"view records cannot be deleted"` in `OnRecordDelete` system handler priority `-99` (`:360-386`).
- After create/update/delete success/error priorities `-99` call field interceptors (`record_model.go:320-385`).
- `OnRecordEnrich` is triggered by API `EnrichRecords` iteratively per record; handler can mutate `e.Record`; event has `RequestInfo` (`apis/record_helpers.go:263-354`).

Other built-in hooks/cron:
- Settings system hook id `__pbSettingsSystemHook__`: `OnModelAfterCreateSuccess("_params")` / UpdateSuccess priority `-999` runs `e.Next()` then `Settings().PostScan()` + `ReloadSettings()` if `PK()=="settings"` (`settings_model.go:33-61`); `OnModelDelete("_params")` priority -999 rejects deleting settings with `"the app params settings cannot be deleted"` (`:63-73`); `OnCollectionUpdate` priority 99 rewrites rate-limit rule labels on collection rename and saves settings (`:75-112`).
- Settings save serializes `s.settings` with deterministic JSON; if env var named `app.EncryptionEnv()` is non-empty, encrypts value with `security.Encrypt`; otherwise stores plain JSON; `id="settings"`, `created` if new, `updated` always (`settings_model.go:243-277`). Loading tries plain JSON first, then decrypts with env key; missing key/unparseable error `invalid settings db data or missing encryption key %q` (`settings_query.go:57-88`). `Settings.MarshalJSON` empties `smtp.password`, `s3.secret`, `backups.s3.secret` (and omits SMTP password) (`settings_model.go:327-351`, `:408-422`).
- Superuser system hooks (`record_model_superusers.go:18-112`): `OnRecordDelete("_superusers")` id `pbSuperusersRecordDelete` priority -99 prevents deleting last superuser with `router.NewBadRequestError("You can't delete the only existing superuser", nil)`; `OnRecordCreateExecute`/`UpdateExecute("_superusers")` id `pbSuperusersRecordSaveExec` priority -99 force `verified=true`, delete installer superuser `__pbinstaller@example.com` after non-installer create; `OnMailerRecordPasswordResetSend("_superusers")` blocks reset for installer with error `"cannot reset the password for the installer superuser"`; `OnCollectionCreateExecute`/`UpdateExecute("_superusers")` id `pbSuperusersCollectionSaveExec` priority 99 force name `_superusers`, disable OAuth2, force password auth, enable MFA when OTP enabled.
- ExternalAuth hooks (`external_auth_model.go:120-177`): `recordRefHooks` validates `collectionRef` required + auth collection (`validation_invalid_collection_id`, `validation_invalid_collection_type`) and `recordRef` required + exists (`validation_invalid_record`); provider must be in `auth.Providers`; update execute removes all external auths and refreshes tokenKey when record becomes verified.
- MFA/OTP/AuthOrigin hooks (`mfa_model.go:121-156`, `otp_model.go:119-152`, `auth_origin_model.go:110-139`): `recordRefHooks` for their collections; cron `__pbMFACleanup__` and `__pbOTPCleanup__` hourly `0 * * * *`; delete all MFAs/AuthOrigins on password hash change; delete all OTPs on tokenKey change; binds `OnRecordUpdate`/`Execute` priority 99.
- Base hooks (`base.go:1447-1553`): `OnModelAfterDeleteSuccess` id `__pbFilesManagerDelete__` priority -99 deletes storage prefix `BaseFilesPath()+"/"` asynchronously using weighted semaphore limit `PB_FILES_DELETE_MAX_WORKERS` (default 2000); `OnServe` id `__pbCronStart__` priority 999 starts cron; `OnBootstrapClear` id `__pbCronStop__` priority 999 stops cron; `__pbDBOptimize__` daily; settings/autobackup/collection/record/superuser/external/MFA/OTP/authorigin/notify hooks.
- Notify watcher hooks id `__pbNotifyWatcherSystemHook__`: bootstrap priority -998 creates watcher; terminate priority -998 closes and removes settings/collections notify files; `OnModelAfterCreateSuccess/UpdateSuccess("_params")` priority 999 notifies settings change; `OnCollectionAfterCreate/Update/DeleteSuccess` priority 999 notify collection change (`notify_watcher.go:19-126`).

### 3.8 Backup / restore exact algorithm

**Create** (`core/backup_create.go:66-288`):
- Guard active backup; trigger `OnBackupCreate` (default `Exclude` list above). Default handler:
  - If `e.Name == ""`, generate name.
  - Create temp zip at `{DataDir}/.pb_temp_to_delete/pb_backup_<random6>`.
  - During zip: track storage deletions (copy deleted file into zip before deletion unless excluded/S3); `VACUUM INTO` `data.db` copy into zip, exclude data.db/-wal/-shm; track new storage files written during backup and exclude them; `VACUUM INTO` `auxiliary.db` copy into zip, exclude aux/-wal/-shm; best-effort WAL checkpoints; walk remaining data dir with exclusions into zip (Deflate BestSpeed). DB write locks only during `VACUUM INTO`.
  - Upload zip to `NewBackupsFilesystem()` with key `e.Name`; remove temp zip; log debug `[<name>] zip archive started/completed`.

**Restore** (`core/backup_restore.go:49-192`):
- Guard active backup; Windows error `"restore is not supported on Windows"`; trigger `OnBackupRestore` with default excludes.
- Default handler: ensure `.pb_temp_to_delete`; open backups FS; if name missing error `missing or invalid backup file %q to restore`; extract to `.pb_temp_to_delete/pb_restore_<random8>` (S3 downloads blob to temp zip first); require extracted `data.db` else `data.db file is missing or invalid: %w`.
- Inside data+aux transactions: move current data dir contents (excluding list) to `.pb_temp_to_delete/old_pb_data_<random8>`, move extracted contents into data dir. Then `e.App.Restart()`; on restart error revert dirs (panic if revert fails) and return `failed to restart the app process: %w`. If success, process replaced; next bootstrap deletes `.pb_temp_to_delete`.

### 3.9 Logging pipeline (aux DB)

`initLogger()` (`core/base.go:1576-1769`):
- `logger.NewBatchHandler` with `Level = getLoggerMinLevel(app)`: dev => `-99999`, else `Settings().Logs.MinLevel`; `BatchSize: 200`.
- `BeforeAddFunc`: in dev prints log; if level < settings min returns false; when not stopped resets 3-second flush ticker; returns `settings.Logs.MaxDays > 0` (disabled retention => don't persist).
- `WriteFunc`: if context has `logger.BlockKey=true` runs write synchronously; otherwise `routine.FireAndForget`; writes logs in one `AuxRunInTransaction`, inserting `Log` models into `_logs` with random 15-char id, level int, message, data, created parsed.
- Ticker goroutine calls `WriteAll` every 3s.
- `OnBootstrapClear` priority -999 flushes queued logs (`BlockKey = !isAuxTx`), sets stopped, stops ticker, closes loop.
- `OnSettingsReload` priority -999 after `e.Next()` updates batch handler level, deletes logs where `created <= now - MaxDays days OR level < MinLevel`, and if `MaxDays == 0` runs `AuxVacuum()`.
- Cron `__pbLogsCleanup__` every 6h deletes old logs and vacuums after 50,000 deletions.

---

## 4. Migrations System

### 4.1 `_migrations` table (in `data.db`)

`DefaultMigrationsTable = "_migrations"` (`core/migrations_runner.go:17`). Created by `initMigrationsTable()` on `app.DB()` (`runner.go:246-263`):

```sql
CREATE TABLE IF NOT EXISTS {{_migrations}} (file VARCHAR(255) PRIMARY KEY NOT NULL, applied INTEGER NOT NULL)
```

`saveAppliedMigration` inserts `file` and `applied = time.Now().UnixMicro()` (`:277-284`). `saveRevertedMigration` deletes by `file` (`:286-290`). `isMigrationApplied` checks `SELECT (1) FROM _migrations WHERE file = {:file} LIMIT 1` (`:265-275`). `lastAppliedMigrations(limit)` SQL conditions (`:292-317`):

- `NOT (applied IS NULL)` (from `dbx.Not(dbx.HashExp{"applied": nil})`)
- `file IN <current migration list files>`
- `ORDER BY substr(applied||'0000000000000000', 0, 17) DESC, file DESC`
- `LIMIT <limit>`

`RemoveMissingAppliedMigrations` executes `DELETE FROM _migrations WHERE NOT (file IN <loaded files>)` via `app.DB().Delete(...)` (`:229-244`). (If loaded list is empty, `dbx.NotIn`/HashExp slice semantics produce an empty NOT expression, i.e. deletes all rows — see `tmp/dbx/expression.go:175-224`.)

### 4.2 `Migration` and `MigrationsList`

`core.Migration` fields (`core/migrations_list.go:9-14`): `Up func(txApp App) error`, `Down func(txApp App) error`, `File string`, `ReapplyCondition func(txApp App, runner *MigrationsRunner, fileName string) (bool, error)`.

`MigrationsList` (`migrations_list.go:16-83`):
- Holds `list []*Migration`.
- `Item(index)`, `Items()`.
- `Copy(list)` calls `Register(item.Up, item.Down, item.File)` (drops ReapplyCondition).
- `Add(m)`: if `m.File == ""` sets from `runtime.Caller(1)` basename; appends; stable-sorts by `File` ascending.
- `Register(up, down, optFilename...)`: filename explicit or runtime caller basename; appends; stable-sorts by `File` ascending.
- Test shows lexicographic ordering and duplicate filenames allowed (`migrations_list_test.go:9-47`).

Globals `core.AppMigrations` and `core.SystemMigrations` (`migrations_runner.go:14-15`). Package `migrations` exposes helper `Register(up, down, optFilename...)` delegating to `AppMigrations.Register` (`tmp/pocketbase/migrations/1640988000_init.go:12-27`). System migrations register in `init()` functions.

### 4.3 Runner operations (exact order / messages)

`NewMigrationsRunner(app, list)` sets table `_migrations` (`runner.go:27-34`).

`Run(args ...string)` (`runner.go:36-117`):
1. `initMigrationsTable()`.
2. `cmd = "up"` default or `args[0]`.
3. `"up"`: `Up()`; no applied → print green `No new migrations to apply.`; else print `Applied <file>` per file. Return nil.
4. `"down"`: default count 1; if `args[1]` parse int (cast.ToInt), negative → `len(list.Items())`. Compute names via `lastAppliedMigrations(count)`; print prompt `"\n%v\nDo you really want to revert the last %d applied migration(s)?"` with names newline-joined; `YesNoPrompt(..., false)`. If declined print `The command has been cancelled` and return nil. Call `Down(count)`; none → `No migrations to revert.`; else `Reverted <file>` per file. Return nil.
5. `"history-sync"`: `RemoveMissingAppliedMigrations()`; print `The _migrations table was synced with the available migrations.` Return nil.
6. default: return error `unsupported command: %q`.

`Up()` (`runner.go:119-173`):
- `initMigrationsTable`; applied list.
- Wrap in `app.AuxRunInTransaction` + nested `txApp.RunInTransaction` (both data and aux in transaction).
- For each migration in sorted list:
  - If already applied: if `ReapplyCondition == nil` skip; else call condition; on error return; if false skip; if true delete existing history row (`saveRevertedMigration`).
  - If `m.Up != nil`, call `m.Up(txApp)`; error wrapped `failed to apply migration <file>: %w`.
  - Insert applied row; error wrapped `failed to save applied migration info for <file>: %w`.
  - Append file to returned list. (Even migrations with nil Up are recorded applied.)
- Return applied, nil.

`Down(toRevertCount)` (`runner.go:175-227`):
- `initMigrationsTable`; `lastAppliedMigrations(toRevertCount)`; wrap in both transactions.
- For each name (most recently applied first): find matching migration in list; stop if remaining count reached; if `m.Down != nil`, call it; error wrapped `failed to revert migration <file>: %w`; delete history row; append reverted. Note iteration does not `break` out of inner list loop after matching but file names unique normally; count guard exits.
- Return reverted names.

Tests verify out-of-order applied history, reapply condition, down reverts in applied time order and ignores history entries from other lists (`migrations_runner_test.go:14-200`).

### 4.4 System migrations shipped in `migrations/`

| File | Purpose | Source |
|---|---|---|
| `1640988000_init.go` | System migration (auto filename from caller). Creates `_params`, `_collections` (exact SQL below), plus collection rows `_mfas`, `_otps`, `_externalAuths`, `_authOrigins`, `_superusers`, `users`. Down drops `users`, `_superusers`, `_mfas`, `_otps`, `_authOrigins`, `_params`, `_collections`. | `tmp/pocketbase/migrations/1640988000_init.go:29-347` |
| `1640988000_aux_init.go` | Creates `_logs` table and indexes on aux DB; Down drops `_logs`; `ReapplyCondition` re-runs only if `AuxHasTable("_logs")` false. | `tmp/pocketbase/migrations/1640988000_aux_init.go:7-35` |
| `1717233556_v0.23_migrate.go` | One-time upgrade from pre-0.23: skips if `_mfas` and `_authOrigins` tables exist; migrates old `_params` settings, collections schema/options/fields, `_admins` → `_superusers`, externalAuths, creates MFA/OTP/AuthOrigin collections, removes `logs.db`. Down nil. | `tmp/pocketbase/migrations/1717233556_v0.23_migrate.go:19-69`, `:282-...` |
| `1717233557_v0.23_migrate2.go` | `CREATE INDEX IF NOT EXISTS idx__collections_type on {{_collections}} ([[type]])`; resets DeleteRule nil for `_mfas`, `_otps`. Down nil. | `tmp/pocketbase/migrations/1717233557_v0.23_migrate2.go:9-34` |
| `1717233558_v0.23_migrate3.go` | Normalizes system collection IDs (`pbc_<crc32(type+name)>`) and system field IDs (`<type><crc32(name)>`), updates relation/ref rows and cache. Down nil. | `tmp/pocketbase/migrations/1717233558_v0.23_migrate3.go:13-144` |
| `1717233559_v0.23_migrate4.go` | Adds hidden system `sentTo` text field to `_otps` if missing. Down nil. | `tmp/pocketbase/migrations/1717233559_v0.23_migrate4.go:9-29` |
| `1763020353_update_default_auth_alert_templates.go` | Updates auth collections' `AuthAlert.EmailTemplate.Body` from old fixed template to current default; Down restores old. | `tmp/pocketbase/migrations/1763020353_update_default_auth_alert_templates.go:7-61` |
| `1778828400_normalize_indexes.go` | For each non-system non-view collection compares sqlite_master indexes with collection.Indexes, drops/re-adds missing indexes (skipping auth unique tokenKey/email duplicates), appends normalized missing indexes to collection and resaves. Down nil. | `tmp/pocketbase/migrations/1778828400_normalize_indexes.go:13-119` |

Exact initial SQL (`1640988000_init.go:37-59`, `:107-118`):

```sql
CREATE TABLE {{_collections}} (
    [[id]]         TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
    [[system]]     BOOLEAN DEFAULT FALSE NOT NULL,
    [[type]]       TEXT DEFAULT "base" NOT NULL,
    [[name]]       TEXT UNIQUE NOT NULL,
    [[fields]]     JSON DEFAULT "[]" NOT NULL,
    [[indexes]]    JSON DEFAULT "[]" NOT NULL,
    [[listRule]]   TEXT DEFAULT NULL,
    [[viewRule]]   TEXT DEFAULT NULL,
    [[createRule]] TEXT DEFAULT NULL,
    [[updateRule]] TEXT DEFAULT NULL,
    [[deleteRule]] TEXT DEFAULT NULL,
    [[options]]    JSON DEFAULT "{}" NOT NULL,
    [[created]]    TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
    [[updated]]    TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx__collections_type on {{_collections}} ([[type]]);

CREATE TABLE {{_params}} (
    [[id]]      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
    [[value]]   JSON DEFAULT NULL,
    [[created]] TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL,
    [[updated]] TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
```

Exact aux logs SQL (`1640988000_aux_init.go:10-22`):

```sql
CREATE TABLE IF NOT EXISTS {{_logs}} (
    [[id]]      TEXT PRIMARY KEY DEFAULT ('r'||lower(hex(randomblob(7)))) NOT NULL,
    [[level]]   INTEGER DEFAULT 0 NOT NULL,
    [[message]] TEXT DEFAULT "" NOT NULL,
    [[data]]    JSON DEFAULT "{}" NOT NULL,
    [[created]] TEXT DEFAULT (strftime('%Y-%m-%d %H:%M:%fZ')) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_logs_level on {{_logs}} ([[level]]);
CREATE INDEX IF NOT EXISTS idx_logs_message on {{_logs}} ([[message]]);
CREATE INDEX IF NOT EXISTS idx_logs_created_hour on {{_logs}} (strftime('%Y-%m-%d %H:00:00', [[created]]));
```

System collection definitions created by `init` migration (`1640988000_init.go:120-347`):
- `_mfas` system base collection, fields `collectionRef` (text required system), `recordRef` (text required system), `method` (text required system), `created`/`updated` autodate system; index `idx_mfas_collectionRef_recordRef` non-unique on `(collectionRef,recordRef)`; list/view rules `@request.auth.id != '' && recordRef = @request.auth.id && collectionRef = @request.auth.collectionId`.
- `_otps` system base collection, fields `collectionRef`, `recordRef`, `password` (password system hidden required cost 8), `sentTo` (text system hidden), `created`/`updated`; index `idx_otps_collectionRef_recordRef` on `(collectionRef,recordRef)`; list/view owner rule same.
- `_externalAuths` system base collection, fields `collectionRef`, `recordRef`, `provider`, `providerId` all text required system, `created`/`updated`; indexes `idx_externalAuths_record_provider` unique `(collectionRef,recordRef,provider)` and `idx_externalAuths_collection_provider` unique `(collectionRef,provider,providerId)`; list/view/delete owner rule same.
- `_authOrigins` system base collection, fields `collectionRef`, `recordRef`, `fingerprint` text required system, `created`/`updated`; unique index `idx_authOrigins_unique_pairs` on `(collectionRef,recordRef,fingerprint)`; list/view/delete owner rule.
- `_superusers` system auth collection; `email` system required; `created`/`updated`; `AuthToken.Duration = 86400`; down drops table.
- `users` auth collection id `_pb_users_auth_`; rules list/view/update/delete `id = @request.auth.id`, create `""`; fields `name` text max 255, `avatar` file maxSelect 1 mime types jpeg/png/svg/gif/webp, `created`/`updated`; OAuth2 mapped name=`name`, avatarURL=`avatar`.

Built-in **app** collection record tables are generated from `_collections` schema, not static migrations; initial rows above create their tables via `txApp.Save(col)` in the migration transaction.

### 4.5 `migratecmd` plugin

`plugins/migratecmd` (`tmp/pocketbase/plugins/migratecmd/migratecmd.go:32-89`):
- `Config`: `Dir string`, `Automigrate bool`, `TemplateLang string`.
- `TemplateLang` defaults to `TemplateLangGo = "go"`; `TemplateLangJS = "js"` (`templates.go:16-18`).
- Default `Dir`: if JS → `filepath.Join(DataDir(), "../pb_migrations")`; if Go → `filepath.Join(DataDir(), "../migrations")` (`migratecmd.go:64-74`).
- `Register(app, rootCmd, config) error`: constructs plugin, adds command if `rootCmd != nil`, and if `Automigrate` binds `p.automigrateOnCollectionChange` to `OnCollectionCreateRequest`, `OnCollectionUpdateRequest`, `OnCollectionDeleteRequest` (`:61-88`).
- `MustRegister` panics on `Register` error (`:54-58`).
- CLI dispatch (`:96-144`): `migrate create <name>` → `migrateCreateHandler("", args[1:], true)`; `migrate collections` → `migrateCollectionsHandler(args[1:], true)`; everything else → runner over copy of `SystemMigrations` + `AppMigrations` with `runner.Run(args...)`. Long help text lists `up`, `down [number]`, `create name`, `collections`, `history-sync`; `ValidArgs` only includes `up`, `down`, `create`, `collections` (`:97-110`).
- `migrateCreateHandler` (`:146-194`): requires `args[0]` else error `missing migration file name`; filename `fmt.Sprintf("%d_%s.%s", time.Now().Unix(), inflector.Snakecase(name), TemplateLang)`; prompts `Do you really want to create migration %q?` default false → `The command has been cancelled`; chooses template (JS or Go blank); `os.MkdirAll(dir, os.ModePerm)`; writes mode `0644`; interactive prints `Successfully created file %q`; returns filename.
- `migrateCollectionsHandler` (`:196-218`): prepends `"collections_snapshot"` to args, loads all collections ordered `created ASC`, builds JS/Go snapshot template, calls create handler. Effective generated filename `<unix>_collections_snapshot.<lang>`.
- Automigrate (`automigrate.go:16-106`): bound to collection **request** hooks; captures old collection via `FindCollectionByNameOrId(e.Collection.Id)` if not new; calls `e.Next()`; loads new collection allowing `sql.ErrNoRows`; strips `OAuth2.Providers` from old/new auth collections; builds JS/Go diff template; `ErrEmptyTemplate` → no-op nil; action name `deleted_<name>` / `created_<name>` / `updated_<oldName>` with `normalizeCollectionName` appending `_` if name ends with `test` case-insensitively; filename `<unix>_<action>.<lang>`; inside `RunInTransaction`: insert `_migrations` row `{file: name, applied: time.Now().UnixMicro()}`, `MkdirAll(dir)`, write file mode `0644`. Errors: `failed to resolve template: %w`, `failed to create migration dir: %w`, `failed to save automigrate file: %w`.
- Templates (`templates.go`):
  - JS blank (`:32-41`): prefix `/// <reference path="../pb_data/types.d.ts" />` + `migrate((app) => { ... }, (app) => { ... })`.
  - JS snapshot (`:43-72`): embeds collection maps (created/updated and oauth2.providers removed) and calls `app.importCollections(snapshot, false)`; down returns null.
  - JS create (`:74-101`): `new Collection({...})` + `app.save(collection)`; down finds by id and `app.delete`.
  - JS delete (`:103-130`): reverse.
  - JS diff (`:132-295`): updates collection non-field diff with `unmarshal(...)`, removes/adds fields with `fields.removeById`/`fields.addAt(i, new Field(...))`, modified fields; test fixtures confirm exact output format (`migratecmd_test.go:17-...`, `:910-1304`).
  - Go blank (`:301-323`): `package <basename(dir)>`, imports core + `m "ganigeorgiev.com/pocketbase/pocketbase/migrations"`, `m.Register(up, down)`.
  - Go snapshot (`:325-366`): `jsonData := \`...\`` + `app.ImportCollectionsByMarshaledJSON([]byte(jsonData), false)`; down nil.
  - Go create/delete/diff (`:368-...`): analogous using `encoding/json/v2` `json.Unmarshal` into `&core.Collection{}` and `app.Save/app.Delete`.
- Automigrate tests confirm filename contains `_updated_test123.<lang>`, single generated file, and no file when only OAuth2 providers/secrets changed (`migratecmd_test.go:1272-1304`, `:1306-1368`).

---

## 5. Hook System

### 5.1 `Handler`, `Hook`, `Event` semantics

`tools/hook/hook.go`:
- `Handler[T] { Func func(T) error; Id string; Priority int }` (`:10-32`).
- `Hook[T]` concurrency-safe (`sync.RWMutex`) slice of handlers (`:54-57`).
- `Bind(handler)` (`:65-104`):
  - Empty `Id` → generates 20-char pseudorandom `security.PseudorandomString(20)` and re-rolls until unique in this hook.
  - Non-empty Id matching existing handler → replaces that handler in place; otherwise append.
  - Then **stable-sorts all handlers by `Priority` ascending** (lower number executes earlier; equal priority preserves registration order — including replacement keeps slot/order relative to others with equal priority).
  - Returns final handler Id.
- `BindFunc(fn)` binds `Handler{Func: fn}` (empty id, Priority 0) (`:111-113`).
- `Unbind(ids...)` removes first matching handler per id; unknown ids no-op (`:116-128`). `UnbindAll()` clears (`:131-136`). `Length()` (`:139-144`).
- `Trigger(event, oneOffHandlerFuncs...)` (`:153-174`):
  - Snapshots handler `Func`s plus one-off funcs appended at end (so one-offs execute after all registered handlers).
  - `event.setNextFunc(nil)` resets reused event chain.
  - Builds chain backwards so calling `event.Next()` invokes handlers in order; if a handler returns without calling `Next()`, later handlers (and one-off callback) are skipped. Error returned by a handler is returned by the `Next()` that invoked it and propagates to `Trigger` return unless swallowed; a handler may call `Next()` first and then return an error (test `hook_test.go:31-49` shows chain continues, final error returned? Test ignores Trigger result there; `TestHookTriggerErrorPropagation` verifies error returned).
- `Event` (`tools/hook/event.go:25-48`): fields `next func() error` (private), `Extra map[string]any`; `Next()` calls `next` if non-nil else returns nil. Events may be reused; `Trigger` resets next.

Test expected sequences (`hook_test.go:8-51`): priorities ascending, stable order among equal, replacement by Id, one-off appended, skipping chain when no Next.

### 5.2 Tagged hooks

`tools/hook/tagged.go:20-84`:
- `NewTaggedHook(mainHook, tags...)` wraps the same underlying `*Hook[T]`; all tagged instances share the main hook list.
- `CanTriggerOn(eventTags)` returns true if wrapper `tags` empty (match all); else true if any event tag equals any wrapper tag (exact string equality, case-sensitive via `list.ExistInSlice`).
- `Bind` wraps handler func: if `CanTriggerOn(e.Tags())` true calls original; else directly `e.Next()` (handler skipped).
- `BindFunc` same wrapping via mainHook.BindFunc.
- `Unbind`/`UnbindAll`/`Length` not overridden on TaggedHook? `TaggedHook` embeds `mainHook[T]` which embeds `*Hook[T]`, so it exposes `Unbind`/`UnbindAll`/`Length` and `Bind`/`BindFunc` overridden (`tagged.go:16-33`, `hook_test.go`, `tagged_test.go`).

Event tag implementations (`core/events.go`):
- `HookTagger { HookTags() []string }`.
- `baseModelEventData.Tags()` (`:25-39`): nil if Model nil; else if Model implements `HookTagger` use `HookTags()`, else `[]string{Model.TableName()}`. `Record.HookTags()` returns `[]string{collection.Name, collection.Id}` (`record_model.go:585-588`); `Collection.TableName()` = `"_collections"`, `Record.TableName()` = collection name, `Log.TableName()` = `"_logs"`.
- `baseRecordEventData.Tags()` (`:43-53`): `Record.HookTags()` or nil.
- `baseCollectionEventData.Tags()` (`:57-80`): collection Id then Name (non-empty only); used by collection events, record CRUD request events, OAuth request events, FileDownloadRequest, etc.
- Test sequence confirms wrapper with priority -2 and tag `b2` runs before untagged priority -1; untagged TaggedHook matches all; events matching multiple tags trigger each handler once (`tagged_test.go:17-83`).

### 5.3 Event payload catalog

Common embedding:
- `hook.Event { Extra map[string]any }` (so all events have `Next()` and `Extra`; fields below omit hook.Event).
- Request-event based structs embed `*RequestEvent` (which itself embeds `router.Event`). `RequestEvent` fields/methods in §6.3.
- `ModelEventTypeCreate = "create"`, `Update = "update"`, `Delete = "delete"`, `Validate = "validate"` (`events.go:221-226`).

#### App / infrastructure events (`core/events.go:86-215`)

| Event | Hook method(s) | Struct fields | When fired |
|---|---|---|---|
| `BootstrapEvent` | `OnBootstrap`, `OnBootstrapClear` | `App App` | Bootstrap start (triggered around default init); ClearBootstrap start (triggered around default cleanup) (`base.go:474-517`, `:537-577`). |
| `TerminateEvent` | `OnTerminate` | `App App`; `IsRestart bool` | On OS signal/command exit (Execute always fires), or `Restart()` fires with `IsRestart=true` before exec (`pocketbase.go:180-215`, `base.go:893-919`). |
| `BackupEvent` | `OnBackupCreate`, `OnBackupRestore` | `App App`; `Name string`; `Exclude []string` | CreateBackup/RestoreBackup around default operation (`backup_create.go:66-132`, `backup_restore.go:49-192`). |
| `ServeEvent` | `OnServe` | `App App`; `Router *router.Router[*RequestEvent]`; `Server *http.Server`; `CertManager *autocert.Manager`; `Listener net.Listener`; `InstallerFunc func(app App, systemSuperuser *Record, baseURL string) error`; `UIExtensions []UIExtension`; `StartBannerFunc func(baseURL string)` | `apis.Serve` after migrations/router creation, before blocking server; default callback builds mux, binds listener, starts installer goroutine (`serve.go:209-272`). |
| `UIExtension` | (in ServeEvent.UIExtensions) | `Name string`; `FS fs.FS` | UI extension served at `/_/extensions/{name}/*` (`events.go:147-155`; comment). |
| `MailerEvent` | `OnMailerSend` | `App App`; `Mailer mailer.Mailer`; `Message *mailer.Message` | Inside mail client's internal `OnSend` hook when `Mail.Send(msg)` called; default handler after `e.Next()` prints mail in dev, sends via `e.Mailer` if replaced, else `e.Next()` executes actual send (`base.go:735-801`). |
| `MailerRecordEvent` | `OnMailerRecordAuthAlertSend`, `OnMailerRecordPasswordResetSend`, `OnMailerRecordVerificationSend`, `OnMailerRecordEmailChangeSend`, `OnMailerRecordOTPSend` | embedded `MailerEvent`; `Record *Record`; `Meta map[string]any` | In `mails.SendRecord*` before calling `e.Mailer.Send(e.Message)` (`mails/record.go:14-242`). Tagged by record tags. |
| `FilesystemNewWriterEvent` | internal `onFilesystemNewWriter` | `App App`; `*filesystem.NewWriterEvent` (`Filesystem *System`, `FileKey string`, `Options *blob.WriterOptions`, `Writer filled after e.Next()`) | `NewFilesystem()` attaches to FS `OnNewWriter` only if app hook has handlers (`base.go:834-857`, `filesystem.go:40-52`). |
| `FilesystemDeleteEvent` | internal `onFilesystemDelete` | `App App`; `*filesystem.DeleteEvent` (`Filesystem *System`, `FileKey string`) | `NewFilesystem()` attaches to FS `OnDelete` only if handlers exist (`base.go:833-844`, `filesystem.go:40-44`). |

#### Model / Record / Collection model events (`events.go:25-80`, `:228-405`)

| Event | Hook methods | Struct fields |
|---|---|---|
| `ModelEvent` | `OnModelValidate`, `OnModelCreate`, `OnModelCreateExecute`, `OnModelAfterCreateSuccess`, `OnModelUpdate`, `OnModelUpdateExecute`, `OnModelAfterUpdateSuccess`, `OnModelDelete`, `OnModelDeleteExecute`, `OnModelAfterDeleteSuccess` | `App App`; `Model Model`; `Type string` (`create/update/delete/validate`) |
| `ModelErrorEvent` | `OnModelAfterCreateError`, `OnModelAfterUpdateError`, `OnModelAfterDeleteError` | `Error error`; embedded `ModelEvent` |
| `RecordEvent` | `OnRecordValidate`, `OnRecordCreate`, `OnRecordCreateExecute`, `OnRecordAfterCreateSuccess`, `OnRecordUpdate`, `OnRecordUpdateExecute`, `OnRecordAfterUpdateSuccess`, `OnRecordDelete`, `OnRecordDeleteExecute`, `OnRecordAfterDeleteSuccess` | `App App`; `Record *Record`; `Type string` |
| `RecordErrorEvent` | `OnRecordAfterCreateError`, `OnRecordAfterUpdateError`, `OnRecordAfterDeleteError` | `Error error`; embedded `RecordEvent` |
| `CollectionEvent` | `OnCollectionValidate`, `OnCollectionCreate`, `OnCollectionCreateExecute`, `OnCollectionAfterCreateSuccess`, `OnCollectionUpdate`, `OnCollectionUpdateExecute`, `OnCollectionAfterUpdateSuccess`, `OnCollectionDelete`, `OnCollectionDeleteExecute`, `OnCollectionAfterDeleteSuccess` | `App App`; `Collection *Collection`; `Type string` |
| `CollectionErrorEvent` | `OnCollectionAfterCreateError`, `OnCollectionAfterUpdateError`, `OnCollectionAfterDeleteError` | `Error error`; embedded `CollectionEvent` |

Firing semantics:
- `OnModel*` fire inside `App.Save`/`App.SaveNoValidate`/`App.Delete`/`App.Validate` as detailed §3.6.
- `OnRecord*`/`OnCollection*` are proxy triggers inside the model hook chain (priority -99 wrapper): only fire for model of type `*Record`/`RecordProxy` or `*Collection` respectively; they receive synced `App`, `Type`, record/collection/error (`events.go:268-400`; `record_model.go:56-385`; `collection_model.go:33-272`). `RecordProxy` wrappers (OTP, MFA, ExternalAuth, AuthOrigin) convert to `ProxyRecord()` for `RecordEvent`.
- `OnModelCreate` etc. before `e.Next()` runs before validation and INSERT; after `e.Next()` runs after validation and INSERT (still before success/error hook, and before tx commit if transactional) (`app.go:760-990` docs; `db.go:229-278`).
- `OnModelUpdate` doc in app.go has typo "create"; implementation uses update (`db.go:317-396`).
- In-tx After* hooks are delayed to transaction completion; error after hooks receive tx error; `After*Success` only on commit (`db.go:138-156`, `:292-310`, `:375-393`; `db_tx_test.go`). `Save` failure triggers `After*Error` immediately with the save error (unless tx rollback path).
- `OnRecordEnrich` is not a model hook; fired per record by `apis.EnrichRecords` before response serialization / expansion / realtime enrichment; event `App`, `Record`, `RequestInfo` (`events.go:526-532`; `apis/record_helpers.go:263-354`). Note handler must call `e.Next()` to proceed (for enrich, default fallback does finalizer after all records; test docs in app.go:996-1018).
- `OnCollection*` fire around `App.Save`/`Delete` of Collection; built-in normalization system hooks at priorities noted §3.7; on `OnCollectionValidate` system validation runs priority 99; cache reload on execute/error hooks.
- Tagged hook matching uses tags as in §5.2.

#### API event payloads (`events.go:406-645`, `event_request_batch.go:10-33`)

| Event | Hook method | Struct fields / notes | When fired |
|---|---|---|---|
| `FileTokenRequestEvent` | `OnFileTokenRequest(tags...)` | `*RequestEvent`; `Record *Record`; `Token string` | API auth file token request (`apis/file.go:78`). |
| `FileDownloadRequestEvent` | `OnFileDownloadRequest(tags...)` | `*RequestEvent`; `Collection *Collection`; `Record *Record`; `FileField *FileField`; `ServedPath string`; `ServedName string`; `ThumbError error` | API file download before response (`apis/file.go:207`). |
| `CollectionsListRequestEvent` | `OnCollectionsListRequest` | `*RequestEvent`; `Collections []*Collection`; `Result *search.Result` | Collections list endpoint after query, before JSON (`apis/collection.go:54`). |
| `CollectionsImportRequestEvent` | `OnCollectionsImportRequest` | `*RequestEvent`; `CollectionsData []map[string]any`; `DeleteMissing bool` | Collections import endpoint (`apis/collection_import.go:29`). |
| `CollectionRequestEvent` | `OnCollectionViewRequest`, `OnCollectionCreateRequest`, `OnCollectionUpdateRequest`, `OnCollectionDeleteRequest` | `*RequestEvent`; `Collection *Collection` | Respective collection API endpoints before action (`apis/collection.go:71,100,132,160`). |
| `RealtimeConnectRequestEvent` | `OnRealtimeConnectRequest` | `*RequestEvent`; `Client subscriptions.Client`; `IdleTimeout time.Duration` (default 5m); `MaxTimeout time.Duration` (default 30m) | SSE connection establishment before streaming (`apis/realtime.go:77`; defaults documented `events.go:462-486`). |
| `RealtimeMessageEvent` | `OnRealtimeMessageSend` | `*RequestEvent`; `Client`; `Message *subscriptions.Message` | Each SSE message sent (`apis/realtime.go:94,139`). |
| `RealtimeSubscribeRequestEvent` | `OnRealtimeSubscribeRequest` | `*RequestEvent`; `Client`; `Subscriptions []string` | Realtime subscribe update request (`apis/realtime.go:215`). |
| `RecordsListRequestEvent` | `OnRecordsListRequest(tags...)` | `*RequestEvent`; `Collection`; `Records []*Record`; `Result *search.Result` | Record list endpoint after search before enrich/JSON (`apis/record_crud.go:99`). |
| `RecordRequestEvent` | `OnRecordViewRequest`, `OnRecordCreateRequest`, `OnRecordUpdateRequest`, `OnRecordDeleteRequest` (all tags) | `*RequestEvent`; `Collection *Collection`; `Record *Record` | Record view/create/update/delete API before response/action (`apis/record_crud.go:198,346,485,592`). |
| `RecordEnrichEvent` | `OnRecordEnrich(tags...)` | `App App`; `Record *Record`; `RequestInfo *RequestInfo` | Per record during enrichment (`events.go:526-532`, `apis/record_helpers.go:315-354`). |
| `RecordCreateOTPRequestEvent` | `OnRecordRequestOTPRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` (may be nil if no match); `Password string` | Request OTP auth endpoint (`apis/record_auth_otp_request.go:50`). |
| `RecordAuthWithOTPRequestEvent` | `OnRecordAuthWithOTPRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record`; `OTP *OTP` | Auth with OTP endpoint (`apis/record_auth_with_otp.go:67`). |
| `RecordAuthRequestEvent` | `OnRecordAuthRequest(tags...)` | `*RequestEvent`; `Collection`; `Record`; `Token string`; `Meta any`; `AuthMethod string` | Each successful auth request via helper (`apis/record_helpers.go:71`, called by sign-in/refresh/etc.; tests count `OnRecordAuthRequest`). |
| `RecordAuthWithPasswordRequestEvent` | `OnRecordAuthWithPasswordRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` (nil if no match); `Identity string`; `IdentityField string`; `Password string` | Password sign-in endpoint (`apis/record_auth_with_password.go:86`). |
| `RecordAuthWithOAuth2RequestEvent` | `OnRecordAuthWithOAuth2Request(tags...)` | `*RequestEvent`; `Collection`; `ProviderName string`; `ProviderClient auth.Provider`; `Record *Record`; `OAuth2User *auth.AuthUser`; `CreateData map[string]any`; `IsNewRecord bool` | OAuth2 sign-in/up after token exchange before linking (`apis/record_auth_with_oauth2.go:154`). |
| `RecordAuthRefreshRequestEvent` | `OnRecordAuthRefreshRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` | Auth refresh before generating new auth token (`apis/record_auth_refresh.go:20`). |
| `RecordRequestPasswordResetRequestEvent` | `OnRecordRequestPasswordResetRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` | Request password reset (`apis/record_auth_password_reset_request.go:53`). |
| `RecordConfirmPasswordResetRequestEvent` | `OnRecordConfirmPasswordResetRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` | Confirm password reset (`apis/record_auth_password_reset_confirm.go:39`). |
| `RecordRequestVerificationRequestEvent` | `OnRecordRequestVerificationRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` | Request verification (`apis/record_auth_verification_request.go:53`). |
| `RecordConfirmVerificationRequestEvent` | `OnRecordConfirmVerificationRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record` | Confirm verification (`apis/record_auth_verification_confirm.go:44`). |
| `RecordRequestEmailChangeRequestEvent` | `OnRecordRequestEmailChangeRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record`; `NewEmail string` | Request email change (`apis/record_auth_email_change_request.go:41`). |
| `RecordConfirmEmailChangeRequestEvent` | `OnRecordConfirmEmailChangeRequest(tags...)` | `*RequestEvent`; `Collection`; `Record *Record`; `NewEmail string` | Confirm email change (`apis/record_auth_email_change_confirm.go:40`). |
| `SettingsListRequestEvent` | `OnSettingsListRequest` | `*RequestEvent`; `Settings *Settings` | Settings list API before JSON; event.Settings is a clone (`apis/settings.go:34`). |
| `SettingsUpdateRequestEvent` | `OnSettingsUpdateRequest` | `*RequestEvent`; `OldSettings *Settings`; `NewSettings *Settings` | Settings update API after body bound into NewSettings, before Save (`apis/settings.go:48-65`). |
| `SettingsReloadEvent` | `OnSettingsReload` | `App App` | `App.ReloadSettings()` trigger around loading stored settings (`settings_query.go:44-49`). |
| `BatchRequestEvent` | `OnBatchRequest` | `*RequestEvent`; `Batch []*InternalRequest` | Batch API endpoint (`apis/batch.go:155`). |
| `InternalRequest` | n/a | `Body map[string]any`; `Headers map[string]string`; `Method string`; `URL string` | Validation: method required and in GET/POST/PUT/PATCH/DELETE; URL required length 0..2000 (`event_request_batch.go:17-33`). |

### 5.4 Built-in hook IDs & priorities (selected exact values)

| Hook | ID | Priority | Source |
|---|---|---|---|
| OnBootstrap | `pbModerncDepsCheck` | 0 | `pocketbase.go:145-160` |
| OnBootstrap | `__pbNotifyWatcherSystemHook__` | -998 | `notify_watcher.go:29-49` |
| OnBootstrap | `__pbCollectionSystemHook__` | 99 | `collection_model.go:333-347` |
| OnBootstrapClear | `__pbCronStop__` | 999 | `base.go:1517-1524` |
| OnBootstrapClear | `__pbAppLoggerFlushBeforeStop__` | -999 | `base.go:1665-1685` |
| OnServe | `__pbCronStart__` | 999 | `base.go:1508-1515` |
| OnModelAfterDeleteSuccess | `__pbFilesManagerDelete__` | -99 | `base.go:1471-1506` |
| OnModel* record proxy | `__pbRecordSystemHook__` | -99 (record hooks); OnRecordValidate/CreateExecute/UpdateExecute system field validation 99 | `record_model.go:54-390` |
| OnCollection* proxy | `__pbCollectionSystemHook__` | -99 proxies, -99 save normalization, 99 validate/save execute/delete execute, -99 error reload | `collection_model.go:29-348` |
| OnModelAfterCreate/UpdateSuccess (`_params`) | `__pbSettingsSystemHook__` | -999 | `settings_model.go:51-61` |
| OnModelDelete (`_params`) | `__pbSettingsSystemHook__` | -999 | `settings_model.go:63-73` |
| OnSettingsReload | `__pbAppLoggerOnSettingsReload__` | -999 | `base.go:1688-1724` |
| OnSettingsReload | `__pbSettingsSystemHook__` (collection rename rate limit update on update hook id same) | 99 (collection update) | `settings_model.go:75-112` |
| OnMailerSend internal client hook | `__pbMailerOnSend__` | 0 | `base.go:736-801` |
| OnTerminate graceful server shutdown | `pbGracefulShutdown` | -9999 | `serve.go:171-195` |
| OnRecordDelete (`_superusers`) | `pbSuperusersRecordDelete` | -99 | `record_model_superusers.go:19-42` |
| OnRecordCreate/UpdateExecute (`_superusers`) | `pbSuperusersRecordSaveExec` | -99 | `record_model_superusers.go:44-73` |
| OnCollectionCreate/UpdateExecute (`_superusers`) | `pbSuperusersCollectionSaveExec` | 99 | `record_model_superusers.go:87-111` |
| OnMailerRecordPasswordResetSend (`_superusers`) | `pbSuperusersInstallerPasswordReset` | 0 | `record_model_superusers.go:76-85` |
| backup temp hooks | `__pbTempBackupFilesystemWatcher__` | -99 | `backup_create.go:143-245` |
| OnCollectionAfter*Success/OnModelAfter*Create/UpdateSuccess (`_params`) notify watcher | `__pbNotifyWatcherSystemHook__` | 999 | `notify_watcher.go:84-125` |
| Temporary backup FS watchers | bound only during createZip, unbound in defer | -99 | `backup_create.go:143-148` |

---

## 6. Router API, `RequestEvent` and Error Format

### 6.1 Router / group API

`tools/router` (`tmp/pocketbase/tools/router/router.go`, `group.go`, `route.go`):

| Item | Signature / behavior | Source |
|---|---|---|
| `EventFactoryFunc[T]` | `func(w http.ResponseWriter, r *http.Request) (T, EventCleanupFunc)`; cleanup invoked after route execution | `router.go:16-22` |
| `NewRouter` | `NewRouter[T hook.Resolver](eventFactory EventFactoryFunc[T]) *Router[T]`; root has empty `RouterGroup` | `router.go:53-59` |
| `Router.BuildMux()` | If no route registered for `("", "/")`, registers `Route("", "/", func(e T) error { return NewNotFoundError("", nil) })`; builds `http.ServeMux` | `router.go:61-81` |
| `RouterGroup.Group(prefix)` | Creates child group with `Prefix`; returns it; only root group may include HOST in prefix | `group.go:24-40` |
| `BindFunc(funcs...)` | Appends anonymous `hook.Handler{T: {Func: m}}` (Priority 0) to group/route middlewares; returns receiver | `group.go:49-55`, `route.go:21-27` |
| `Bind(handlers...)` | Appends `*hook.Handler[T]`; clears matching ids from `excludedMiddlewares`; returns receiver | `group.go:58-71`, `route.go:30-43` |
| `Unbind(ids...)` | Removes matching middleware ids from group and recursively children/routes (for group) or route; ignores empty id; adds id to `excludedMiddlewares` so parent middleware with same id is skipped too; returns receiver | `group.go:78-109`, `route.go:52-73` |
| `Route(method, path, action)` | Adds `*Route{Method, Path, Action}` child; returns route for route-only middlewares | `group.go:118-128` |
| Method aliases | `Any` = method `""` matches any; `GET`, `SEARCH`, `POST`, `DELETE`, `PATCH`, `PUT`, `HEAD`, `OPTIONS` set exact method string; return `*Route` | `group.go:130-173` |
| `HasRoute(method, path)` | Pattern check over group tree; normalizes method uppercase + space; wildcard `/{name...}` at end stripped for equality (`/{.+\.\.\.}$` → `/`) | `group.go:175-231` |
| `Route` fields | `Action func(e T) error`; `Method string`; `Path string`; `Middlewares []*hook.Handler[T]`; private excluded map | `route.go:5-12` |
| `WrapStdHandler(h http.Handler)` | Returns `func(*core.RequestEvent) error` calling `h.ServeHTTP(e.Response,e.Request)` | `apis/base.go:60-66` |
| `WrapStdMiddleware(m)` | Wraps std middleware around `e.Next()` updating `e.Response/e.Request` from inner handler | `apis/base.go:68-78` |

**Route pattern construction and middleware binding** (`router.go:83-159`):
- Pattern = method + `" "` if method nonempty, then concatenated parent group prefixes from root→parent, current group prefix, route path. Pattern follows Go `net/http.ServeMux` syntax (`[HOST]/[PATH]`, `{name}`, `{path...}`; `e.Request.PathValue(name)` to read wildcard; `HEAD` auto-registered with `GET` by ServeMux; path conflicts panic at `mux.HandleFunc`).
- Middleware collection per route: for each parent p in order: for each handler h in `p.Middlewares`, include if h.Id not in `p.excludedMiddlewares`, `group.excludedMiddlewares`, `route.excludedMiddlewares`; then current group middlewares similarly excluding group/route excluded; then route middlewares excluding route excluded. Handlers are bound via `routeHook.Bind(h)` into a fresh `Hook[T]`, so **all included middlewares from all levels + final action** execute in chain order, sorted by `Priority` ascending (stable), meaning a priority on a parent middleware can interleave with child/route priorities; default priority 0 preserves parent→child→route registration order. Final action is one-off appended after handlers (effective after all equal/higher priorities, but middleware with priority > 0 still runs before action because action is one-off appended at end and chain handlers sorted; Wait: one-off action appended after sorted handlers, so any positive-priority middleware still executes before the action. Only handlers that don't call `Next` can shortcut). Actually routeHook.Trigger(event, v.Action) has action appended after all registered middleware handlers regardless of priority; so action always last if chain reaches it. Middlewares sorted by priority ascending. Test `router_test.go:26-97` shows root middleware wraps action and error normalization; cleanup runs after.
- On request (`router.go:131-152`): wrap response in `router.ResponseWriter` (tracks written/status; forwards Flusher/Hijacker/Pusher/ReaderFrom/Unwrap); wrap `req.Body` in `RereadableReadCloser`; defer close; call eventFactory; `err := routeHook.Trigger(event, v.Action)`; if `err != nil` call `ErrorHandler(resp, req, err)`; then cleanupFunc.
- `RereadableReadCloser` (`rereadable_read_closer.go:18-96`): on `Read` copies bytes into internal buffer (`bufferWithFile` max memory `DefaultMaxMemory = 16<<20`, spills to temp file `pb_buffer_file_*` beyond limit); on EOF calls `Reread()` switching to copy reader; multiple reads possible; `Close()` closes and joins errors.

### 6.2 Response tracking & error handling

`ResponseWriter` (`router.go:219-340`): `WriteHeader` only first call records status & written; `Write` auto `WriteHeader(200)`; `Written()`, `Status()`, `FlushError`/`Flush`, `Hijack`, `Push`, `ReadFrom`, `Unwrap`. `getWritten`/`getStatus` unwrap `RWUnwrapper`.

`ErrorHandler(resp, req, err)` (`router.go:161-191`):
- If `err == nil` return; if response already written (`getWritten` true) return (do not override).
- Set `Content-Type: application/json` if empty.
- `apiErr := ToApiError(err)`.
- `WriteHeader(apiErr.Status)`; if method != HEAD, write JSON with deterministic marshaling and `AllowInvalidUTF8(false)`.

`ApiError` JSON shape (`core/router/error.go:35-147`):

```json
{
  "status": 400,
  "message": "Something went wrong while processing your request.",
  "data": {}
}
```

- Field order in deterministic JSON: `data`, `message`, `status`; keys sorted deterministically.
- `Data` is always an object (`{}` when raw data is not a supported map/error type); `Status` int; `Message` is `inflector.Sentenize(message)`: trims, uppercases first character, appends `.` unless ends with `.`, `?`, or `!` (`tools/inflector/inflector.go:29-43`).
- `ApiError.Error()` returns `Message`; `Is(target)` matches wrapped raw error via `errors.Is` or same pointer for ApiError; `RawData()` returns original raw data.
- Constructors (`error.go:66-131`):
  - `NewNotFoundError("", nil)` → 404, message `"The requested resource wasn't found."`
  - `NewBadRequestError("", nil)` → 400, message `"Something went wrong while processing your request."`
  - `NewForbiddenError("", nil)` → 403, message `"You are not allowed to perform this request."`
  - `NewUnauthorizedError("", nil)` → 401, message `"Missing or invalid authentication."`
  - `NewTooManyRequestsError("", nil)` → 429, message `"Too Many Requests."`
  - `NewInternalServerError("", nil)` → 500, message `"Something went wrong while processing your request."`
  - `NewApiError(status, "", data)` → message `http.StatusText(status)` sentenized if empty.
- `ToApiError(err)` (`error.go:133-147`): existing `*ApiError` (including wrapped) preserved; `sql.ErrNoRows` or `fs.ErrNotExist` → `NewNotFoundError("", err)`; all other errors → `NewBadRequestError("", err)` (message default generic; raw error not exposed in JSON).
- Validation data sanitization (`error.go:151-231`):
  - Supported containers: `validation.Errors`, any error wrapping `validation.Errors`, `map[string]validation.Error`, `map[string]SafeErrorItem`, `map[string]error`, `map[string]string`, `map[string]any`; nested containers recursively.
  - Item implementing `SafeErrorItem` (`Code() string`, `Error() string`) → `{"code": Code(), "message": Sentenize(Error())}`; implements `SafeErrorParamsResolver` → optional `"params"` map if non-empty; implements `SafeErrorResolver.Resolve(map)` → replaced object.
  - Else fallback `{"code":"validation_invalid_value","message":"Invalid value."}`. Non-map raw data serializes as `{}`.
  - Example from tests: `validation.ErrRequired` → `{"code":"validation_required","message":"Cannot be blank."}`; custom `validation.NewError("test_code","test_message")` → `{"code":"test_code","message":"Test_message."}`; nested errors preserve field keys (`error_test.go:41-78`, `:80-228`).
  - `validation.Required` without custom code maps to `validation_invalid_value` in router test when raw `map[string]any{"a": validation.Required}` (because that's an error not `validation.ErrRequired`?) See `event_test.go:794-805` expected `validation_invalid_value` for `validation.Required`; actual validation error `validation.ErrRequired` has code `validation_required` (`error_test.go:49-65`).

### 6.3 `router.Event` helpers

`router.Event` fields (`tools/router/event.go:32-39`): `Response http.ResponseWriter`; `Request *http.Request`; embedded `hook.Event`; private `data store.Store[string, any]`. Intended to be embedded in custom route event structs.

| Helper | Behavior | Source |
|---|---|---|
| `Written() bool` | Checks `WriteTracker` through unwrap; false if unsupported | `event.go:51-54` |
| `Status() int` | Reads `StatusTracker` status through unwrap; 0 if unsupported/not written | `event.go:60-63` |
| `Flush() error` | `http.NewResponseController(e.Response).Flush()` | `event.go:69-71` |
| `IsTLS() bool` | `e.Request.TLS != nil` | `event.go:74-76` |
| `SetCookie(*http.Cookie)` | `http.SetCookie(e.Response, cookie)` | `event.go:83-85` |
| `RemoteIP() string` | Splits `Request.RemoteAddr` host:port, parses `netip.Addr`, returns `StringExpanded()`; invalid returns `"invalid IP"` (tested) | `event.go:94-98`, `event_test.go:192-223` |
| `FindUploadedFiles(key string) ([]*filesystem.File, error)` | Parses multipart form with `DefaultMaxMemory` if needed; returns `http.ErrMissingFile` when none; wraps each `multipart.FileHeader` via `filesystem.NewFileFromMultipart` | `event.go:102-126`, tests `event_test.go:225-300` |
| `Get/GetAll/Set/SetAll` | Per-request mutable `store.Store[string, any]` (not concurrency guarded beyond store) | `event.go:132-151` |
| `String(status, data)` | Plain string body; sets `Content-Type: text/plain; charset=utf-8` only if empty; writes status then body | `event.go:166-171` |
| `HTML(status, data)` | Sets `text/html; charset=utf-8` if empty; writes status/body | `event.go:174-179` |
| `JSON(status, data)` | Optional `?fields=` picker for 2xx; sets `Content-Type: application/json` if empty; status; jsonv2 with duplicate names allowed, invalid UTF-8 allowed/mangled | `event.go:181-217`; tests `event_test.go:426-559` |
| `XML(status, data)` | Sets `application/xml; charset=utf-8` if empty; writes status, `xml.Header`, then `xml.NewEncoder.Encode(data)` | `event.go:221-228` |
| `Stream(status, contentType, reader)` | **Sets** content-type; writes status; `io.Copy` | `event.go:231-236` |
| `Blob(status, contentType, []byte)` | Sets content-type if empty; writes status/bytes | `event.go:239-244` |
| `FileFS(fsys, filename)` | Opens file; if missing returns `ErrFileNotFound` (`404 File not found.`); if directory opens `filename/index.html` (`IndexPage = "index.html"`); requires `io.ReadSeeker` else error `"[FileFS] file does not implement io.ReadSeeker"`; serves via `http.ServeContent` (sets content-length, modtime handling) | `event.go:26`, `:249-284`; tests `event_test.go:696-792` |
| `NoContent(status)` | `WriteHeader(status)` only | `event.go:287-290` |
| `Redirect(status, url)` | Status must 300..399 else returns `ErrInvalidRedirectStatusCode` (500, message `"Invalid redirect status code."`); sets `Location`, writes status | `event.go:23`, `:294-301` |
| `Error(status, message, data) *ApiError` | `NewApiError` | `event.go:306-308` |
| `BadRequestError/NotFoundError/ForbiddenError/UnauthorizedError/TooManyRequestsError/InternalServerError(message, data)` | Constructor shortcuts | `event.go:310-332` |
| `BindBody(dst any) error` | See §6.4 | `event.go:337-423` |

JSON fields picker details (`event.go:181-217`):
- Only when `?fields=` non-empty and response status 200..299.
- Calls `picker.Pick(data, rawFields)`; on success replaces data; if error is `picker.ErrInvalidModifierData`, ignored and original data sent; other picker errors returned without writing status/body (test `event_test.go:477-507`). E.g. `?fields=a,c` serializes `{"a":123,"c":"test"}` for test map; invalid UTF-8 byte `\xc3` mangled to `�`; duplicate JSON keys last wins for normal JSON (`event_test.go:426-474`).

### 6.4 `BindBody` and `UnmarshalRequestData`

`BindBody(dst)` (`event.go:366-423`):
- If `Request.ContentLength == 0` → returns nil without decoding (does not error even with unsupported content type).
- Reads `Content-Type` header:
  - prefix `application/json` → jsonv2 decoder with `MatchCaseInsensitiveNames(true)` (minimal breaking changes); on success calls `Reread()` if body implements `Rereader` (ensures full body consumed / trailing garbage behavior matches old decoder; note trailing invalid JSON errors from decoder).
  - prefix `multipart/form-data` → `Request.ParseMultipartForm(DefaultMaxMemory)` (16 MiB) then `UnmarshalRequestData(Request.Form, dst, "", "")`.
  - prefix `application/x-www-form-urlencoded` → `Request.ParseForm()` then `UnmarshalRequestData(Request.Form, dst, "", "")`.
  - prefix `text/xml` or `application/xml` → `xml.NewDecoder(Request.Body).Decode(dst)`.
  - otherwise returns `ErrUnsupportedContentType` = 400 ApiError message `"Unsupported Content-Type"` → serialized `"Unsupported Content-Type."` data `{}` (test expects error for "", `application/rtf`; `event_test.go:919-1021`).

`UnmarshalRequestData(data map[string][]string, dst any, structTagKey string, structPrefix string)` (`unmarshal_request_data.go:55-342`):
- Empty data → nil.
- `dst` must be pointer; dereferences/initializes nil pointers along path (`dereference` at `:239-248`).
- If map: must be `map[string]any` (elem interface) else error `"dst map value type must be any/interface{}"`; each key skipped if `"@jsonPayload"`; single value → `inferValue(raw)`; multiple values → `[]any` inferred.
- If struct: default tag key `"form"` when empty; iterates fields in order:
  - skips tag `"-"`, skips unexported non-anonymous fields; exported field with empty tag uses Go field name.
  - pointer/slice variations supported; slice of structs not populated (`continue`); nested/anonymous structs recursively handled with prefix; if anonymous and tag empty, fields treated as parent fields (no prefix); if tag present, nested fields prefixed `tag.` (or existing `structPrefix + "." + name`).
  - Field implementing `encoding.TextUnmarshaler` (or pointer to it): values unmarshaled via `UnmarshalText`; slices fill each item; single uses values[0].
  - Primitives: string sets raw; bool: empty → `"f"`, else `strconv.ParseBool`; ints: empty → `"0"`, else `ParseInt(value, 0, 64)` (base 0 allows 0x/octal); uints: empty → `"0"`, `ParseUint(...,0,64)`; floats: empty → `"0"`, `ParseFloat(64)`; interface sets `inferValue(value)`. Errors from parse returned directly.
  - Missing key/no values/unsettable skipped.
- Finally special `@jsonPayload`: each value in `data["@jsonPayload"]` JSON-unmarshaled into `dst` using jsonv2 (applied after form fields; test multipart `@jsonPayload={"a":123}` + `b=-456` + `c=test` yields `a=123,b=-456,c=test`, `event_test.go:909-1021`).
- `inferValue` rules (`:312-342`): `""`→`""`; `"true"`→`true`; `"false"`→`false`; if first char `-` or digit and regex `^[\-\.\d]+$` matches, parse float64 and **only** convert if `strconv.FormatFloat(v,'f',-1,64) == raw` (so `"0.0"`, `"0001"`, scientific notation stay strings); otherwise raw string.
- Tests parse multipart/form/json/xml into struct and verify empty body leaves zero struct (`event_test.go:885-1023`); more rules in `unmarshal_request_data_test.go`.

### 6.5 `core.RequestEvent` & `RequestInfo`

`core.RequestEvent` (`core/event_request.go:19-197`):
- Fields: `App App`; `Auth *Record`; embedded `router.Event`; cached private `cachedRequestInfo` + mutex.
- `RealIP() string`: iterate `Settings().TrustedProxy.Headers` in configured order; for each header, take last header value (`Header.Values(h)[len-1]`), split on `,`; if `UseLeftmostIP` pick first parseable IP, else pick last parseable IP; return `parsed.StringExpanded()`; fallback `e.RemoteIP()` (`:40-75`; tests for X-Real-IP and X-Forwarded-For at `event_request_test.go:13-107`).
- `HasSuperuserAuth() bool`: `Auth != nil && Auth.IsSuperuser()` (collection name `_superusers`) (`:77-80`).
- `RequestInfo() (*RequestInfo, error)`: cached; refresh `Auth` and `Context` on each call from e.Auth and store key `RequestEventKeyInfoContext = "infoContext"` (default context `"default"`). On first call builds `RequestInfo{Context, Method, Query, Headers, Body}`: `BindBody(&info.Body)`; Query first value per param; Headers first value per header with key snakecased (`X-Test` → `x_test`); `Auth=e.Auth` (`:82-148`; test expected JSON at `event_request_test.go:180-197`).
- `RequestInfo` JSON (`:152-197`): fields `query map[string]string`, `headers map[string]string`, `body map[string]any`, `auth *Record`, `method string`, `context string`; `HasSuperuserAuth() bool`; `Clone()` shallow copies maps + `Auth.Fresh()`.
- Context constants: `RequestInfoContextDefault = "default"`, `Expand = "expand"`, `Realtime = "realtime"`, `ProtectedFile = "protectedFile"`, `Batch = "batch"`, `OAuth2 = "oauth2"`, `OTP = "otp"`, `PasswordAuth = "password"` (`:150-161`).

`core.RequestInfo` example from test (`event_request_test.go:192`):
```json
{"query":{"q1":"123","q2":"456"},"headers":{"content_type":"application/json","x_test":"test"},"body":{"a":123,"b":"test"},"auth":{"id":"user1","collectionId":"_pb_users_auth_","collectionName":"users","email":"test1@example.com","...":"..."},"method":"POST","context":"test"}
```

### 6.6 Default API router and middlewares

`apis.NewRouter(app)` (`apis/base.go:19-58`):
- Event factory creates `core.RequestEvent{App: app}` with Response/Request; cleanup nil.
- Registers default middlewares in this bind order (all on root group, priorities sorted at build):
  1. `activityLogger()` id `pbActivityLogger`, priority `DefaultRateLimitMiddlewarePriority - 40 = -1040` (`middlewares.go:34-36`, `:372`).
  2. `panicRecover()` id `pbPanicRecover`, priority `-1030` (`:38-39`, `:275`).
  3. `rateLimit()` priority `DefaultRateLimitMiddlewarePriority = -1000`; id(s) see rate_limit.go (`middlewares_rate_limit.go:16-61`).
  4. `loadAuthToken()` id `pbLoadAuthToken`, priority `-1020`; parses `Authorization` header, optionally strips case-insensitive `Bearer ` prefix, loads auth token type `auth`, ignores failure; leaves existing `e.Auth` if set (`middlewares.go:41-42`, `:190-215`).
  5. `rejectUnknownToken()` id `pbRejectUnknownToken`, priority `9999`; rejects requests with auth token headers that failed auth? (`middlewares.go:50`, `:228`).
  6. `superuserIPsWhitelist()` id `pbSuperuserIPsWhitelist`, priority `-1015` (`middlewares.go:44-45`, `:332`).
  7. `securityHeaders()` id `pbSecurityHeaders`, priority `-1010` (`middlewares.go:47`, `:310`).
  8. `BodyLimit(DefaultMaxBodySize)` id `pbBodyLimit`, priority `-990` (`middlewares_body_limit.go:14-30`; max body `32 << 20 = 33554432` bytes; over limit returns `ErrRequestEntityTooLarge` status 413 message `"Request entity too large"`; `limitBytes <= 0` disables limit; replaces body with rereadable-aware max bytes reader).
- API routes are registered under `apiGroup := pbRouter.Group("/api")`; default endpoints grouped in `bindSettingsApi`, `bindCollectionApi`, `bindRecordCrudApi`, `bindRecordAuthApi`, `bindLogsApi`, `bindBackupApi`, `bindCronApi`, `bindFileApi`, `bindBatchApi`, `bindRealtimeApi`, `bindHealthApi`, `bindSQLApi` (`apis/base.go:39-52`).
- UI route registered by `apis.Serve` if `ui.DistDirFS != nil`: `GET /_/{path...}` -> `apis.Static(ui.DistDirFS, false)` + middleware setting cache-control `max-age=1209600, stale-while-revalidate=86400` for non-dev non-root files when unset, CSP default header if unset, and `Gzip()` (`apis/serve.go:25`, `:82-100`).
- Other default middleware IDs/priorities: `pbCors` priority `DefaultActivityLoggerMiddlewarePriority - 1 = -1041` (added by `apis.Serve` with allowed origins default `*`, methods GET/HEAD/PUT/PATCH/POST/DELETE) (`middlewares_cors.go:27-31`, `serve.go:61-80`); `pbWWWRedirect` priority `-99999` (`middlewares.go:31-32`, `serve.go:129-132`); `pbGzip` id (no explicit priority, 0) (`middlewares_gzip.go:30-33`, `:54-75`).
- Auth middlewares constants (`middlewares.go:52-57`): `pbRequireGuestOnly` (error 400 `"The request can be accessed only by guests."`), `pbRequireAuth` (401 `"The request requires valid record authorization token."`, optional collection filter 403 `"The authorized record is not allowed to perform this action."`), `pbRequireSuperuserAuth` (same via collection `_superusers`), `pbRequireSuperuserOrOwnerAuth` (401 `"The request requires superuser or record authorization token."`; 403 `"You are not allowed to perform this request."`; compares auth id to path param default `"id"`), `pbRequireSameCollectionContextAuth` (401; 403 `"The request requires auth record from %s collection."`; path param default `"collection"`).

Router test expected behavior (`router_test.go:13-118`):
- `GET /a` also serves `HEAD /a`.
- Unmatched method for path uses catch-all `"/"` route → root middleware + action returning 404 ApiError, cleanup still runs (`POST /a` yields `root_m:/error:cleanup`).
- Path wildcard `GET /a/b/{param}` reads `e.Request.PathValue("param")`; action error normalized to ApiError via ErrorHandler.
- Cleanup func invoked after route execution even on errors (`TestRouter`).

---

## 7. Mailer and Email Helpers

### 7.1 `mailer.Message` and interfaces

`tools/mailer/mailer.go`:
```go
type Message struct {
    From              mail.Address         `json:"from"`
    To                []mail.Address       `json:"to"`
    Bcc               []mail.Address       `json:"bcc"`
    Cc                []mail.Address       `json:"cc"`
    Subject           string               `json:"subject"`
    HTML              string               `json:"html"`
    Text              string               `json:"text"`
    Headers           map[string]string    `json:"headers"`
    Attachments       map[string]io.Reader `json:"attachments"`
    InlineAttachments map[string]io.Reader `json:"inlineAttachments"`
}
```
Interfaces: `Mailer { Send(message *Message) error }`; optional `SendInterceptor { OnSend() *hook.Hook[*SendEvent] }`; `SendEvent { hook.Event; Message *Message }` (`mailer.go:12-40`).

`App.NewMailClient()` (`base.go:715-804`):
- If `Settings().SMTP.Enabled` true → `&mailer.SMTPClient{Host,Port,Username,Password,TLS,AuthMethod,LocalName}`; else `&mailer.Sendmail{}`.
- If client implements `SendInterceptor`, binds internal `OnSend` handler id `"__pbMailerOnSend__"` which triggers `OnMailerSend` with `MailerEvent{App, Mailer, Message}`; in dev prints preview (`Mail sent`, From/To/Cc/Bcc/Subject/Attachment keys/Text or HTML) using `color.HiBlack`; if `OnMailerSend` handler replaced `ae.Mailer` (`client != ae.Mailer`) calls `ae.Mailer.Send(e.Message)` and returns (does not call `e.Next()`); else calls `e.Next()` executing client's real send with potentially mutated `e.Message`.
- Tests assert Sendmail used when SMTP disabled, SMTPClient when enabled, and OnSend hook registered on both (`base_test.go:280-309`).

### 7.2 SMTP client (`tools/mailer/smtp.go`)

Fields: `TLS bool`, `Port int`, `Host string`, `Username string`, `Password string`, `AuthMethod string` (default `PLAIN`; `SMTPAuthLogin = "LOGIN"`, `SMTPAuthPlain = "PLAIN"`), `LocalName string` default `localhost` (`:18-43`).
`Send(m)` if `onSend != nil` triggers `SendEvent` with default callback `c.send(e.Message)`; else `c.send(m)` (`:53-62`).
`send(m)` behavior (`:64-163`):
- Auth created if `Username != "" || Password != ""`: `AuthMethod == "LOGIN"` → custom `smtpLoginAuth{username,password}`; default/anything else → `smtp.PlainAuth("", username, password, host)`.
- Address `net.JoinHostPort(Host, strconv.Itoa(Port))`.
- Mailyak client: `NewWithTLS` if `TLS` true, else `New` (STARTTLS opportunistic via mailyak).
- LocalName set if non-empty; FromName set if `m.From.Name != ""`; `From(m.From.Address)`, `Subject(m.Subject)`.
- HTML set if non-empty; if `m.Text == ""` tries `html2Text(m.HTML)` and sets plain only on success; else sets `m.Text`.
- `To`/`Bcc`/`Cc` addresses converted with `addressesToStrings(..., true)` (retains quoted name if Name non-empty; else raw email) (`mailer.go:42-58`).
- Attachments and InlineAttachments: iterates map; detects MIME with `mimetype.DetectReader(io.TeeReader(r, copy))`, then `io.MultiReader(readCopy, r)`; attaches with `AttachWithMimeType`/`AttachInlineWithMimeType` (`smtp.go:124-140`, `mailer.go:60-72`; test MIME detection `mailer_test.go:53-77`).
- Headers map added via `AddHeader`; tracks if any key case-insensitively `Message-ID`; if missing and From address splits into 2 parts on `@`, adds `Message-ID: <15-char random@domain>` (`smtp.go:142-160`).
- `smtpLoginAuth.Start` allows non-TLS only for server names `localhost`, `127.0.0.1`, `::1`, else error `"unencrypted connection"`; returns mechanism `"LOGIN"`; `Next` replies to case-insensitive `"username:"` / `"password:"` prompts when `more` true (`:169-219`; tests `smtp_test.go:8-165`).

### 7.3 Sendmail client (`tools/mailer/sendmail.go`)

- `Send` triggers `OnSend` hook same pattern then `send(e.Message)` (`:34-43`).
- `send(m)` (`:45-111`):
  - Headers via `http.Header`: `Subject` mime Q-encoded UTF-8; `From` `m.From.String()`; `To` joined raw addresses (no names); `Content-Type` `text/html; charset=UTF-8` if `m.HTML != ""` else `text/plain; charset=UTF-8`; optional `Cc`/`Bcc` joined raw addresses; custom `m.Headers` override/set; default `Message-ID` `<random15@domain>` if unset and From has `@`.
  - Writes headers, blank line `\r\n`, then HTML if non-empty else Text. **Attachments and InlineAttachments are not encoded** (`@todo` in source `:53`). `Text` ignored if HTML set.
  - Finds executable in order `/usr/sbin/sendmail`, `/usr/bin/sendmail`, `sendmail` via `exec.LookPath`; if none error `"failed to locate a sendmail executable path"` (`:113-128`).
  - Runs `<path> -i -t` with message on stdin, returns `Run()` error.

### 7.4 `html2Text` (`tools/mailer/html2text.go`)

Very simple HTML→text converter used for SMTP plain-text fallback:
- Skips child elements `style`, `script`, `iframe`, `applet`, `object`, `svg`, `img`, `button`, `form`, `textarea`, `input`, `select`, `option`, `template` (`:13-16`).
- Inline tags list (`a, span, small, strike, strong, sub, sup, em, b, u, i`) do not force newline; other block elements insert `\r\n` when previous text existed; `<br>` always writes `\r\n`; `<li>` prefixed `"- "`.
- Text nodes collapse whitespace runs `\s+` to single space; trims left space unless previous was newline (`:53-80`).
- Links become `[text](href)` or `[text]` if `href=""`; empty link text → `LINK`; link text trimmed (`:88-112`).
- Final result `strings.TrimSpace` (`:117`). Test fixtures include exact multiline output (`html2text_test.go:7-131`).

### 7.5 `mails` record email helpers and templates

`mails/record.go` functions (all return `error`):
- `SendRecordAuthAlert(app, authRecord, info string)` (`:14-49`): `info = html.EscapeString(info)`; resolves `AuthAlert.EmailTemplate` with placeholders `{ALERT_INFO: info}`; message From = `Settings().Meta.SenderName/Address`, To auth record email, Subject/HTML from resolved template; triggers `OnMailerRecordAuthAlertSend` with `Meta{"info": info}`; default callback `e.Mailer.Send(e.Message)`.
- `SendRecordOTP(app, authRecord, otpId, pass string)` (`:51-125`): resolves `OTP.EmailTemplate` with `{OTP_ID: otpId, OTP: pass}`; triggers `OnMailerRecordOTPSend` `Meta{"otpId": otpId, "password": pass}`; default sends; after successful send finds OTP by id (warn if missing), if `otp.SentTo()==""` sets `sentTo = first To address` and saves (logs error on failure), skips if already set or no To.
- `SendRecordPasswordReset(app, authRecord)` (`:127-163`): creates token via `authRecord.NewPasswordResetToken()` (claims type passwordReset, id, collectionId, email, signed with tokenKey + PasswordResetToken.Secret, duration from collection token config; `record_tokens.go:98-119`); resolves `ResetPasswordTemplate` with `{TOKEN: token}`; triggers `OnMailerRecordPasswordResetSend` `Meta{"token": token}`.
- `SendRecordVerification(app, authRecord)` (`:165-201`): new verification token; resolves `VerificationTemplate`; triggers `OnMailerRecordVerificationSend` `Meta{"token": token}`.
- `SendRecordChangeEmail(app, authRecord, newEmail)` (`:203-242`): new email-change token with `newEmail` claim; resolves `ConfirmEmailChangeTemplate`; To newEmail; triggers `OnMailerRecordEmailChangeSend` `Meta{"token": token, "newEmail": newEmail}`.
- Template resolution (`:244-303`):
  - Placeholders include `APP_NAME` = `Settings().Meta.AppName`, `APP_URL` = `Settings().Meta.AppURL`; caller placeholders override only if absent.
  - For every non-hidden collection field of auth record, adds `{RECORD:<fieldName>}` = `authRecord.GetString(fieldName)`; HTML-escapes value unless field type is one of autodate/date/bool/number (`nonescapeTypes`). `{RECORD:tokenKey}` is a **field** lookup and test expects unresolved-looking literal `{RECORD:tokenKey}` for hidden fields? Test expected `html.EscapeString(name) + "{RECORD:tokenKey}"` because tokenKey is hidden and its placeholder remains literal (`record_test.go:34-36`); document that hidden fields are skipped, so placeholder stays unchanged if present.
  - `emailTemplate.Resolve(placeholders)` gives subject/rawBody; body then rendered through `templates.Layout` + `templates.HTMLBody` with `HTMLContent: template.HTML(rawBody)` (`mails/templates/layout.go:3-79`, `html_content.go:6-8`; `mails/base.go:11-33` uses `text/template`).
- Tests confirm all five send 1 email via test mailer, escaped record name interpolation, token links `http://localhost:8090/_/#/auth/...` (`mails/record_test.go:12-171`).

System alerts: `core/system_alert.go` sends mail to superusers using `OnMailerSend` etc. (not expanded here; see `system_alert_test.go`).

---

## 8. CLI, `serve` and Go Library Usage

### 8.1 Root command and global flags

`pocketbase.NewWithConfig` (`tmp/pocketbase/pocketbase.go:88-163`):
- Default `Config.DefaultDataDir`: if empty, `inspectRuntime()` => base dir + `pb_data`; `inspectRuntime` uses `osutils.IsProbablyGoRun()`: go run => cwd, otherwise `filepath.Dir(os.Args[0])` (`:88-93`, `:298-309`). Default `DefaultQueryTimeout = core.DefaultQueryTimeout` (30s) if zero.
- `RootCmd` `Use = filepath.Base(os.Args[0])`, `Short = "<name> CLI"`, `Version = pocketbase.Version` (default `"(untracked)"`, var in `pocketbase.go:27`), `FParseErrWhitelist.UnknownFlags = true`, default completion command disabled (`:99-118`).
- Error output set to `nopWrite{}` so Cobra errors don't duplicate when returned to `app.Start()` (`:120-122`, `:311-317`).
- Eager flags parsed before app creation using `RootCmd.ParseFlags(os.Args[1:])` (errors ignored) (`:124-126`, `:219-249`).
- `core.NewBaseApp(core.BaseAppConfig{IsDev: pb.devFlag, DataDir: pb.dataDirFlag, EncryptionEnv: pb.encryptionEnvFlag, QueryTimeout: time.Duration(pb.queryTimeout)*time.Second, DataMaxOpenConns: config.DataMaxOpenConns, ...})` (`:128-139`).
- Help command hidden (`:141-142`).

Global persistent flags (`:220-247`):

| Flag | Type | Default | Description (exact text core) |
|---|---|---|---|
| `--dir` | string | `DefaultDataDir` (executable dir or cwd `/pb_data`) | `the PocketBase data directory` |
| `--encryptionEnv` | string | `DefaultEncryptionEnv` (`""`) | `the env variable whose value of 32 characters will be used \n as encryption key for the app settings (default none)` |
| `--dev` | bool | `DefaultDev` (`true` automatically when run via `go run`) | `enable dev mode, aka. printing logs and sql statements to the console` |
| `--queryTimeout` | int (seconds) | `int(DefaultQueryTimeout.Seconds())` (30) | `the default SELECT queries timeout in seconds` |

Cobra built-in `--version`/`-v` works because `RootCmd.Version` is set; `Start()` registers only `superuser` and `serve` subcommands (comment says serve/superuser/version but code adds two; `pocketbase.go:165-173`). `Start()` then calls `Execute()`.

`New()` vs `NewWithConfig(Config)` (`pocketbase.go:46-87`):
- `Config` fields: `HideStartBanner bool`; `DefaultDev bool`; `DefaultDataDir string`; `DefaultEncryptionEnv string`; `DefaultQueryTimeout time.Duration`; `DataMaxOpenConns int`; `DataMaxIdleConns int`; `AuxMaxOpenConns int`; `AuxMaxIdleConns int`; `DBConnect core.DBConnectFunc`.
- `New()` calls `NewWithConfig(Config{DefaultDev: isUsingGoRun})`.
- Custom flags can be added to `app.RootCmd.PersistentFlags()` before `app.Start()`/`Execute()`; e.g. examples/base adds plugin flags then calls `app.RootCmd.ParseFlags(os.Args[1:])` itself before plugin registration.

### 8.2 `serve` command and `apis.Serve`

`cmd.NewServeCommand(app, showStartBanner)` (`cmd/serve.go:14-77`):
- `Use: "serve [domain(s)]"`, `Args: cobra.ArbitraryArgs`, `Short: "Starts the web server (default to 127.0.0.1:8090 if no domain is specified)"`, `SilenceUsage: true`.
- Flags:
  - `--origins` string slice, default `[]string{"*"}`, description `CORS allowed domain origins list`.
  - `--http` string, default `""`.
  - `--https` string, default `""`.
- Address defaults in RunE (`:25-37`):
  - If positional domain args > 0: HTTP default `0.0.0.0:80`, HTTPS default `0.0.0.0:443` (only when flag empty).
  - If no args: HTTP default `127.0.0.1:8090`, HTTPS remains empty (no TLS).
- Calls `apis.Serve(app, apis.ServeConfig{HttpAddr, HttpsAddr, ShowStartBanner, AllowedOrigins, CertificateDomains: args})`; treats `http.ErrServerClosed` as nil.

`apis.ServeConfig` (`apis/serve.go:27-48`): `ShowStartBanner bool`, `HttpAddr string`, `HttpsAddr string`, `CertificateDomains []string`, `AllowedOrigins []string` (defaults to `["*"]` if empty).

`apis.Serve` sequence (`serve.go:61-304`):
1. Default allowed origins `*`; `app.RunAllMigrations()`.
2. Create router `apis.NewRouter(app)`; bind `CORS` with origins + methods GET/HEAD/PUT/PATCH/POST/DELETE (`:72-80`).
3. If `ui.DistDirFS != nil`, bind static UI route (`:82-100`).
4. `mainAddr = HttpAddr`; if `HttpsAddr != ""` `mainAddr = HttpsAddr`.
5. Certificate hostnames: `CertificateDomains` or host from `mainAddr`; for each non-`www.` host add `www.<host>` if absent and schedule redirect `wwwRedirect`; bind `wwwRedirect` middleware priority `-99999` (`:109-132`).
6. `autocert.Manager{Prompt: autocert.AcceptTOS, Cache: autocert.DirCache(dataDir/.autocert_cache), HostPolicy: autocert.HostWhitelist(...)}` (`:134-138`).
7. Base context `context.WithCancel(app.Context())` used as `Server.BaseContext` so terminate cancels SSE etc. (`:140-158`).
8. `http.Server` TLS config MinVersion TLS 1.2, `GetCertificate: certManager.GetCertificate`, `NextProtos: []string{acme.ALPNProto}`; `WriteTimeout 5m`, `ReadTimeout 5m`, `ReadHeaderTimeout 1m`, `Addr mainAddr`, `ErrorLog` writes debug via app logger (`:145-160`, `:334-342`).
9. Graceful shutdown hook on `OnTerminate` id `pbGracefulShutdown`, priority `-9999`: cancels base ctx; `server.Shutdown` with 1s timeout; if `IsRestart` schedules `wg.Done` after 3 seconds else immediate; calls `te.Next()` (`:164-205`). WaitGroup waited in defer before returning and listener closed.
10. Construct `ServeEvent{App, Router, Server, CertManager, InstallerFunc: DefaultInstallerFunc}`, `StartBannerFunc = defaultStartBannerFunc` only if `config.ShowStartBanner` (`:207-218`).
11. Trigger `OnServe` with default one-off handler (`:220-272`):
    - `handler, err := e.Router.BuildMux()`; sets `e.Server.Handler = handler`.
    - Computes `baseURL`: `http://` + `serverAddrToHost(server.Addr)` if no HTTPS; else `https://` + first certificate domain or `serverAddrToHost(server.Addr)`.
    - `addr := e.Server.Addr`; if empty fallback `:https` if HttpsAddr nonempty else `:http`.
    - If `e.Listener == nil`: `net.Listen("tcp", addr)`; else use `e.Listener`.
    - If `e.InstallerFunc != nil`: `routine.FireAndForget(loadInstaller(app, baseURL, installerFunc))`.
12. If OnServe error return it. If listener nil error `"The OnServe listener was not initialized. Did you forget to call the ServeEvent.Next() method?"` (`:273-280`).
13. If `StartBannerFunc != nil` call it with baseURL (default banner prints `Server started at <url>` and Dashboard/REST API lines; `:306-324`).
14. If HTTPS: optionally start additional HTTP redirect server `go http.ListenAndServe(config.HttpAddr, certManager.HTTPHandler(nil))`; then `serveEvent.Server.ServeTLS(listener, "", "")`. Else `Serve(listener)`. `http.ErrServerClosed` swallowed; other errors returned (`:286-303`).
15. Defer waits on wg and closes listener.

Default installer (`apis/installer.go:18-102`): `loadInstaller` runs only if `InstallerFunc != nil` and no superuser other than `__pbinstaller@example.com` exists (`needInstallerSuperuser` counts non-installer superusers == 0). Finds or creates superuser email `__pbinstaller@example.com` with random password (`core.DefaultInstallerEmail`, `record_model_superusers.go:14-16`). `DefaultInstallerFunc`: if `ui.DistDirFS == nil` prints `You can create your first superuser by running: %s superuser upsert EMAIL PASS`; else creates 30-minute static auth token (`superuser.NewStaticAuthToken(30*time.Minute)`), opens/prints URL `<baseURL>/_/#/pbinstall/<token>` via osutils.LaunchURL and help text; errors ignored for launch. When any real superuser is created, superuser system hook deletes the installer record (`record_model_superusers.go:53-66`).

### 8.3 `superuser` CLI commands

Registered by `Start()` via `cmd.NewSuperuserCommand(app)` (`cmd/superuser.go:16-30`). Subcommands: `upsert`, `create`, `update`, `delete`, `otp`, `ips`. No flags.

Exact argument validation and outputs (`cmd/superuser.go:32-247`, tests `cmd/superuser_test.go`):

| Command | Args | Validation / behavior | Errors / output |
|---|---|---|---|
| `superuser upsert <email> <password>` | exactly 2 | len != 2 → `missing email and password arguments`; email empty or invalid → `missing or invalid email address`; fetch cached `_superusers`; find by email or `NewRecord`; `SetEmail`, `SetPassword`, `app.Save` | fetch error `failed to fetch "_superusers" collection: %w`; save error `failed to upsert superuser account: %w`; success green `Successfully saved superuser %q!` |
| `superuser create <email> <password>` | exactly 2 | same arg/email checks; always new record | save error `failed to create new superuser account: %w`; success `Successfully created new superuser %q!` |
| `superuser update <email> <password>` | exactly 2 | same arg/email checks; must exist; SetPassword; Save | missing `superuser with email %q doesn't exist`; save error `failed to change superuser %q password: %w`; success `Successfully changed superuser %q password!` |
| `superuser delete <email>` | `args[0]` required, extras ignored | email empty/invalid → `invalid or missing email address`; missing record → yellow warning `superuser %q is missing or already deleted`, return nil (success) | delete error `failed to delete superuser %q: %w`; success `Successfully deleted superuser %q!` |
| `superuser otp <email>` | `args[0]` required, extras ignored | email checks same as delete; missing superuser error `superuser with email %q doesn't exist`; requires `collection.OTP.Enabled` else `OTP auth is not enabled for the _superusers collection`; generates password `security.RandomStringWithAlphabet(collection.OTP.Length, "1234567890")`; creates `core.NewOTP(app)`, sets collectionRef, recordRef, password, `app.Save` | save error `failed to create OTP: %w`; success prints OTP details (`Successfully created OTP for superuser %q:`, Id, Pass, Valid duration seconds) |
| `superuser ips [ip/subnet ...]` | all args | sets `Settings().SuperuserIPs = args`; `app.Save(settings)` (validated `IPOrSubnet` each; invalid fails e.g. test `invalid`) | save error returned directly; success prints `Successfully cleared SuperuserIPs setting!` if no args else list |

Password validation: superuser collection uses auth collection defaults; tests expect password shorter than 8 fails (`"1234567"` error; `"12345678"` success) and duplicate email create fails (`cmd/superuser_test.go:12-257`). Superuser `create`/`upsert` tested at command level with `command.SetArgs(...); command.Execute()`.

### 8.4 `migrate` CLI (plugin-based)

Not added by `pocketbase.Start()`; must be registered via `migratecmd.Register(app, app.RootCmd, migratecmd.Config{...})` or `MustRegister` (`plugins/migratecmd/migratecmd.go:48-89`). See §4.5 for config/defaults, automigrate, templates. Command syntax and behavior:

| Command | What happens | Source |
|---|---|---|
| `migrate up` (or `migrate` with no args) | `runner.Run("up")` over combined system+app migrations; prints `No new migrations to apply.` or `Applied <file>` lines | `migratecmd.go:126-137`, `runner.go:52-67` |
| `migrate down [number]` | default 1; negative → all; prompts confirmation (`YesNoPrompt` default false); prints `Reverted <file>` or `No migrations to revert.`; cancel prints `The command has been cancelled` | `runner.go:68-106` |
| `migrate history-sync` | `RemoveMissingAppliedMigrations()`; prints sync message | `runner.go:107-113` |
| `migrate create <name>` | creates `pb_migrations`/`migrations` dir as needed; filename `<unix>_<snakecase(name)>.<lang>`; interactive prompt; writes 0644 template; prints `Successfully created file %q`; missing name error `missing migration file name` | `migratecmd.go:146-194` |
| `migrate collections` | snapshot of all collections ordered `created ASC`; writes `<unix>_collections_snapshot.<lang>`; same prompt/write behavior | `migratecmd.go:196-218`, `templates.go:43-72`, `:325-366` |

System migrations are also always applied during `Bootstrap()` (`RunSystemMigrations`), and `apis.Serve` runs `RunAllMigrations()` before serving (`serve.go:66-70`).

### 8.5 Go library embedding (use as framework)

Minimal README example (`tmp/pocketbase/README.md:53-79`), reproduced as usage documentation:

```go
package main

import (
    "log"

    "ganigeorgiev.com/pocketbase/pocketbase"
    "ganigeorgiev.com/pocketbase/pocketbase/core"
)

func main() {
    app := pocketbase.New()

    app.OnServe().BindFunc(func(se *core.ServeEvent) error {
        // registers new "GET /hello" route
        se.Router.GET("/hello", func(re *core.RequestEvent) error {
            return re.String(200, "Hello world!")
        })

        return se.Next()
    })

    if err := app.Start(); err != nil {
        log.Fatal(err)
    }
}
```

Important embedding facts:
- Importing `pocketbase` registers system migrations; `pocketbase.New()`/`NewWithConfig(Config)` creates `PocketBase` embedding `core.App`; app is not bootstrapped until `Start()` or `Execute()` or manual `Bootstrap()` (`pocketbase.go:65-72`, `:81-87`).
- `Start()` registers `superuser` + `serve`, then `Execute()`; `Execute()` itself does **not** register default system commands (use `app.Execute()` if providing only custom commands) (`pocketbase.go:165-180`).
- `Config` in `NewWithConfig` controls data dir/dev/encryption/query timeout/DB pool sizes/custom `DBConnect` (`pocketbase.go:46-63`).
- `RootCmd` is standard Cobra command; add custom commands/flags through `app.RootCmd` (`examples/base/main.go:26-82`).
- Programmatic server start without CLI: `app.Bootstrap(); apis.Serve(app, apis.ServeConfig{HttpAddr: "127.0.0.1:8080", ShowStartBanner: false})` (`apis/serve.go:50-60`).
- Custom route/hook patterns: `app.OnServe().Bind(...)` or `BindFunc`, add routes to `se.Router` (`GET`, `Group`, `Route`, middleware `Bind`/`BindFunc`, `Unbind`, `HasRoute`), and return `e.Next()` in middleware/hook chains; `se.Router.HasRoute(http.MethodGet, "/{path...}")` used to avoid duplicate path panic (`examples/base/main.go:111-122`).
- Go hooks use `app.OnRecordCreate("collection").BindFunc(func(e *core.RecordEvent) error { ...; return e.Next() })`, etc. (types in §5.3).
- `app.OnTerminate().BindFunc` handlers run on signal and normal CLI exit; `ClearBootstrap` one-off runs only if chain reaches it (`pocketbase.go:198-215`).

`examples/base/main.go` (canonical full-featured executable, `tmp/pocketbase/examples/base/main.go:19-136`):
1. `app := pocketbase.New()`.
2. Defines optional plugin flags on `app.RootCmd.PersistentFlags()`:
   - `--hooksDir` (string, `""`) JS app hooks directory
   - `--hooksWatch` (bool, `true`) auto restart on pb_hooks change
   - `--hooksPool` (int, `15`) prewarmed goja runtime count
   - `--migrationsDir` (string, `""`)
   - `--automigrate` (bool, `true`)
   - `--publicDir` (string, `defaultPublicDir()`) static files dir; default `./pb_public` for go run, else `<os.Args[0]>/../pb_public`
   - `--indexFallback` (bool, `true`) SPA fallback to index.html on missing static path
3. Calls `app.RootCmd.ParseFlags(os.Args[1:])`.
4. Registers plugins:
   - `jsvm.MustRegister(app, jsvm.Config{MigrationsDir, HooksDir, HooksWatch, HooksPoolSize})`
   - `migratecmd.MustRegister(app, app.RootCmd, migratecmd.Config{TemplateLang: migratecmd.TemplateLangJS, Automigrate: automigrate, Dir: migrationsDir})`
   - `update.MustRegister(app, app.RootCmd, update.Config{BaseURL: "https://ganigeorgiev.com", Project: "pocketbase", Repository: "pocketbase", Channel: "default"})`
5. Adds static fallback route in `OnServe` with handler `Priority: 999` (latest): if `!e.Router.HasRoute(http.MethodGet, "/{path...}")`, `e.Router.GET("/{path...}", apis.Static(os.DirFS(publicDir), indexFallback))`; then `return e.Next()`.
6. Calls `app.Start()` and `log.Fatal` on error.

Build note from README (`README.md:89-124`): build with `CGO_ENABLED=0 go build` (pure Go SQLite); supported GOOS/GOARCH table listed there (darwin/linux/freebsd/netbsd/openbsd/windows with amd64/arm64/etc). Go 1.27+ required (`README.md:50`).

---

## 9. `tools/store` and `tools/routine`

### 9.1 `store.Store[K comparable, T any]`

`tools/store/store.go:11-271`; tests `store_test.go:13-437`:
- Concurrent-safe wrapper around `map[K]T` with `sync.RWMutex`; `ShrinkThreshold = 200`.
- `New(data)` resets with shallow copy of input map (mutations don't affect original) (`:18-43`; test `:13-41`).
- `Reset(newData)` replaces map with shallow copy (or empty), resets deleted counter.
- `Length()`, `RemoveAll()` (= `Reset(nil)`), `Has(key)`, `Get(key)` returns zero value of T if missing, `GetOk(key) (T, bool)`.
- `Remove(key)` deletes and increments deleted; when deleted >= 200, rebuilds map to shrink and resets counter (`:61-79`; test `:405-437`).
- `GetAll()` returns shallow copy of map; `Keys()` / `Values()` order unspecified; `Set(key,val)`; `SetFunc(key, fn(old) T)` stores fn(old); `GetOrSet(key, setFn)` double-checked locking; `SetIfLessThanLimit(key,val,max)` returns false if new key would exceed limit, overwrites existing key even at limit.
- Implements JSON `UnmarshalJSON` merge into existing entries (does not delete missing keys) and `MarshalJSON` of `GetAll()`; test asserts expected JSON output (`store_test.go:365-403`).
- Used for `app.Store()` (`StoreKeyCachedCollections = "pbAppCachedCollections"`, `StoreKeyActiveBackup = "@activeBackup"`) and `router.Event` data store.

### 9.2 `routine`

`tools/routine/routine.go:11-52`:
- `FireAndForget(f func(), wg ...*sync.WaitGroup)`: if optional wg non-nil `wg.Add(1)`, spawns goroutine; defers `wg.Done()` if provided; recovers panic, logs `"[FireAndForget] RECOVERED FROM PANIC: <rec>"` plus 2KB stack via `log.Println`; calls `f()`.
- `SafeWrap(f func() error) func() error`: returns wrapper that recovers panic into `fmt.Errorf("[SafeWrap] recovered from panic: %v\n%s", rec, stack)`; normal error returned unchanged.
- Tests `routine_test.go:12-79` verify panic recovery and error propagation.

---

## 10. Cross-Cutting Behavior Checklist / Gotchas

| Topic | Exact requirement / gotcha | Source |
|---|---|---|
| `OnBootstrap` chain | Default bootstrap runs only if some handler calls `e.Next()`; otherwise Bootstrap returns nil with warning and app remains unbootstrapped. | `base.go:478-523` |
| `OnServe` chain | Default listener creation is one-off at end; custom middleware/route handlers must `return e.Next()`. Missing `e.Next()` causes `Serve` error `"The OnServe listener was not initialized. Did you forget to call the ServeEvent.Next() method?"`. | `serve.go:220-280` |
| `OnTerminate` always fires | `PocketBase.Execute` triggers OnTerminate even when command completes normally; cleanup (`ClearBootstrap`) only runs if chain reaches one-off. | `pocketbase.go:198-215` |
| Hook replacement by Id | Binding handler with same Id replaces existing handler and re-sorts by priority; auto ids are 20-char random. | `hook.go:65-104` |
| Priority ordering | Lower `Priority` runs first; stable among equal. Tagged hooks share main hook ordering. | `hook.go:98-101`, `tagged.go:58-84` |
| Event reuse | `Trigger` resets `event.next`; reusing event is supported (`TestBaseAppTriggerOnTerminate` triggers 3x). | `hook.go:162`, `base_test.go:761-775` |
| Transaction after hooks | `OnModelAfterCreate/Update/DeleteSuccess` skipped on rollback; `After*Error` called with txErr after rollback; after hooks run with parent non-transactional app. | `db.go:138-156`, `:292-310`, `:375-393`; `db_tx_test.go` |
| Delete non-existing model | Error `"the model can be deleted only if it is existing and has a non-empty primary key"`. | `db.go:104-107` |
| DBExporter create/update | Missing `id` in exported map filled from `PK()` on insert; empty PK error; update rejects PK change `"primary key change is not allowed"`. | `db.go:247-266`, `:341-356` |
| SQLite busy retry | Only errors containing `database is locked` or `table is locked`; intervals indexed from attempt=1 up to 1000ms; default 12 retries. | `db_retry.go:14-71` |
| Query timeout | Applied only if query context nil or `baseAppCtx`; custom `WithContext` overrides (use `context.Background()` for no limit). | `db_retry.go:20-32`, `db_retry_test.go:70-132` |
| Dual builder routing | `SELECT`/`WITH` prefix trims whitespace and compares case-insensitively → concurrent; writes/DDL/other → nonconcurrent. In tx both same tx. | `db_builder.go:154-192`, `base_test.go:609-759` |
| SQLite pragmas | busy_timeout 10000 first; WAL; journal_size_limit 200000000; synchronous NORMAL; foreign_keys ON; temp_store MEMORY; cache_size -32000; _defensive=1. | `db_connect.go:10-16` |
| JSON error response | `Content-Type: application/json`; status from ApiError; deterministic JSON; `data` always object; message Sentenized; HEAD skips body; if already written ErrorHandler no-op. | `router.go:161-191`, `error.go:35-131` |
| Error mapping | Unknown error → 400 generic; `sql.ErrNoRows`/`fs.ErrNotExist` → 404; existing ApiError preserved; validation maps recursively normalized; fallback code `validation_invalid_value` message `Invalid value.` | `error.go:133-231` |
| Request body | `BindBody` empty ContentLength returns nil before content-type check; unsupported type → 400 `Unsupported Content-Type.`. | `router/event.go:366-423` |
| Form inference | Map values infer `true`/`false` and minimal numbers only; `@jsonPayload` unmarshals JSON into dst after other form values. | `unmarshal_request_data.go:18-118`, `:310-342` |
| Router route matching | Go 1.22+ ServeMux patterns; `GET` auto-serves `HEAD`; method mismatch falls through catch-all `"/"` to 404; cleanup always called. | `router.go:61-159`, `router_test.go` |
| CORS preflight | Priority -1041 runs before activity logger & rate limit; `apis.Serve` default allow origins `*`, methods GET/HEAD/PUT/PATCH/POST/DELETE. | `middlewares_cors.go:27-31`, `serve.go:61-80` |
| Backups | Only one Create/Restore at a time via store key; default exclusions; zip has DB copies not live WAL; restore restarts process. | `backup_create.go`, `backup_restore.go`, `backup_test.go` |
| Migrations | Every migration with nil Up still recorded applied; down order by applied microsecond/first-17-digit string and file desc; negative down count = all list items. | `runner.go:122-227`, `migrations_runner_test.go` |
| Automigrate | Only API collection request hooks (create/update/delete); creates migration file + inserts `_migrations` row using UnixMicro; skipped when no diff; OAuth providers excluded. | `automigrate.go:16-106` |
| CLI exit errors | `RootCmd.SetErr(nopWrite)` avoids duplicate error text; `Execute` returns joined error from OnTerminate and command. | `pocketbase.go:120-122`, `:198-215` |
| Settings encryption | Optional env var named by `--encryptionEnv`; if set, settings `value` JSON encrypted on save and decrypted on load; sensitive fields masked in Settings JSON output. | `settings_model.go:243-351`, `settings_query.go:57-88` |
| Mailer hooks | `OnMailerRecord*` wrap before `Mailer.Send`; then client `OnSend` bridge triggers `OnMailerSend`; replacing `e.Mailer` in `OnMailerSend` bypasses client's own `e.Next()` and calls `ae.Mailer.Send(e.Message)`. | `mails/record.go`, `base.go:735-801` |
| Sendmail limitations | No attachments/inline attachments encoding; HTML preferred over Text; uses `sendmail -i -t`; headers via `http.Header`. | `sendmail.go:45-111` |
| SMTP LOGIN security | LOGIN auth refuses unencrypted non-localhost (`localhost`, `127.0.0.1`, `::1` only) with `unencrypted connection`. | `smtp.go:169-219` |
| Default superuser installer | Created only when no non-installer superuser exists; deleted automatically after first real superuser create; installer address protected from password reset. | `installer.go:46-94`, `record_model_superusers.go:18-85` |
| `superuser` collection restrictions | Name forced `_superusers`, OAuth2 disabled, password auth forced, superusers always `verified=true`, deleting last superuser rejected `"You can't delete the only existing superuser"`. | `record_model_superusers.go:18-112` |

### 10.1 Unverified / notes

- Exact Cobra handling of root `--version` flag output formatting is Cobra-version-dependent; source only sets `RootCmd.Version` and `skipBootstrap` recognizes `-v/--version` (`pocketbase.go:99-111`, `:259-292`). `UNVERIFIED` beyond that.
- `core/log_query.go` header lines were not all read in full; `LogQuery()` body beyond line 16 was inferred from `FindLogById`/`CountLogs`/`LogsStats` using aux DB. `UNVERIFIED` exact one-line implementation, but auxiliary DB usage is confirmed by `DeleteOldLogs` using `auxNonconcurrentDB` and `LogsTableName = "_logs"` (`log_model.go:10-13`).
- Not all fields/rules of `Collection` validation and every API endpoint were re-read; this document focuses on hooks/router/CLI/core mechanics requested. API endpoint request/response shapes are covered by sibling docs.
- Exact behavior of `migrate` when `history-sync` is invoked with an empty migration list relies on dbx `Not`/`HashExp` empty-list code path (`tmp/dbx/expression.go:175-224`); `UNVERIFIED` runtime consequence beyond generated SQL.
- Some `-test.go` files contain fixtures for API endpoints (not all listed here); hook event counts and common error payloads referenced in this document came from `cmd/superuser_test.go`, `core/base_test.go`, `core/db*_test.go`, `core/migrations_*_test.go`, `core/backup_test.go`, `core/event_request_test.go`, `core/record_model*_test.go`, `plugins/migratecmd/migratecmd_test.go`, `tools/hook/*_test.go`, `tools/router/*_test.go`, `tools/store/store_test.go`, `tools/routine/routine_test.go`, `tools/mailer/*_test.go`, `mails/record_test.go`.

---

## 11. Quick Source Index (primary files/lines)

- `tmp/pocketbase/pocketbase.go:47-63` Config; `:88-163` NewWithConfig; `:167-215` Start/Execute; `:219-292` flags/skipBootstrap.
- `tmp/pocketbase/core/app.go:28-1577` full App interface (methods/hooks).
- `tmp/pocketbase/core/base.go:33-51` constants; `:225-260` NewBaseApp; `:474-577` Bootstrap/ClearBootstrap; `:587-675` DB builders; `:715-941` mailer/filesystems/restart/migrations; `:1329-1418` initDataDB/initAuxDB; `:1447-1769` base hooks + logger.
- `tmp/pocketbase/core/events.go:25-645` all core event structs/tags.
- `tmp/pocketbase/core/event_request.go:19-197` RequestEvent/RequestInfo.
- `tmp/pocketbase/core/event_request_batch.go:10-33` BatchRequestEvent/InternalRequest.
- `tmp/pocketbase/core/db_connect.go:10-22` pragmas; `db.go:66-396` model operations; `db_retry.go:15-71`; `db_tx.go:11-112`; `db_builder.go:19-192`; `db_context_builder.go:17-130`; `db_table.go:11-137`; `db_model.go:3-59`.
- `tmp/pocketbase/core/migrations_runner.go:14-317`; `migrations_list.go:9-83`.
- `tmp/pocketbase/migrations/1640988000_init.go:29-347`; `1640988000_aux_init.go:7-35`; other migration files.
- `tmp/pocketbase/plugins/migratecmd/migratecmd.go:32-218`; `automigrate.go:16-106`; `templates.go:16-...`.
- `tmp/pocketbase/tools/hook/hook.go:10-178`; `event.go:25-48`; `tagged.go:20-84`.
- `tmp/pocketbase/tools/router/router.go:45-340`; `group.go:16-231`; `route.go:5-73`; `event.go:32-423`; `error.go:35-231`; `unmarshal_request_data.go:55-342`; `rereadable_read_closer.go:18-96`; `buffer_with_file.go:12-125`.
- `tmp/pocketbase/apis/base.go:19-181`; `apis/serve.go:25-342`; `apis/installer.go:18-102`; `apis/middlewares.go:24-...`; `apis/record_crud.go`/`record_helpers.go` triggers.
- `tmp/pocketbase/cmd/serve.go:14-77`; `cmd/superuser.go:16-247`.
- `tmp/pocketbase/tools/mailer/mailer.go:12-72`; `smtp.go:18-219`; `sendmail.go:22-128`; `html2text.go:13-118`; `tmp/pocketbase/mails/record.go:14-303`; `mails/base.go:11-33`; `mails/templates/layout.go:3-79`.
- `tmp/pocketbase/tools/store/store.go:11-271`; `tools/routine/routine.go:11-52`.
- `tmp/pocketbase/examples/base/main.go:19-136`; `README.md:43-134`.
- `tmp/dbx/db.go:85-343`; `model_query.go:32-174`; `builder.go:146-271`; `builder_sqlite.go:97-113`; `expression.go:175-224`; `tx.go:10-28`.
