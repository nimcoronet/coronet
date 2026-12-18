import EmptyState from '../../components/EmptyState.jsx'
import FormattedDate from '../../components/FormattedDate.jsx'
import Loader from '../../components/Loader.jsx'
import SortHeader from '../../components/SortHeader.jsx'
import {
  displayValue,
  getLogHighlights,
  getLogLevelInfo,
  highlightBadgeClass,
} from './logUtils.js'

const MAX_MESSAGE_LENGTH = 1000

function truncateMessage(message) {
  const text = message == null ? '' : String(message)
  if (text.length > MAX_MESSAGE_LENGTH) {
    return `${text.slice(0, MAX_MESSAGE_LENGTH)}...`
  }
  return text
}

export default function LogsTable({
  logs = [],
  loading = false,
  loadingMore = false,
  hasMore = false,
  sort = '-@rowid',
  onSort,
  onLoadMore,
  onOpen,
  onClearFilters,
  hasActiveFilters = false,
}) {
  const initialLoading = loading && logs.length === 0

  return (
    <div>
      <div className="table-responsive" style={{ maxHeight: '65vh', overflowY: 'auto' }}>
        <table className="table table-hover align-middle mb-0 small">
          <thead>
            <tr>
              <th
                style={{
                  width: 110,
                  position: 'sticky',
                  top: 0,
                  zIndex: 2,
                  backgroundColor: 'var(--bs-body-bg)',
                  boxShadow: 'inset 0 -1px 0 var(--bs-border-color)',
                }}
                scope="col"
              >
                Level
              </th>
              <th
                style={{
                  position: 'sticky',
                  top: 0,
                  zIndex: 2,
                  backgroundColor: 'var(--bs-body-bg)',
                  boxShadow: 'inset 0 -1px 0 var(--bs-border-color)',
                }}
                scope="col"
              >
                Message
              </th>
              <SortHeader
                field="created"
                label="Created"
                sort={sort}
                onSort={onSort}
                className="text-end"
                style={{
                  position: 'sticky',
                  top: 0,
                  zIndex: 2,
                  backgroundColor: 'var(--bs-body-bg)',
                  boxShadow: 'inset 0 -1px 0 var(--bs-border-color)',
                }}
              />
            </tr>
          </thead>
          <tbody>
            {initialLoading && (
              <tr>
                <td colSpan={3} className="border-0">
                  <Loader text="Loading logs..." />
                </td>
              </tr>
            )}

            {!initialLoading && logs.length === 0 && (
              <tr>
                <td colSpan={3} className="border-0">
                  <EmptyState
                    icon="bi-journal-text"
                    title="No logs found."
                    message="No log entries match the current filters."
                  >
                    {hasActiveFilters && onClearFilters && (
                      <button type="button" className="btn btn-sm btn-outline-primary" onClick={onClearFilters}>
                        Clear filters
                      </button>
                    )}
                  </EmptyState>
                </td>
              </tr>
            )}

            {logs.map((log) => {
              const levelInfo = getLogLevelInfo(log.level)
              const highlights = getLogHighlights(log)
              return (
                <tr
                  key={log.id}
                  className="nb-clickable-row"
                  tabIndex={0}
                  onClick={() => onOpen?.(log)}
                  onKeyDown={(event) => {
                    if (event.key === 'Enter' || event.key === ' ') {
                      event.preventDefault()
                      onOpen?.(log)
                    }
                  }}
                  aria-label={`Open log details for ${log.message || log.id}`}
                >
                  <td className="text-nowrap">
                    <span className={`badge ${levelInfo.badge}`}>
                      {levelInfo.label} ({log.level})
                    </span>
                  </td>
                  <td>
                    <div className="text-break">{truncateMessage(log.message)}</div>
                    {highlights.length > 0 && (
                      <div className="d-flex flex-wrap gap-1 mt-1">
                        {highlights.map((item) => (
                          <span
                            key={item.key}
                            className={`badge fw-normal text-truncate ${
                              highlightBadgeClass(item.key, item.value)
                            }`}
                            style={{ maxWidth: '100%' }}
                            title={`${item.key}: ${displayValue(item.value, 1000)}`}
                          >
                            <span className="fw-semibold">{item.key}:</span> {item.display}
                          </span>
                        ))}
                      </div>
                    )}
                  </td>
                  <td className="text-nowrap text-end">
                    <FormattedDate value={log.created} className="text-body-secondary" />
                  </td>
                </tr>
              )
            })}
          </tbody>
        </table>
      </div>

      {logs.length > 0 && (
        <div className="d-flex justify-content-center border-top py-2">
          {hasMore ? (
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary"
              onClick={() => onLoadMore?.()}
              disabled={loading || loadingMore}
            >
              {loadingMore ? (
                <>
                  <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
                  Loading...
                </>
              ) : (
                <>
                  <i className="bi bi-arrow-down-circle me-1" aria-hidden="true" />
                  Load older logs
                </>
              )}
            </button>
          ) : (
            <span className="small text-body-secondary">No more logs to load.</span>
          )}
        </div>
      )}
    </div>
  )
}
