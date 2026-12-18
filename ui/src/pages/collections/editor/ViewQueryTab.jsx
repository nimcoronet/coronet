import { useEffect, useState } from 'react'
import CodeBlock from '../../../components/CodeBlock.jsx'
import Field from '../../../components/Field.jsx'
import { pb, isAbort, isUnauthorized, clearAuthAndRedirect } from '../../../pb.js'
import { fieldTypeMeta } from '../../../fields/options/index.js'

const CAVEATS = [
  'Wildcard columns (*) are not supported — explicitly list the columns you want the view query to have.',
  'The query must have a unique id column or generate one with (ROW_NUMBER() OVER()) as id.',
  'Column aliases must be valid field names, e.g. MAX(balance) as maxBalance.',
  'Combined or multi-spaced expressions must be wrapped in parentheses, e.g. (MAX(balance) + 1) as maxBalance.',
  'UNION queries are supported if the entire query is wrapped as a subquery.',
]

export default function ViewQueryTab({ draft, errors, onChange }) {
  const query = draft?.viewQuery ?? ''
  const [showCaveats, setShowCaveats] = useState(false)
  const [testState, setTestState] = useState({ loading: false, error: '', result: null })

  useEffect(() => {
    if (!query.trim()) {
      setTestState({ loading: false, error: '', result: null })
      return undefined
    }
    let cancelled = false
    const timer = window.setTimeout(async () => {
      if (cancelled) return
      setTestState((prev) => ({ ...prev, loading: true, error: '' }))
      try {
        const result = await pb.collections.dryRunViewQuery(query, {
          requestKey: 'collectionEditor.dryRunView',
        })
        if (cancelled) return
        setTestState({ loading: false, error: '', result })
      } catch (err) {
        if (cancelled || isAbort(err)) return
        if (isUnauthorized(err)) {
          clearAuthAndRedirect()
          return
        }
        setTestState({
          loading: false,
          error: err?.response?.message || err?.message || 'Invalid query.',
          result: null,
        })
      }
    }, 250)
    return () => {
      cancelled = true
      window.clearTimeout(timer)
      try {
        pb.cancelRequest('collectionEditor.dryRunView')
      } catch {
        // ignore
      }
    }
  }, [query])

  const inferredFields = Array.isArray(testState.result?.fields)
    ? testState.result.fields
    : Array.isArray(testState.result)
      ? []
      : null
  const displayFields =
    inferredFields && inferredFields.length ? inferredFields : draft?.fields || []
  const sample = Array.isArray(testState.result?.sample)
    ? testState.result.sample
    : Array.isArray(testState.result)
      ? testState.result
      : null

  const statusIcon = testState.loading ? (
    <span className="spinner-border spinner-border-sm text-primary" role="status" aria-label="Testing query">
      <span className="visually-hidden">Testing query...</span>
    </span>
  ) : testState.error ? (
    <i
      className="bi bi-exclamation-circle-fill text-danger"
      title={testState.error}
      aria-label="Invalid query"
    />
  ) : testState.result ? (
    <i
      className="bi bi-check-circle-fill text-success"
      title="Query executed successfully"
      aria-label="Valid query"
    />
  ) : null

  return (
    <div>
      <div className="d-flex align-items-center justify-content-between gap-2 mb-2 flex-wrap">
        <p className="small text-body-secondary mb-0">
          View collections are read-only and their fields are inferred automatically from the
          query.
        </p>
        <button
          type="button"
          className="btn btn-sm btn-outline-secondary"
          onClick={() => setShowCaveats((value) => !value)}
          aria-expanded={showCaveats}
        >
          <i className={`bi ${showCaveats ? 'bi-chevron-down' : 'bi-chevron-right'} me-1`} aria-hidden="true" />
          Query caveats
        </button>
      </div>

      {showCaveats && (
        <div className="alert alert-secondary small">
          <div className="fw-semibold mb-1">Query caveats</div>
          <ul className="mb-0 ps-3">
            {CAVEATS.map((caveat) => (
              <li key={caveat}>{caveat}</li>
            ))}
          </ul>
        </div>
      )}

      <Field
        label="Select query"
        name="viewQuery"
        errors={errors}
        labelExtra={statusIcon}
        help="Your SQL SELECT query. The fields and their types are inferred automatically when the query is valid."
      >
        <textarea
          name="viewQuery"
          className="form-control font-monospace"
          rows={8}
          required
          value={query}
          onChange={(event) => onChange(event.target.value)}
          placeholder={'SELECT id, title, created\nFROM posts\nWHERE published = 1'}
          spellCheck={false}
        />
      </Field>

      <div className="card mb-3">
        <div className="card-header py-2 small fw-semibold">
          Inferred fields (read-only)
        </div>
        <div className="card-body py-2">
          {displayFields.length ? (
            <div className="d-flex flex-column gap-1">
              {displayFields.map((field, index) => {
                const meta = fieldTypeMeta[field?.type] || {
                  icon: 'bi-question-circle',
                  label: field?.type || 'unknown',
                }
                return (
                  <div
                    key={`${field?.name || index}-${index}`}
                    className="d-flex align-items-center gap-2 small"
                  >
                    <i className={`bi ${meta.icon} text-body-secondary`} aria-hidden="true" />
                    <code>{field?.name || '(unnamed)'}</code>
                    <span className="text-body-secondary">{meta.label}</span>
                    {field?.primaryKey && <span className="badge text-bg-secondary">PK</span>}
                  </div>
                )
              })}
            </div>
          ) : (
            <div className="small text-body-secondary">
              No fields inferred yet. Enter a valid query to see the inferred fields.
            </div>
          )}
        </div>
      </div>

      <div>
        <div className="d-flex align-items-center gap-2 mb-1">
          <span className="small fw-semibold">Sample output</span>
          {testState.loading && (
            <span className="spinner-border spinner-border-sm text-primary" role="status" aria-label="Loading sample">
              <span className="visually-hidden">Loading...</span>
            </span>
          )}
        </div>
        {testState.error ? (
          <div className="alert alert-danger py-2 small mb-0" role="alert">
            <i className="bi bi-exclamation-triangle me-1" aria-hidden="true" />
            <span className="text-break" style={{ whiteSpace: 'pre-wrap' }}>
              {testState.error}
            </span>
          </div>
        ) : sample ? (
          <>
            <CodeBlock code={sample} language="json" maxHeight={260} />
            {sample.length === 0 && (
              <div className="form-text">Query executed successfully, but no sample records were returned.</div>
            )}
          </>
        ) : (
          <div className="small text-body-secondary">
            Provide a valid query to preview sample records.
          </div>
        )}
      </div>
    </div>
  )
}
