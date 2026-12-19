## The `coronet` executable.
import coronet
import coronet/jsvm

proc registerCliJsvm(app: App, opts: CliJsvmOptions) =
  ## Bridges the CLI's jsvm flags to the opt-in jsvm module. Only this binary
  ## imports jsvm; `import coronet` never compiles QuickJS.
  # --hooksPool is accepted and ignored: Coronet runs one VM per App.
  var cfg = defaultJsvmConfig()
  cfg.hooksDir = opts.hooksDir
  cfg.hooksWatch = opts.hooksWatch
  cfg.timeoutMs = opts.hooksTimeoutMs
  registerJsvm(app, cfg)

when isMainModule:
  let app = newApp()
  app.runCli(jsvmHook = registerCliJsvm)
