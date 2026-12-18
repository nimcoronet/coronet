import { useCallback, useEffect, useRef, useState } from 'react'
import Modal from '../../components/Modal.jsx'
import Searchbar from '../../components/Searchbar.jsx'
import Loader from '../../components/Loader.jsx'
import EmptyState from '../../components/EmptyState.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { handleApiError, isAbort, pb } from '../../pb.js'
import { escapeFilterString, recordLabel } from '../../fields/utils.js'
import { normalizeSearchFilter } from './recordsUtils.js'

const PICKER_PAGE_SIZE = 50

export default function RelationPickerModal({
  show,
  onHide,
  collection,
  selectedIds = [],
  maxSelect = 1,
  onSelect,
}) {
  const toast = useToast()
  const [search, setSearch] = useState('')
  const [list, setList] = useState([])
  const [page, setPage] = useState(1)
  const [hasMore, setHasMore] = useState(false)
  const [loading, setLoading] = useState(false)
  const [loadingMore, setLoadingMore] = useState(false)
  const [selected, setSelected] = useState([])
  const listRef = useRef(null)
  const seqRef = useRef(0)
  const max = Number(maxSelect) > 0 ? Number(maxSelect) : 0
  const collectionKey = collection?.id || collection?.name || ''

  useEffect(() => {
    if (!show || !collection) return undefined
    let alive = true
    const ids = [...new Set((selectedIds || []).filter(Boolean).map(String))]
    if (!ids.length) {
      setSelected([])
      return undefined
    }
    setSelected(ids.map((id) => ({ id })))
    const loadSelected = async () => {
      try {
        const fetched = []
        for (let i = 0; i < ids.length; i += 100) {
          const chunk = ids.slice(i, i + 100)
          const filter = chunk.map((id) => `id="${escapeFilterString(id)}"`).join('||')
          const items = await pb.collection(collection.name || collection.id).getFullList({
            filter,
            requestKey: null,
          })
          fetched.push(...items)
        }
        if (!alive) return
        const map = new Map(fetched.map((item) => [item.id, item]))
        setSelected(ids.map((id) => map.get(id) || { id }))
      } catch (err) {
        if (!alive || isAbort(err)) return
        // keep id placeholders so the selection is not lost
      }
    }
    loadSelected()
    return () => {
      alive = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [show, collectionKey])

  useEffect(() => {
    if (!show) return undefined
    setSearch('')
    setList([])
    setPage(1)
    setHasMore(false)
  }, [show, collectionKey])

  useEffect(() => {
    if (!show || !collection) return undefined
    const seq = ++seqRef.current
    let alive = true
    setLoading(true)
    const filter = normalizeSearchFilter(search, collection)
    const sort = collection.type === 'view' ? undefined : '-@rowid'
    pb.collection(collection.name || collection.id)
      .getList(1, PICKER_PAGE_SIZE, {
        filter: filter || undefined,
        sort,
        skipTotal: 1,
        requestKey: null,
      })
      .then((result) => {
        if (!alive || seq !== seqRef.current) return
        setList(result.items || [])
        setPage(1)
        setHasMore((result.items || []).length >= PICKER_PAGE_SIZE)
        if (listRef.current) listRef.current.scrollTop = 0
      })
      .catch((err) => {
        if (!alive || seq !== seqRef.current || isAbort(err)) return
        handleApiError(err, toast, null, 'Failed to load records.')
        setList([])
        setHasMore(false)
      })
      .finally(() => {
        if (alive && seq === seqRef.current) setLoading(false)
      })
    return () => {
      alive = false
    }
  }, [show, collectionKey, search, toast, collection])

  const loadMore = useCallback(async () => {
    if (!collection || loading || loadingMore || !hasMore) return
    const seq = seqRef.current
    setLoadingMore(true)
    try {
      const nextPage = page + 1
      const filter = normalizeSearchFilter(search, collection)
      const sort = collection.type === 'view' ? undefined : '-@rowid'
      const result = await pb.collection(collection.name || collection.id).getList(nextPage, PICKER_PAGE_SIZE, {
        filter: filter || undefined,
        sort,
        skipTotal: 1,
        requestKey: null,
      })
      if (seq !== seqRef.current) return
      const items = result.items || []
      setList((prev) => {
        const seen = new Set(prev.map((item) => item.id))
        return [...prev, ...items.filter((item) => !seen.has(item.id))]
      })
      setPage(nextPage)
      setHasMore(items.length >= PICKER_PAGE_SIZE)
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, null, 'Failed to load more records.')
    } finally {
      setLoadingMore(false)
    }
  }, [collection, loading, loadingMore, hasMore, page, search, toast])

  const toggleRecord = (rec) => {
    setSelected((prev) => {
      const exists = prev.some((item) => item.id === rec.id)
      if (exists) return prev.filter((item) => item.id !== rec.id)
      if (max === 1) return [rec]
      let next = [...prev, rec]
      if (max > 0 && next.length > max) next = next.slice(next.length - max)
      return next
    })
  }

  const handleScroll = (event) => {
    const el = event.currentTarget
    if (el.scrollTop + el.clientHeight >= el.scrollHeight - 80) loadMore()
  }

  const selectedIdSet = new Set(selected.map((item) => item.id))

  return (
    <Modal
      show={show}
      onHide={onHide}
      title={
        <span className="d-inline-flex align-items-center gap-2">
          <i className="bi bi-diagram-3 text-primary" aria-hidden="true" />
          <span>Select {collection?.name || 'records'}</span>
        </span>
      }
      size="lg"
      footer={
        <>
          <button type="button" className="btn btn-secondary" onClick={onHide}>
            Close
          </button>
          <button
            type="button"
            className="btn btn-primary"
            disabled={!collection || loading}
            onClick={() => {
              onSelect?.(selected.filter((item) => item && item.id))
              onHide?.()
            }}
          >
            <i className="bi bi-check2 me-1" aria-hidden="true" />
            Set selection{selected.length ? ` (${selected.length})` : ''}
          </button>
        </>
      }
    >
      <div className="mb-2">
        <div className="d-flex align-items-center justify-content-between mb-1">
          <span className="small fw-semibold text-body-secondary">
            Selected ({selected.length}
            {max > 0 ? ` of ${max}` : ''})
          </span>
          {selected.length > 0 && max !== 1 && (
            <span className="small text-body-secondary">Order is preserved.</span>
          )}
        </div>
        {selected.length === 0 ? (
          <div className="text-body-secondary small border rounded px-2 py-2 bg-body-tertiary">
            No records selected yet.
          </div>
        ) : (
          <div className="d-flex flex-wrap gap-1">
            {selected.map((rec) => {
              const label = rec.id ? recordLabel(collection, rec) || rec.id : ''
              return (
                <span
                  key={rec.id}
                  className="badge bg-body-tertiary text-body border d-inline-flex align-items-center gap-1 fw-normal"
                  title={rec.id}
                >
                  <span className="text-truncate" style={{ maxWidth: 180 }}>
                    {label || rec.id}
                  </span>
                  <button
                    type="button"
                    className="btn-close nb-tag-remove"
                    aria-label={`Remove ${label || rec.id}`}
                    onClick={() =>
                      setSelected((prev) => prev.filter((item) => item.id !== rec.id))
                    }
                  />
                </span>
              )
            })}
          </div>
        )}
        {max === 1 && (
          <div className="form-text">Single selection: picking another record replaces the current choice.</div>
        )}
      </div>

      <div className="mb-2">
        <Searchbar
          value={search}
          onSearch={(value) => setSearch(value)}
          placeholder="Search or filter..."
          disabled={!collection}
        />
      </div>

      <div
        ref={listRef}
        className="border rounded overflow-auto"
        style={{ maxHeight: 360, minHeight: 180 }}
        onScroll={handleScroll}
      >
        {loading ? (
          <Loader text="Loading records..." />
        ) : list.length === 0 ? (
          <EmptyState
            icon="bi-inbox"
            title="No records found."
            className="py-4"
          >
            {search && (
              <button type="button" className="btn btn-sm btn-outline-secondary" onClick={() => setSearch('')}>
                Clear search
              </button>
            )}
          </EmptyState>
        ) : (
          <div className="list-group list-group-flush">
            {list.map((rec) => {
              const isSelected = selectedIdSet.has(rec.id)
              const label = recordLabel(collection, rec) || rec.id
              return (
                <button
                  key={rec.id}
                  type="button"
                  className={`list-group-item list-group-item-action d-flex align-items-center gap-2 text-start ${
                    isSelected ? 'active' : ''
                  }`}
                  onClick={() => toggleRecord(rec)}
                >
                  {max !== 1 ? (
                    <i
                      className={`bi ${isSelected ? 'bi-check-circle-fill' : 'bi-circle'}`}
                      aria-hidden="true"
                    />
                  ) : (
                    <i
                      className={`bi ${isSelected ? 'bi-record-circle' : 'bi-circle'}`}
                      aria-hidden="true"
                    />
                  )}
                  <span className="flex-grow-1 min-w-0">
                    <span className="d-block text-truncate">{label}</span>
                    <span className={`d-block small text-truncate ${isSelected ? 'text-white-50' : 'text-body-secondary'}`}>
                      {rec.id}
                    </span>
                  </span>
                </button>
              )
            })}
            {hasMore && (
              <div className="p-2 text-center">
                <button
                  type="button"
                  className="btn btn-sm btn-outline-secondary"
                  onClick={loadMore}
                  disabled={loadingMore}
                >
                  {loadingMore ? (
                    <>
                      <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                      Loading...
                    </>
                  ) : (
                    'Load more'
                  )}
                </button>
              </div>
            )}
          </div>
        )}
      </div>
    </Modal>
  )
}
