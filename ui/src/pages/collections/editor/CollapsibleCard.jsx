import { useEffect, useState } from 'react'

export default function CollapsibleCard({
  title,
  icon,
  status,
  error = false,
  defaultOpen = false,
  children,
}) {
  const [open, setOpen] = useState(defaultOpen || error)

  useEffect(() => {
    if (error) setOpen(true)
  }, [error])

  return (
    <div className={`card mb-3 ${error ? 'border-danger' : ''}`}>
      <div className="card-header p-0">
        <button
          type="button"
          className="btn btn-link text-body text-decoration-none w-100 d-flex align-items-center gap-2 px-3 py-2 text-start"
          onClick={() => setOpen((value) => !value)}
          aria-expanded={open}
        >
          <i
            className={`bi ${open ? 'bi-chevron-down' : 'bi-chevron-right'} small text-body-secondary`}
            aria-hidden="true"
          />
          {icon && <i className={`bi ${icon}`} aria-hidden="true" />}
          <span className="fw-semibold flex-grow-1">{title}</span>
          {status && <span className="small text-body-secondary fw-normal">{status}</span>}
          {error && (
            <i
              className="bi bi-exclamation-circle-fill text-danger"
              title="This section has validation errors"
              aria-label="Section has validation errors"
            />
          )}
        </button>
      </div>
      {open && <div className="card-body border-top">{children}</div>}
    </div>
  )
}
