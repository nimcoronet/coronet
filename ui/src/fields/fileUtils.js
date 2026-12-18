import { pb } from '../pb.js'

let tokenCache = { token: '', expiresAt: 0 }
let pendingPromise = null

function readExpiry(token) {
  try {
    const part = String(token).split('.')[1]
    if (!part) return 0
    const payload = JSON.parse(atob(part.replace(/-/g, '+').replace(/_/g, '/')))
    if (payload?.exp) return Number(payload.exp) * 1000
  } catch {
    // ignore
  }
  return 0
}

export function getCachedFileTokenSync() {
  if (tokenCache.token && Date.now() < tokenCache.expiresAt - 5000) return tokenCache.token
  return ''
}

export async function getFileToken() {
  const cached = getCachedFileTokenSync()
  if (cached) return cached
  if (!pendingPromise) {
    pendingPromise = pb.files
      .getToken({ requestKey: null })
      .then((token) => {
        const expiresAt = readExpiry(token) || Date.now() + 5 * 60 * 1000
        tokenCache = { token: token || '', expiresAt }
        return token || ''
      })
      .catch(() => '')
      .finally(() => {
        pendingPromise = null
      })
  }
  return pendingPromise
}

export function clearFileTokenCache() {
  tokenCache = { token: '', expiresAt: 0 }
}

export function buildFileUrl(record, collection, filename, options = {}) {
  if (!filename) return ''
  const target = {
    id: record?.id || record?.recordId || '',
    collectionId: record?.collectionId || collection?.id || '',
    collectionName: record?.collectionName || collection?.name || '',
  }
  if (!target.id || (!target.collectionId && !target.collectionName)) return ''
  return pb.files.getURL(target, filename, options)
}
