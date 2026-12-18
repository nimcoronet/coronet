import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import Searchbar from '../../components/Searchbar.jsx'
import Toggle from '../../components/Toggle.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { pb, handleApiError } from '../../pb.js'
import LogsChart from './LogsChart.jsx'
import LogsTable from './LogsTable.jsx'
import LogDetailModal from './LogDetailModal.jsx'
import { LOG_LEVEL_OPTIONS, buildLogFilter } from './logUtils.js'

const PER_PAGE = 50
const SUPERUSER_REQUESTS_STORAGE_KEY = 'pbLogSuperuserRequests'

function readInitialIncludeSuperusers(searchParams) {
  const queryValue = Number(searchParams.get('superuserRequests') || 0)
  let storedValue = 0
  try {
    storedValue = Number(window.localStorage.getItem(SUPERUSER_REQUESTS_STORAGE_KEY) || 0)
  } catch {
    storedValue = 0
  }
  return queryValue > 0 || storedValue > 0
}

function dedupeLogs(existing, incoming) {
  const seen = new Set(existing.map((item) => item.id))
  const result = [...existing]
  for (const item of incoming) {
    if (!seen.has(item.id)) {
      seen.add(item.id)
      result.push(item)
    }
  }
  return result
}

export default function LogsPage() {
  const toast = useToast()
  const [searchParams, setSearchParams] = useSearchParams()

  const filter = searchParams.get('filter') || ''
  const activeLogId = searchParams.get('logId') || ''

  const [includeSuperusers, setIncludeSuperusers] = useState(() =>
    readInitialIncludeSuperusers(searchParams),
  )
  const [level, setLevel] = useState('')
  const [sort, setSort] = useState('-@rowid')
  const [refreshKey, setRefreshKey] = useState(0)

  const [logs, setLogs] = useState([])
  const [page, setPage] = useState(1)
  const [hasMore, setHasMore] = useState(false)
  const [listLoading, setListLoading] = useState(false)
  const [loadingMore, setLoadingMore] = useState(false)

  const [stats, setStats] = useState([])
  const [statsLoading, setStatsLoading] = useState(false)

  const listReqRef = useRef(0)
  const statsReqRef = useRef(0)

  const setParam = useCallback(
    (key, value) => {
      setSearchParams(
        (prev) => {
          const next = new URLSearchParams(prev)
          if (value === null || value === undefined || value === '') {
            next.delete(key)
          } else {
            next.set(key, String(value))
          }
          return next
        },
        { replace: true },
      )
    },
    [setSearchParams],
  )

  // Persist the "include superusers" toggle to both localStorage and the URL query.
  useEffect(() => {
    try {
      window.localStorage.setItem(
        SUPERUSER_REQUESTS_STORAGE_KEY,
        includeSuperusers ? '1' : '0',
      )
    } catch {
      // ignore storage failures
    }
    setParam('superuserRequests', includeSuperusers ? '1' : '')
  }, [includeSuperusers, setParam])

  const activeFilter = useMemo(
    () => buildLogFilter({ filter, includeSuperusers, level }),
    [filter, includeSuperusers, level],
  )

  // Chart stats.
  useEffect(() => {
    const reqId = ++statsReqRef.current
    setStatsLoading(true)
    pb.logs
      .getStats({ filter: activeFilter, requestKey: null })
      .then((result) => {
        if (reqId !== statsReqRef.current) return
        setStats(Array.isArray(result) ? result : [])
        setStatsLoading(false)
      })
      .catch((err) => {
        if (reqId !== statsReqRef.current) return
        setStats([])
        setStatsLoading(false)
        handleApiError(err, toast)
      })
  }, [activeFilter, refreshKey, toast])

  const loadPage = useCallback(
    async (pageToLoad, append) => {
      const reqId = ++listReqRef.current
      if (append) {
        setLoadingMore(true)
      } else {
        setListLoading(true)
      }
      try {
        const result = await pb.logs.getList(pageToLoad, PER_PAGE, {
          filter: activeFilter,
          sort,
          skipTotal: 1,
          requestKey: null,
        })
        if (reqId !== listReqRef.current) return
        const items = Array.isArray(result?.items) ? result.items : []
        setLogs((prev) => (append ? dedupeLogs(prev, items) : items))
        setPage(pageToLoad)
        setHasMore(items.length >= PER_PAGE)
      } catch (err) {
        if (reqId !== listReqRef.current) return
        handleApiError(err, toast)
        if (!append) {
          setLogs([])
          setHasMore(false)
        }
      } finally {
        if (reqId === listReqRef.current) {
          setListLoading(false)
          setLoadingMore(false)
        }
      }
    },
    [activeFilter, sort, toast],
  )

  // Reload the list from page 1 whenever the filter, sort or refresh key changes.
  useEffect(() => {
    setLogs([])
    setPage(1)
    setHasMore(false)
    setLoadingMore(false)
    loadPage(1, false)
  }, [loadPage, refreshKey])

  const totalFound = useMemo(
    () => stats.reduce((sum, item) => sum + (Number(item?.total) || 0), 0),
    [stats],
  )

  const handleLoadMore = () => {
    if (listLoading || loadingMore || !hasMore) return
    loadPage(page + 1, true)
  }

  const handleRefresh = () => setRefreshKey((key) => key + 1)

  const handleClearFilters = () => {
    setParam('filter', '')
    setLevel('')
  }

  const handleOpenLog = (log) => {
    setParam('logId', log.id)
  }

  const handleCloseLog = () => {
    setParam('logId', '')
  }

  const busy = listLoading || statsLoading

  return (
    <div className="nb-page d-flex flex-column gap-3 flex-grow-1">
      <div className="nb-page-header mb-0">
        <div>
          <h2 className="h4 mb-1 d-flex align-items-center gap-2">
            <i className="bi bi-bar-chart-line text-primary" aria-hidden="true" />
            <span>Logs</span>
          </h2>
          <p className="text-body-secondary mb-0 small">
            Inspect API request logs, errors and warnings.
          </p>
        </div>
        <button
          type="button"
          className="btn btn-outline-secondary"
          onClick={handleRefresh}
          disabled={busy}
          title="Refresh logs"
          aria-label="Refresh logs"
        >
          {busy ? (
            <span className="spinner-border spinner-border-sm" aria-hidden="true" />
          ) : (
            <i className="bi bi-arrow-clockwise" aria-hidden="true" />
          )}
          <span className="ms-1 d-none d-sm-inline">Refresh</span>
        </button>
      </div>

      <div className="row g-2 align-items-center">
        <div className="col-12 col-lg">
          <Searchbar
            id="logs-filter"
            value={filter}
            onSearch={(value) => setParam('filter', value)}
            placeholder="Search term or filter like `level > 0`"
            loading={listLoading}
          />
        </div>
        <div className="col-6 col-md-auto">
          <select
            id="logs-level-filter"
            className="form-select"
            value={level}
            onChange={(event) => setLevel(event.target.value)}
            aria-label="Filter by log level"
            style={{ minWidth: 140 }}
          >
            {LOG_LEVEL_OPTIONS.map((option) => (
              <option key={option.value} value={option.value}>
                {option.label}
              </option>
            ))}
          </select>
        </div>
        <div className="col-6 col-md-auto">
          <Toggle
            id="logs_include_superusers"
            label="Include requests by superusers"
            checked={includeSuperusers}
            onChange={(checked) => setIncludeSuperusers(checked)}
            className="text-nowrap"
          />
        </div>
      </div>

      <div className="card">
        <div className="card-header d-flex align-items-center justify-content-between py-2">
          <span className="small fw-semibold text-body-secondary">Logs activity</span>
          <span className="small text-body-secondary">
            {statsLoading ? (
              <span className="spinner-border spinner-border-sm" role="status" aria-label="Loading stats" />
            ) : (
              `${totalFound} total`
            )}
          </span>
        </div>
        <div className="card-body p-2">
          <LogsChart stats={stats} loading={statsLoading} />
        </div>
      </div>

      <div className="card">
        <LogsTable
          logs={logs}
          loading={listLoading}
          loadingMore={loadingMore}
          hasMore={hasMore}
          sort={sort}
          onSort={setSort}
          onLoadMore={handleLoadMore}
          onOpen={handleOpenLog}
          onClearFilters={handleClearFilters}
          hasActiveFilters={Boolean(filter || level)}
        />
      </div>

      <footer className="d-flex flex-wrap justify-content-between gap-2 small text-body-secondary pb-2">
        <span>
          Total: {statsLoading && stats.length === 0 ? '...' : totalFound}
        </span>
        <span>Loaded: {logs.length}</span>
      </footer>

      <LogDetailModal logId={activeLogId} onHide={handleCloseLog} />
    </div>
  )
}
