export default function EmptyState({
  icon = 'bi-inbox',
  title,
  message,
  children,
  className = '',
}) {
  return (
    <div
      className={`d-flex flex-column align-items-center justify-content-center text-center py-5 px-3 text-body-secondary ${className}`}
    >
      <i className={`bi ${icon} display-5 mb-3 opacity-50`} aria-hidden="true" />
      {title && <div className="fw-semibold text-body fs-5 mb-1">{title}</div>}
      {message && <div className="small mb-3">{message}</div>}
      {children && <div className="d-flex gap-2 flex-wrap justify-content-center">{children}</div>}
    </div>
  )
}
