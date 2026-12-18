import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { pb, handleApiError } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import CodeBlock from '../../components/CodeBlock.jsx'
import CopyButton from '../../components/CopyButton.jsx'
import {
  SettingsPage,
  SettingsLoader,
  downloadJSON,
} from './settingsCommon.jsx'
import {
  stripCollection,
  sortCollectionsForExport,
} from './collectionHelpers.js'

export default function SettingsExportCollections() {
  const toast = useToast()
  const [collections, setCollections] = useState([])
  const [selectedIds, setSelectedIds] = useState(() => new Set())
  const [loading, setLoading] = useState(true)
  const [loadError, setLoadError] = useState(false)
  const lastIndexRef = useRef(null)
  const selectAllRef = useRef(null)

  const loadCollections = useCallback(async () => {
    setLoading(true)
    setLoadError(false)
    try {
      const list = await pb.collections.getFullList({
        requestKey: 'settingsExport.collections',
      })
      const sorted = sortCollectionsForExport((list || []).map(stripCollection))
      setCollections(sorted)
      setSelectedIds(new Set(sorted.map((collection) => collection.id)))
      lastIndexRef.current = null
    } catch (err) {
      if (!handleApiError(err, toast, null, 'Failed to load collections.')) {
        setLoadError(true)
      }
    } finally {
      setLoading(false)
    }
  }, [toast])

  useEffect(() => {
    loadCollections()
  }, [loadCollections])

  useEffect(() => {
    if (selectAllRef.current) {
      const allSelected = collections.length > 0 && selectedIds.size === collections.length
      selectAllRef.current.indeterminate =
        selectedIds.size > 0 && selectedIds.size < collections.length && !allSelected
    }
  }, [collections, selectedIds])

  const selectedCollections = useMemo(
    () =>
      sortCollectionsForExport(
        collections.filter((collection) => selectedIds.has(collection.id)),
      ),
    [collections, selectedIds],
  )

  const previewJson = useMemo(
    () => JSON.stringify(selectedCollections, null, 2),
    [selectedCollections],
  )

  const handleToggle = (index, checked, shiftKey) => {
    const target = collections[index]
    if (!target) return
    setSelectedIds((prev) => {
      const next = new Set(prev)
      if (shiftKey && lastIndexRef.current != null) {
        const start = Math.min(lastIndexRef.current, index)
        const end = Math.max(lastIndexRef.current, index)
        for (let i = start; i <= end; i += 1) {
          const item = collections[i]
          if (!item) continue
          if (checked) next.add(item.id)
          else next.delete(item.id)
        }
      } else if (checked) {
        next.add(target.id)
      } else {
        next.delete(target.id)
      }
      return next
    })
    lastIndexRef.current = index
  }

  const handleSelectAll = (checked) => {
    if (checked) {
      setSelectedIds(new Set(collections.map((collection) => collection.id)))
    } else {
      setSelectedIds(new Set())
    }
    lastIndexRef.current = null
  }

  const handleDownload = () => {
    if (!selectedCollections.length) return
    downloadJSON('pb_schema.json', selectedCollections)
  }

  if (loading) return <SettingsLoader title="Export collections" />

  return (
    <SettingsPage
      title="Export collections"
      description="Select collections and export their configuration as a JSON schema file."
    >
      {loadError ? (
        <div className="alert alert-danger d-flex align-items-center justify-content-between gap-2 mb-3">
          <span>Failed to load collections.</span>
          <button type="button" className="btn btn-sm btn-outline-danger" onClick={loadCollections}>
            Retry
          </button>
        </div>
      ) : null}

      <div className="card">
        <div className="row g-0">
          <div className="col-md-4 border-end">
            <div className="p-3 border-bottom d-flex align-items-center justify-content-between gap-2">
              <div className="form-check mb-0">
                <input
                  ref={selectAllRef}
                  type="checkbox"
                  className="form-check-input"
                  id="export-select-all"
                  checked={
                    collections.length > 0 && selectedIds.size === collections.length
                  }
                  onChange={(event) => handleSelectAll(event.target.checked)}
                />
                <label className="form-check-label fw-semibold" htmlFor="export-select-all">
                  Select all
                </label>
              </div>
              <span className="small text-body-secondary">
                {selectedIds.size}/{collections.length}
              </span>
            </div>
            <div className="list-group list-group-flush" style={{ maxHeight: '60vh', overflowY: 'auto' }}>
              {collections.length === 0 ? (
                <div className="p-3 text-body-secondary small">No collections found.</div>
              ) : (
                collections.map((collection, index) => (
                  <label
                    key={collection.id}
                    className="list-group-item list-group-item-action d-flex align-items-center gap-2"
                    htmlFor={`export-collection-${collection.id}`}
                    style={{ cursor: 'pointer' }}
                  >
                    <input
                      type="checkbox"
                      className="form-check-input mt-0 flex-shrink-0"
                      id={`export-collection-${collection.id}`}
                      checked={selectedIds.has(collection.id)}
                      onChange={(event) =>
                        handleToggle(
                          index,
                          event.target.checked,
                          event.nativeEvent?.shiftKey,
                        )
                      }
                    />
                    <span className="font-monospace small text-truncate flex-grow-1">
                      {collection.name}
                    </span>
                    <span className="badge text-bg-secondary fw-normal">{collection.type}</span>
                  </label>
                ))
              )}
            </div>
          </div>

          <div className="col-md-8">
            <div className="p-3 border-bottom d-flex align-items-center justify-content-between gap-2 flex-wrap">
              <div>
                <div className="fw-semibold">JSON preview</div>
                <div className="small text-body-secondary">
                  {selectedCollections.length} collection
                  {selectedCollections.length === 1 ? '' : 's'} selected
                </div>
              </div>
              <div className="d-flex align-items-center gap-2">
                <CopyButton
                  text={previewJson}
                  title="Copy JSON"
                  label="Copy"
                  className="btn btn-sm btn-outline-secondary"
                />
                <button
                  type="button"
                  className="btn btn-sm btn-primary"
                  onClick={handleDownload}
                  disabled={selectedCollections.length === 0}
                >
                  <i className="bi bi-download me-1" aria-hidden="true" />
                  Download as JSON
                </button>
              </div>
            </div>
            <div className="p-3">
              <CodeBlock code={previewJson} language="json" maxHeight="60vh" />
            </div>
          </div>
        </div>
      </div>
    </SettingsPage>
  )
}
