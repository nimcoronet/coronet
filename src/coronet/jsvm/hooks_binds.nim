## JS hook registration globals (`onBootstrap`, `onRecordCreate`, ...),
## generated from the App hook table.

import std/macros
import ./vm, ./models
import ../core/types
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
      let eObj = wrapEvent(capturedVm, cast[HookEvent](e), capturedClass)
      try:
        let fn = capturedVm.heldValue(handlerIdx)
        let res = capturedVm.callFunction(fn, qjs_undefined(), [eObj])
        jsFree(capturedVm, res)
      except ApiError as err:
        raise err
      except JsError as err:
        logJsError(capturedApp, "JS " & capturedName & " error", err)
        raise err
      finally:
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
  generateHookBinds(vm, vm.app)
