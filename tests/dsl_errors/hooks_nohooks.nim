import nimbase, nimbase/dsl

collection nohooks, base, NoHook:
  title: text
  hooks = false

proc useBinder(app: App) =
  discard app.onNoHookCreate(proc (e: DslEvent[NoHook, RecordEvent]) = discard)
