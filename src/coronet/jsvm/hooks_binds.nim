## JS hook registration globals (`onBootstrap`, `onRecordCreate`, ...),
## generated from the App hook table.

import std/[macros, tables, json]
import ./vm, ./models
import ../core/types
import ../core/logs
import ../tools/[hook, router]

export vm, models

type
  HookEntry = tuple[jsName, fieldName, eventClass: string]

const HookTable* = [
  ("onBootstrap", "onBootstrap", "BootstrapEvent"),
  ("onServe", "onServe", "ServeEvent"),
  ("onTerminate", "onTerminate", "TerminateEvent"),
  ("onSettingsReload", "onSettingsReload", "SettingsReloadEvent"),
  ("onBackupCreate", "onBackupCreate", "BackupEvent"),
  ("onBackupRestore", "onBackupRestore", "BackupEvent"),

  ("onModelValidate", "onModelValidate", "ModelEvent"),
  ("onModelCreate", "onModelCreate", "ModelEvent"),
  ("onModelCreateExecute", "onModelCreateExecute", "ModelEvent"),
  ("onModelAfterCreateSuccess", "onModelAfterCreateSuccess", "ModelEvent"),
  ("onModelAfterCreateError", "onModelAfterCreateError", "ModelErrorEvent"),
  ("onModelUpdate", "onModelUpdate", "ModelEvent"),
  ("onModelUpdateExecute", "onModelUpdateExecute", "ModelEvent"),
  ("onModelAfterUpdateSuccess", "onModelAfterUpdateSuccess", "ModelEvent"),
  ("onModelAfterUpdateError", "onModelAfterUpdateError", "ModelErrorEvent"),
  ("onModelDelete", "onModelDelete", "ModelEvent"),
  ("onModelDeleteExecute", "onModelDeleteExecute", "ModelEvent"),
  ("onModelAfterDeleteSuccess", "onModelAfterDeleteSuccess", "ModelEvent"),
  ("onModelAfterDeleteError", "onModelAfterDeleteError", "ModelErrorEvent"),

  ("onRecordEnrich", "onRecordEnrich", "RecordEnrichEvent"),
  ("onRecordValidate", "onRecordValidate", "RecordEvent"),
  ("onRecordCreate", "onRecordCreate", "RecordEvent"),
  ("onRecordCreateExecute", "onRecordCreateExecute", "RecordEvent"),
  ("onRecordAfterCreateSuccess", "onRecordAfterCreateSuccess", "RecordEvent"),
  ("onRecordAfterCreateError", "onRecordAfterCreateError", "RecordErrorEvent"),
  ("onRecordUpdate", "onRecordUpdate", "RecordEvent"),
  ("onRecordUpdateExecute", "onRecordUpdateExecute", "RecordEvent"),
  ("onRecordAfterUpdateSuccess", "onRecordAfterUpdateSuccess", "RecordEvent"),
  ("onRecordAfterUpdateError", "onRecordAfterUpdateError", "RecordErrorEvent"),
  ("onRecordDelete", "onRecordDelete", "RecordEvent"),
  ("onRecordDeleteExecute", "onRecordDeleteExecute", "RecordEvent"),
  ("onRecordAfterDeleteSuccess", "onRecordAfterDeleteSuccess", "RecordEvent"),
  ("onRecordAfterDeleteError", "onRecordAfterDeleteError", "RecordErrorEvent"),

  ("onCollectionValidate", "onCollectionValidate", "CollectionEvent"),
  ("onCollectionCreate", "onCollectionCreate", "CollectionEvent"),
  ("onCollectionAfterCreateSuccess", "onCollectionAfterCreateSuccess", "CollectionEvent"),
  ("onCollectionUpdate", "onCollectionUpdate", "CollectionEvent"),
  ("onCollectionAfterUpdateSuccess", "onCollectionAfterUpdateSuccess", "CollectionEvent"),
  ("onCollectionDelete", "onCollectionDelete", "CollectionEvent"),
  ("onCollectionAfterDeleteSuccess", "onCollectionAfterDeleteSuccess", "CollectionEvent"),

  ("onMailerSend", "onMailerSend", "MailerEvent"),
  ("onMailerRecordAuthAlertSend", "onMailerRecordAuthAlertSend", "MailerRecordEvent"),
  ("onMailerRecordPasswordResetSend", "onMailerRecordPasswordResetSend", "MailerRecordEvent"),
  ("onMailerRecordVerificationSend", "onMailerRecordVerificationSend", "MailerRecordEvent"),
  ("onMailerRecordEmailChangeSend", "onMailerRecordEmailChangeSend", "MailerRecordEvent"),
  ("onMailerRecordOTPSend", "onMailerRecordOTPSend", "MailerRecordEvent"),

  ("onRealtimeConnectRequest", "onRealtimeConnectRequest", "RealtimeConnectRequestEvent"),
  ("onRealtimeSubscribeRequest", "onRealtimeSubscribeRequest", "RealtimeSubscribeRequestEvent"),
  ("onRealtimeMessageSend", "onRealtimeMessageSend", "RealtimeMessageEvent"),

  ("onRecordsListRequest", "onRecordsListRequest", "RecordsListRequestEvent"),
  ("onRecordViewRequest", "onRecordViewRequest", "RecordRequestEvent"),
  ("onRecordCreateRequest", "onRecordCreateRequest", "RecordRequestEvent"),
  ("onRecordUpdateRequest", "onRecordUpdateRequest", "RecordRequestEvent"),
  ("onRecordDeleteRequest", "onRecordDeleteRequest", "RecordRequestEvent"),
  ("onRecordAuthRequest", "onRecordAuthRequest", "RecordAuthRequestEvent"),
  ("onRecordAuthWithPasswordRequest", "onRecordAuthWithPasswordRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordAuthWithOAuth2Request", "onRecordAuthWithOAuth2Request", "RecordAuthFlowRequestEvent"),
  ("onRecordAuthWithOTPRequest", "onRecordAuthWithOTPRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordAuthRefreshRequest", "onRecordAuthRefreshRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordRequestOTPRequest", "onRecordRequestOTPRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordRequestPasswordResetRequest", "onRecordRequestPasswordResetRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordConfirmPasswordResetRequest", "onRecordConfirmPasswordResetRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordRequestVerificationRequest", "onRecordRequestVerificationRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordConfirmVerificationRequest", "onRecordConfirmVerificationRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordRequestEmailChangeRequest", "onRecordRequestEmailChangeRequest", "RecordAuthFlowRequestEvent"),
  ("onRecordConfirmEmailChangeRequest", "onRecordConfirmEmailChangeRequest", "RecordAuthFlowRequestEvent"),
  ("onCollectionsListRequest", "onCollectionsListRequest", "CollectionsListRequestEvent"),
  ("onCollectionViewRequest", "onCollectionViewRequest", "CollectionRequestEvent"),
  ("onCollectionCreateRequest", "onCollectionCreateRequest", "CollectionRequestEvent"),
  ("onCollectionUpdateRequest", "onCollectionUpdateRequest", "CollectionRequestEvent"),
  ("onCollectionDeleteRequest", "onCollectionDeleteRequest", "CollectionRequestEvent"),
  ("onSettingsListRequest", "onSettingsListRequest", "SettingsRequestEvent"),
  ("onSettingsUpdateRequest", "onSettingsUpdateRequest", "SettingsRequestEvent"),
  ("onFileDownloadRequest", "onFileDownloadRequest", "FileDownloadRequestEvent"),
  ("onFileTokenRequest", "onFileTokenRequest", "FileTokenRequestEvent"),
  ("onBatchRequest", "onBatchRequest", "BatchRequestEvent")
]

proc tags*(e: RecordErrorEvent): seq[string] =
  if e.record != nil and e.record.collection != nil:
    @[e.record.collection.id, e.record.collection.name]
  else: @[]

proc tags*(e: ModelErrorEvent): seq[string] =
  if e.model.kind == mkRecord:
    if e.model.record != nil and e.model.record.collection != nil:
      return @[e.model.record.collection.id, e.model.record.collection.name]
  else:
    result = @["_collections"]

proc tags*(e: CollectionErrorEvent): seq[string] =
  if e.collection != nil: @[e.collection.id, e.collection.name] else: @[]

proc tags*(e: CollectionRequestEvent): seq[string] =
  if e.collection != nil: @[e.collection.id, e.collection.name] else: @[]

proc tags[T](e: T): seq[string] = @[]

proc tags*[T: HookEvent](e: T): seq[string] = @[]

proc isTransactionalHook(name: string): bool =
  ## Hooks fired as part of a save (before/inside the write transaction and
  ## execute hooks) cannot be awaited.
  case name
  of "onModelValidate", "onModelCreate", "onModelCreateExecute",
     "onModelUpdate", "onModelUpdateExecute", "onModelDelete",
     "onModelDeleteExecute",
     "onRecordValidate", "onRecordCreate", "onRecordCreateExecute",
     "onRecordUpdate", "onRecordUpdateExecute", "onRecordDelete",
     "onRecordDeleteExecute",
     "onCollectionValidate", "onCollectionCreate", "onCollectionUpdate",
     "onCollectionDelete":
    true
  else:
    false

type
  HookNextState = ref object
    vm: JsVm
    ev: HookEvent
    active: bool
    consumed: bool
    pendingNext: proc () {.closure.}

var
  hookNextStates = initTable[int, HookNextState]()
  hookNextCounter = 0
  hookNextFuncs = initTable[pointer, JSValue]()

proc hookEventNextProc(vm: JsVm, thisVal: JSValue, args: seq[JSValue]): JSValue =
  syncEventFromJs(vm, thisVal)
  let idV = vm.getProperty(thisVal, "__pbHookNextId")
  var id = -1
  try:
    if not jsIsUndefined(idV) and not jsIsNull(idV):
      id = int(vm.jsToInt32(idV))
  except CatchableError:
    id = -1
  finally:
    jsFree(vm, idV)
  if id >= 0 and hookNextStates.hasKey(id):
    let st = hookNextStates[id]
    if not st.isNil:
      if st.active and not st.ev.nextFn.isNil:
        st.consumed = true
        st.pendingNext = nil
        let f = st.ev.nextFn
        f()
        return qjs_undefined()
      if not st.consumed and not st.pendingNext.isNil:
        st.consumed = true
        let c = st.pendingNext
        st.pendingNext = nil
        c()
        return qjs_undefined()
  qjs_undefined()

proc warnTransactionalOnce(vm: JsVm, app: App, hookName: string) =
  if vm.warnedTransactionalHooks.hasKey(hookName): return
  vm.warnedTransactionalHooks[hookName] = true
  let msg = "JS " & hookName & " returned a pending Promise inside a database " &
    "transaction; it will not be awaited. Use $http.sendSync or move the " &
    "call to an After*Success hook."
  if app != nil:
    try:
      logs.logWarn(app, msg, %*{"hook": hookName})
    except CatchableError:
      discard
    if app.config.isDev:
      stderr.writeLine("[coronet] " & msg)
  else:
    stderr.writeLine("[coronet] " & msg)

proc bindHookGlobal*[T: HookEvent](vm: JsVm, app: App, jsName, className: string,
                                   hook: Hook[T]) =
  let capturedVm = vm
  let capturedApp = app
  let capturedName = jsName
  let capturedClass = className
  vm.defineFunction(jsName, proc (vm: JsVm, thisVal: JSValue,
                                  args: seq[JSValue]): JSValue =
    if args.len < 1 or not isCallable(vm, args[0]):
      raise newException(JsError, capturedName & " expects a handler function")
    let handlerIdx = vm.holdValue(args[0])
    var tags: seq[string] = @[]
    for i in 1 ..< args.len:
      tags.add argString(vm, args, i)

    let handler = proc (e: T) =
      if capturedVm.closed: return
      let hookEv = cast[HookEvent](e)
      let nextFn = hookNextFuncs.getOrDefault(cast[pointer](capturedVm), qjs_undefined())
      let stateId = block:
        inc hookNextCounter
        hookNextCounter
      let nst = HookNextState(vm: capturedVm, ev: hookEv, active: true,
                              pendingNext: hookEv.nextFn)
      hookNextStates[stateId] = nst
      let eObj = wrapEvent(capturedVm, hookEv, capturedClass)
      var keepState = false
      try:
        if not jsIsUndefined(nextFn):
          capturedVm.setProperty(eObj, "next", jsDupValue(capturedVm.ctx, nextFn))
        capturedVm.setProperty(eObj, "__pbHookNextId",
                               capturedVm.newInt(int64(stateId)))
        let fn = capturedVm.heldValue(handlerIdx)
        let res = capturedVm.callFunction(fn, qjs_undefined(), [eObj])
        nst.active = false
        try:
          if isPromise(res):
            keepState = true
            if isTransactionalHook(capturedName) and
               isPromisePending(capturedVm, res):
              warnTransactionalOnce(capturedVm, capturedApp, capturedName)
            let ctxName = "JS " & capturedName & " promise"
            let stId = stateId
            capturedVm.attachPromiseHandlers(res,
              proc (v: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
                hookNextStates.del(stId)
                qjs_undefined(),
              proc (v: JsVm, tv: JSValue, args: seq[JSValue]): JSValue =
                hookNextStates.del(stId)
                let reason = if args.len > 0: args[0] else: qjs_undefined()
                try:
                  let err = v.valueToException(reason)
                  if err of JsError:
                    logJsError(capturedApp, ctxName, (ref JsError)(err))
                  else:
                    if capturedApp != nil:
                      try:
                        logs.logError(capturedApp, ctxName,
                                      %*{"error": err.msg})
                      except CatchableError: discard
                except CatchableError as err2:
                  if capturedApp != nil:
                    try:
                      logs.logError(capturedApp, ctxName,
                                    %*{"error": err2.msg})
                    except CatchableError: discard
                qjs_undefined())
        finally:
          jsFree(capturedVm, res)
        capturedVm.drainJobsLogged()
      except ApiError as err:
        raise err
      except JsError as err:
        logJsError(capturedApp, "JS " & capturedName & " error", err)
        raise err
      finally:
        nst.active = false
        if not keepState:
          hookNextStates.del(stateId)
        jsFree(capturedVm, eObj)

    if tags.len > 0:
      discard hook.tagged(tags).bindFn(handler)
    else:
      discard hook.bindFn(handler)
    qjs_undefined(), 1)

macro generateHookBinds*(vm: typed, app: typed): untyped =
  result = newStmtList()
  for entry in HookTable:
    let jn = newLit(entry[0])
    let fn = entry[1]
    let cn = newLit(entry[2])
    let field = newDotExpr(app, ident(fn))
    result.add newCall(bindSym"bindHookGlobal", vm, app, jn, cn, field)

proc setupHooksBinds*(vm: JsVm) =
  let key = cast[pointer](vm)
  let nextFn = vm.newNativeFunction("__pbHookEventNext", hookEventNextProc, 0)
  hookNextFuncs[key] = nextFn
  vm.addCloseCallback(proc () =
    if hookNextFuncs.hasKey(key):
      let f = hookNextFuncs[key]
      hookNextFuncs.del(key)
      if vm.ctx != nil and not jsIsUndefined(f): jsFree(vm, f)
    var ids: seq[int] = @[]
    for id, st in hookNextStates:
      if st.vm == vm: ids.add id
    for id in ids: hookNextStates.del(id))
  generateHookBinds(vm, vm.app)
