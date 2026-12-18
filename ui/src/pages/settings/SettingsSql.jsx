import { useEffect, useRef, useState } from 'react'
import { pb, isAbort, isUnauthorized, clearAuthAndRedirect } from '../../pb.js'
import { useApp } from '../../store/AppContext.jsx'
import { useConfirm } from '../../components/Confirm.jsx'
import { SettingsPage } from './settingsCommon.jsx'
import SqlResultTable from './SqlResultTable.jsx'
import {
  loadSqlHistory,
  saveSqlHistory,
  addSqlHistory,
  isDangerousSqlQuery,
} from './sqlUtils.js'

export default function SettingsSql() {
  const { settings } = useApp()
  const confirm = useConfirm()
  const [query, setQuery] = useState('')
  const [result, setResult] = useState(null)
  const [errorMsg, setErrorMsg] = useState('')
  const [executing, setExecuting] = useState(false)
  const [history, setHistory] = useState(loadSqlHistory)
  const queryRef = useRef(null)
  const historyButtonRef = useRef(null)
  const firstExecutedRef = useRef(false)

  useEffect(() => {
    return () => {
      pb.cancelRequest('sql_console')
    }
  }, [])

  const updateHistory = (next) => {
    setHistory(next)
    saveSqlHistory(next)
  }

  const handlePickHistory = (item) => {
    setQuery(item)
    queryRef.current?.focus()
    try {
      window.bootstrap?.Dropdown?.getOrCreateInstance(historyButtonRef.current)?.hide()
    } catch {
      // ignore dropdown hide failures
    }
  }

  const handleRemoveHistory = (index) => {
    const next = history.filter((_, itemIndex) => itemIndex !== index)
    updateHistory(next)
  }

  const executeQuery = async () => {
    const raw = query
    if (!raw.trim()) {
      pb.cancelRequest('sql_console')
      return
    }
    if (executing) return

    const hideControls = !!settings?.meta?.hideControls
    const needsConfirm =
      (!firstExecutedRef.current && hideControls) || isDangerousSqlQuery(raw)
    if (needsConfirm) {
      const ok = await confirm(
        'You are about to execute a SQL query that may modify or delete application data. This action could be irreversible. Are you sure you want to execute it?',
        { title: 'Confirm SQL query', yesText: 'Execute', noText: 'Cancel', danger: true },
      )
      if (!ok) return
    }

    firstExecutedRef.current = true
    updateHistory(addSqlHistory(history, raw))
    setExecuting(true)
    setErrorMsg('')
    setResult(null)

    try {
      const response = await pb.send('/api/sql', {
        method: 'POST',
        body: { query: raw },
        requestKey: 'sql_console',
      })
      setResult(response || {})
    } catch (err) {
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      let message = err?.response?.message || err?.message || 'Failed to execute query.'
      if (err?.status === 404) {
        message = 'The SQL console endpoint is not available on this server (404).'
      }
      setErrorMsg(message)
    } finally {
      setExecuting(false)
    }
  }

  return (
    <SettingsPage
      title="SQL console"
      description="Execute SQL statements against the application database."
      actions={
        <>
          <div className="dropdown">
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary dropdown-toggle"
              data-bs-toggle="dropdown"
              aria-expanded="false"
              title="SQL caveats"
            >
              <i className="bi bi-info-circle me-1" aria-hidden="true" />
              Caveats
            </button>
            <ul className="dropdown-menu p-3" style={{ maxWidth: 360 }}>
              <li className="small mb-1">Rows are limited to 1000 per query.</li>
              <li className="small mb-1">The maximum query timeout is 3 minutes.</li>
              <li className="small mb-1">Data is returned as raw byte strings.</li>
              <li className="small mb-0">
                Multiple queries are supported, but only the last result is returned.
              </li>
            </ul>
          </div>

          <div className="dropdown">
            <button
              ref={historyButtonRef}
              type="button"
              className="btn btn-sm btn-outline-secondary"
              data-bs-toggle="dropdown"
              aria-expanded="false"
              title="Recently executed queries"
              aria-label="Recently executed queries"
            >
              <i className="bi bi-clock-history" aria-hidden="true" />
            </button>
            <ul className="dropdown-menu dropdown-menu-end nb-sql-history-menu p-0">
              <li>
                <h6 className="dropdown-header mb-0">Recently executed queries</h6>
              </li>
              {history.length === 0 ? (
                <li>
                  <span className="dropdown-item-text small text-body-secondary">
                    No recently executed queries.
                  </span>
                </li>
              ) : (
                history.map((item, index) => (
                  <li
                    key={`${index}-${item.slice(0, 32)}`}
                    className="d-flex align-items-start gap-2 px-2 py-1 border-top"
                  >
                    <button
                      type="button"
                      className="btn btn-link p-0 text-start text-decoration-none flex-grow-1 nb-sql-history-item"
                      onClick={() => handlePickHistory(item)}
                      title={item}
                    >
                      {item}
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm btn-link p-0 text-danger"
                      onClick={(event) => {
                        event.stopPropagation()
                        handleRemoveHistory(index)
                      }}
                      title="Remove query"
                      aria-label="Remove query from history"
                    >
                      <i className="bi bi-x-lg" aria-hidden="true" />
                    </button>
                  </li>
                ))
              )}
            </ul>
          </div>

          <button
            type="button"
            className="btn btn-sm btn-primary"
            onClick={executeQuery}
            disabled={executing}
          >
            {executing ? (
              <>
                <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                Executing...
              </>
            ) : (
              <>
                <i className="bi bi-play-fill me-1" aria-hidden="true" />
                Execute
              </>
            )}
          </button>
        </>
      }
    >
      <div className="card mb-3">
        <div className="card-body">
          <label htmlFor="sql-query" className="form-label">
            Query
          </label>
          <textarea
            ref={queryRef}
            id="sql-query"
            name="query"
            className="form-control font-monospace"
            rows={10}
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            onBlur={() => setQuery((prev) => prev.trim())}
            onKeyDown={(event) => {
              if ((event.ctrlKey || event.metaKey) && event.key === 'Enter') {
                event.preventDefault()
                executeQuery()
              }
            }}
            placeholder="e.g. EXPLAIN QUERY PLAN SELECT * from users WHERE verified=true"
            spellCheck={false}
            required
            style={{ minHeight: 220 }}
          />
          <div className="form-text">
            Press Ctrl+Enter (or Cmd+Enter) to execute. Multiple queries are supported, but only
            the last result is returned.
          </div>
        </div>
      </div>

      {errorMsg ? (
        <div className="alert alert-danger">
          <pre className="mb-0" style={{ whiteSpace: 'pre-wrap' }}>
            {errorMsg}
          </pre>
        </div>
      ) : null}

      {result ? <SqlResultTable result={result} /> : null}
      {!result && !errorMsg && !executing ? (
        <div className="text-body-secondary small">Run a query to see the results here.</div>
      ) : null}
    </SettingsPage>
  )
}
