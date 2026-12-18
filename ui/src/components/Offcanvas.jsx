import { useEffect, useId, useRef } from 'react'

export default function Offcanvas({
  show = false,
  onHide,
  title,
  placement = 'end',
  width,
  children,
  footer,
  className = '',
  bodyClassName = '',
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
    if (!bs?.Offcanvas) return

    const instance = bs.Offcanvas.getOrCreateInstance(el, {
      backdrop: true,
      scroll: true,
    })
    instanceRef.current = instance

    const handleHidden = () => {
      if (showRef.current) {
        onHideRef.current?.()
      }
    }
    el.addEventListener('hidden.bs.offcanvas', handleHidden)

    return () => {
      el.removeEventListener('hidden.bs.offcanvas', handleHidden)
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
  }, [])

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

  const style = width
    ? { width: typeof width === 'number' ? `${width}px` : width, maxWidth: '100vw' }
    : { maxWidth: '100vw' }

  return (
    <div
      className={`offcanvas offcanvas-${placement} ${className}`}
      tabIndex={-1}
      ref={ref}
      style={style}
      aria-labelledby={title ? titleId : undefined}
    >
      <div className="offcanvas-header border-bottom">
        <h5 className="offcanvas-title" id={titleId}>
          {title}
        </h5>
        <button
          type="button"
          className="btn-close"
          aria-label="Close"
          onClick={() => onHide?.()}
        />
      </div>
      <div className={`offcanvas-body ${bodyClassName}`}>{children}</div>
      {footer != null && (
        <div className="offcanvas-footer border-top p-3 d-flex justify-content-end gap-2">
          {footer}
        </div>
      )}
    </div>
  )
}
