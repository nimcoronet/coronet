import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react'

const ToastContext = createContext(null)
let nextToastId = 0

export function ToastProvider({ children }) {
  const [toasts, setToasts] = useState([])
  const timers = useRef(new Map())

  const remove = useCallback((id, animate = true) => {
    const timer = timers.current.get(id)
    if (timer) {
      clearTimeout(timer)
      timers.current.delete(id)
    }
    if (!animate) {
      setToasts((prev) => prev.filter((t) => t.id !== id))
      return
    }
    setToasts((prev) => prev.map((t) => (t.id === id ? { ...t, removing: true } : t)))
    window.setTimeout(() => {
      setToasts((prev) => prev.filter((t) => t.id !== id))
    }, 150)
  }, [])

  const add = useCallback(
    (message, type, duration) => {
      const id = ++nextToastId
      const toast = { id, message, type, removing: false }
      setToasts((prev) => [toast, ...prev].slice(0, 12))
      const timer = window.setTimeout(() => remove(id), duration)
      timers.current.set(id, timer)
    },
    [remove],
  )

  const api = useMemo(
    () => ({
      success: (message) => add(message, 'success', 3000),
      error: (message) => add(message, 'error', 3500),
      info: (message) => add(message, 'info', 3000),
      remove,
    }),
    [add, remove],
  )

  useEffect(() => {
    return () => {
      timers.current.forEach((timer) => clearTimeout(timer))
      timers.current.clear()
    }
  }, [])

  return (
    <ToastContext.Provider value={api}>
      {children}
      <div
        className="toast-container position-fixed bottom-0 end-0 p-3 nb-toasts"
        aria-live="polite"
        aria-atomic="true"
      >
        {toasts.map((toast) => {
          const icon =
            toast.type === 'success'
              ? 'bi-check-circle-fill text-success'
              : toast.type === 'error'
                ? 'bi-exclamation-triangle-fill text-danger'
                : 'bi-info-circle-fill text-primary'
          return (
            <div
              key={toast.id}
              className={`toast show align-items-center bg-body border nb-toast nb-toast-${toast.type} ${
                toast.removing ? 'opacity-0' : ''
              }`}
              role="status"
              style={{ transition: 'opacity 150ms ease' }}
            >
              <div className="d-flex align-items-center">
                <div className="toast-body d-flex align-items-start gap-2 flex-grow-1">
                  <i className={`bi ${icon} flex-shrink-0 mt-1`} aria-hidden="true" />
                  <div className="flex-grow-1 text-break" style={{ whiteSpace: 'pre-line' }}>
                    {toast.message}
                  </div>
                </div>
                <button
                  type="button"
                  className="btn-close me-2 m-auto"
                  aria-label="Close"
                  onClick={() => remove(toast.id)}
                />
              </div>
            </div>
          )
        })}
      </div>
    </ToastContext.Provider>
  )
}

export function useToast() {
  const ctx = useContext(ToastContext)
  if (!ctx) throw new Error('useToast must be used within a ToastProvider')
  return ctx
}
