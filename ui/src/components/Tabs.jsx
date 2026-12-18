export default function Tabs({
  tabs = [],
  active,
  onChange,
  className = '',
  fill = false,
  pills = false,
}) {
  return (
    <ul
      className={`nav ${pills ? 'nav-pills' : 'nav-tabs'} ${fill ? 'nav-fill' : ''} ${className}`}
      role="tablist"
    >
      {tabs.map((tab) => {
        const key = tab.key ?? tab.id
        const isActive = key === active
        return (
          <li className="nav-item" role="presentation" key={key}>
            <button
              type="button"
              role="tab"
              aria-selected={isActive}
              className={`nav-link d-inline-flex align-items-center gap-1 ${
                isActive ? 'active' : ''
              }`}
              onClick={() => !tab.disabled && onChange?.(key)}
              disabled={tab.disabled}
            >
              {tab.icon && <i className={`bi ${tab.icon}`} aria-hidden="true" />}
              <span>{tab.label}</span>
              {tab.error && (
                <i
                  className="bi bi-exclamation-circle-fill text-danger"
                  title={typeof tab.error === 'string' ? tab.error : 'Has errors'}
                />
              )}
              {tab.badge != null && (
                <span className="badge text-bg-secondary rounded-pill">{tab.badge}</span>
              )}
            </button>
          </li>
        )
      })}
    </ul>
  )
}
