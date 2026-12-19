## Generated TypeScript declarations for the PocketBase-compatible JS hooks
## API exposed by Coronet's jsvm module, plus `writeTypesDts` which writes
## `<dataDir>/types.d.ts` (only when its content changed).
##
## Keep this file in sync with the actual JS globals in `jsvm.nim` and the
## `jsvm/*_binds.nim` modules; `tests/test_jsvm_types.nim` checks it against
## the hook table and type-checks it with `tsc` when available.

import std/os

const CoronetTypesDts* = """// Coronet pb_hooks TypeScript declarations.
// Written by Coronet's JS hooks VM to <dataDir>/types.d.ts on startup.
// Do not edit: the file is regenerated when these declarations change.
//
// Editor autocompletion: add this reference at the top of your .pb.js files
// (Coronet's default data directory is "data" and the default hooks directory
// is "<dataDir>/../pb_hooks", so the relative path is "../data/types.d.ts"):
//   /// <reference path="../data/types.d.ts" />
// If you run with --dir=pb_data (PocketBase's default layout), use:
//   /// <reference path="../pb_data/types.d.ts" />
// Adjust the relative path if you use a custom --hooksDir or --dir.

type JsonMap = { [key: string]: any };

type HookHandler<T> = (e: T) => void | Promise<void>;
type RequestHandler = (e: RequestEvent) => void | Promise<void>;

// ---------------------------------------------------------------------------
// Globals: state, utilities, console, modules
// ---------------------------------------------------------------------------

/** Absolute path of the active hooks directory. */
declare const __hooks: string;

/** Blocks the whole single-threaded server for `milliseconds`. */
declare function sleep(milliseconds: number): void;

/** Converts a value (strings, byte arrays, objects) to a string. */
declare function toString(value: any): string;

/** Converts a string/array/object to an array of byte values (0..255). */
declare function toBytes(value: any): number[];

interface Console {
  log(...args: any[]): void;
  info(...args: any[]): void;
  warn(...args: any[]): void;
  error(...args: any[]): void;
  debug(...args: any[]): void;
}
declare var console: Console;

// ---------------------------------------------------------------------------
// Errors (throw these from hooks/routes; ApiError subclasses reproduce the
// PocketBase HTTP response status/message/data)
// ---------------------------------------------------------------------------

declare class ApiError extends Error {
  status: number;
  data: JsonMap;
  constructor(status: number, message?: string, data?: any);
}
declare class BadRequestError extends ApiError {
  constructor(message?: string, data?: any);
}
declare class NotFoundError extends ApiError {
  constructor(message?: string, data?: any);
}
declare class ForbiddenError extends ApiError {
  constructor(message?: string, data?: any);
}
declare class UnauthorizedError extends ApiError {
  constructor(message?: string, data?: any);
}
declare class TooManyRequestsError extends ApiError {
  constructor(message?: string, data?: any);
}
declare class InternalServerError extends ApiError {
  constructor(message?: string, data?: any);
}

// ---------------------------------------------------------------------------
// Models (core namespace avoids colliding with TypeScript's built-in Record)
// ---------------------------------------------------------------------------

declare namespace core {
  interface Record {
    id: string;
    get(key: string): any;
    getRaw(key: string): any;
    set(key: string, value: any): void;
    setRaw(key: string, value: any): void;
    load(data: JsonMap): void;
    getString(key: string): string;
    getInt(key: string): number;
    getInt64(key: string): number;
    getFloat(key: string): number;
    getBool(key: string): boolean;
    getStringSlice(key: string): string[];
    getDateTime(key: string): string;
    setEmail(email: string): void;
    email(): string;
    setEmailVisibility(visible: boolean): void;
    emailVisibility(): boolean;
    verified(): boolean;
    setVerified(verified: boolean): void;
    setPassword(password: string): void;
    validatePassword(password: string): boolean;
    tokenKey(): string;
    setTokenKey(key: string): void;
    refreshTokenKey(): void;
    collection(): Collection | null;
    isNew(): boolean;
    isSuperuser(): boolean;
    tableName(): string;
    publicExport(): JsonMap;
    toJSON(): JsonMap;
    original(): Record | null;
    expandedOne(relField: string): Record | null;
    expandedAll(relField: string): Record[];
    expand(): JsonMap;
    setExpand(expand: any): void;
    hide(...fields: string[]): Record;
    unhide(...fields: string[]): Record;
    ignoreEmailVisibility(ignore: boolean): Record;
    /** Accepted for compatibility; currently a no-op returning undefined. */
    withCustomData(...args: any[]): void;
  }

  interface Collection {
    id: string;
    name: string;
    type: string;
    viewQuery: string;
    created: string;
    updated: string;
    system: boolean;
    listRule: string | null;
    viewRule: string | null;
    createRule: string | null;
    updateRule: string | null;
    deleteRule: string | null;
    authRule: string | null;
    manageRule: string | null;
    fields: JsonMap[];
    indexes: string[];
    tableName(): string;
    isBase(): boolean;
    isAuth(): boolean;
    isView(): boolean;
    toJSON(): JsonMap;
    string(): string;
  }
}

type Collection = core.Collection;

/** Creates a new Record (for a Collection or collection name/id, optional data). */
declare const Record: {
  new (collection?: core.Collection | string, data?: JsonMap): core.Record;
  (collection?: core.Collection | string, data?: JsonMap): core.Record;
};

/** Creates a new Collection (or copies an existing one / parses JSON data). */
declare const Collection: {
  new (data?: JsonMap | core.Collection): core.Collection;
  (data?: JsonMap | core.Collection): core.Collection;
};

// ---------------------------------------------------------------------------
// Request helpers and event objects
// ---------------------------------------------------------------------------

interface RequestUrlValues {
  get(key: string): string;
  getAll(key: string): string[];
  has(key: string): boolean;
  encode(): string;
}

interface RequestUrl {
  scheme: string;
  host: string;
  path: string;
  rawQuery: string;
  query(): RequestUrlValues;
  toString(): string;
  string(): string;
}

interface RequestHeaders {
  get(name: string): string;
}

interface RequestObject {
  method: string;
  url: RequestUrl;
  header: RequestHeaders;
  pathValue(name: string): string;
  formValue(name: string): string;
}

interface RequestInfo {
  method: string;
  context: string;
  query: JsonMap;
  headers: JsonMap;
  body: JsonMap;
  auth: core.Record | null;
  hasSuperuserAuth(): boolean;
  clone(): RequestInfo;
}

interface RealtimeClient {
  id: string;
  auth: core.Record | null;
  closed: boolean;
}

interface MailAddress {
  name: string;
  address: string;
}

interface MailAttachment {
  filename: string;
  contentType: string;
  content: string;
}

interface MailMessage {
  from: MailAddress;
  to: MailAddress[];
  cc: MailAddress[];
  bcc: MailAddress[];
  subject: string;
  html: string;
  text: string;
  headers: { [key: string]: string };
  attachments: MailAttachment[];
}

interface HookEvent {
  app: App;
  next(): void;
}

interface BootstrapEvent extends HookEvent {}
interface ServeEvent extends HookEvent {
  address: string;
}
interface TerminateEvent extends HookEvent {
  isRestart: boolean;
}
interface SettingsReloadEvent extends HookEvent {}
interface BackupEvent extends HookEvent {
  name: string;
  exclude: string[];
}

interface ModelEvent extends HookEvent {
  model: core.Record | core.Collection | null;
  tags(): string[];
}
interface ModelErrorEvent extends ModelEvent {
  error: Error;
}

interface RecordEvent extends HookEvent {
  record: core.Record | null;
  requestInfo: RequestInfo | null;
  tags(): string[];
}
interface RecordErrorEvent extends RecordEvent {
  error: Error;
}
interface RecordEnrichEvent extends HookEvent {
  record: core.Record | null;
  requestInfo: RequestInfo | null;
  tags(): string[];
}

interface CollectionEvent extends HookEvent {
  collection: core.Collection | null;
  tags(): string[];
}
interface CollectionErrorEvent extends CollectionEvent {
  error: Error;
}

interface MailerEvent extends HookEvent {
  message: MailMessage;
}
interface MailerRecordEvent extends MailerEvent {
  record: core.Record | null;
  meta: JsonMap;
  tags(): string[];
}

interface RequestEvent extends HookEvent {
  request: RequestObject;
  auth: core.Record | null;
  json(status: number, data?: any): void;
  string(status: number, data?: string): void;
  html(status: number, html: string): void;
  noContent(status?: number): void;
  redirect(status: number, url: string): void;
  requestInfo(): RequestInfo;
  hasSuperuserAuth(): boolean;
  isTLS(): boolean;
  realIP(): string;
  remoteIP(): string;
  bindBody(target: JsonMap): void;
}

interface RecordRequestEvent extends RequestEvent {
  collection: core.Collection | null;
  record: core.Record | null;
  tags(): string[];
}
interface RecordsListRequestEvent extends RequestEvent {
  collection: core.Collection | null;
  records: core.Record[];
  result: JsonMap;
  tags(): string[];
}
interface RecordAuthRequestEvent extends RequestEvent {
  collection: core.Collection | null;
  record: core.Record | null;
  token: string;
  authMethod: string;
  meta: JsonMap;
  tags(): string[];
}
interface RecordAuthFlowRequestEvent extends RequestEvent {
  collection: core.Collection | null;
  record: core.Record | null;
  data: JsonMap;
  tags(): string[];
}
interface CollectionRequestEvent extends RequestEvent {
  collection: core.Collection | null;
  tags(): string[];
}
interface CollectionsListRequestEvent extends RequestEvent {
  collections: core.Collection[];
  result: JsonMap;
}
interface SettingsRequestEvent extends RequestEvent {
  oldSettings: JsonMap;
  newSettings: JsonMap;
}
interface FileTokenRequestEvent extends RequestEvent {
  record: core.Record | null;
  token: string;
  tags(): string[];
}
interface FileDownloadRequestEvent extends RequestEvent {
  collection: core.Collection | null;
  record: core.Record | null;
  fileField: JsonMap | null;
  servedPath: string;
  servedName: string;
  tags(): string[];
}
interface RealtimeConnectRequestEvent extends RequestEvent {
  client: RealtimeClient | null;
  idleTimeout: number;
  idleTimeoutMs: number;
}
interface RealtimeSubscribeRequestEvent extends RequestEvent {
  client: RealtimeClient | null;
  subscriptions: string[];
}
interface RealtimeMessageEvent extends HookEvent {
  client: RealtimeClient | null;
  name: string;
  data: string;
}
interface BatchRequestEvent extends RequestEvent {
  batch: any;
}

// ---------------------------------------------------------------------------
// $app (subset of PocketBase's app bindings)
// ---------------------------------------------------------------------------

interface Logger {
  debug(message: string, ...keyvals: any[]): void;
  info(message: string, ...keyvals: any[]): void;
  warn(message: string, ...keyvals: any[]): void;
  error(message: string, ...keyvals: any[]): void;
}

interface App {
  findRecordById(collection: core.Collection | string, id: string): core.Record;
  findRecordsByIds(collection: core.Collection | string, ids: string[]): core.Record[];
  findFirstRecordByData(collection: core.Collection | string, key: string, value: any): core.Record;
  findFirstRecordByFilter(collection: core.Collection | string, filter: string, params?: JsonMap): core.Record;
  findRecordsByFilter(collection: core.Collection | string, filter: string, sort?: string, limit?: number, offset?: number, params?: JsonMap): core.Record[];
  countRecords(collection: core.Collection | string, filterOrParams?: string | JsonMap, params?: JsonMap): number;
  findAuthRecordByEmail(collection: core.Collection | string, email: string): core.Record;
  findAuthRecordByToken(token: string, ...types: string[]): core.Record;
  findCollectionByNameOrId(collection: core.Collection | string): core.Collection;
  save(model: core.Record | core.Collection): void;
  saveNoValidate(model: core.Record | core.Collection): void;
  delete(model: core.Record | core.Collection): void;
  settings(): JsonMap;
  logger(): Logger;
  isDev(): boolean;
  dataDir(): string;
  isBootstrapped(): boolean;
}

declare const $app: App;

// ---------------------------------------------------------------------------
// Router and middlewares
// ---------------------------------------------------------------------------

interface Middleware {
  func: RequestHandler;
  priority: number;
  id: string;
}

declare const Middleware: {
  new (func: RequestHandler | string, priority?: number, id?: string): Middleware;
  (func: RequestHandler | string, priority?: number, id?: string): Middleware;
};

type MiddlewareArgument = RequestHandler | Middleware;

declare function routerAdd(
  method: string,
  path: string,
  handler: RequestHandler,
  ...middlewares: MiddlewareArgument[]
): void;

declare function routerUse(...middlewares: MiddlewareArgument[]): void;

// ---------------------------------------------------------------------------
// Hook registration functions
// ---------------------------------------------------------------------------

declare function onBootstrap(handler: HookHandler<BootstrapEvent>, ...tags: string[]): void;
declare function onServe(handler: HookHandler<ServeEvent>, ...tags: string[]): void;
declare function onTerminate(handler: HookHandler<TerminateEvent>, ...tags: string[]): void;
declare function onSettingsReload(handler: HookHandler<SettingsReloadEvent>, ...tags: string[]): void;
declare function onBackupCreate(handler: HookHandler<BackupEvent>, ...tags: string[]): void;
declare function onBackupRestore(handler: HookHandler<BackupEvent>, ...tags: string[]): void;

declare function onModelValidate(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelCreate(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelCreateExecute(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelAfterCreateSuccess(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelAfterCreateError(handler: HookHandler<ModelErrorEvent>, ...tags: string[]): void;
declare function onModelUpdate(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelUpdateExecute(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelAfterUpdateSuccess(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelAfterUpdateError(handler: HookHandler<ModelErrorEvent>, ...tags: string[]): void;
declare function onModelDelete(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelDeleteExecute(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelAfterDeleteSuccess(handler: HookHandler<ModelEvent>, ...tags: string[]): void;
declare function onModelAfterDeleteError(handler: HookHandler<ModelErrorEvent>, ...tags: string[]): void;

declare function onRecordEnrich(handler: HookHandler<RecordEnrichEvent>, ...tags: string[]): void;
declare function onRecordValidate(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordCreate(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordCreateExecute(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordAfterCreateSuccess(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordAfterCreateError(handler: HookHandler<RecordErrorEvent>, ...tags: string[]): void;
declare function onRecordUpdate(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordUpdateExecute(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordAfterUpdateSuccess(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordAfterUpdateError(handler: HookHandler<RecordErrorEvent>, ...tags: string[]): void;
declare function onRecordDelete(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordDeleteExecute(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordAfterDeleteSuccess(handler: HookHandler<RecordEvent>, ...tags: string[]): void;
declare function onRecordAfterDeleteError(handler: HookHandler<RecordErrorEvent>, ...tags: string[]): void;

declare function onCollectionValidate(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;
declare function onCollectionCreate(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;
declare function onCollectionAfterCreateSuccess(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;
declare function onCollectionUpdate(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;
declare function onCollectionAfterUpdateSuccess(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;
declare function onCollectionDelete(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;
declare function onCollectionAfterDeleteSuccess(handler: HookHandler<CollectionEvent>, ...tags: string[]): void;

declare function onMailerSend(handler: HookHandler<MailerEvent>, ...tags: string[]): void;
declare function onMailerRecordAuthAlertSend(handler: HookHandler<MailerRecordEvent>, ...tags: string[]): void;
declare function onMailerRecordPasswordResetSend(handler: HookHandler<MailerRecordEvent>, ...tags: string[]): void;
declare function onMailerRecordVerificationSend(handler: HookHandler<MailerRecordEvent>, ...tags: string[]): void;
declare function onMailerRecordEmailChangeSend(handler: HookHandler<MailerRecordEvent>, ...tags: string[]): void;
declare function onMailerRecordOTPSend(handler: HookHandler<MailerRecordEvent>, ...tags: string[]): void;

declare function onRealtimeConnectRequest(handler: HookHandler<RealtimeConnectRequestEvent>, ...tags: string[]): void;
declare function onRealtimeSubscribeRequest(handler: HookHandler<RealtimeSubscribeRequestEvent>, ...tags: string[]): void;
declare function onRealtimeMessageSend(handler: HookHandler<RealtimeMessageEvent>, ...tags: string[]): void;

declare function onRecordsListRequest(handler: HookHandler<RecordsListRequestEvent>, ...tags: string[]): void;
declare function onRecordViewRequest(handler: HookHandler<RecordRequestEvent>, ...tags: string[]): void;
declare function onRecordCreateRequest(handler: HookHandler<RecordRequestEvent>, ...tags: string[]): void;
declare function onRecordUpdateRequest(handler: HookHandler<RecordRequestEvent>, ...tags: string[]): void;
declare function onRecordDeleteRequest(handler: HookHandler<RecordRequestEvent>, ...tags: string[]): void;
declare function onRecordAuthRequest(handler: HookHandler<RecordAuthRequestEvent>, ...tags: string[]): void;
declare function onRecordAuthWithPasswordRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordAuthWithOAuth2Request(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordAuthWithOTPRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordAuthRefreshRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordRequestOTPRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordRequestPasswordResetRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordConfirmPasswordResetRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordRequestVerificationRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordConfirmVerificationRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordRequestEmailChangeRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onRecordConfirmEmailChangeRequest(handler: HookHandler<RecordAuthFlowRequestEvent>, ...tags: string[]): void;
declare function onCollectionsListRequest(handler: HookHandler<CollectionsListRequestEvent>, ...tags: string[]): void;
declare function onCollectionViewRequest(handler: HookHandler<CollectionRequestEvent>, ...tags: string[]): void;
declare function onCollectionCreateRequest(handler: HookHandler<CollectionRequestEvent>, ...tags: string[]): void;
declare function onCollectionUpdateRequest(handler: HookHandler<CollectionRequestEvent>, ...tags: string[]): void;
declare function onCollectionDeleteRequest(handler: HookHandler<CollectionRequestEvent>, ...tags: string[]): void;
declare function onSettingsListRequest(handler: HookHandler<SettingsRequestEvent>, ...tags: string[]): void;
declare function onSettingsUpdateRequest(handler: HookHandler<SettingsRequestEvent>, ...tags: string[]): void;
declare function onFileDownloadRequest(handler: HookHandler<FileDownloadRequestEvent>, ...tags: string[]): void;
declare function onFileTokenRequest(handler: HookHandler<FileTokenRequestEvent>, ...tags: string[]): void;
declare function onBatchRequest(handler: HookHandler<BatchRequestEvent>, ...tags: string[]): void;

// ---------------------------------------------------------------------------
// $apis (middlewares and helpers)
// ---------------------------------------------------------------------------

declare namespace $apis {
  function requireGuestOnly(): Middleware;
  function requireSuperuserAuth(): Middleware;
  function requireAuth(...collections: string[]): Middleware;
  function requireSuperuserOrOwnerAuth(param?: string): Middleware;
  function requireSameCollectionContextAuth(param?: string): Middleware;
  function bodyLimit(bytes: number): Middleware;
  function skipSuccessActivityLog(): Middleware;
  function enrichRecord(event: RequestEvent, record: core.Record, ...expands: string[]): void;
}

// ---------------------------------------------------------------------------
// $security
// ---------------------------------------------------------------------------

declare namespace $security {
  function md5(text: string): string;
  function sha256(text: string): string;
  function sha512(text: string): string;
  function hs256(data: string, key: string): string;
  function hs512(data: string, key: string): string;
  function equal(a: string, b: string): boolean;
  function randomString(length: number): string;
  function randomStringWithAlphabet(length: number, alphabet: string): string;
  function randomStringByRegex(pattern: string): string;
  function pseudorandomString(length: number): string;
  function pseudorandomStringWithAlphabet(length: number, alphabet: string): string;
  function parseUnverifiedJWT(token: string): JsonMap;
  function parseJWT(token: string, key: string): JsonMap;
  function createJWT(payload: JsonMap, key: string, durationInSeconds: number): string;
  function encrypt(data: string, key: string): string;
  function decrypt(data: string, key: string): string;
}

// ---------------------------------------------------------------------------
// $os (getenv only)
// ---------------------------------------------------------------------------

declare namespace $os {
  function getenv(name: string): string;
}

// ---------------------------------------------------------------------------
// $http
// ---------------------------------------------------------------------------

interface HttpRequestConfig {
  url: string;
  method?: string;
  body?: any;
  /** Legacy alias: JSON-encoded into the body when `body` is absent/empty. */
  data?: JsonMap;
  headers?: { [key: string]: string | number | boolean | string[] };
  /** Timeout in seconds (sendSync: default 10, clamped to 120). */
  timeout?: number;
}

interface HttpCookie {
  name: string;
  value: string;
  path: string;
  domain: string;
  expires: string | null;
  rawExpires: string;
  maxAge: number;
  secure: boolean;
  httpOnly: boolean;
  sameSite: string;
  partitioned: boolean;
  raw: string;
  unparsed: any[];
}

interface HttpResponse {
  statusCode: number;
  headers: { [key: string]: string[] };
  cookies: { [name: string]: HttpCookie };
  raw: string;
  body: number[];
  json: any;
}

declare namespace $http {
  /** Non-blocking request; resolves to the response (async work). */
  function send(config: HttpRequestConfig): Promise<HttpResponse>;
  /** Blocking request on the event-loop thread. */
  function sendSync(config: HttpRequestConfig): HttpResponse;
}

// ---------------------------------------------------------------------------
// cron
// ---------------------------------------------------------------------------

declare function cronAdd(jobId: string, cronExpr: string, handler: () => void): void;
declare function cronRemove(jobId: string): void;

// ---------------------------------------------------------------------------
// Local CommonJS modules (under the hooks directory only)
// ---------------------------------------------------------------------------

declare function require(modulePath: string): any;

// Available inside files loaded with require() (wrapped as CommonJS):
declare var module: { exports: any };
declare var exports: any;
declare var __filename: string;
declare var __dirname: string;
"""

proc writeTypesDts*(dataDir: string) =
  ## Writes `<dataDir>/types.d.ts` when its content differs from
  ## `CoronetTypesDts`. Does nothing when `dataDir` is empty.
  if dataDir.len == 0:
    return
  if not dirExists(dataDir):
    createDir(dataDir)
  let path = dataDir / "types.d.ts"
  if fileExists(path):
    try:
      if readFile(path) == CoronetTypesDts:
        return
    except CatchableError:
      discard
  writeFile(path, CoronetTypesDts)
