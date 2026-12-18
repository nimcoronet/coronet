import { useState } from 'react'
import EmptyState from '../../../components/EmptyState.jsx'
import { useConfirm } from '../../../components/Confirm.jsx'
import { resolveError } from '../../../pb.js'
import IndexModal from './IndexModal.jsx'
import { parseIndex } from './utils.js'

export default function IndexesTab({ draft, errors, onIndexesChange }) {
  const confirm = useConfirm()
  const indexes = draft?.indexes || []
  const [modal, setModal] = useState({ open: false, index: null, sql: '' })

  const openCreate = () => setModal({ open: true, index: null, sql: '' })
  const openEdit = (index) =>
    setModal({ open: true, index, sql: indexes[index] || '' })
  const closeModal = () => setModal((prev) => ({ ...prev, open: false }))

  const handleSave = (sql) => {
    if (modal.index == null) {
      onIndexesChange([...indexes, sql])
    } else {
      const next = indexes.slice()
      next[modal.index] = sql
      onIndexesChange(next)
    }
    closeModal()
  }

  const deleteIndex = async (index) => {
    const ok = await confirm(
      'Do you really want to remove the selected index from the collection?',
      { yesText: 'Remove', danger: true },
    )
    if (!ok) return
    const next = indexes.slice()
    next.splice(index, 1)
    onIndexesChange(next)
    closeModal()
  }

  return (
    <div>
      <div className="d-flex align-items-center justify-content-between gap-2 mb-3">
        <div>
          <div className="fw-semibold">Unique constraints and indexes ({indexes.length})</div>
          <div className="small text-body-secondary">
            Manage the collection SQL indexes and unique constraints.
          </div>
        </div>
        <button type="button" className="btn btn-sm btn-outline-primary" onClick={openCreate}>
          <i className="bi bi-plus-lg me-1" aria-hidden="true" />
          New index
        </button>
      </div>

      {indexes.length === 0 ? (
        <EmptyState
          icon="bi-lightning-charge"
          title="No indexes"
          message="Add an index to speed up queries or enforce unique constraints."
        >
          <button type="button" className="btn btn-sm btn-primary" onClick={openCreate}>
            <i className="bi bi-plus-lg me-1" aria-hidden="true" />
            New index
          </button>
        </EmptyState>
      ) : (
        <div className="list-group">
          {indexes.map((sql, index) => {
            const parsed = parseIndex(sql)
            const error = resolveError(errors, `indexes.${index}`)
            return (
              <div
                key={`${index}-${sql}`}
                className={`list-group-item ${error ? 'border-danger' : ''}`}
              >
                <div className="d-flex align-items-start gap-2">
                  <button
                    type="button"
                    className="btn btn-link text-start text-body text-decoration-none p-0 flex-grow-1"
                    onClick={() => openEdit(index)}
                    title="Edit index"
                  >
                    <code className="d-block text-break" style={{ whiteSpace: 'pre-wrap' }}>
                      {sql}
                    </code>
                    <span className="small text-body-secondary">
                      {parsed
                        ? `${parsed.unique ? 'Unique index' : 'Index'} on ${parsed.columns
                            .map((column) => column.name)
                            .join(', ')}`
                        : 'Custom index expression'}
                    </span>
                  </button>
                  <div className="d-flex gap-1 flex-shrink-0">
                    <button
                      type="button"
                      className="btn btn-sm btn-outline-secondary py-0 px-1"
                      onClick={() => openEdit(index)}
                      title="Edit index"
                      aria-label={`Edit index ${index + 1}`}
                    >
                      <i className="bi bi-pencil-square" aria-hidden="true" />
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm btn-outline-danger py-0 px-1"
                      onClick={() => deleteIndex(index)}
                      title="Delete index"
                      aria-label={`Delete index ${index + 1}`}
                    >
                      <i className="bi bi-trash" aria-hidden="true" />
                    </button>
                  </div>
                </div>
                {error ? (
                  <div className="invalid-feedback d-block nb-field-error mt-2">{error}</div>
                ) : null}
              </div>
            )
          })}
        </div>
      )}

      <IndexModal
        show={modal.open}
        index={modal.index}
        initialSql={modal.sql}
        collectionName={draft?.name || ''}
        fields={draft?.fields || []}
        existingIndexes={modal.index == null ? indexes : indexes.filter((_, i) => i !== modal.index)}
        errors={errors}
        onSave={handleSave}
        onDelete={deleteIndex}
        onHide={closeModal}
      />
    </div>
  )
}
