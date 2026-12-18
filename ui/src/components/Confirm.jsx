import { createContext, useCallback, useContext, useMemo, useRef, useState } from 'react'
import Modal from './Modal.jsx'

const ConfirmContext = createContext(null)

export function ConfirmProvider({ children }) {
  const [state, setState] = useState(null)
  const resolverRef = useRef(null)

  const confirm = useCallback((message, options = {}) => {
    return new Promise((resolve) => {
      if (resolverRef.current) {
        resolverRef.current(false)
      }
      resolverRef.current = resolve
      setState({
        message,
        yesText: options.yesText || 'Yes',
        noText: options.noText || 'No',
        danger: !!options.danger,
        title: options.title || '',
      })
    })
  }, [])

  const finish = useCallback((result) => {
    const resolve = resolverRef.current
    resolverRef.current = null
    setState(null)
    if (resolve) resolve(result)
  }, [])

  const value = useMemo(() => ({ confirm }), [confirm])

  return (
    <ConfirmContext.Provider value={value}>
      {children}
      <Modal
        show={!!state}
        onHide={() => finish(false)}
        size="sm"
        closeButton={false}
        backdrop="static"
        keyboard={false}
        title={state?.title || undefined}
        footer={
          <>
            <button
              type="button"
              className="btn btn-secondary w-50"
              onClick={() => finish(false)}
            >
              {state?.noText || 'No'}
            </button>
            <button
              type="button"
              className={`btn w-50 ${state?.danger ? 'btn-danger' : 'btn-primary'}`}
              onClick={() => finish(true)}
            >
              {state?.yesText || 'Yes'}
            </button>
          </>
        }
      >
        <div className="fs-6">{state?.message}</div>
      </Modal>
    </ConfirmContext.Provider>
  )
}

export function useConfirm() {
  const ctx = useContext(ConfirmContext)
  if (!ctx) throw new Error('useConfirm must be used within a ConfirmProvider')
  return ctx.confirm
}
