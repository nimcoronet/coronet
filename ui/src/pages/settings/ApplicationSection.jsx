import { useEffect, useState } from 'react'

export default function ApplicationSection({
  title,
  summary,
  error = false,
  defaultOpen = false,
  icon,
  children,
}) {
  const [open, setOpen] = useState(defaultOpen)

  useEffect(() => {
    if (error) setOpen(true)
  }, [error])

  return (
    <div className={`card mb-3 ${error ? 'border-danger' : ''}`}>
      <button
        type="button"
        className="nb-settings-section-header"
        onClick={() => setOpen((prev) => !prev)}
        aria-expanded={open}
      >
        {icon ? <i className={`bi ${icon} text-body-secondary`} aria-hidden="true" /> : null}
        <span className="fw-semibold flex-grow-1">{title}</span>
        {summary != null ? <span className="small text-body-secondary">{summary}</span> : null}
        {error ? (
          <i
            className="bi bi-exclamation-circle-fill text-danger"
            title="Has validation errors"
            aria-label="Has validation errors"
          />
        ) : null}
        <i
          className={`bi ${open ? 'bi-chevron-up' : 'bi-chevron-down'} text-body-secondary`}
          aria-hidden="true"
        />
      </button>
      {open ? <div className="nb-settings-section-body p-3">{children}</div> : null}
    </div>
  )
}
