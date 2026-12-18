import { useEffect, useMemo, useState } from 'react'
import Field from '../../../components/Field.jsx'
import Modal from '../../../components/Modal.jsx'
import Toggle from '../../../components/Toggle.jsx'
import {
  buildIndex,
  generateIndexName,
  parseIndex,
} from './utils.js'

export default function IndexModal({
  show,
  index,
  initialSql,
  collectionName,
  fields,
  existingIndexes,
  errors,
  onSave,
  onDelete,
  onHide,
}) {
  const [sql, setSql] = useState(initialSql || '')
  const [pendingUnique, setPendingUnique] = useState(false)

  useEffect(() => {
    if (!show) return
    setSql(initialSql || '')
    const parsed = parseIndex(initialSql || '')
    setPendingUnique(!!parsed?.unique)
  }, [show, index, initialSql])

  const parsed = useMemo(() => parseIndex(sql), [sql])
  const unique = parsed ? parsed.unique : pendingUnique
  const selectedNames = useMemo(
    () => (parsed?.columns || []).map((column) => column.name),
    [parsed],
  )
  const columnFields = useMemo(
    () =>
      (fields || [])
        .filter((field) => field && !field['@ToDelete'] && field.name)
        .map((field) => field.name),
    [fields],
  )

  const errorName = `indexes.${index != null ? index : (existingIndexes || []).length}`

  const handleUnique = (checked) => {
    if (parsed) {
      setSql(
        buildIndex({
          ...parsed,
          tableName: parsed.tableName || collectionName || 'collection',
          unique: checked,
        }),
      )
    } else {
      setPendingUnique(checked)
    }
  }

  const toggleColumn = (name) => {
    const currentColumns = parsed?.columns || []
    const exists = currentColumns.some((column) => column.name === name)
    const nextColumns = exists
      ? currentColumns.filter((column) => column.name !== name)
      : [...currentColumns, { name, collate: '', sort: '' }]
    if (!nextColumns.length) {
      setSql('')
      setPendingUnique(unique)
      return
    }
    const indexName =
      parsed?.indexName ||
      generateIndexName(
        collectionName,
        nextColumns.map((column) => column.name),
        existingIndexes || [],
      )
    const nextParsed = {
      unique: parsed ? parsed.unique : pendingUnique,
      ifNotExists: parsed?.ifNotExists || false,
      indexName,
      tableName: parsed?.tableName || collectionName || 'collection',
      columns: nextColumns,
      where: parsed?.where || '',
    }
    setSql(buildIndex(nextParsed))
  }

  const handleSqlChange = (value) => {
    setSql(value)
  }

  const canSave = !!sql.trim() && !!parsed?.columns?.length

  const footer = (
    <>
      {index != null && (
        <button
          type="button"
          className="btn btn-outline-danger me-auto"
          onClick={() => onDelete?.(index)}
        >
          <i className="bi bi-trash me-1" aria-hidden="true" />
          Delete
        </button>
      )}
      <button type="button" className="btn btn-secondary" onClick={onHide}>
        Cancel
      </button>
      <button
        type="button"
        className="btn btn-primary"
        disabled={!canSave}
        onClick={() => canSave && onSave?.(sql.trim())}
      >
        Set index
      </button>
    </>
  )

  return (
    <Modal
      show={show}
      onHide={onHide}
      title={index != null ? 'Update index' : 'Create index'}
      size="lg"
      footer={footer}
    >
      <div className="mb-3">
        <Toggle label="Unique" checked={unique} onChange={handleUnique} />
        <div className="form-text">
          A unique index prevents duplicate values and is required for auth identity fields.
        </div>
      </div>

      <div className="mb-3">
        <div className="form-label mb-1">Columns</div>
        <div className="d-flex flex-wrap gap-2">
          {columnFields.length ? (
            columnFields.map((name) => {
              const selected = selectedNames.includes(name)
              return (
                <button
                  key={name}
                  type="button"
                  className={`btn btn-sm ${selected ? 'btn-primary' : 'btn-outline-secondary'}`}
                  onClick={() => toggleColumn(name)}
                  aria-pressed={selected}
                >
                  {selected && <i className="bi bi-check2 me-1" aria-hidden="true" />}
                  {name}
                </button>
              )
            })
          ) : (
            <span className="text-body-secondary small">No fields available.</span>
          )}
        </div>
        <div className="form-text">Click fields to toggle them in the index expression.</div>
      </div>

      <Field
        label="Index expression"
        name={errorName}
        errors={errors}
        help="Raw SQL CREATE INDEX statement. The table name is automatically normalized on save."
      >
        <textarea
          name={errorName}
          className="form-control font-monospace"
          rows={5}
          value={sql}
          onChange={(event) => handleSqlChange(event.target.value)}
          placeholder={`CREATE INDEX idx_${collectionName || 'collection'}_field ON \`${
            collectionName || 'collection'
          }\` (\`field\`)`}
          spellCheck={false}
        />
      </Field>

      {sql.trim() && !parsed && (
        <div className="alert alert-warning py-2 small mb-0">
          <i className="bi bi-exclamation-triangle me-1" aria-hidden="true" />
          The expression could not be parsed as a standard CREATE INDEX statement.
        </div>
      )}
      {parsed && (
        <div className="small text-body-secondary">
          {parsed.unique ? 'Unique index' : 'Index'} on{' '}
          <code>{parsed.columns.map((column) => column.name).join(', ')}</code>
        </div>
      )}
    </Modal>
  )
}
