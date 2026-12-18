import { useState } from 'react'
import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'
import MailTestModal from './MailTestModal.jsx'
import {
  SettingsPage,
  SettingsLoader,
  useSettingsForm,
} from './settingsCommon.jsx'

const MAIL_SECTIONS = ['meta', 'smtp']

function normalizeMailSettings(server) {
  const s = server || {}
  return {
    meta: {
      senderName: '',
      senderAddress: '',
      ...(s.meta || {}),
    },
    smtp: Object.assign(
      {
        enabled: false,
        port: 587,
        host: '',
        username: '',
        tls: false,
        localName: '',
      },
      s.smtp || {},
      { authMethod: s.smtp?.authMethod || 'PLAIN' },
    ),
  }
}

function toServerMail(form, chosen) {
  const out = {}
  for (const key of chosen) out[key] = form[key]
  return out
}

export default function SettingsMail() {
  const {
    loading,
    saving,
    form,
    errors,
    setField,
    dirty,
    save,
    reset,
    reload,
  } = useSettingsForm(normalizeMailSettings, toServerMail, MAIL_SECTIONS)
  const [showMoreSmtp, setShowMoreSmtp] = useState(false)
  const [showTestModal, setShowTestModal] = useState(false)

  if (loading || !form) {
    if (!loading && !form) {
      return (
        <SettingsPage title="Mail settings">
          <div className="alert alert-danger d-flex align-items-center justify-content-between gap-2">
            <span>Failed to load mail settings.</span>
            <button type="button" className="btn btn-sm btn-outline-danger" onClick={reload}>
              Retry
            </button>
          </div>
        </SettingsPage>
      )
    }
    return <SettingsLoader title="Mail settings" />
  }

  const { meta, smtp } = form
  const passwordRedacted = smtp.password === undefined || smtp.password === '******'
  const passwordValue = passwordRedacted ? '' : smtp.password ?? ''

  const handleSave = async () => {
    await save({ successMessage: 'Successfully saved mail settings.' })
  }

  return (
    <SettingsPage
      title="Mail settings"
      description="Configure common settings for sending emails."
    >
      <div className="card mb-3">
        <div className="card-body">
          <h2 className="h5 mb-3">Sender</h2>
          <div className="row g-3">
            <div className="col-md-6">
              <Field
                label="Sender name"
                name="meta.senderName"
                errors={errors}
                className="mb-0"
              >
                <input
                  type="text"
                  className="form-control"
                  name="meta.senderName"
                  value={meta.senderName || ''}
                  onChange={(event) => setField('meta.senderName', event.target.value)}
                  required
                  disabled={saving}
                />
              </Field>
            </div>
            <div className="col-md-6">
              <Field
                label="Sender address"
                name="meta.senderAddress"
                errors={errors}
                className="mb-0"
              >
                <input
                  type="email"
                  className="form-control"
                  name="meta.senderAddress"
                  value={meta.senderAddress || ''}
                  onChange={(event) => setField('meta.senderAddress', event.target.value)}
                  required
                  disabled={saving}
                />
              </Field>
            </div>
          </div>
        </div>
      </div>

      <div className="card mb-3">
        <div className="card-body">
          <Field name="smtp.enabled" errors={errors} className="mb-0">
            <Toggle
              id="smtp-enabled"
              label="Use SMTP mail server (recommended)"
              checked={!!smtp.enabled}
              onChange={(checked) => setField('smtp.enabled', checked)}
              disabled={saving}
            />
          </Field>
          <div className="form-text mt-1">
            When disabled, the local unix <code>sendmail</code> executable is used if available.
          </div>

          {smtp.enabled ? (
            <div className="border-top pt-3 mt-3">
              <div className="row g-3">
                <div className="col-md-8">
                  <Field
                    label="SMTP server host"
                    name="smtp.host"
                    errors={errors}
                    className="mb-0"
                  >
                    <input
                      type="text"
                      className="form-control"
                      name="smtp.host"
                      value={smtp.host || ''}
                      onChange={(event) => setField('smtp.host', event.target.value)}
                      placeholder="smtp.example.com"
                      autoComplete="off"
                      required
                      disabled={saving}
                    />
                  </Field>
                </div>
                <div className="col-md-4">
                  <Field label="Port" name="smtp.port" errors={errors} className="mb-0">
                    <input
                      type="number"
                      className="form-control"
                      name="smtp.port"
                      min={0}
                      step={1}
                      value={smtp.port ?? ''}
                      onChange={(event) =>
                        setField(
                          'smtp.port',
                          event.target.value === '' ? '' : Number(event.target.value),
                        )
                      }
                      required
                      disabled={saving}
                    />
                  </Field>
                </div>
              </div>

              <div className="row g-3 mt-0">
                <div className="col-md-6">
                  <Field
                    label="Username"
                    name="smtp.username"
                    errors={errors}
                    className="mb-0"
                  >
                    <input
                      type="text"
                      className="form-control"
                      name="smtp.username"
                      value={smtp.username || ''}
                      onChange={(event) => setField('smtp.username', event.target.value)}
                      autoComplete="off"
                      disabled={saving}
                    />
                  </Field>
                </div>
                <div className="col-md-6">
                  <Field
                    label="Password"
                    name="smtp.password"
                    errors={errors}
                    className="mb-0"
                  >
                    <input
                      type="password"
                      className="form-control"
                      name="smtp.password"
                      value={passwordValue}
                      onChange={(event) => setField('smtp.password', event.target.value)}
                      onKeyDown={(event) => {
                        if (
                          event.key === 'Backspace' &&
                          passwordRedacted &&
                          !event.currentTarget.value
                        ) {
                          event.preventDefault()
                          setField('smtp.password', '')
                        }
                      }}
                      placeholder={passwordRedacted ? '* * * * * *' : ''}
                      autoComplete="new-password"
                      disabled={saving}
                    />
                  </Field>
                </div>
              </div>

              <button
                type="button"
                className="btn btn-sm btn-link p-0 text-decoration-none mt-3"
                onClick={() => setShowMoreSmtp((prev) => !prev)}
                aria-expanded={showMoreSmtp}
              >
                <i
                  className={`bi ${showMoreSmtp ? 'bi-chevron-up' : 'bi-chevron-down'} me-1`}
                  aria-hidden="true"
                />
                {showMoreSmtp ? 'Hide more options' : 'Show more options'}
              </button>

              {showMoreSmtp ? (
                <div className="row g-3 mt-0">
                  <div className="col-md-4">
                    <Field label="TLS" name="smtp.tls" errors={errors} className="mb-0">
                      <select
                        className="form-select"
                        name="smtp.tls"
                        value={String(!!smtp.tls)}
                        onChange={(event) => setField('smtp.tls', event.target.value === 'true')}
                        disabled={saving}
                        required
                      >
                        <option value="false">Auto (StartTLS)</option>
                        <option value="true">Always</option>
                      </select>
                    </Field>
                  </div>
                  <div className="col-md-4">
                    <Field
                      label="Auth method"
                      name="smtp.authMethod"
                      errors={errors}
                      className="mb-0"
                    >
                      <select
                        className="form-select"
                        name="smtp.authMethod"
                        value={smtp.authMethod || 'PLAIN'}
                        onChange={(event) => setField('smtp.authMethod', event.target.value)}
                        disabled={saving}
                        required
                      >
                        <option value="PLAIN">PLAIN</option>
                        <option value="LOGIN">LOGIN</option>
                      </select>
                    </Field>
                  </div>
                  <div className="col-md-4">
                    <Field
                      label="EHLO/HELO domain"
                      name="smtp.localName"
                      errors={errors}
                      className="mb-0"
                      help="Some relays such as Gmail may require it to match the sending domain."
                    >
                      <input
                        type="text"
                        className="form-control"
                        name="smtp.localName"
                        value={smtp.localName || ''}
                        onChange={(event) => setField('smtp.localName', event.target.value)}
                        placeholder="Default to localhost"
                        autoComplete="off"
                        disabled={saving}
                      />
                    </Field>
                  </div>
                </div>
              ) : null}
            </div>
          ) : null}
        </div>
      </div>

      <div className="d-flex justify-content-end gap-2 flex-wrap mt-3">
        {dirty ? (
          <>
            <button
              type="button"
              className="btn btn-outline-secondary"
              onClick={reset}
              disabled={saving}
            >
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              onClick={handleSave}
              disabled={saving}
            >
              {saving ? (
                <>
                  <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                  Saving...
                </>
              ) : (
                'Save changes'
              )}
            </button>
          </>
        ) : (
          <button
            type="button"
            className="btn btn-outline-primary"
            onClick={() => setShowTestModal(true)}
            disabled={saving}
          >
            <i className="bi bi-envelope-check me-1" aria-hidden="true" />
            Send test email
          </button>
        )}
      </div>

      <MailTestModal show={showTestModal} onHide={() => setShowTestModal(false)} />
    </SettingsPage>
  )
}
