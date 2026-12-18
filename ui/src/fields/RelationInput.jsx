import { useEffect, useMemo, useState } from 'react'
import FieldShell from './common.jsx'
import { useApp } from '../store/AppContext.jsx'
import { useToast } from '../components/Toasts.jsx'
import { handleApiError, isAbort, pb } from '../pb.js'
import { escapeFilterString, recordLabel, truncate } from './utils.js'
import RelationPickerModal from '../pages/collections/RelationPickerModal.jsx'

function normalizeIds(value, multiple) {
  const list = Array.isArray(value) ? value : value ? [value] : []
  const ids = list.filter((item) => item !== null && item !== undefined && item !== '').map(String)
  return multiple ? ids : ids.slice(0, 1)
}

export default function RelationInput({
  field,
  value,
  onChange,
  errors,
  disabled = false,
  record,
  originalRecord,
}) {
  const toast = useToast()
  const { collections } = useApp()
  const multiple = Number(field.maxSelect) > 1
  const ids = normalizeIds(value, multiple)
  const idsKey = ids.join('|')
  const [recordsMap, setRecordsMap] = useState({})
  const [fetchedTarget, setFetchedTarget] = useState(null)
  const [pickerOpen, setPickerOpen] = useState(false)

  const target = useMemo(() => {
    const fromStore = collections.find(
      (item) => item.id === field.collectionId || item.name === field.collectionId,
    )
    if (fromStore) return fromStore
    if (
      fetchedTarget &&
      (fetchedTarget.id === field.collectionId || fetchedTarget.name === field.collectionId)
    ) {
      return fetchedTarget
    }
    return null
  }, [collections, field.collectionId, fetchedTarget])

  useEffect(() => {
    if (target || !field.collectionId) return undefined
    let alive = true
    pb.collections
      .getOne(field.collectionId, { requestKey: null })
      .then((item) => {
        if (alive) setFetchedTarget(item)
      })
      .catch(() => {
        // relation target may have been deleted
      })
    return () => {
      alive = false
    }
  }, [target, field.collectionId])

  useEffect(() => {
    if (!target || !ids.length) return undefined
    const missing = ids.filter((id) => !recordsMap[id])
    if (!missing.length) return undefined
    let alive = true
    const filter = missing
      .map((id) => `id="${escapeFilterString(id)}"`)
      .join('||')
    pb.collection(target.name || target.id)
      .getFullList({ filter, requestKey: null })
      .then((list) => {
        if (!alive) return
        setRecordsMap((prev) => {
          const next = { ...prev }
          for (const item of list) next[item.id] = item
          return next
        })
      })
      .catch((err) => {
        if (!alive || isAbort(err)) return
        handleApiError(err, toast, null, 'Failed to load related records.')
      })
    return () => {
      alive = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [target, idsKey])

  const emitIds = (nextIds) => {
    const list = multiple ? nextIds : nextIds.slice(0, 1)
    onChange?.(multiple ? list : list[0] ?? '')
  }

  const removeId = (id) => emitIds(ids.filter((item) => item !== id))

  const handlePicked = (selectedRecords) => {
    const map = {}
    for (const rec of selectedRecords) map[rec.id] = rec
    setRecordsMap((prev) => ({ ...prev, ...map }))
    emitIds(selectedRecords.map((rec) => rec.id))
  }

  const expanded = originalRecord?.expand?.[field.name] ?? record?.expand?.[field.name]
  const maxSelect = multiple ? Number(field.maxSelect) || 0 : 1
  const displayRecord = (id) => {
    if (recordsMap[id]) return recordsMap[id]
    if (Array.isArray(expanded)) return expanded.find((item) => item?.id === id)
    if (expanded && expanded.id === id) return expanded
    return null
  }

  return (
    <FieldShell field={field} errors={errors}>
      <div className="d-flex flex-column gap-2">
        {ids.length === 0 ? (
          <div className="text-body-secondary small border rounded px-2 py-2 bg-body-tertiary">
            No records selected.
          </div>
        ) : (
          <div className="d-flex flex-column gap-1">
            {ids.map((id) => {
              const rec = displayRecord(id)
              const label = rec && target ? recordLabel(target, rec) : id
              return (
                <div
                  key={id}
                  className="d-flex align-items-center justify-content-between gap-2 border rounded px-2 py-1 bg-body"
                >
                  <span className="d-flex align-items-center gap-2 min-w-0">
                    <i className="bi bi-link-45deg text-body-secondary" aria-hidden="true" />
                    <span className="text-truncate small" title={`${label} (${id})`}>
                      {label}
                    </span>
                  </span>
                  <button
                    type="button"
                    className="btn btn-sm btn-link text-danger p-0 lh-1"
                    onClick={() => removeId(id)}
                    disabled={disabled}
                    title="Remove relation"
                    aria-label={`Remove ${label}`}
                  >
                    <i className="bi bi-x-lg" aria-hidden="true" />
                  </button>
                </div>
              )
            })}
          </div>
        )}
        <div className="d-flex align-items-center gap-2 flex-wrap">
          <button
            type="button"
            className="btn btn-sm btn-outline-primary"
            onClick={() => setPickerOpen(true)}
            disabled={disabled || !target}
          >
            <i className="bi bi-search me-1" aria-hidden="true" />
            Open records picker
          </button>
          <span className="text-body-secondary small">
            {ids.length}
            {maxSelect ? ` / ${maxSelect}` : ''} selected
          </span>
        </div>
      </div>

      <RelationPickerModal
        show={pickerOpen}
        onHide={() => setPickerOpen(false)}
        collection={target}
        selectedIds={ids}
        maxSelect={maxSelect}
        onSelect={handlePicked}
      />
    </FieldShell>
  )
}

export function RelationCell({ value, field, short = true, record }) {
  const { collections } = useApp()
  const target = collections.find(
    (item) => item.id === field.collectionId || item.name === field.collectionId,
  )
  const ids = (Array.isArray(value) ? value : value ? [value] : []).filter(Boolean)
  if (!ids.length) return <span className="text-body-secondary">-</span>
  const expanded = record?.expand?.[field.name]
  const expandedList = Array.isArray(expanded) ? expanded : expanded ? [expanded] : []
  const expandedMap = new Map(expandedList.filter(Boolean).map((item) => [item.id, item]))
  const limit = short ? 3 : 1000
  const shown = ids.slice(0, limit)
  const more = ids.length - shown.length

  return (
    <span className="d-inline-flex flex-wrap gap-1">
      {shown.map((id) => {
        const rec = expandedMap.get(id)
        const label = rec && target ? recordLabel(target, rec) : id
        const href = `#/collections?collection=${encodeURIComponent(
          target?.name || field.collectionId || '',
        )}&record=${encodeURIComponent(id)}`
        return (
          <a
            key={id}
            href={href}
            target="_blank"
            rel="noopener noreferrer"
            onClick={(event) => event.stopPropagation()}
            className="badge bg-body-tertiary text-body border fw-normal text-decoration-none"
            title={`${label} (${id})`}
          >
            {short ? truncate(label, 60) : label}
          </a>
        )
      })}
      {more > 0 && (
        <span className="badge text-bg-secondary fw-normal" title={ids.slice(limit).join(', ')}>
          +{more}
        </span>
      )}
    </span>
  )
}
