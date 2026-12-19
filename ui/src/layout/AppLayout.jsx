import { Link, Navigate, NavLink, Outlet, useNavigate } from 'react-router-dom'
import { useApp } from '../store/AppContext.jsx'
import { pb } from '../pb.js'
import Dropdown from '../components/Dropdown.jsx'

const mainLinks = [
  { to: '/collections', label: 'Collections', icon: 'bi-database' },
  { to: '/logs', label: 'Logs', icon: 'bi-bar-chart-line' },
  { to: '/settings', label: 'Settings', icon: 'bi-gear' },
]

function initialsOf(value) {
  const text = String(value || '').trim()
  if (!text) return 'SU'
  return text.slice(0, 2).toUpperCase()
}

export default function AppLayout() {
  const { superuser, settings, colorScheme, resolvedColorScheme, setColorScheme } = useApp()
  const navigate = useNavigate()
  const hideControls = !!settings?.meta?.hideControls

  if (!superuser) {
    return <Navigate to="/login" replace />
  }

  const handleLogout = () => {
    pb.authStore.clear()
    navigate('/login', { replace: true })
  }

  const schemeItems = [
    { label: 'Light', icon: 'bi-sun', active: colorScheme === 'light', onClick: () => setColorScheme('light') },
    { label: 'Dark', icon: 'bi-moon-stars', active: colorScheme === 'dark', onClick: () => setColorScheme('dark') },
    { label: 'Auto', icon: 'bi-circle-half', active: colorScheme === 'auto', onClick: () => setColorScheme('auto') },
  ]

  const accountItems = [
    { header: superuser.email || 'Superuser' },
    { divider: true },
    {
      label: 'Manage superusers',
      icon: 'bi-people',
      href: '#/collections?collection=_superusers',
    },
    { divider: true },
    { label: 'Logout', icon: 'bi-box-arrow-right', danger: true, onClick: handleLogout },
  ]

  return (
    <div className={`nb-app app d-flex flex-column${hideControls ? ' hide-controls' : ''}`}>
      <nav className="navbar navbar-expand border-bottom sticky-top bg-body nb-navbar py-2">
        <div className="container-fluid px-3 gap-2">
          <Link
            to="/collections"
            className="navbar-brand d-flex align-items-center gap-2 fw-semibold mb-0 me-3"
          >
            <i className="bi bi-database-fill text-primary fs-5" aria-hidden="true" />
            <span>Coronet</span>
          </Link>

          <ul className="navbar-nav flex-row gap-1 me-auto align-items-center">
            {mainLinks.map((link) => (
              <li className="nav-item" key={link.to}>
                <NavLink
                  to={link.to}
                  end={link.to !== '/settings'}
                  className={({ isActive }) =>
                    `nav-link d-flex align-items-center gap-2 px-2 px-sm-3 py-1 ${
                      isActive ? 'active' : ''
                    }`
                  }
                >
                  <i className={`bi ${link.icon}`} aria-hidden="true" />
                  <span>{link.label}</span>
                </NavLink>
              </li>
            ))}
          </ul>

          <div className="d-flex align-items-center gap-2">
            <Dropdown
              align="end"
              toggleClassName="btn btn-outline-secondary btn-sm d-inline-flex align-items-center"
              button={
                <i
                  className={`bi ${resolvedColorScheme === 'dark' ? 'bi-moon-stars' : 'bi-sun'}`}
                  aria-hidden="true"
                />
              }
              title="Color scheme"
              ariaLabel="Color scheme"
              items={schemeItems}
            />

            <Dropdown
              align="end"
              toggleClassName="btn btn-light border btn-sm d-inline-flex align-items-center gap-2"
              button={
                <>
                  <span className="nb-avatar">{initialsOf(superuser.email || superuser.name)}</span>
                  <span className="d-none d-md-inline small text-truncate" style={{ maxWidth: 180 }}>
                    {superuser.email || 'Superuser'}
                  </span>
                  <i className="bi bi-caret-down-fill small" aria-hidden="true" />
                </>
              }
              ariaLabel="Account menu"
              items={accountItems}
            />
          </div>
        </div>
      </nav>

      <main className="flex-grow-1 d-flex flex-column min-h-0">
        <Outlet />
      </main>
    </div>
  )
}
