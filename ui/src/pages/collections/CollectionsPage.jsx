import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import { useApp } from '../../store/AppContext.jsx'
import Loader from '../../components/Loader.jsx'
import EmptyState from '../../components/EmptyState.jsx'
import CollectionsSidebar from './CollectionsSidebar.jsx'
import RecordsSearchbar from './RecordsSearchbar.jsx'
import RecordsList from './RecordsList.jsx'
import RecordEditor from './RecordEditor.jsx'
import RecordPreviewModal from './RecordPreviewModal.jsx'
import CollectionEditor from './editor/CollectionEditor.jsx'
import ApiPreviewModal from './apiPreview/ApiPreviewModal.jsx'
import './collections.css'

function collectionTypeIcon(collection) {
  if (collection?.type === 'auth') return 'bi-people'
  if (collection?.type === 'view') return 'bi-table'
  return 'bi-folder2'
}

export default function CollectionsPage() {
  const {
    collections,
    loadingCollections,
    activeCollection,
    reloadCollections,
    setActiveCollection,
  } = useApp()
  const [searchParams, setSearchParams] = useSearchParams()
  const [sidebarOpen, setSidebarOpen] = useState(false)
  const [collectionEditor, setCollectionEditor] = useState({ show: false, collection: null })
  const [editor, setEditor] = useState({ show: false, record: null })
  const [preview, setPreview] = useState({ show: false, record: null })
  const [apiPreview, setApiPreview] = useState({ show: false, session: 0 })
  const [refreshKey, setRefreshKey] = useState(0)
  const prevCollectionIdRef = useRef(null)
  const openedRecordRef = useRef('')
  const dismissedRecordRef = useRef('')

  const collectionParam = searchParams.get('collection')
  const filter = searchParams.get('filter') || ''
  const sort = searchParams.get('sort') || ''
  const recordParam = searchParams.get('record') || ''

  const resolved = useMemo(() => {
    const list = collections || []
    if (!list.length) return null
    if (collectionParam) {
      const found = list.find(
        (item) => item.id === collectionParam || item.name === collectionParam,
      )
      if (found) return found
    }
    let last = null
    try {
      last = localStorage.getItem('pbLastActiveCollection')
    } catch {
      // ignore storage failures
    }
    if (last) {
      const found = list.find((item) => item.id === last || item.name === last)
      if (found) return found
    }
    if (activeCollection) {
      const found = list.find((item) => item.id === activeCollection.id)
      if (found) return found
    }
    return list[0]
  }, [collections, collectionParam, activeCollection])

  const updateQuery = useCallback(
    (updates, options = {}) => {
      const { replace = true } = options
      setSearchParams(
        (prev) => {
          const next = new URLSearchParams(prev)
          for (const [key, value] of Object.entries(updates)) {
            if (value === null || value === undefined || value === '') next.delete(key)
            else next.set(key, String(value))
          }
          return next
        },
        { replace },
      )
    },
    [setSearchParams],
  )

  useEffect(() => {
    if (!resolved) {
      document.title = 'Collections'
      return
    }
    document.title = resolved.name || 'Collections'
    if (collectionParam !== resolved.name) {
      updateQuery({ collection: resolved.name }, { replace: true })
    }
    setActiveCollection(resolved.id)
    try {
      localStorage.setItem('pbLastActiveCollection', resolved.id)
    } catch {
      // ignore storage failures
    }
  }, [resolved, collectionParam, updateQuery, setActiveCollection])

  useEffect(() => {
    const id = resolved?.id || null
    if (prevCollectionIdRef.current && id && prevCollectionIdRef.current !== id) {
      setEditor({ show: false, record: null })
      setPreview({ show: false, record: null })
      setApiPreview((prev) => (prev.show ? { ...prev, show: false } : prev))
      setSidebarOpen(false)
    }
    prevCollectionIdRef.current = id
  }, [resolved?.id])

  useEffect(() => {
    if (!resolved) return
    if (recordParam && !editor.show && !preview.show) {
      const key = `${resolved.id}:${recordParam}`
      if (openedRecordRef.current === key || dismissedRecordRef.current === key) return
      openedRecordRef.current = key
      if (resolved.type === 'view') setPreview({ show: true, record: { id: recordParam } })
      else setEditor({ show: true, record: { id: recordParam } })
    }
    if (!recordParam) {
      openedRecordRef.current = ''
      dismissedRecordRef.current = ''
    }
  }, [recordParam, resolved, editor.show, preview.show])

  const handleSelectCollection = useCallback(
    (collection) => {
      setSidebarOpen(false)
      if (resolved?.id === collection.id) return
      updateQuery(
        { collection: collection.name, filter: null, sort: null, record: null },
        { replace: false },
      )
      setActiveCollection(collection.id)
      try {
        localStorage.setItem('pbLastActiveCollection', collection.id)
      } catch {
        // ignore storage failures
      }
      setEditor({ show: false, record: null })
      setPreview({ show: false, record: null })
    },
    [resolved?.id, updateQuery, setActiveCollection],
  )

  const handleFilterChange = useCallback(
    (text) => {
      updateQuery({ filter: text || null }, { replace: true })
    },
    [updateQuery],
  )

  const handleSortChange = useCallback(
    (nextSort) => {
      updateQuery({ sort: nextSort || null }, { replace: true })
    },
    [updateQuery],
  )

  const handleNewRecord = useCallback(() => {
    setPreview({ show: false, record: null })
    setEditor({ show: true, record: null })
    if (searchParams.get('record')) updateQuery({ record: null }, { replace: true })
  }, [searchParams, updateQuery])

  const handleEditRecord = useCallback(
    (record) => {
      setPreview({ show: false, record: null })
      setEditor({ show: true, record })
      updateQuery({ record: record.id }, { replace: true })
    },
    [updateQuery],
  )

  const handlePreviewRecord = useCallback(
    (record) => {
      setEditor({ show: false, record: null })
      setPreview({ show: true, record })
      updateQuery({ record: record.id }, { replace: true })
    },
    [updateQuery],
  )

  const handleEditorHide = useCallback(() => {
    if (resolved?.id && recordParam) {
      dismissedRecordRef.current = `${resolved.id}:${recordParam}`
    }
    setEditor({ show: false, record: null })
    updateQuery({ record: null }, { replace: true })
  }, [resolved?.id, recordParam, updateQuery])

  const handlePreviewHide = useCallback(() => {
    if (resolved?.id && recordParam) {
      dismissedRecordRef.current = `${resolved.id}:${recordParam}`
    }
    setPreview({ show: false, record: null })
    updateQuery({ record: null }, { replace: true })
  }, [resolved?.id, recordParam, updateQuery])

  const handleRecordSaved = useCallback(
    (saved, wasNew, keepOpen) => {
      setRefreshKey((value) => value + 1)
      if (keepOpen && saved?.id) {
        updateQuery({ record: saved.id }, { replace: true })
      } else {
        if (resolved?.id && recordParam) {
          dismissedRecordRef.current = `${resolved.id}:${recordParam}`
        }
        updateQuery({ record: null }, { replace: true })
      }
    },
    [resolved?.id, recordParam, updateQuery],
  )

  const handleRecordDeleted = useCallback(
    (id) => {
      if (resolved?.id) {
        dismissedRecordRef.current = `${resolved.id}:${recordParam || id}`
      }
      setEditor({ show: false, record: null })
      updateQuery({ record: null }, { replace: true })
      setRefreshKey((value) => value + 1)
    },
    [resolved?.id, recordParam, updateQuery],
  )

  const openApiPreview = useCallback(() => {
    setApiPreview((prev) => ({ show: true, session: prev.session + 1 }))
  }, [])

  const closeApiPreview = useCallback(() => {
    setApiPreview((prev) => ({ ...prev, show: false }))
  }, [])

  const openCollectionEditor = useCallback((collectionModel) => {
    setCollectionEditor({ show: true, collection: collectionModel })
  }, [])

  const closeCollectionEditor = useCallback(() => {
    setCollectionEditor({ show: false, collection: null })
  }, [])

  const handleCollectionSaved = useCallback(
    async (saved) => {
      await reloadCollections()
      setRefreshKey((value) => value + 1)
      if (saved && (saved.id || saved.name)) {
        setActiveCollection(saved.id || saved.name)
        try {
          if (saved.id) localStorage.setItem('pbLastActiveCollection', saved.id)
        } catch {
          // ignore storage failures
        }
        setEditor({ show: false, record: null })
        setPreview({ show: false, record: null })
        updateQuery(
          {
            collection: saved.name || saved.id,
            filter: null,
            sort: null,
            record: null,
          },
          { replace: true },
        )
      }
    },
    [reloadCollections, setActiveCollection, updateQuery],
  )

  const handleCollectionDeleted = useCallback(
    async (collectionId) => {
      await reloadCollections()
      setRefreshKey((value) => value + 1)
      try {
        if (localStorage.getItem('pbLastActiveCollection') === collectionId) {
          localStorage.removeItem('pbLastActiveCollection')
        }
      } catch {
        // ignore storage failures
      }
      if (resolved?.id === collectionId) {
        setEditor({ show: false, record: null })
        setPreview({ show: false, record: null })
        updateQuery(
          { collection: null, filter: null, sort: null, record: null },
          { replace: true },
        )
      }
      setCollectionEditor({ show: false, collection: null })
    },
    [reloadCollections, resolved?.id, updateQuery],
  )

  return (
    <div className="nb-collections-page d-flex flex-grow-1 min-h-0">
      <CollectionsSidebar
        collections={collections}
        active={resolved}
        onSelect={handleSelectCollection}
        onNew={() => openCollectionEditor(null)}
        open={sidebarOpen}
      />

      <div className="nb-collections-main flex-grow-1 min-w-0 d-flex flex-column">
        <div className="border-bottom px-3 py-2 bg-body d-flex align-items-center gap-2 flex-wrap">
          <button
            type="button"
            className="btn btn-sm btn-outline-secondary nb-col-sidebar-toggle"
            onClick={() => setSidebarOpen((value) => !value)}
            aria-label="Toggle collections sidebar"
            title="Collections"
          >
            <i className="bi bi-list" aria-hidden="true" />
          </button>

          <div className="me-auto min-w-0">
            <div className="small text-body-secondary">Collections{resolved ? ' /' : ''}</div>
            <h2 className="h5 mb-0 d-flex align-items-center gap-2">
              {resolved ? (
                <>
                  <i
                    className={`bi ${collectionTypeIcon(resolved)} text-primary`}
                    aria-hidden="true"
                  />
                  <span className="text-truncate">{resolved.name}</span>
                  <span className="badge text-bg-secondary fw-normal">{resolved.type}</span>
                </>
              ) : (
                'Collections'
              )}
            </h2>
          </div>

          <div className="d-flex align-items-center gap-2 flex-wrap">
            {resolved && (
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary"
                onClick={() => setRefreshKey((value) => value + 1)}
                title="Refresh records"
                aria-label="Refresh records"
              >
                <i className="bi bi-arrow-clockwise" aria-hidden="true" />
              </button>
            )}
            {resolved && (
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary nb-api-preview-btn"
                onClick={openApiPreview}
                title="API preview"
              >
                <i className="bi bi-code-slash me-1" aria-hidden="true" />
                API preview
              </button>
            )}
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary btn-collection-settings"
              onClick={() => openCollectionEditor(resolved)}
              disabled={!resolved}
            >
              <i className="bi bi-gear me-1" aria-hidden="true" />
              Edit collection
            </button>
            {resolved && resolved.type !== 'view' && (
              <button type="button" className="btn btn-sm btn-primary" onClick={handleNewRecord}>
                <i className="bi bi-plus-lg me-1" aria-hidden="true" />
                New record
              </button>
            )}
          </div>
        </div>

        {resolved && (
          <div className="px-3 pt-3">
            <RecordsSearchbar
              value={filter}
              onSearch={handleFilterChange}
              collection={resolved}
            />
          </div>
        )}

        <div className="nb-collections-content p-3">
          {loadingCollections && !collections.length ? (
            <Loader fullPage text="Loading collections..." />
          ) : !resolved ? (
            <EmptyState
              icon="bi-database"
              title="No collections found."
              message="Create a collection to start managing records."
            >
              <button
                type="button"
                className="btn btn-primary new-collection"
                onClick={() => openCollectionEditor(null)}
              >
                <i className="bi bi-plus-lg me-1" aria-hidden="true" />
                New collection
              </button>
            </EmptyState>
          ) : (
            <RecordsList
              key={resolved.id}
              collection={resolved}
              filter={filter}
              sort={sort}
              refreshKey={refreshKey}
              onFilterChange={handleFilterChange}
              onSortChange={handleSortChange}
              onEditRecord={handleEditRecord}
              onPreviewRecord={handlePreviewRecord}
              onNewRecord={handleNewRecord}
            />
          )}
        </div>
      </div>

      <CollectionEditor
        show={collectionEditor.show}
        collection={collectionEditor.collection}
        onHide={closeCollectionEditor}
        onSaved={handleCollectionSaved}
        onDeleted={handleCollectionDeleted}
      />

      <RecordEditor
        show={editor.show}
        collection={resolved}
        record={editor.record}
        onHide={handleEditorHide}
        onSaved={handleRecordSaved}
        onDeleted={handleRecordDeleted}
      />

      <RecordPreviewModal
        show={preview.show}
        collection={resolved}
        record={preview.record}
        onHide={handlePreviewHide}
      />

      <ApiPreviewModal
        key={`${resolved?.id || 'none'}:${apiPreview.session}`}
        show={apiPreview.show}
        collection={resolved}
        onHide={closeApiPreview}
      />
    </div>
  )
}
