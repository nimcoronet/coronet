import { useEffect, useMemo, useState } from 'react'
import { pb, handleApiError, isAbort } from '../../pb.js'
import { useApp } from '../../store/AppContext.jsx'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'
import Modal from '../../components/Modal.jsx'
import Toggle from '../../components/Toggle.jsx'
import ApplicationSection from './ApplicationSection.jsx'
import { hasErrorsAt, isEqual } from './settingsCommon.jsx'

const BASE_TAGS = [
  '*:list',
  '*:view',
  '*:create',
  '*:update',
  '*:delete',
  '*:file',
  '*:listAuthMethods',
  '*:authRefresh',
  '*:auth',
  '*:authWithPassword',
  '*:authWithOAuth2',
  '*:authWithOTP',
  '*:requestOTP',
  '*:requestPasswordReset',
  '*:confirmPasswordReset',
  '*:requestVerification',
  '*:confirmVerification',
  '*:requestEmailChange',
  '*:confirmEmailChange',
]

const AUTH_COLLECTION_TAGS = [
  'listAuthMethods',
  'authRefresh',
  'auth',
  'authWithPassword',
  'authWithOAuth2',
  'authWithOTP',
  'requestOTP',
  'requestPasswordReset',
  'confirmPasswordReset',
  'requestVerification',
  'confirmVerification',
  'requestEmailChange',
  'confirmEmailChange',
]

function buildTags(collections) {
  const collectionTags = []
  const seen = new Set()
  const add = (tag) => {
    if (!seen.has(tag)) {
      seen.add(tag)
      collectionTags.push(tag)
    }
  }
  for (const collection of collections || []) {
    if (!collection?.name || collection.system || String(collection.name).startsWith('_')) continue
    add(`${collection.name}:list`)
    add(`${collection.name}:view`)
    if (collection.type !== 'view') {
      add(`${collection.name}:create`)
      add(`${collection.name}:update`)
      add(`${collection.name}:delete`)
    }
    if (collection.type === 'auth') {
      for (const tag of AUTH_COLLECTION_TAGS) add(`${collection.name}:${tag}`)
    }
    if ((collection.fields || []).some((field) => field?.type === 'file')) {
      add(`${collection.name}:file`)
    }
  }
  return collectionTags
}

export default function RateLimitsSection({
  rateLimits,
  baselineRateLimits,
  onChange,
  errors,
  disabled,
}) {
  const { collections: contextCollections } = useApp()
  const toast = useToast()
  const [collections, setCollections] = useState(contextCollections || [])
  const [showInfo, setShowInfo] = useState(false)
  const [showMore, setShowMore] = useState(false)
  const [datalistId] = useState('nb-rate-limit-tags')

  const rules = Array.isArray(rateLimits?.rules) ? rateLimits.rules : []
  const enabled = !!rateLimits?.enabled
  const excludedIPs = rateLimits?.excludedIPs ?? ''
  const rulesChanged = !isEqual(rules, baselineRateLimits?.rules || [])

  useEffect(() => {
    let active = true
    ;(async () => {
      try {
        const list = await pb.collections.getFullList({ requestKey: 'rateLimitTags' })
        if (active) setCollections(list || [])
      } catch (err) {
        if (!active || isAbort(err)) return
        // Keep the collections from context as fallback, but surface unexpected errors.
        handleApiError(err, toast, null, 'Failed to load collections for rate limit suggestions.')
      }
    })()
    return () => {
      active = false
    }
  }, [toast])

  useEffect(() => {
    if (hasErrorsAt(errors, 'rateLimits.excludedIPs')) setShowMore(true)
  }, [errors])

  const collectionTags = useMemo(() => buildTags(collections), [collections])
  const allTags = useMemo(
    () => [...BASE_TAGS, ...collectionTags],
    [collectionTags],
  )

  const updateRule = (index, key, value) => {
    const nextRules = rules.map((rule, i) => (i === index ? { ...rule, [key]: value } : rule))
    onChange({ ...rateLimits, rules: nextRules })
  }

  const addRule = () => {
    const nextRules = [...rules, { label: '', maxRequests: 200, duration: 3, audience: '' }]
    onChange({
      ...rateLimits,
      enabled: rules.length === 0 ? true : enabled,
      rules: nextRules,
    })
  }

  const removeRule = (index) => {
    const nextRules = rules.filter((_, i) => i !== index)
    onChange({
      ...rateLimits,
      enabled: nextRules.length === 0 ? false : enabled,
      rules: nextRules,
    })
  }

  const summary = (
    <span className="d-inline-flex align-items-center gap-2 flex-wrap justify-content-end">
      {rulesChanged && !enabled ? (
        <span className="text-warning-emphasis">
          <i className="bi bi-exclamation-triangle-fill me-1" aria-hidden="true" />
          Rules changed
        </span>
      ) : null}
      <span>{enabled ? 'Enabled' : 'Disabled'}</span>
    </span>
  )

  return (
    <ApplicationSection
      title="Rate limiting"
      icon="bi-activity"
      summary={summary}
      error={hasErrorsAt(errors, 'rateLimits')}
    >
      <div className="d-flex align-items-center justify-content-between gap-2 flex-wrap mb-2">
        <Field name="rateLimits.enabled" errors={errors} className="mb-0">
          <Toggle
            id="rate-limits-enabled"
            label="Enable"
            checked={enabled}
            onChange={(checked) => onChange({ ...rateLimits, enabled: checked })}
            disabled={disabled}
          />
        </Field>
        <button
          type="button"
          className="btn btn-sm btn-outline-secondary"
          onClick={() => setShowInfo(true)}
        >
          <i className="bi bi-info-circle me-1" aria-hidden="true" />
          Learn more about the rate limit rules
        </button>
      </div>

      {rulesChanged && !enabled ? (
        <div className="alert alert-warning py-2 px-3 small">
          The rate limit rules have changed but rate limiting is currently disabled. Enable rate
          limiting to apply the new rules.
        </div>
      ) : null}

      <div className="table-responsive">
        <table className="table table-sm align-top mb-1">
          <thead>
            <tr>
              <th scope="col" style={{ minWidth: 220 }}>
                Rate limit label
              </th>
              <th scope="col" style={{ width: 140 }}>
                Max requests (per IP)
              </th>
              <th scope="col" style={{ width: 130 }}>
                Interval (seconds)
              </th>
              <th scope="col" style={{ minWidth: 150 }}>
                Targeted users
              </th>
              <th scope="col" style={{ width: 44 }}>
                <span className="visually-hidden">Remove</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {rules.length === 0 ? (
              <tr>
                <td colSpan={5} className="text-center text-body-secondary py-3">
                  No rate limit rules configured.
                </td>
              </tr>
            ) : (
              rules.map((rule, index) => (
                <tr key={index}>
                  <td>
                    <Field
                      name={`rateLimits.rules.${index}.label`}
                      errors={errors}
                      className="mb-0"
                    >
                      <input
                        type="text"
                        className="form-control form-control-sm"
                        name={`rateLimits.rules.${index}.label`}
                        list={datalistId}
                        value={rule.label ?? ''}
                        onChange={(event) => updateRule(index, 'label', event.target.value)}
                        placeholder="tag (users:create) or path (/api/)"
                        aria-label={`Rate limit label #${index + 1}`}
                        disabled={disabled}
                      />
                    </Field>
                  </td>
                  <td>
                    <Field
                      name={`rateLimits.rules.${index}.maxRequests`}
                      errors={errors}
                      className="mb-0"
                    >
                      <input
                        type="number"
                        className="form-control form-control-sm"
                        name={`rateLimits.rules.${index}.maxRequests`}
                        min={1}
                        step={1}
                        value={rule.maxRequests ?? ''}
                        onChange={(event) =>
                          updateRule(
                            index,
                            'maxRequests',
                            event.target.value === '' ? '' : Number(event.target.value),
                          )
                        }
                        aria-label={`Max requests for rule #${index + 1}`}
                        required
                        disabled={disabled}
                      />
                    </Field>
                  </td>
                  <td>
                    <Field
                      name={`rateLimits.rules.${index}.duration`}
                      errors={errors}
                      className="mb-0"
                    >
                      <input
                        type="number"
                        className="form-control form-control-sm"
                        name={`rateLimits.rules.${index}.duration`}
                        min={1}
                        step={1}
                        value={rule.duration ?? ''}
                        onChange={(event) =>
                          updateRule(
                            index,
                            'duration',
                            event.target.value === '' ? '' : Number(event.target.value),
                          )
                        }
                        aria-label={`Interval in seconds for rule #${index + 1}`}
                        required
                        disabled={disabled}
                      />
                    </Field>
                  </td>
                  <td>
                    <Field
                      name={`rateLimits.rules.${index}.audience`}
                      errors={errors}
                      className="mb-0"
                    >
                      <select
                        className="form-select form-select-sm"
                        name={`rateLimits.rules.${index}.audience`}
                        value={rule.audience ?? ''}
                        onChange={(event) => updateRule(index, 'audience', event.target.value)}
                        aria-label={`Targeted users for rule #${index + 1}`}
                        disabled={disabled}
                      >
                        <option value="">All</option>
                        <option value="@guest">Guest only</option>
                        <option value="@auth">Auth only</option>
                      </select>
                    </Field>
                  </td>
                  <td>
                    <button
                      type="button"
                      className="btn btn-sm btn-outline-danger"
                      onClick={() => removeRule(index)}
                      title="Remove rule"
                      aria-label={`Remove rule #${index + 1}`}
                      disabled={disabled}
                    >
                      <i className="bi bi-x-lg" aria-hidden="true" />
                    </button>
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>
      <datalist id={datalistId}>
        {allTags.map((tag) => (
          <option key={tag} value={tag} />
        ))}
      </datalist>

      <div className="d-flex align-items-center gap-3 flex-wrap mt-2">
        <button
          type="button"
          className="btn btn-sm btn-outline-primary"
          onClick={addRule}
          disabled={disabled}
        >
          <i className="bi bi-plus-lg me-1" aria-hidden="true" />
          Add rate limit rule
        </button>
        <button
          type="button"
          className="btn btn-sm btn-link p-0 text-decoration-none"
          onClick={() => setShowMore((prev) => !prev)}
          aria-expanded={showMore}
        >
          <i className={`bi ${showMore ? 'bi-chevron-up' : 'bi-chevron-right'} me-1`} aria-hidden="true" />
          {showMore ? 'Hide options' : 'More options'}
        </button>
      </div>

      {showMore ? (
        <div className="mt-3">
          <Field
            label="Excluded IPs"
            name="rateLimits.excludedIPs"
            errors={errors}
            className="mb-0"
            help="Comma-separated list of IP addresses or CIDR ranges excluded from rate limiting. Superusers are always excluded."
          >
            <div className="input-group">
              <input
                type="text"
                className="form-control"
                name="rateLimits.excludedIPs"
                value={excludedIPs}
                onChange={(event) =>
                  onChange({ ...rateLimits, excludedIPs: event.target.value })
                }
                placeholder="e.g. 192.168.1.0/24, 10.0.0.1"
                autoComplete="off"
                disabled={disabled}
              />
              <button
                type="button"
                className="btn btn-outline-secondary"
                onClick={() => onChange({ ...rateLimits, excludedIPs: '' })}
                disabled={!excludedIPs || disabled}
              >
                Clear
              </button>
            </div>
          </Field>
        </div>
      ) : null}

      <Modal
        show={showInfo}
        onHide={() => setShowInfo(false)}
        title="Rate limit rules"
        size="lg"
        scrollable
        footer={
          <button type="button" className="btn btn-secondary" onClick={() => setShowInfo(false)}>
            Close
          </button>
        }
      >
        <h6>Rule resolution order</h6>
        <ol className="small">
          <li>Exact tag rule (e.g. <code>users:create</code>)</li>
          <li>Wildcard tag rule (e.g. <code>*:create</code>)</li>
          <li>HTTP method + exact path rule (e.g. <code>POST /api/collections/users/records</code>)</li>
          <li>HTTP method + path prefix rule with trailing slash (e.g. <code>POST /api/</code>)</li>
          <li>Exact path rule (e.g. <code>/api/collections/users/records</code>)</li>
          <li>Path prefix rule with trailing slash (e.g. <code>/api/</code>)</li>
        </ol>
        <p className="small text-body-secondary">
          The first matching rule wins. Rules with the same label but a different audience are
          kept separately and only apply to their matching audience (all users, guest only or
          authenticated users only).
        </p>
        <h6>Label formats</h6>
        <ul className="small">
          <li>
            <code>[METHOD ]/path</code> — exact request path, e.g. <code>/api/collections/users/records</code>
          </li>
          <li>
            <code>[METHOD ]/prefix/</code> — path prefix ending with <code>/</code>, e.g. <code>/api/</code>
          </li>
          <li>
            <code>collection:tag</code> — API action tag for a collection, e.g. <code>users:create</code>
          </li>
          <li>
            <code>*:tag</code> — API action tag for all collections, e.g. <code>*:create</code>
          </li>
        </ul>
        <h6>Base tags</h6>
        <div className="d-flex flex-wrap gap-1 mb-3">
          {BASE_TAGS.map((tag) => (
            <code key={tag} className="badge text-bg-light border fw-normal">
              {tag}
            </code>
          ))}
        </div>
        <h6>Collection tags</h6>
        {collectionTags.length ? (
          <div className="d-flex flex-wrap gap-1">
            {collectionTags.map((tag) => (
              <code key={tag} className="badge text-bg-light border fw-normal">
                {tag}
              </code>
            ))}
          </div>
        ) : (
          <p className="small text-body-secondary mb-0">No custom collections available.</p>
        )}
      </Modal>
    </ApplicationSection>
  )
}
