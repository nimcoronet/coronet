import { useEffect, useId, useRef } from 'react'

export default function Modal({
  show = false,
  onHide,
  title,
  size,
  footer,
  children,
  backdrop = true,
  keyboard = true,
  closeButton = true,
  className = '',
  bodyClassName = '',
  scrollable = false,
}) {
  const ref = useRef(null)
  const instanceRef = useRef(null)
  const showRef = useRef(show)
  const onHideRef = useRef(onHide)
  const titleId = useId()

  showRef.current = show
  onHideRef.current = onHide

  useEffect(() => {
    const el = ref.current
    if (!el) return
    const bs = window.bootstrap
    if (!bs?.Modal) return

    const instance = bs.Modal.getOrCreateInstance(el, {
      backdrop,
      keyboard,
      focus: true,
    })
    instanceRef.current = instance

    const handleHidden = () => {
      if (showRef.current) {
        onHideRef.current?.()
      }
    }
    el.addEventListener('hidden.bs.modal', handleHidden)

    return () => {
      el.removeEventListener('hidden.bs.modal', handleHidden)
      if (el.classList.contains('show')) {
        try {
          instance.hide()
        } catch {
          // ignore
        }
      }
      try {
        instance.dispose()
      } catch {
        // ignore
      }
      instanceRef.current = null
    }
  }, [backdrop, keyboard])

  useEffect(() => {
    const instance = instanceRef.current
    if (!instance) return
    const el = ref.current
    if (show) {
      if (el && !el.classList.contains('show')) {
        try {
          instance.show()
        } catch {
          // ignore
        }
      }
    } else if (el && el.classList.contains('show')) {
      try {
        instance.hide()
      } catch {
        // ignore
      }
    }
  }, [show])

  const hasHeader = Boolean(title) || closeButton

  return (
    <div
      className="modal fade"
      ref={ref}
      tabIndex={-1}
      aria-hidden="true"
      aria-labelledby={title ? titleId : undefined}
    >
      <div
        className={`modal-dialog modal-dialog-centered ${size ? `modal-${size}` : ''} ${
          scrollable ? 'modal-dialog-scrollable' : ''
        } ${className}`}
      >
        <div className="modal-content">
          {hasHeader && (
            <div className="modal-header">
              {title && (
                <h5 className="modal-title" id={titleId}>
                  {title}
                </h5>
              )}
              {closeButton && (
                <button
                  type="button"
                  className="btn-close"
                  aria-label="Close"
                  onClick={() => onHide?.()}
                />
              )}
            </div>
          )}
          <div className={`modal-body ${bodyClassName}`}>{children}</div>
          {footer != null && <div className="modal-footer">{footer}</div>}
        </div>
      </div>
    </div>
  )
}
