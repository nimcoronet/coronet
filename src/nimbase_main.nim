## The `nimbase` executable.
import nimbase

when isMainModule:
  let app = newApp()
  app.runCli()
