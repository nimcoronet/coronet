export default function Dropdown({
  button,
  label,
  icon,
  items,
  children,
  align = 'start',
  variant = 'outline-secondary',
  size = 'sm',
  className = '',
  toggleClassName = '',
  menuClassName = '',
  title,
  ariaLabel,
  disabled = false,
}) {
  const btnClass =
    toggleClassName ||
    `btn btn-${variant} ${size ? `btn-${size}` : ''} dropdown-toggle d-inline-flex align-items-center gap-1`

  return (
    <div className={`dropdown ${className}`}>
      <button
        type="button"
        className={btnClass}
        data-bs-toggle="dropdown"
        aria-expanded="false"
        title={title}
        aria-label={ariaLabel}
        disabled={disabled}
      >
        {button ?? (
          <>
            {icon && <i className={`bi ${icon}`} aria-hidden="true" />}
            {label && <span>{label}</span>}
          </>
        )}
      </button>
      <ul className={`dropdown-menu dropdown-menu-${align} ${menuClassName}`}>
        {children ??
          (items || []).map((item, index) => {
            if (item.divider) {
              return (
                <li key={`divider-${index}`}>
                  <hr className="dropdown-divider" />
                </li>
              )
            }
            if (item.header) {
              return (
                <li key={`header-${index}`}>
                  <span className="dropdown-header">{item.header}</span>
                </li>
              )
            }
            const itemClass = `dropdown-item${item.danger ? ' text-danger' : ''}${
              item.active ? ' active' : ''
            }${item.disabled ? ' disabled' : ''}`
            const content = (
              <>
                {item.icon && <i className={`bi ${item.icon} me-2`} aria-hidden="true" />}
                {item.label}
                {item.hint && <span className="ms-2 text-body-secondary small">{item.hint}</span>}
              </>
            )
            if (item.href) {
              return (
                <li key={item.key ?? index}>
                  <a
                    className={itemClass}
                    href={item.href}
                    target={item.target}
                    rel={item.target === '_blank' ? 'noopener noreferrer' : undefined}
                    onClick={item.onClick}
                    aria-disabled={item.disabled || undefined}
                  >
                    {content}
                  </a>
                </li>
              )
            }
            return (
              <li key={item.key ?? index}>
                <button
                  type="button"
                  className={itemClass}
                  onClick={item.onClick}
                  disabled={item.disabled}
                >
                  {content}
                </button>
              </li>
            )
          })}
      </ul>
    </div>
  )
}
