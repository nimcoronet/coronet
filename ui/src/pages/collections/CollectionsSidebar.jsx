import { useEffect, useMemo, useRef, useState } from 'react'

const PINNED_KEY = 'pbPinnedCollections'

function readPinned() {
  try {
    let value = localStorage.getItem(PINNED_KEY)
    if (!value) return []
    let parsed = JSON.parse(value)
    if (typeof parsed === 'string') parsed = JSON.parse(parsed)
    return Array.isArray(parsed) ? parsed.filter(Boolean).map(String) : []
  } catch {
    return []
  }
}

function isSystemCollection(collection) {
  return !!collection?.system || String(collection?.name || '').startsWith('_')
}

function collectionIcon(collection) {
  if (collection.type === 'auth') return 'bi-people'
  if (collection.type === 'view') return 'bi-table'
  return 'bi-folder2'
}

function normalize(value) {
  return String(value || '')
    .toLowerCase()
    .replace(/\s+/g, '')
}

export default function CollectionsSidebar({
  collections = [],
  active,
  onSelect,
  onNew,
  open = false,
}) {
  const [search, setSearch] = useState('')
  const [pinnedIds, setPinnedIds] = useState(readPinned)
  const [systemOpen, setSystemOpen] = useState(false)
  const listRef = useRef(null)

  const filtered = useMemo(() => {
    const query = normalize(search)
    if (!query) return collections
    return collections.filter((item) =>
      normalize(`${item.name} ${item.id} ${item.type}`).includes(query),
    )
  }, [collections, search])

  const pinnedSet = useMemo(() => new Set(pinnedIds), [pinnedIds])
  const pinned = filtered.filter((item) => pinnedSet.has(item.id))
  const nonSystem = filtered.filter((item) => !isSystemCollection(item))
  const others = nonSystem.filter((item) => !pinnedSet.has(item.id))
  const system = filtered.filter(isSystemCollection)
  const visibleCount = filtered.length
  const compact = visibleCount >= 12

  useEffect(() => {
    if (active && isSystemCollection(active)) setSystemOpen(true)
  }, [active])

  useEffect(() => {
    if (!active?.id) return
    const container = listRef.current
    if (!container) return
    const node = container.querySelector(`[data-col-id="${active.id}"]`)
    if (node) node.scrollIntoView({ block: 'nearest' })
  }, [active?.id, systemOpen, search, collections])

  const togglePin = (collection) => {
    setPinnedIds((prev) => {
      const next = prev.includes(collection.id)
        ? prev.filter((id) => id !== collection.id)
        : [...prev, collection.id]
      try {
        localStorage.setItem(PINNED_KEY, JSON.stringify(next))
      } catch {
        // ignore storage failures
      }
      return next
    })
  }

  const openInNewTab = (collection) => {
    const base = `${window.location.origin}${window.location.pathname}`
    window.open(`${base}#/collections?collection=${encodeURIComponent(collection.name)}`, '_blank')
  }

  const renderItem = (collection) => {
    const isActive = active?.id === collection.id
    const pinnedItem = pinnedSet.has(collection.id)
    const oauthWarning =
      collection.type === 'auth' &&
      collection.oauth2?.enabled &&
      !(collection.oauth2?.providers?.length)
    return (
      <div
        key={collection.id}
        className={`nb-col-item ${isActive ? 'active' : ''}`}
        data-col-id={collection.id}
      >
        <button
          type="button"
          className="nb-col-link"
          onClick={() => onSelect?.(collection)}
          onAuxClick={(event) => {
            if (event.button === 1) {
              event.preventDefault()
              openInNewTab(collection)
            }
          }}
          title={`${collection.name} (${collection.type})`}
          aria-current={isActive ? 'page' : undefined}
        >
          <i className={`bi ${collectionIcon(collection)} nb-col-icon`} aria-hidden="true" />
          <span className="nb-col-name text-truncate">{collection.name}</span>
          {oauthWarning && (
            <i
              className="bi bi-exclamation-triangle-fill text-warning"
              title="OAuth2 is enabled but no providers are configured"
              aria-label="OAuth2 configuration warning"
            />
          )}
        </button>
        <button
          type="button"
          className={`nb-col-pin ${pinnedItem ? 'pinned' : ''}`}
          onClick={() => togglePin(collection)}
          title={pinnedItem ? `Unpin ${collection.name}` : `Pin ${collection.name}`}
          aria-label={pinnedItem ? `Unpin ${collection.name}` : `Pin ${collection.name}`}
        >
          <i
            className={`bi ${pinnedItem ? 'bi-pin-angle-fill' : 'bi-pin-angle'}`}
            aria-hidden="true"
          />
        </button>
      </div>
    )
  }

  const renderSection = (title, items, icon) => {
    if (!items.length) return null
    return (
      <div className="mb-2">
        <div className="nb-col-section-title text-uppercase small text-body-secondary fw-semibold px-2 py-1">
          {icon && <i className={`bi ${icon} me-1`} aria-hidden="true" />}
          {title}
        </div>
        <div className="d-flex flex-column gap-1">{items.map(renderItem)}</div>
      </div>
    )
  }

  return (
    <aside className={`nb-col-sidebar border-end bg-body-tertiary ${open ? 'active' : ''}`}>
      <div className="p-2 border-bottom">
        <div className="input-group input-group-sm">
          <span className="input-group-text bg-body">
            <i className="bi bi-search" aria-hidden="true" />
          </span>
          <input
            type="text"
            className="form-control"
            placeholder="Search collections..."
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            aria-label="Search collections"
          />
          {search && (
            <button
              type="button"
              className="btn btn-outline-secondary"
              onClick={() => setSearch('')}
              title="Clear search"
              aria-label="Clear search"
            >
              <i className="bi bi-x-lg" aria-hidden="true" />
            </button>
          )}
        </div>
      </div>

      <div ref={listRef} className={`nb-col-list flex-grow-1 overflow-auto p-2 ${compact ? 'compact' : ''}`}>
        {visibleCount === 0 ? (
          <div className="text-center text-body-secondary py-4 small">
            <div className="mb-2">No collections found.</div>
            {search && (
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary"
                onClick={() => setSearch('')}
              >
                Clear search
              </button>
            )}
          </div>
        ) : (
          <>
            {pinned.length > 0 && renderSection('Pinned', pinned, 'bi-pin-angle')}
            {others.length > 0 && (
              renderSection(pinned.length > 0 ? 'Others' : 'Collections', others, 'bi-folder2')
            )}
            {system.length > 0 && (
              <details
                className="nb-col-system"
                open={!!search || systemOpen}
                onToggle={(event) => {
                  if (!search) setSystemOpen(event.currentTarget.open)
                }}
              >
                <summary className="nb-col-section-title text-uppercase small text-body-secondary fw-semibold px-2 py-1">
                  <i className="bi bi-shield-lock me-1" aria-hidden="true" />
                  System
                </summary>
                <div className="d-flex flex-column gap-1 mt-1">
                  {system.map(renderItem)}
                </div>
              </details>
            )}
          </>
        )}
      </div>

      <div className="p-2 border-top sidebar-content new-collection">
        <button type="button" className="btn btn-outline-primary btn-sm w-100" onClick={onNew}>
          <i className="bi bi-plus-lg me-1" aria-hidden="true" />
          New collection
        </button>
      </div>
    </aside>
  )
}
