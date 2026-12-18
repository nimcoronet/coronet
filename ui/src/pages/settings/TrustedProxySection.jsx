import Field from '../../components/Field.jsx'
import { hasErrorsAt, splitList } from './settingsCommon.jsx'
import ApplicationSection from './ApplicationSection.jsx'

const SUGGESTED_HEADERS = ['X-Forwarded-For', 'Fly-Client-IP', 'CF-Connecting-IP']

export default function TrustedProxySection({ value, onChange, errors, healthInfo, healthLoading, disabled }) {
  const headersString = value?.headers ?? ''
  const headersList = splitList(headersString)
  const enabled = headersList.length > 0
  const detected = healthInfo?.possibleProxyHeader || ''
  const proxyMismatch = !!detected && !headersList.includes(detected)

  const suggestions = []
  for (const header of [detected, ...SUGGESTED_HEADERS]) {
    if (header && !suggestions.includes(header)) suggestions.push(header)
  }

  const setFieldValue = (key, next) => onChange({ ...value, [key]: next })

  let summary = enabled ? 'Enabled' : 'Disabled'
  if (proxyMismatch) {
    summary = (
      <span className="text-warning-emphasis">
        <i className="bi bi-exclamation-triangle-fill me-1" aria-hidden="true" />
        {enabled ? 'Configured header mismatch' : 'Proxy header detected'}
      </span>
    )
  }

  return (
    <ApplicationSection
      title="IP proxy headers"
      icon="bi-shield-check"
      summary={summary}
      error={hasErrorsAt(errors, 'trustedProxy')}
    >
      <div className="alert alert-info py-2 px-3 small mb-3">
        <div className="d-flex flex-column gap-1">
          <div>
            <span className="fw-semibold">Resolved user IP:</span>{' '}
            {healthLoading ? (
              <span className="spinner-border spinner-border-sm" aria-label="Loading" />
            ) : (
              <code>{healthInfo?.realIP || 'N/A'}</code>
            )}
          </div>
          <div>
            <span className="fw-semibold">Detected proxy header:</span>{' '}
            {healthLoading ? (
              <span className="spinner-border spinner-border-sm" aria-label="Loading" />
            ) : (
              <code>{detected || 'N/A'}</code>
            )}
          </div>
        </div>
      </div>

      <p className="small text-body-secondary">
        If your application is served behind a reverse proxy or load balancer, enable the proxy
        headers that the proxy adds so that the real client IP can be resolved for rate limiting,
        logs and superuser IP restrictions.
      </p>
      <p className="small text-body-secondary">
        <strong>Important:</strong> only enable headers that are set and overwritten by your trusted
        proxy. Allowing arbitrary client-supplied headers can let users spoof their IP address.
      </p>

      <Field
        label="Trusted proxy headers"
        name="trustedProxy.headers"
        errors={errors}
        help="Comma-separated list of trusted proxy header names. Leave empty to disable."
      >
        <div className="input-group">
          <input
            type="text"
            className="form-control"
            name="trustedProxy.headers"
            value={headersString}
            onChange={(event) => setFieldValue('headers', event.target.value)}
            placeholder="Leave empty to disable"
            autoComplete="off"
            disabled={disabled}
          />
          <button
            type="button"
            className="btn btn-outline-secondary"
            onClick={() => setFieldValue('headers', '')}
            disabled={!headersString || disabled}
          >
            Clear
          </button>
        </div>
      </Field>

      <div className="d-flex align-items-center gap-2 flex-wrap mb-3">
        <span className="small text-body-secondary">Suggestions:</span>
        {suggestions.map((header) => (
          <button
            key={header}
            type="button"
            className={`btn btn-sm ${
              headersList.includes(header) ? 'btn-primary' : 'btn-outline-secondary'
            }`}
            onClick={() => setFieldValue('headers', header)}
            disabled={disabled}
          >
            {header}
            {header === detected ? ' (detected)' : ''}
          </button>
        ))}
      </div>

      <Field
        label="IP priority"
        name="trustedProxy.useLeftmostIP"
        errors={errors}
        className="mb-0"
        help="Choose which address from the proxy header chain should be treated as the client IP."
      >
        <select
          className="form-select"
          name="trustedProxy.useLeftmostIP"
          value={String(!!value?.useLeftmostIP)}
          onChange={(event) => setFieldValue('useLeftmostIP', event.target.value === 'true')}
          disabled={disabled}
          required
        >
          <option value="true">Use leftmost IP</option>
          <option value="false">Use rightmost IP</option>
        </select>
      </Field>
    </ApplicationSection>
  )
}
