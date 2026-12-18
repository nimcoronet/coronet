import PocketBase from 'pocketbase'

// The admin UI is served at /_/ so "../" resolves to the NimBase server root.
export const pb = new PocketBase(import.meta.env.VITE_BACKEND_URL || '../')
export default pb

export function isAbort(err) {
  return !!(err && (err.isAbort || err.name === 'AbortError'))
}

export function isUnauthorized(err) {
  return err?.status === 401
}

export function getApiErrorData(err) {
  const data = err?.response?.data
  return data && typeof data === 'object' ? data : {}
}

export function getByPath(obj, path) {
  if (obj == null || path == null || path === '') return undefined
  return String(path)
    .split('.')
    .reduce((acc, key) => (acc == null ? undefined : acc[key]), obj)
}

export function resolveError(errors, path) {
  const value = getByPath(errors, path)
  if (!value) return ''
  if (typeof value === 'string') return value
  if (typeof value === 'object') {
    if (typeof value.message === 'string') return value.message
    return Object.entries(value)
      .map(([key, val]) => {
        const msg = typeof val === 'object' && val ? val.message ?? JSON.stringify(val) : String(val)
        return `${key}: ${msg}`
      })
      .join('\n')
  }
  return String(value)
}

export function formatApiError(err, fallback = 'Something went wrong!') {
  if (!err) return fallback
  return err.response?.message || err.message || fallback
}

export function clearAuthAndRedirect() {
  try {
    pb.cancelAllRequests()
  } catch {
    // ignore
  }
  pb.authStore.clear()
  if (!window.location.hash.startsWith('#/login')) {
    window.location.hash = '#/login'
  }
}

/**
 * Shared error handling helper following the project conventions.
 * Returns true if the error was an abort (caller can simply `return`).
 */
export function handleApiError(err, toast, setErrors, fallback = 'Something went wrong!') {
  if (isAbort(err)) return true
  if (isUnauthorized(err)) {
    clearAuthAndRedirect()
    return false
  }
  if (toast) toast.error(formatApiError(err, fallback))
  if (setErrors) setErrors(getApiErrorData(err))
  return false
}
