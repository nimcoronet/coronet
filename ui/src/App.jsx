import { Navigate, Route, Routes, HashRouter } from 'react-router-dom'

import { ToastProvider } from './components/Toasts.jsx'
import { ConfirmProvider } from './components/Confirm.jsx'
import { AppProvider, useApp } from './store/AppContext.jsx'

import AppLayout from './layout/AppLayout.jsx'
import GuestLayout from './layout/GuestLayout.jsx'

import Login from './pages/auth/Login.jsx'
import Installer from './pages/auth/Installer.jsx'
import RequestPasswordReset from './pages/auth/RequestPasswordReset.jsx'
import ConfirmPasswordReset from './pages/auth/ConfirmPasswordReset.jsx'
import ConfirmVerification from './pages/auth/ConfirmVerification.jsx'
import ConfirmEmailChange from './pages/auth/ConfirmEmailChange.jsx'

import CollectionsPage from './pages/collections/CollectionsPage.jsx'
import LogsPage from './pages/logs/LogsPage.jsx'

import SettingsLayout from './pages/settings/SettingsLayout.jsx'
import SettingsApplication from './pages/settings/SettingsApplication.jsx'
import SettingsMail from './pages/settings/SettingsMail.jsx'
import SettingsStorage from './pages/settings/SettingsStorage.jsx'
import SettingsBackups from './pages/settings/SettingsBackups.jsx'
import SettingsCrons from './pages/settings/SettingsCrons.jsx'
import SettingsExportCollections from './pages/settings/SettingsExportCollections.jsx'
import SettingsImportCollections from './pages/settings/SettingsImportCollections.jsx'
import SettingsSql from './pages/settings/SettingsSql.jsx'

function RootRedirect() {
  const { superuser } = useApp()
  return <Navigate to={superuser ? '/collections' : '/login'} replace />
}

export default function App() {
  return (
    <ToastProvider>
      <ConfirmProvider>
        <AppProvider>
          <HashRouter>
            <Routes>
              <Route path="/" element={<RootRedirect />} />

              <Route element={<GuestLayout />}>
                <Route path="/login" element={<Login />} />
                <Route path="/pbinstall/:token" element={<Installer />} />
                <Route path="/request-password-reset" element={<RequestPasswordReset />} />
              </Route>

              <Route element={<GuestLayout redirectIfAuth={false} />}>
                <Route path="/confirm-password-reset/:token" element={<ConfirmPasswordReset />} />
                <Route
                  path="/auth/confirm-password-reset/:token"
                  element={<ConfirmPasswordReset />}
                />
                <Route path="/confirm-verification/:token" element={<ConfirmVerification />} />
                <Route
                  path="/auth/confirm-verification/:token"
                  element={<ConfirmVerification />}
                />
                <Route path="/confirm-email-change/:token" element={<ConfirmEmailChange />} />
                <Route
                  path="/auth/confirm-email-change/:token"
                  element={<ConfirmEmailChange />}
                />
              </Route>

              <Route element={<AppLayout />}>
                <Route path="/collections" element={<CollectionsPage />} />
                <Route path="/logs" element={<LogsPage />} />
                <Route path="/settings" element={<SettingsLayout />}>
                  <Route index element={<SettingsApplication />} />
                  <Route path="mail" element={<SettingsMail />} />
                  <Route path="storage" element={<SettingsStorage />} />
                  <Route path="backups" element={<SettingsBackups />} />
                  <Route path="crons" element={<SettingsCrons />} />
                  <Route path="export-collections" element={<SettingsExportCollections />} />
                  <Route path="import-collections" element={<SettingsImportCollections />} />
                  <Route path="sql" element={<SettingsSql />} />
                </Route>
              </Route>

              <Route path="*" element={<Navigate to="/" replace />} />
            </Routes>
          </HashRouter>
        </AppProvider>
      </ConfirmProvider>
    </ToastProvider>
  )
}
