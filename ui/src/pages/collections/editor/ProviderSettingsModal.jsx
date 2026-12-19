import { useEffect, useState } from 'react'
import Field from '../../../components/Field.jsx'
import Modal from '../../../components/Modal.jsx'
import Toggle from '../../../components/Toggle.jsx'
import ProviderLogo from './ProviderLogo.jsx'
import AppleSecretModal from './AppleSecretModal.jsx'
import {
  LARK_SITES,
  applyLarkSite,
  isOidcProvider,
  larkSiteFromConfig,
} from './providerConfig.js'
import { deepClone } from './utils.js'

const MICROSOFT_EMAIL_CLAIMS = [
  { value: '', label: 'Graph API mail field (default)' },
  { value: 'email', label: 'Email claim' },
  { value: 'email_and_xms_edov', label: 'Email or xms_edov claim' },
  { value: 'verified_primary_email', label: 'Verified primary email claim' },
  { value: 'any_verified', label: 'Any verified email claim' },
]

export default function ProviderSettingsModal({
  show,
  providerInfo,
  config,
  isNew = false,
  namePrefix,
  errors,
  onSave,
  onHide,
}) {
  const [form, setForm] = useState({})
  const [hadInitialSecret, setHadInitialSecret] = useState(false)
  const [oidcMode, setOidcMode] = useState('idtoken')
  const [larkSite, setLarkSite] = useState('lark')
  const [localError, setLocalError] = useState('')
  const [appleSecretOpen, setAppleSecretOpen] = useState(false)

  useEffect(() => {
    if (!show) {
      setAppleSecretOpen(false)
      return
    }
    const initial = deepClone(config || {})
    setForm(initial)
    setHadInitialSecret(Object.prototype.hasOwnProperty.call(initial, 'clientSecret'))
    setOidcMode(initial.userInfoURL ? 'userinfo' : 'idtoken')
    setLarkSite(larkSiteFromConfig(initial))
    setLocalError('')
    setAppleSecretOpen(false)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [show, providerInfo?.name, isNew])

  const activeInfo = providerInfo || { name: '', displayName: '', logo: '' }
  const providerName = form.name || activeInfo.name
  const oidc = isOidcProvider(providerName)
  const microsoft = providerName === 'microsoft'
  const lark = providerName === 'lark'
  const selfHosted = providerName === 'gitlab' || providerName === 'gitea'
  const mailcow = providerName === 'mailcow'
  const preserveExistingSecret =
    !isNew && !!config && !Object.prototype.hasOwnProperty.call(config, 'clientSecret')

  const fp = (prop) => `${namePrefix}.${prop}`
  const ep = (prop) => `${namePrefix}.extra.${prop}`
  const extra = form.extra && typeof form.extra === 'object' ? form.extra : {}

  const update = (patch) => setForm((prev) => ({ ...prev, ...patch }))
  const updateExtra = (patch) => update({ extra: { ...extra, ...patch } })

  const handleSecretChange = (value) => {
    setForm((prev) => {
      const next = { ...prev }
      if (value === '' && !hadInitialSecret) delete next.clientSecret
      else next.clientSecret = value
      return next
    })
  }

  const handleOidcMode = (mode) => {
    setOidcMode(mode)
    if (mode === 'idtoken') {
      setForm((prev) => ({ ...prev, userInfoURL: '' }))
    }
  }

  const handleLarkSite = (site) => {
    setLarkSite(site)
    setForm((prev) => applyLarkSite(prev, site))
  }

  const handleSubmit = (event) => {
    event?.preventDefault?.()
    const next = deepClone(form)
    for (const key of ['clientId', 'clientSecret', 'displayName', 'authURL', 'tokenURL', 'userInfoURL']) {
      if (typeof next[key] === 'string') next[key] = next[key].trim()
    }
    if (!next.clientId) {
      setLocalError('Client ID is required.')
      return
    }
    const secretRequired = isNew || hadInitialSecret
    if (secretRequired && !next.clientSecret) {
      setLocalError('Client secret is required.')
      return
    }
    if (oidc) {
      if (!next.displayName) {
        setLocalError('Display name is required.')
        return
      }
      if (!next.authURL) {
        setLocalError('Auth URL is required.')
        return
      }
      if (!next.tokenURL) {
        setLocalError('Token URL is required.')
        return
      }
      if (oidcMode === 'userinfo') {
        if (!next.userInfoURL) {
          setLocalError('User info URL is required when fetching user info from the user info endpoint.')
          return
        }
        next.extra = null
      } else {
        next.userInfoURL = ''
        const nextExtra = next.extra && typeof next.extra === 'object' ? { ...next.extra } : {}
        nextExtra.jwksURL = String(nextExtra.jwksURL || '').trim()
        const issuersRaw = Array.isArray(nextExtra.issuers)
          ? nextExtra.issuers.join(', ')
          : String(nextExtra.issuers || '')
        nextExtra.issuers = issuersRaw
          .split(',')
          .map((item) => item.trim())
          .filter(Boolean)
        next.extra = nextExtra
      }
    }
    if (microsoft) {
      if (!next.authURL) {
        setLocalError('Auth URL is required.')
        return
      }
      if (!next.tokenURL) {
        setLocalError('Token URL is required.')
        return
      }
      next.extra = {
        ...(next.extra && typeof next.extra === 'object' ? next.extra : {}),
        idTokenEmailClaim: extra.idTokenEmailClaim || '',
      }
    }
    if (mailcow) {
      if (!next.authURL || !next.tokenURL || !next.userInfoURL) {
        setLocalError('All provider endpoints are required for mailcow.')
        return
      }
    }
    if (lark) {
      const urls = LARK_SITES[larkSite] || LARK_SITES.lark
      next.authURL = urls.authURL
      next.tokenURL = urls.tokenURL
      next.userInfoURL = urls.userInfoURL
    }
    setLocalError('')
    onSave?.(next)
  }

  const endpointFields = (
    <>
      <Field
        label="Auth URL"
        name={fp('authURL')}
        errors={errors}
        help="OAuth2 authorization endpoint URL."
      >
        <input
          type="url"
          name={fp('authURL')}
          className="form-control"
          value={form.authURL ?? ''}
          onChange={(event) => update({ authURL: event.target.value })}
          required={mailcow || oidc || microsoft}
          placeholder="https://example.com/oauth2/authorize"
        />
      </Field>
      <Field
        label="Token URL"
        name={fp('tokenURL')}
        errors={errors}
        help="OAuth2 token endpoint URL."
      >
        <input
          type="url"
          name={fp('tokenURL')}
          className="form-control"
          value={form.tokenURL ?? ''}
          onChange={(event) => update({ tokenURL: event.target.value })}
          required={mailcow || oidc || microsoft}
          placeholder="https://example.com/oauth2/token"
        />
      </Field>
      <Field
        label="User info URL"
        name={fp('userInfoURL')}
        errors={errors}
        help="Endpoint returning the authenticated user profile."
      >
        <input
          type="url"
          name={fp('userInfoURL')}
          className="form-control"
          value={form.userInfoURL ?? ''}
          onChange={(event) => update({ userInfoURL: event.target.value })}
          required={mailcow || (oidc && oidcMode === 'userinfo')}
          placeholder="https://example.com/oauth2/userinfo"
        />
      </Field>
    </>
  )

  const footer = (
    <>
      <button type="button" className="btn btn-secondary" onClick={onHide}>
        Cancel
      </button>
      <button
        type="submit"
        form="provider-settings-form"
        className="btn btn-primary"
      >
        Set provider config
      </button>
    </>
  )

  return (
    <>
      <Modal
        show={!!show && !!providerInfo}
        onHide={onHide}
      title={`${activeInfo.displayName || activeInfo.name}${
        activeInfo.displayName && activeInfo.displayName !== activeInfo.name
          ? ` (${activeInfo.name})`
          : ''
      }`}
      size="lg"
      footer={providerInfo ? footer : null}
    >
      {!providerInfo ? null : (
      <form id="provider-settings-form" onSubmit={handleSubmit} noValidate>
        <div className="d-flex align-items-center gap-2 mb-3">
          <ProviderLogo logo={activeInfo.logo} alt="" size={32} />
          <div>
            <div className="fw-semibold">{activeInfo.displayName || activeInfo.name}</div>
            <div className="small text-body-secondary font-monospace">{providerName}</div>
          </div>
        </div>

        {localError && (
          <div className="alert alert-danger py-2 small" role="alert">
            <i className="bi bi-exclamation-triangle me-1" aria-hidden="true" />
            {localError}
          </div>
        )}

        <Field
          label="Display name"
          name={fp('displayName')}
          errors={errors}
          help="Optional custom display name shown in the auth methods response."
        >
          <input
            type="text"
            name={fp('displayName')}
            className="form-control"
            value={form.displayName ?? ''}
            onChange={(event) => update({ displayName: event.target.value })}
            required={oidc}
            placeholder={activeInfo.displayName || providerName}
          />
        </Field>

        <Field label="Client ID" name={fp('clientId')} errors={errors}>
          <input
            type="text"
            name={fp('clientId')}
            className="form-control"
            value={form.clientId ?? ''}
            onChange={(event) => update({ clientId: event.target.value })}
            required
            autoComplete="off"
            spellCheck={false}
          />
        </Field>

        <Field
          label="Client secret"
          name={fp('clientSecret')}
          errors={errors}
          help={
            preserveExistingSecret
              ? 'Leave empty to keep the existing secret.'
              : undefined
          }
        >
          <input
            type="password"
            name={fp('clientSecret')}
            className="form-control"
            value={form.clientSecret ?? ''}
            onChange={(event) => handleSecretChange(event.target.value)}
            required={isNew || hadInitialSecret}
            placeholder={preserveExistingSecret && form.clientSecret === undefined ? '••••••••' : ''}
            autoComplete="new-password"
          />
        </Field>

        {providerName === 'apple' && (
          <div className="mb-3">
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary"
              onClick={() => setAppleSecretOpen(true)}
            >
              <i className="bi bi-key me-1" aria-hidden="true" />
              Generate secret
            </button>
          </div>
        )}

        {(selfHosted || mailcow) && (
          <>
            <div className="small fw-semibold text-body-secondary mb-2">
              {selfHosted ? 'Self-hosted endpoints (optional)' : 'Provider endpoints'}
            </div>
            {endpointFields}
          </>
        )}

        {oidc && (
          <>
            <Field
              label="Auth URL"
              name={fp('authURL')}
              errors={errors}
              help="OIDC authorization endpoint URL."
            >
              <input
                type="url"
                name={fp('authURL')}
                className="form-control"
                value={form.authURL ?? ''}
                onChange={(event) => update({ authURL: event.target.value })}
                required
                placeholder="https://example.com/oauth2/authorize"
              />
            </Field>
            <Field
              label="Token URL"
              name={fp('tokenURL')}
              errors={errors}
              help="OIDC token endpoint URL."
            >
              <input
                type="url"
                name={fp('tokenURL')}
                className="form-control"
                value={form.tokenURL ?? ''}
                onChange={(event) => update({ tokenURL: event.target.value })}
                required
                placeholder="https://example.com/oauth2/token"
              />
            </Field>
            <Field label="Fetch user info from" name={`${namePrefix}.oidcMode`}>
              <select
                className="form-select"
                value={oidcMode}
                onChange={(event) => handleOidcMode(event.target.value)}
                aria-label="Fetch user info from"
              >
                <option value="idtoken">ID Token</option>
                <option value="userinfo">User info URL</option>
              </select>
            </Field>
            {oidcMode === 'userinfo' && (
              <Field
                label="User info URL"
                name={fp('userInfoURL')}
                errors={errors}
                help="Endpoint returning the authenticated user profile."
              >
                <input
                  type="url"
                  name={fp('userInfoURL')}
                  className="form-control"
                  value={form.userInfoURL ?? ''}
                  onChange={(event) => update({ userInfoURL: event.target.value })}
                  required
                  placeholder="https://example.com/oauth2/userinfo"
                />
              </Field>
            )}
            {oidcMode === 'idtoken' && (
              <>
                <Field
                  label="JWKS URL (optional)"
                  name={ep('jwksURL')}
                  errors={errors}
                  help="Optional URL used to verify the ID token signature."
                >
                  <input
                    type="url"
                    name={ep('jwksURL')}
                    className="form-control"
                    value={extra.jwksURL ?? ''}
                    onChange={(event) => updateExtra({ jwksURL: event.target.value })}
                    placeholder="https://example.com/.well-known/jwks.json"
                  />
                </Field>
                <Field
                  label="Issuers (optional)"
                  name={ep('issuers')}
                  errors={errors}
                  help="Comma-separated list of allowed ID token issuers."
                >
                  <input
                    type="text"
                    name={ep('issuers')}
                    className="form-control"
                    value={
                      Array.isArray(extra.issuers)
                        ? extra.issuers.join(', ')
                        : extra.issuers ?? ''
                    }
                    onChange={(event) => updateExtra({ issuers: event.target.value })}
                    placeholder="https://issuer1.example.com, https://issuer2.example.com"
                  />
                </Field>
              </>
            )}
            <Field errors={errors} name={fp('pkce')} className="mb-3">
              <Toggle
                label="Support PKCE"
                checked={form.pkce !== false}
                onChange={(checked) => update({ pkce: checked })}
              />
            </Field>
          </>
        )}

        {microsoft && (
          <>
            <Field
              label="Auth URL"
              name={fp('authURL')}
              errors={errors}
              help="Default: https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
            >
              <input
                type="url"
                name={fp('authURL')}
                className="form-control"
                value={form.authURL ?? ''}
                onChange={(event) => update({ authURL: event.target.value })}
                required
              />
            </Field>
            <Field
              label="Token URL"
              name={fp('tokenURL')}
              errors={errors}
              help="Default: https://login.microsoftonline.com/common/oauth2/v2.0/token"
            >
              <input
                type="url"
                name={fp('tokenURL')}
                className="form-control"
                value={form.tokenURL ?? ''}
                onChange={(event) => update({ tokenURL: event.target.value })}
                required
              />
            </Field>
            <Field
              label="Extract email from"
              name={ep('idTokenEmailClaim')}
              errors={errors}
              help="Select which Microsoft claim should be used for the user email. The default uses the Graph API mail field."
            >
              <select
                name={ep('idTokenEmailClaim')}
                className="form-select"
                value={extra.idTokenEmailClaim || ''}
                onChange={(event) => updateExtra({ idTokenEmailClaim: event.target.value })}
              >
                {MICROSOFT_EMAIL_CLAIMS.map((claim) => (
                  <option key={claim.value} value={claim.value}>
                    {claim.label}
                  </option>
                ))}
              </select>
            </Field>
          </>
        )}

        {lark && (
          <>
            <div className="alert alert-info py-2 small">
              <i className="bi bi-info-circle me-1" aria-hidden="true" />
              Lark and Feishu use the Union ID as the provider user id and cannot be mixed
              within the same app.
            </div>
            <Field label="Site" name={`${namePrefix}.larkSite`}>
              <select
                className="form-select"
                value={larkSite}
                onChange={(event) => handleLarkSite(event.target.value)}
                aria-label="Lark site"
              >
                {Object.entries(LARK_SITES).map(([key, site]) => (
                  <option key={key} value={key}>
                    {site.label}
                  </option>
                ))}
              </select>
            </Field>
          </>
        )}

      </form>
      )}
      </Modal>

      {providerName === 'apple' && (
        <AppleSecretModal
          show={appleSecretOpen}
          onHide={() => setAppleSecretOpen(false)}
          onGenerate={(secret) =>
            setForm((prev) => ({
              ...prev,
              clientSecret: secret,
            }))
          }
        />
      )}
    </>
  )
}
