import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useToast } from '../../components/Toasts.jsx'
import { useConfirm } from '../../components/Confirm.jsx'
import SortHeader from '../../components/SortHeader.jsx'
import Loader from '../../components/Loader.jsx'
import EmptyState from '../../components/EmptyState.jsx'
import { handleApiError, isAbort, pb } from '../../pb.js'
import { getFieldIcon } from '../../fields/icons.js'
import { getFieldType } from '../../fields/index.js'
import {
  PER_PAGE,
  downloadJson,
  normalizeSearchFilter,
  normalizeSort,
  relationExpandNames,
  stripExpand,
} from './recordsUtils.js'

function prefsStorageKey(collectionId) {
  return collectionId ? `pbColumns_${collectionId}` : ''
}

function readPrefs(collectionId) {
  if (!collectionId) return {}
  try {
    const raw = localStorage.getItem(prefsStorageKey(collectionId))
    if (!raw) return {}
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {}
  } catch {
    return {}
  }
}

function fieldKey(field) {
  return field?.id || field?.name
}

function isFieldVisible(field, prefsMap) {
  if (field.primaryKey) return true
  const key = fieldKey(field)
  if (Object.prototype.hasOwnProperty.call(prefsMap, key)) return !!prefsMap[key]
  return !field.hidden
}

export default function RecordsList({
  collection,
  filter = '',
  sort = '',
  refreshKey = 0,
  onFilterChange,
  onSortChange,
  onEditRecord,
  onPreviewRecord,
  onNewRecord,
}) {
  const toast = useToast()
  const confirm = useConfirm()
  const [records, setRecords] = useState([])
  const [loading, setLoading] = useState(false)
  const [loadingMore, setLoadingMore] = useState(false)
  const [hasMore, setHasMore] = useState(false)
  const [total, setTotal] = useState(null)
  const [selected, setSelected] = useState(() => new Set())
  const [bulkBusy, setBulkBusy] = useState(false)
  const [localRefresh, setLocalRefresh] = useState(0)
  const [prefsState, setPrefsState] = useState({ id: null, map: {} })

  const seqRef = useRef(0)
  const pageRef = useRef(1)
  const lastSelectedIndexRef = useRef(null)
  const headerCheckRef = useRef(null)
  const collectionId = collection?.id || ''
  const collectionName = collection?.name || collection?.id || ''

  const allFields = useMemo(() => {
    const fields = (collection?.fields || []).filter(
      (field) =>
        field &&
        field.type !== 'password' &&
        field.name !== 'tokenKey' &&
        !(collection?.name === '_superusers' && field.name === 'verified'),
    )
    if (!fields.some((field) => field.name === 'id' || field.primaryKey)) {
      fields.unshift({
        id: '__id',
        name: 'id',
        type: 'text',
        primaryKey: true,
        system: true,
        hidden: false,
        required: true,
      })
    }
    return fields
  }, [collection])

  const toggleableFields = useMemo(
    () => allFields.filter((field) => !field.primaryKey && field.name !== 'id'),
    [allFields],
  )

  const prefs = prefsState.id === collectionId ? prefsState.map : {}

  const visibleFields = useMemo(
    () => allFields.filter((field) => isFieldVisible(field, prefs)),
    [allFields, prefs],
  )

  const normalizedFilter = useMemo(
    () => normalizeSearchFilter(filter, collection),
    [filter, collection],
  )
  const effectiveSort = useMemo(() => normalizeSort(sort, collection), [sort, collection])
  const expand = useMemo(() => relationExpandNames(collection), [collection])

  useEffect(() => {
    if (!collectionId) {
      setPrefsState({ id: null, map: {} })
      return
    }
    setPrefsState({ id: collectionId, map: readPrefs(collectionId) })
  }, [collectionId])

  useEffect(() => {
    if (!prefsState.id || prefsState.id !== collectionId) return
    try {
      localStorage.setItem(prefsStorageKey(prefsState.id), JSON.stringify(prefsState.map))
    } catch {
      // ignore storage failures
    }
  }, [prefsState, collectionId])

  const toggleColumn = (field) => {
    const key = fieldKey(field)
    setPrefsState((prev) => {
      const base = prev.id === collectionId ? prev.map : {}
      const current = isFieldVisible(field, base)
      return { id: collectionId, map: { ...base, [key]: !current } }
    })
  }

  const loadFirst = useCallback(async () => {
    if (!collectionName) return
    const seq = ++seqRef.current
    setLoading(true)
    setLoadingMore(false)
    setHasMore(false)
    setRecords([])
    setSelected(new Set())
    lastSelectedIndexRef.current = null
    pageRef.current = 1
    try {
      const result = await pb.collection(collectionName).getList(1, PER_PAGE, {
        filter: normalizedFilter || undefined,
        sort: effectiveSort || undefined,
        expand: expand || undefined,
        requestKey: null,
      })
      if (seq !== seqRef.current) return
      const items = result.items || []
      setRecords(items)
      setTotal(typeof result.totalItems === 'number' ? result.totalItems : items.length)
      setHasMore(items.length >= PER_PAGE)
    } catch (err) {
      if (seq !== seqRef.current || isAbort(err)) return
      handleApiError(err, toast, null, 'Failed to load records.')
      setRecords([])
      setHasMore(false)
      setTotal(0)
    } finally {
      if (seq === seqRef.current) setLoading(false)
    }
  }, [collectionName, normalizedFilter, effectiveSort, expand, toast])

  useEffect(() => {
    loadFirst()
  }, [loadFirst, refreshKey, localRefresh])

  useEffect(() => {
    return () => {
      seqRef.current += 1
    }
  }, [])

  const loadMore = useCallback(async () => {
    if (!collectionName || loading || loadingMore || !hasMore) return
    const seq = seqRef.current
    setLoadingMore(true)
    try {
      const nextPage = pageRef.current + 1
      const result = await pb.collection(collectionName).getList(nextPage, PER_PAGE, {
        filter: normalizedFilter || undefined,
        sort: effectiveSort || undefined,
        expand: expand || undefined,
        skipTotal: 1,
        requestKey: null,
      })
      if (seq !== seqRef.current) return
      const items = result.items || []
      setRecords((prev) => {
        const seen = new Set(prev.map((item) => item.id))
        return [...prev, ...items.filter((item) => !seen.has(item.id))]
      })
      pageRef.current = nextPage
      setHasMore(items.length >= PER_PAGE)
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, null, 'Failed to load more records.')
    } finally {
      setLoadingMore(false)
    }
  }, [collectionName, loading, loadingMore, hasMore, normalizedFilter, effectiveSort, expand, toast])

  const allLoadedSelected = records.length > 0 && records.every((item) => selected.has(item.id))
  const someLoadedSelected = records.some((item) => selected.has(item.id))

  useEffect(() => {
    if (headerCheckRef.current) {
      headerCheckRef.current.indeterminate = someLoadedSelected && !allLoadedSelected
    }
  }, [someLoadedSelected, allLoadedSelected])

  const toggleAll = () => {
    if (allLoadedSelected) {
      setSelected(new Set())
    } else {
      setSelected(new Set(records.map((item) => item.id)))
      lastSelectedIndexRef.current = records.length - 1
    }
  }

  const toggleRow = (index, event) => {
    const record = records[index]
    if (!record) return
    const shiftKey = !!(event?.nativeEvent?.shiftKey || event?.shiftKey)
    const lastIndex = lastSelectedIndexRef.current
    setSelected((prev) => {
      const next = new Set(prev)
      if (shiftKey && lastIndex !== null && lastIndex >= 0 && lastIndex < records.length) {
        const start = Math.min(lastIndex, index)
        const end = Math.max(lastIndex, index)
        const shouldSelect = !prev.has(record.id)
        for (let i = start; i <= end; i++) {
          const id = records[i]?.id
          if (!id) continue
          if (shouldSelect) next.add(id)
          else next.delete(id)
        }
      } else if (prev.has(record.id)) {
        next.delete(record.id)
      } else {
        next.add(record.id)
      }
      return next
    })
    lastSelectedIndexRef.current = index
  }

  const selectedRecords = records.filter((item) => selected.has(item.id))

  const handleBulkDelete = async () => {
    const ids = selectedRecords.map((item) => item.id)
    if (!ids.length) return
    const ok = await confirm('Do you really want to delete the selected records?', {
      title: 'Delete records',
      yesText: 'Delete',
      danger: true,
    })
    if (!ok) return
    setBulkBusy(true)
    try {
      for (let i = 0; i < ids.length; i += 100) {
        const batch = ids.slice(i, i + 100)
        await Promise.all(
          batch.map((id) => pb.collection(collectionName).delete(id, { requestKey: null })),
        )
      }
      toast.success(`Successfully deleted ${ids.length} record(s).`)
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, null, 'Failed to delete records.')
    } finally {
      setBulkBusy(false)
      setSelected(new Set())
      setLocalRefresh((value) => value + 1)
    }
  }

  const handleBulkJson = () => {
    const items = selectedRecords.map((item) => stripExpand(item))
    if (!items.length) return
    const data = items.length === 1 ? items[0] : items
    const filename =
      items.length === 1
        ? `${collectionName}_${items[0].id}.json`
        : `${items.length}_${collectionName}_records.json`
    downloadJson(filename, data)
  }

  const openRow = (record) => {
    if (collection?.type === 'view') onPreviewRecord?.(record)
    else onEditRecord?.(record)
  }

  return (
    <div className="d-flex flex-column gap-2">
      <div className="d-flex align-items-center justify-content-between gap-2 flex-wrap">
        <div className="d-flex align-items-center gap-2 flex-wrap">
          {selected.size > 0 && (
            <div className="d-flex align-items-center gap-2 flex-wrap bg-body-tertiary border rounded px-2 py-1">
              <span className="small">
                Selected <strong>{selected.size}</strong> record(s)
              </span>
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary"
                onClick={() => setSelected(new Set())}
                disabled={bulkBusy}
              >
                Reset
              </button>
              {collection?.type !== 'view' && (
                <button
                  type="button"
                  className="btn btn-sm btn-danger"
                  onClick={handleBulkDelete}
                  disabled={bulkBusy}
                >
                  {bulkBusy ? (
                    <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                  ) : (
                    <i className="bi bi-trash3 me-1" aria-hidden="true" />
                  )}
                  Delete
                </button>
              )}
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary"
                onClick={handleBulkJson}
                disabled={bulkBusy}
              >
                <i className="bi bi-braces me-1" aria-hidden="true" />
                JSON
              </button>
            </div>
          )}
        </div>
        {toggleableFields.length > 0 && (
          <div className="dropdown ms-auto">
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary"
              data-bs-toggle="dropdown"
              data-bs-auto-close="outside"
              aria-expanded="false"
              title="Toggle columns"
              aria-label="Toggle columns"
            >
              <i className="bi bi-layout-three-columns" aria-hidden="true" />
            </button>
            <ul
              className="dropdown-menu dropdown-menu-end p-2"
              style={{ minWidth: 230, maxHeight: 340, overflowY: 'auto' }}
            >
              <li className="small text-body-secondary fw-semibold px-2 pb-1">Visible columns</li>
              {toggleableFields.map((field) => (
                <li key={fieldKey(field)}>
                  <label className="dropdown-item d-flex align-items-center gap-2 mb-0 rounded">
                    <input
                      type="checkbox"
                      className="form-check-input mt-0"
                      checked={isFieldVisible(field, prefs)}
                      onChange={() => toggleColumn(field)}
                    />
                    <i className={`bi ${getFieldIcon(field.type)} text-body-secondary`} aria-hidden="true" />
                    <span className="text-truncate">{field.name}</span>
                    {field.hidden && (
                      <span className="badge text-bg-secondary fw-normal ms-auto">hidden</span>
                    )}
                  </label>
                </li>
              ))}
            </ul>
          </div>
        )}
      </div>

      {loading && records.length === 0 ? (
        <div className="border rounded bg-body">
          <Loader text="Loading records..." />
        </div>
      ) : records.length === 0 ? (
        <div className="border rounded bg-body">
          <EmptyState
            icon="bi-inbox"
            title="No records found."
            message={
              filter
                ? 'No records match the current search or filter.'
                : collection?.type === 'view'
                  ? 'This view returned no records.'
                  : 'This collection has no records yet.'
            }
          >
            {filter && (
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary"
                onClick={() => onFilterChange?.('')}
              >
                Clear search
              </button>
            )}
            {!filter && collection?.type !== 'view' && (
              <button
                type="button"
                className="btn btn-sm btn-primary"
                onClick={() => onNewRecord?.()}
              >
                <i className="bi bi-plus-lg me-1" aria-hidden="true" />
                New record
              </button>
            )}
          </EmptyState>
        </div>
      ) : (
        <div className="border rounded bg-body overflow-hidden">
          <div className="table-responsive">
            <table className="table table-hover align-middle mb-0 nb-records-table">
              <thead className="table-light">
                <tr>
                  <th style={{ width: 40 }} scope="col">
                    <input
                      ref={headerCheckRef}
                      type="checkbox"
                      className="form-check-input mt-0"
                      checked={allLoadedSelected}
                      onChange={toggleAll}
                      disabled={loading || records.length === 0}
                      aria-label="Select all records"
                      title="Select all loaded records"
                    />
                  </th>
                  {visibleFields.map((field) => {
                    const icon = field.primaryKey || field.name === 'id' ? 'bi-key' : getFieldIcon(field.type)
                    return (
                      <SortHeader
                        key={fieldKey(field)}
                        field={field.name}
                        sort={sort}
                        onSort={onSortChange}
                        className="small fw-semibold"
                      >
                        <span className="d-inline-flex align-items-center gap-1">
                          <i className={`bi ${icon} text-body-secondary`} aria-hidden="true" />
                          <span>{field.name}</span>
                        </span>
                      </SortHeader>
                    )
                  })}
                  <th style={{ width: 32 }} scope="col" aria-label="Open" />
                </tr>
              </thead>
              <tbody>
                {records.map((record, index) => (
                  <tr
                    key={record.id}
                    className={`nb-clickable-row ${selected.has(record.id) ? 'table-active' : ''}`}
                    tabIndex={0}
                    onClick={() => openRow(record)}
                    onKeyDown={(event) => {
                      if (event.target !== event.currentTarget) return
                      if (event.key === 'Enter' || event.key === ' ') {
                        event.preventDefault()
                        openRow(record)
                      }
                    }}
                  >
                    <td onClick={(event) => event.stopPropagation()}>
                      <input
                        type="checkbox"
                        className="form-check-input mt-0"
                        checked={selected.has(record.id)}
                        onChange={(event) => toggleRow(index, event)}
                        aria-label={`Select record ${record.id}`}
                      />
                    </td>
                    {visibleFields.map((field) => {
                      const { Cell } = getFieldType(field.type)
                      return (
                        <td key={fieldKey(field)} className="align-middle">
                          <Cell
                            value={record[field.name]}
                            record={record}
                            field={field}
                            collection={collection}
                            short
                          />
                        </td>
                      )
                    })}
                    <td className="text-end text-body-secondary pe-3">
                      <i className="bi bi-chevron-right small" aria-hidden="true" />
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {hasMore && (
            <div className="p-2 text-center border-top">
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
                  <>
                    <i className="bi bi-arrow-down-circle me-1" aria-hidden="true" />
                    Load more
                  </>
                )}
              </button>
            </div>
          )}
          {loading && records.length > 0 && (
            <div className="p-2 text-center border-top">
              <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
              <span className="small text-body-secondary">Loading...</span>
            </div>
          )}
        </div>
      )}

      <div className="d-flex align-items-center justify-content-between small text-body-secondary border-top pt-2">
        <span className={loading ? 'opacity-50' : ''}>
          Total: {total === null ? '...' : total}
        </span>
        <span>
          Loaded {records.length}
          {total !== null && records.length < total ? ` of ${total}` : ''}
        </span>
      </div>
    </div>
  )
}
