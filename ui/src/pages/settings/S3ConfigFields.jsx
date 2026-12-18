import { useEffect, useMemo, useState } from 'react'
import { pb, isAbort, isUnauthorized, clearAuthAndRedirect } from '../../pb.js'
import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'
import { filterRedactedProps, isEqual } from './settingsCommon.jsx'

export default function S3ConfigFields({
  config,
  baselineConfig,
  onChange,
  pathPrefix = 's3',
  errors,
  toggleLabel = 'Use S3 storage',
  testFilesystem = 'storage',
  disabled = false,
}) {
  const cfg = config || {}
  const prefix = pathPrefix || 's3'
  const testKey = `s3_test_request_${testFilesystem}`
  const [testState, setTestState] = useState({ status: 'idle', message: '' })
  const [testNonce, setTestNonce] = useState(0)

  const matchesSaved = useMemo(
    () =>
      isEqual(
        filterRedactedProps(cfg),
        filterRedactedProps(baselineConfig || {}),
      ),
    [cfg, baselineConfig],
  )

  useEffect(() => {
    if (disabled || !cfg.enabled) {
      setTestState({ status: 'idle', message: '' })
      return undefined
    }
    if (!matchesSaved) {
      setTestState({
        status: 'idle',
        message: 'Save changes to test the updated S3 configuration.',
      })
      return undefined
    }

    let cancelled = false
    let timeoutId = null
    let requestStarted = false
    setTestState({ status: 'testing', message: '' })

    const debounceId = setTimeout(() => {
      requestStarted = true
      let timedOut = false
      timeoutId = setTimeout(() => {
        timedOut = true
        pb.cancelRequest(testKey)
        if (!cancelled) {
          setTestState({ status: 'error', message: 'S3 test connection timeout.' })
        }
      }, 30000)

      pb.settings
        .testS3(testFilesystem, { requestKey: testKey })
        .then(() => {
          if (!cancelled && !timedOut) setTestState({ status: 'success', message: '' })
        })
        .catch((err) => {
          if (cancelled || timedOut || isAbort(err)) return
          if (isUnauthorized(err)) {
            clearAuthAndRedirect()
            return
          }
          setTestState({
            status: 'error',
            message:
              err?.response?.message || err?.message || 'Failed to establish S3 connection.',
          })
        })
        .finally(() => {
          if (timeoutId) clearTimeout(timeoutId)
          timeoutId = null
        })
    }, 150)

    return () => {
      cancelled = true
      clearTimeout(debounceId)
      if (timeoutId) clearTimeout(timeoutId)
      if (requestStarted) pb.cancelRequest(testKey)
    }
  }, [cfg, disabled, matchesSaved, testFilesystem, testKey, testNonce])

  const update = (key, value) => {
    onChange({ ...cfg, [key]: value })
  }

  const secretRedacted = cfg.secret === undefined || cfg.secret === '******'
  const secretValue = secretRedacted ? '' : cfg.secret ?? ''

  return (
    <div>
      <Field name={`${prefix}.enabled`} errors={errors} className="mb-2">
        <Toggle
          id={`${prefix}-enabled`}
          label={toggleLabel}
          checked={!!cfg.enabled}
          onChange={(checked) => update('enabled', checked)}
          disabled={disabled}
        />
      </Field>

      {cfg.enabled ? (
        <div className="border rounded p-3 bg-body-tertiary mt-2">
          <div className="row g-3">
            <div className="col-md-6">
              <Field label="Endpoint" name={`${prefix}.endpoint`} errors={errors} className="mb-0">
                <input
                  type="text"
                  className="form-control"
                  name={`${prefix}.endpoint`}
                  value={cfg.endpoint || ''}
                  onChange={(event) => update('endpoint', event.target.value)}
                  placeholder="https://s3.amazonaws.com"
                  autoComplete="off"
                  required
                  disabled={disabled}
                />
              </Field>
            </div>
            <div className="col-md-6">
              <Field label="Bucket" name={`${prefix}.bucket`} errors={errors} className="mb-0">
                <input
                  type="text"
                  className="form-control"
                  name={`${prefix}.bucket`}
                  value={cfg.bucket || ''}
                  onChange={(event) => update('bucket', event.target.value)}
                  autoComplete="off"
                  required
                  disabled={disabled}
                />
              </Field>
            </div>
            <div className="col-md-6">
              <Field label="Region" name={`${prefix}.region`} errors={errors} className="mb-0">
                <input
                  type="text"
                  className="form-control"
                  name={`${prefix}.region`}
                  value={cfg.region || ''}
                  onChange={(event) => update('region', event.target.value)}
                  autoComplete="off"
                  required
                  disabled={disabled}
                />
              </Field>
            </div>
            <div className="col-md-6">
              <Field label="Access key" name={`${prefix}.accessKey`} errors={errors} className="mb-0">
                <input
                  type="text"
                  className="form-control"
                  name={`${prefix}.accessKey`}
                  value={cfg.accessKey || ''}
                  onChange={(event) => update('accessKey', event.target.value)}
                  autoComplete="off"
                  required
                  disabled={disabled}
                />
              </Field>
            </div>
            <div className="col-md-6">
              <Field label="Secret key" name={`${prefix}.secret`} errors={errors} className="mb-0">
                <input
                  type="password"
                  className="form-control"
                  name={`${prefix}.secret`}
                  value={secretValue}
                  onChange={(event) => update('secret', event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === 'Backspace' && secretRedacted && !event.currentTarget.value) {
                      event.preventDefault()
                      update('secret', '')
                    }
                  }}
                  placeholder={secretRedacted ? '* * * * * *' : ''}
                  autoComplete="new-password"
                  disabled={disabled}
                />
              </Field>
            </div>
          </div>

          <Field
            name={`${prefix}.forcePathStyle`}
            errors={errors}
            className="mt-3 mb-0"
            help="Use https://s3.amazonaws.com/BUCKET/KEY instead of the virtual-hosted https://BUCKET.s3.amazonaws.com/KEY format."
          >
            <div className="form-check">
              <input
                type="checkbox"
                className="form-check-input"
                id={`${prefix}-forcePathStyle`}
                name={`${prefix}.forcePathStyle`}
                checked={!!cfg.forcePathStyle}
                onChange={(event) => update('forcePathStyle', event.target.checked)}
                disabled={disabled}
              />
              <label className="form-check-label" htmlFor={`${prefix}-forcePathStyle`}>
                Force path-style addressing
              </label>
            </div>
          </Field>

          <div className="mt-3 d-flex align-items-start gap-3 flex-wrap small">
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary"
              onClick={() => setTestNonce((prev) => prev + 1)}
              disabled={
                disabled ||
                !cfg.enabled ||
                !matchesSaved ||
                testState.status === 'testing'
              }
              title={
                !matchesSaved
                  ? 'Save changes before testing the new configuration'
                  : 'Test S3 connection'
              }
            >
              {testState.status === 'testing' ? (
                <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
              ) : (
                <i className="bi bi-plug me-1" aria-hidden="true" />
              )}
              Test connection
            </button>

            <div className="d-flex align-items-start gap-2 pt-1">
              {testState.status === 'testing' ? (
                <>
                  <span
                    className="spinner-border spinner-border-sm text-primary mt-1"
                    aria-hidden="true"
                  />
                  <span className="text-body-secondary">Testing S3 connection...</span>
                </>
              ) : null}
              {testState.status === 'success' ? (
                <>
                  <i className="bi bi-check-circle-fill text-success" aria-hidden="true" />
                  <span className="text-success">S3 connected successfully</span>
                </>
              ) : null}
              {testState.status === 'error' ? (
                <>
                  <i
                    className="bi bi-exclamation-triangle-fill text-warning"
                    aria-hidden="true"
                  />
                  <span>
                    <span className="text-warning-emphasis" title={testState.message}>
                      Failed to establish S3 connection
                    </span>
                    {testState.message ? (
                      <span className="d-block text-body-secondary text-break">
                        {testState.message}
                      </span>
                    ) : null}
                  </span>
                </>
              ) : null}
              {testState.status === 'idle' && testState.message ? (
                <span className="text-body-secondary">{testState.message}</span>
              ) : null}
            </div>
          </div>
        </div>
      ) : null}
    </div>
  )
}
