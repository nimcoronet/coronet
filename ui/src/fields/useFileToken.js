import { useEffect, useState } from 'react'
import { getCachedFileTokenSync, getFileToken } from './fileUtils.js'

export function useFileToken(enabled) {
  const [token, setToken] = useState(() => (enabled ? getCachedFileTokenSync() : ''))

  useEffect(() => {
    if (!enabled) {
      setToken('')
      return undefined
    }
    const cached = getCachedFileTokenSync()
    if (cached) {
      setToken(cached)
      return undefined
    }
    let alive = true
    getFileToken().then((result) => {
      if (alive && result) setToken(result)
    })
    return () => {
      alive = false
    }
  }, [enabled])

  return enabled ? token : ''
}
