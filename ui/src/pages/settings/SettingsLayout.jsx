import { NavLink, Outlet } from 'react-router-dom'
import * as bootstrapBundleModule from 'bootstrap/dist/js/bootstrap.bundle.min.js'
import './settings.css'

// The app shell's <Modal> wrapper reads the Bootstrap JS API from window.bootstrap.
// Ensure it is available when the bundle was imported as a module (Vite CJS interop).
const bootstrapApi = bootstrapBundleModule?.default || bootstrapBundleModule
if (typeof window !== 'undefined' && !window.bootstrap && bootstrapApi?.Modal) {
  window.bootstrap = bootstrapApi
}

const settingsNavGroups = [
  {
    name: 'System',
    items: [
      { to: '/settings', label: 'Application', icon: 'bi-house-gear' },
      { to: '/settings/mail', label: 'Mail settings', icon: 'bi-send' },
      { to: '/settings/storage', label: 'Files storage', icon: 'bi-hdd' },
      { to: '/settings/backups', label: 'Backups', icon: 'bi-archive' },
      { to: '/settings/crons', label: 'Crons', icon: 'bi-clock' },
    ],
  },
  {
    name: 'Sync',
    items: [
      { to: '/settings/export-collections', label: 'Export collections', icon: 'bi-box-arrow-up' },
      { to: '/settings/import-collections', label: 'Import collections', icon: 'bi-box-arrow-in-down' },
    ],
  },
  {
    name: 'Debug',
    items: [
      { to: '/settings/sql', label: 'SQL console', icon: 'bi-terminal' },
    ],
  },
]

export default function SettingsLayout() {
  return (
    <div className="d-flex flex-grow-1 flex-column flex-md-row min-h-0">
      <aside
        className="nb-settings-sidebar settings-sidebar border-end bg-body-tertiary p-3"
        aria-label="Settings navigation"
      >
        {settingsNavGroups.map((group) => (
          <details key={group.name} open data-group={group.name} className="mb-2">
            <summary className="text-uppercase small text-body-secondary fw-semibold px-2 py-1">
              {group.name}
            </summary>
            <nav className="nav flex-column mt-1">
              {group.items.map((item) => (
                <NavLink
                  key={item.to}
                  to={item.to}
                  end={item.to === '/settings'}
                  className={({ isActive }) =>
                    `nav-link d-flex align-items-center gap-2 py-1 px-2 rounded ${
                      isActive ? 'active' : ''
                    }`
                  }
                >
                  <i className={`bi ${item.icon}`} aria-hidden="true" />
                  <span>{item.label}</span>
                </NavLink>
              ))}
            </nav>
          </details>
        ))}
      </aside>

      <div className="flex-grow-1 min-w-0">
        <Outlet />
      </div>
    </div>
  )
}
