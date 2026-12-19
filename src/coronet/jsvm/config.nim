## jsvm configuration (mirrors PocketBase's jsvm.Config for the supported subset).

const DefaultJsvmHooksFilesPattern* = r"^.*(\.pb\.js|\.pb\.ts)$"
const DefaultJsvmTimeoutMs* = 30_000
const DefaultJsvmMemoryLimitMb* = 256
const DefaultJsvmHttpMaxConcurrent* = 32

type
  JsvmConfig* = object
    hooksDir*: string          ## default: <dataDir>/../pb_hooks (PocketBase default)
    hooksWatch*: bool          ## restart the app when a *.pb.js file changes (later phase)
    hooksFilesPattern*: string ## default r"^.*(\.pb\.js|\.pb\.ts)$"
    timeoutMs*: int            ## per top-level JS invocation, default 30_000; 0 = none
    memoryLimitMb*: int        ## JS_SetMemoryLimit, default 256; 0 = none
    httpMaxConcurrent*: int    ## max concurrent async $http.send calls, default 32

proc defaultJsvmConfig*(): JsvmConfig =
  JsvmConfig(
    hooksDir: "",
    hooksWatch: false,
    hooksFilesPattern: DefaultJsvmHooksFilesPattern,
    timeoutMs: DefaultJsvmTimeoutMs,
    memoryLimitMb: DefaultJsvmMemoryLimitMb,
    httpMaxConcurrent: DefaultJsvmHttpMaxConcurrent,
  )
