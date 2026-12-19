import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  pb,
  handleApiError,
  isAbort,
  isUnauthorized,
  clearAuthAndRedirect,
} from '../../pb.js'
import { useConfirm } from '../../components/Confirm.jsx'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'
import ApplicationSection from './ApplicationSection.jsx'
import RateLimitsSection from './RateLimitsSection.jsx'
import TrustedProxySection from './TrustedProxySection.jsx'
import SuperuserIPsSection from './SuperuserIPsSection.jsx'
import { applyAccentTheme } from '../../store/AppContext.jsx'
import {
  SettingsPage,
  SettingsLoader,
  SaveFooter,
  useSettingsForm,
  joinList,
  splitList,
  isEqual,
  hasErrorsAt,
} from './settingsCommon.jsx'

const APPLICATION_SECTIONS = [
  'superuserIPs',
  'meta',
  'batch',
  'llms',
  'trustedProxy',
  'rateLimits',
  'logs',
]

const ACCENT_PRESETS = [
  '#1055c9',
  '#0d6efd',
  '#0a58ca',
  '#6610f2',
  '#6f42c1',
  '#b02a37',
  '#dc3545',
  '#c2410c',
  '#198754',
  '#146c43',
  '#212529',
  '#343a40',
]

function getFallbackAccentColor() {
  if (typeof document === 'undefined') return '#1055c9'
  try {
    const styles = getComputedStyle(document.documentElement)
    const candidates = [
      styles.getPropertyValue('--accentColor').trim(),
      styles.getPropertyValue('--bs-primary').trim(),
    ]
    for (const candidate of candidates) {
      if (/^#[0-9a-f]{6}$/i.test(candidate) || /^#[0-9a-f]{3}$/i.test(candidate)) {
        return expandHex(candidate)
      }
    }
  } catch {
    // ignore computed style failures
  }
  return '#1055c9'
}

function expandHex(color) {
  const value = String(color || '').trim()
  if (/^#[0-9a-f]{6}$/i.test(value)) return value
  if (/^#[0-9a-f]{3}$/i.test(value)) {
    return `#${value[1]}${value[1]}${value[2]}${value[2]}${value[3]}${value[3]}`
  }
  return ''
}

function isValidHexColor(color) {
  return !!expandHex(color)
}

function isDarkEnoughForWhiteText(color) {
  const hex = expandHex(color)
  if (!hex) return false
  const r = parseInt(hex.slice(1, 3), 16)
  const g = parseInt(hex.slice(3, 5), 16)
  const b = parseInt(hex.slice(5, 7), 16)
  const yiq = (r * 299 + g * 587 + b * 114) / 1000
  return yiq < 128
}

function sortRules(rules) {
  return [...(rules || [])]
    .map((rule) => ({
      label: '',
      audience: '',
      maxRequests: 200,
      duration: 3,
      ...(rule || {}),
    }))
    .sort(
      (a, b) =>
        String(a.label ?? '').localeCompare(String(b.label ?? '')) ||
        String(a.audience ?? '').localeCompare(String(b.audience ?? '')) ||
        Number(a.maxRequests) - Number(b.maxRequests) ||
        Number(a.duration) - Number(b.duration),
    )
}

function normalizeApplicationSettings(server) {
  const s = server || {}
  const metaSource = s.meta || {}
  const accentColor = isValidHexColor(metaSource.accentColor)
    ? metaSource.accentColor
    : getFallbackAccentColor()

  return {
    superuserIPs: joinList(s.superuserIPs || []),
    meta: Object.assign(
      {
        appName: '',
        appURL: '',
        senderName: '',
        senderAddress: '',
        hideControls: false,
      },
      metaSource,
      { accentColor },
    ),
    batch: {
      enabled: false,
      maxRequests: 50,
      timeout: 3,
      maxBodySize: 0,
      ...(s.batch || {}),
    },
    llms: { enabled: s.llms?.enabled !== false },
    trustedProxy: {
      headers: joinList(s.trustedProxy?.headers || []),
      useLeftmostIP: !!s.trustedProxy?.useLeftmostIP,
    },
    rateLimits: {
      enabled: !!s.rateLimits?.enabled,
      excludedIPs: joinList(s.rateLimits?.excludedIPs || []),
      rules: sortRules(s.rateLimits?.rules || []),
    },
    logs: {
      maxDataSize: 0,
      maxDays: 5,
      minLevel: 0,
      logIP: true,
      logAuthId: false,
      ...(s.logs || {}),
    },
  }
}

function toServerApplication(form, chosen) {
  const out = {}
  for (const key of chosen) {
    if (key === 'superuserIPs') {
      out.superuserIPs = splitList(form.superuserIPs)
    } else if (key === 'trustedProxy') {
      out.trustedProxy = {
        ...form.trustedProxy,
        headers: splitList(form.trustedProxy.headers),
      }
    } else if (key === 'rateLimits') {
      out.rateLimits = {
        ...form.rateLimits,
        excludedIPs: splitList(form.rateLimits.excludedIPs),
        rules: sortRules(form.rateLimits.rules),
      }
    } else {
      out[key] = form[key]
    }
  }
  return out
}

export default function SettingsApplication() {
  const {
    loading,
    saving,
    form,
    baseline,
    errors,
    setField,
    dirty,
    save,
    reset,
    reload,
  } = useSettingsForm(normalizeApplicationSettings, toServerApplication, APPLICATION_SECTIONS)
  const confirm = useConfirm()
  const toast = useToast()

  const [healthInfo, setHealthInfo] = useState(null)
  const [healthLoading, setHealthLoading] = useState(true)
  const savedHeadersKey = joinList(baseline?.trustedProxy?.headers || '')
  const savedAccentRef = useRef('#1055c9')

  const loadHealth = useCallback(async () => {
    setHealthLoading(true)
    try {
      const response = await pb.health.check({ requestKey: 'loadProxyInfo' })
      const data = response?.data || {}
      setHealthInfo({
        realIP: data.realIP || '',
        possibleProxyHeader: data.possibleProxyHeader || '',
      })
    } catch (err) {
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      handleApiError(err, toast, null, 'Failed to load health information.')
      setHealthInfo({ realIP: '', possibleProxyHeader: '' })
    } finally {
      setHealthLoading(false)
    }
  }, [toast])

  useEffect(() => {
    loadHealth()
  }, [loadHealth, savedHeadersKey])

  useEffect(() => {
    if (baseline?.meta?.accentColor) {
      savedAccentRef.current = baseline.meta.accentColor
    }
  }, [baseline])

  const accentColor = form?.meta?.accentColor || ''
  useEffect(() => {
    if (!accentColor || !isValidHexColor(accentColor) || !isDarkEnoughForWhiteText(accentColor)) {
      return undefined
    }
    const timer = setTimeout(() => {
      applyAccentTheme(expandHex(accentColor), { updateMeta: false })
    }, 100)
    return () => clearTimeout(timer)
  }, [accentColor])

  useEffect(() => {
    return () => {
      const saved = savedAccentRef.current
      if (saved && isValidHexColor(saved)) {
        applyAccentTheme(expandHex(saved))
      } else {
        applyAccentTheme('')
      }
    }
  }, [])

  const accentValid = isValidHexColor(accentColor)
  const accentDarkEnough = accentValid && isDarkEnoughForWhiteText(accentColor)
  const accentPickerValue = accentValid ? expandHex(accentColor) : '#000000'

  const accentWarning = useMemo(() => {
    if (!accentColor) return ''
    if (!accentValid) return 'Invalid - must be a hex color like #1055c9'
    if (!accentDarkEnough) return 'Invalid - color is too light'
    return ''
  }, [accentColor, accentValid, accentDarkEnough])

  const handleSave = async () => {
    if (!form || saving) return
    if (!accentDarkEnough) {
      toast.error('Invalid accent color - the selected color is too light for white text.')
      return
    }

    const superuserIPsChanged = !isEqual(form.superuserIPs, baseline?.superuserIPs ?? '')
    const nextIPs = splitList(form.superuserIPs)
    if (superuserIPsChanged && nextIPs.length > 0) {
      const ok = await confirm(
        `The ONLY allowed superuser IPs will change to:\n${nextIPs.join(
          ', ',
        )}\n\nMake sure you can access the dashboard from one of these IPs, otherwise you may lock yourself out.`,
        { title: 'Confirm superuser IPs', yesText: 'Yes, save changes', noText: 'Cancel' },
      )
      if (!ok) return
    }

    const saved = await save({ successMessage: 'Successfully saved application settings.' })
    if (!saved) return

    const savedAccent = saved?.meta?.accentColor
    if (savedAccent && isValidHexColor(savedAccent)) {
      savedAccentRef.current = expandHex(savedAccent)
      applyAccentTheme(savedAccentRef.current)
    }

    if (superuserIPsChanged) {
      try {
        await pb.collection('_superusers').authRefresh({ requestKey: null })
      } catch (err) {
        if (!isAbort(err)) clearAuthAndRedirect()
      }
    }
  }

  if (loading || !form) {
    if (!loading && !form) {
      return (
        <SettingsPage title="Application settings">
          <div className="alert alert-danger d-flex align-items-center justify-content-between gap-2">
            <span>Failed to load application settings.</span>
            <button type="button" className="btn btn-sm btn-outline-danger" onClick={reload}>
              Retry
            </button>
          </div>
        </SettingsPage>
      )
    }
    return <SettingsLoader title="Application settings" />
  }

  const { meta, batch, llms, trustedProxy, rateLimits, logs } = form

  return (
    <SettingsPage
      title="Application settings"
      description="Configure the application name, URL, appearance, API limits and logging."
    >
      <div className="card mb-3">
        <div className="card-body">
          <h2 className="h5 mb-3">General</h2>
          <div className="row g-3">
            <div className="col-md-6">
              <Field
                label="Application name"
                name="meta.appName"
                errors={errors}
                className="mb-0"
              >
                <input
                  type="text"
                  className="form-control"
                  name="meta.appName"
                  value={meta.appName}
                  onChange={(event) => setField('meta.appName', event.target.value)}
                  required
                  disabled={saving}
                />
              </Field>
            </div>
            <div className="col-md-6">
              <Field
                label="Application URL"
                name="meta.appURL"
                errors={errors}
                className="mb-0"
                help="The public URL used for links in emails and OAuth2 redirects."
              >
                <input
                  type="text"
                  className="form-control"
                  name="meta.appURL"
                  value={meta.appURL}
                  onChange={(event) => setField('meta.appURL', event.target.value)}
                  required
                  disabled={saving}
                />
              </Field>
            </div>
          </div>

          <div className="mt-3">
            <Field
              label="Accent color"
              name="meta.accentColor"
              errors={errors}
              help="Accent color used for primary actions and highlights. It must be dark enough for readable white text."
            >
              <div className="d-flex align-items-center gap-2 flex-wrap">
                <input
                  type="color"
                  id="meta-accentColor-picker"
                  className="form-control form-control-color"
                  value={accentPickerValue}
                  onChange={(event) => setField('meta.accentColor', event.target.value)}
                  aria-label="Pick accent color"
                  disabled={saving}
                />
                <input
                  type="text"
                  id="meta_accentColor"
                  className="form-control"
                  style={{ maxWidth: 130 }}
                  value={accentColor}
                  onChange={(event) => setField('meta.accentColor', event.target.value)}
                  aria-label="Accent color hex value"
                  disabled={saving}
                />
                <div className="d-flex align-items-center gap-1 flex-wrap">
                  {ACCENT_PRESETS.map((color) => (
                    <button
                      key={color}
                      type="button"
                      className={`nb-accent-swatch ${
                        accentColor.toLowerCase() === color ? 'active' : ''
                      }`}
                      style={{ backgroundColor: color }}
                      title={color}
                      aria-label={`Use accent color ${color}`}
                      onClick={() => setField('meta.accentColor', color)}
                      disabled={saving}
                    />
                  ))}
                </div>
              </div>
              {accentWarning ? (
                <div className="text-warning-emphasis small mt-1" role="status">
                  <i className="bi bi-exclamation-triangle-fill me-1" aria-hidden="true" />
                  {accentWarning}
                </div>
              ) : null}
            </Field>
          </div>

          <div className="border-top pt-3 mt-2">
            <Field name="meta.hideControls" errors={errors} className="mb-0">
              <Toggle
                id="meta-hideControls"
                label="Hide/Lock collection and record controls"
                checked={!!meta.hideControls}
                onChange={(checked) => setField('meta.hideControls', checked)}
                disabled={saving}
              />
            </Field>
            <div className="form-text">
              When enabled, collection create/update controls and record editing are hidden or
              locked in the admin UI.
            </div>
          </div>
        </div>
      </div>

      <ApplicationSection
        title="Batch Web API"
        icon="bi-layers"
        summary={batch.enabled ? 'Enabled' : 'Disabled'}
        error={hasErrorsAt(errors, 'batch')}
      >
        <Field name="batch.enabled" errors={errors} className="mb-3">
          <Toggle
            id="batch-enabled"
            label="Enable (experimental)"
            checked={!!batch.enabled}
            onChange={(checked) => setField('batch.enabled', checked)}
            disabled={saving}
          />
        </Field>
        <div className="row g-3">
          <div className="col-md-4">
            <Field
              label="Max requests in a batch"
              name="batch.maxRequests"
              errors={errors}
              className="mb-0"
              help="Rate limiting applies to the entire batch as a single request."
            >
              <input
                type="number"
                className="form-control"
                name="batch.maxRequests"
                min={1}
                step={1}
                value={batch.maxRequests ?? ''}
                onChange={(event) =>
                  setField(
                    'batch.maxRequests',
                    event.target.value === '' ? '' : Number(event.target.value),
                  )
                }
                required={!!batch.enabled}
                disabled={!batch.enabled || saving}
              />
            </Field>
          </div>
          <div className="col-md-4">
            <Field
              label="Max processing time (in seconds)"
              name="batch.timeout"
              errors={errors}
              className="mb-0"
            >
              <input
                type="number"
                className="form-control"
                name="batch.timeout"
                min={1}
                step={1}
                value={batch.timeout ?? ''}
                onChange={(event) =>
                  setField(
                    'batch.timeout',
                    event.target.value === '' ? '' : Number(event.target.value),
                  )
                }
                required={!!batch.enabled}
                disabled={!batch.enabled || saving}
              />
            </Field>
          </div>
          <div className="col-md-4">
            <Field
              label="Max body size (in bytes)"
              name="batch.maxBodySize"
              errors={errors}
              className="mb-0"
              help="0 uses the default 128MB limit."
            >
              <input
                type="number"
                className="form-control"
                name="batch.maxBodySize"
                min={0}
                step={1}
                value={batch.maxBodySize ?? ''}
                onChange={(event) =>
                  setField(
                    'batch.maxBodySize',
                    event.target.value === '' ? '' : Number(event.target.value),
                  )
                }
                placeholder="Default to 128MB"
                disabled={!batch.enabled || saving}
              />
            </Field>
          </div>
        </div>
      </ApplicationSection>

      <ApplicationSection
        title="LLM documentation (/llm.txt)"
        icon="bi-robot"
        summary={llms.enabled ? 'Enabled' : 'Disabled'}
        error={hasErrorsAt(errors, 'llms')}
      >
        <Field name="llms.enabled" errors={errors} className="mb-0">
          <Toggle
            id="llms-enabled"
            label="Serve the documentation at /llm.txt"
            checked={!!llms.enabled}
            onChange={(checked) => setField('llms.enabled', checked)}
            disabled={saving}
          />
        </Field>
        <div className="form-text">
          When enabled, anyone who can reach this server can read the full Coronet documentation
          as one text file at <code>/llm.txt</code> (also <code>/llms.txt</code> and{' '}
          <code>/llms-full.txt</code>), for LLM tools and coding agents. It contains no data from
          your app, only the documentation built into this binary. When disabled, those paths
          answer 404 like any unknown path.
        </div>
      </ApplicationSection>

      <TrustedProxySection
        value={trustedProxy}
        onChange={(next) => setField('trustedProxy', next)}
        errors={errors}
        healthInfo={healthInfo}
        healthLoading={healthLoading}
        disabled={saving}
      />

      <RateLimitsSection
        rateLimits={rateLimits}
        baselineRateLimits={baseline?.rateLimits}
        onChange={(next) => setField('rateLimits', next)}
        errors={errors}
        disabled={saving}
      />

      <SuperuserIPsSection
        value={form.superuserIPs}
        onChange={(next) => setField('superuserIPs', next)}
        errors={errors}
        healthInfo={healthInfo}
        disabled={saving}
      />

      <ApplicationSection
        title="Logs"
        icon="bi-journal-text"
        summary={Number(logs.maxDays) === 0 ? 'Disabled' : `${logs.maxDays} days`}
        error={hasErrorsAt(errors, 'logs')}
      >
        <div className="row g-3">
          <div className="col-md-6">
            <Field
              label="Max days retention"
              name="logs.maxDays"
              errors={errors}
              className="mb-0"
              help="Set to 0 to delete all logs and disable logs persistence."
            >
              <input
                type="number"
                className="form-control"
                name="logs.maxDays"
                min={0}
                step={1}
                value={logs.maxDays ?? ''}
                onChange={(event) =>
                  setField(
                    'logs.maxDays',
                    event.target.value === '' ? '' : Number(event.target.value),
                  )
                }
                required
                disabled={saving}
              />
            </Field>
          </div>
          <div className="col-md-6">
            <Field
              label="Min log level"
              name="logs.minLevel"
              errors={errors}
              className="mb-0"
              help="Logs with a level below the minimum are ignored. Default levels: -4:DEBUG, 0:INFO, 4:WARN, 8:ERROR."
            >
              <input
                type="number"
                className="form-control"
                name="logs.minLevel"
                min={-100}
                max={100}
                step={1}
                value={logs.minLevel ?? ''}
                onChange={(event) =>
                  setField(
                    'logs.minLevel',
                    event.target.value === '' ? '' : Number(event.target.value),
                  )
                }
                required
                disabled={saving}
              />
            </Field>
          </div>
        </div>
        <div className="d-flex flex-column gap-2 mt-3">
          <Field name="logs.logIP" errors={errors} className="mb-0">
            <Toggle
              id="logs-logIP"
              label="Enable IP logging"
              checked={!!logs.logIP}
              onChange={(checked) => setField('logs.logIP', checked)}
              disabled={saving}
            />
          </Field>
          <Field name="logs.logAuthId" errors={errors} className="mb-0">
            <Toggle
              id="logs-logAuthId"
              label="Enable Auth ID logging"
              checked={!!logs.logAuthId}
              onChange={(checked) => setField('logs.logAuthId', checked)}
              disabled={saving}
            />
          </Field>
        </div>
      </ApplicationSection>

      <SaveFooter
        dirty={dirty}
        saving={saving}
        onCancel={reset}
        onSave={handleSave}
      />
    </SettingsPage>
  )
}
