export default function Placeholder({
  title,
  icon = 'bi-tools',
  description,
  children,
}) {
  return (
    <div className="nb-page">
      <div className="nb-page-header">
        <div>
          <h2 className="h4 mb-1 d-flex align-items-center gap-2">
            <i className={`bi ${icon} text-primary`} aria-hidden="true" />
            <span>{title}</span>
          </h2>
          {description && <p className="text-body-secondary mb-0">{description}</p>}
        </div>
      </div>

      <div className="card nb-placeholder">
        <div className="card-body text-center py-5 text-body-secondary">
          <i className={`bi ${icon} display-6 d-block mb-3 opacity-50`} aria-hidden="true" />
          <div className="fw-semibold text-body mb-1">{title}</div>
          <div className="small">This section is not implemented yet.</div>
          {children && <div className="mt-3">{children}</div>}
        </div>
      </div>
    </div>
  )
}
