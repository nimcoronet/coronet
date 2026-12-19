import { Navigate, Outlet } from 'react-router-dom'
import { useApp } from '../store/AppContext.jsx'

export default function GuestLayout({ redirectIfAuth = true }) {
  const { superuser, settings } = useApp()
  const hideControls = !!settings?.meta?.hideControls

  if (redirectIfAuth && superuser) {
    return <Navigate to="/" replace />
  }

  return (
    <div
      className={`nb-guest app min-vh-100 d-flex align-items-center justify-content-center p-3${
        hideControls ? ' hide-controls' : ''
      }`}
    >
      <div className="card shadow-sm nb-guest-card w-100">
        <div className="card-body p-4 p-sm-5">
          <div className="text-center mb-4">
            <div className="nb-brand-mark mb-3">
              <i className="bi bi-database-fill" aria-hidden="true" />
            </div>
            <h1 className="h4 fw-semibold mb-1">Coronet</h1>
            <div className="text-body-secondary small">Administration dashboard</div>
          </div>
          <Outlet />
        </div>
      </div>
    </div>
  )
}
