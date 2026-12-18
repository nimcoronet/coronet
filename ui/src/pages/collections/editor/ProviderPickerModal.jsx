import { useMemo, useState } from 'react'
import Modal from '../../../components/Modal.jsx'
import ProviderLogo from './ProviderLogo.jsx'

function normalize(value) {
  return String(value || '')
    .toLowerCase()
    .replace(/\s+/g, '')
}

export default function ProviderPickerModal({ show, providers, exclude, onPick, onHide }) {
  const [search, setSearch] = useState('')

  const excluded = useMemo(() => new Set(exclude || []), [exclude])
  const filtered = useMemo(() => {
    const query = normalize(search)
    return (providers || [])
      .filter((provider) => provider && !excluded.has(provider.name))
      .filter((provider) => {
        if (!query) return true
        return (
          normalize(provider.name).includes(query) ||
          normalize(provider.displayName).includes(query)
        )
      })
  }, [providers, excluded, search])

  const footer = (
    <button type="button" className="btn btn-secondary" onClick={onHide}>
      Close
    </button>
  )

  return (
    <Modal show={show} onHide={onHide} title="Select OAuth2 provider" size="lg" footer={footer}>
      <div className="mb-3">
        <input
          type="search"
          className="form-control"
          placeholder="Search providers..."
          value={search}
          onChange={(event) => setSearch(event.target.value)}
          aria-label="Search OAuth2 providers"
          autoFocus
        />
      </div>

      {filtered.length === 0 ? (
        <div className="text-center py-4 text-body-secondary">
          <i className="bi bi-search display-6 d-block mb-2 opacity-50" aria-hidden="true" />
          <div>No providers found.</div>
          {search && (
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary mt-2"
              onClick={() => setSearch('')}
            >
              Clear search
            </button>
          )}
        </div>
      ) : (
        <div className="row g-2">
          {filtered.map((provider) => (
            <div className="col-sm-6 col-md-4" key={provider.name}>
              <button
                type="button"
                className="btn btn-outline-secondary w-100 d-flex align-items-center gap-2 text-start py-2"
                onClick={() => onPick?.(provider)}
              >
                <ProviderLogo logo={provider.logo} alt="" size={28} />
                <span className="min-w-0">
                  <span className="d-block fw-semibold text-truncate">
                    {provider.displayName || provider.name}
                  </span>
                  <span className="d-block small text-body-secondary text-truncate">
                    {provider.name}
                  </span>
                </span>
              </button>
            </div>
          ))}
        </div>
      )}
    </Modal>
  )
}
