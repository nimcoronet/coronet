import { deepEqual } from './collectionHelpers.js'

function formatValue(value) {
  if (value === undefined) return ''
  if (value === null) return 'null'
  if (typeof value === 'string') return value
  if (typeof value === 'object') return JSON.stringify(value, null, 4)
  return String(value)
}

function DiffValue({ value }) {
  if (value === undefined) {
    return <span className="text-body-secondary">—</span>
  }
  return <pre className="nb-diff-value">{formatValue(value)}</pre>
}

function PropDiffTable({ oldObj, newObj, exclude = [] }) {
  const oldData = oldObj || {}
  const newData = newObj || {}
  const keys = []
  const addKey = (key) => {
    if (!exclude.includes(key) && !keys.includes(key)) keys.push(key)
  }
  for (const key of Object.keys(oldData)) addKey(key)
  for (const key of Object.keys(newData)) addKey(key)

  return (
    <div className="table-responsive">
      <table className="table table-sm table-bordered nb-diff-table mb-0">
        <thead>
          <tr>
            <th scope="col" style={{ width: '22%' }}>
              Props
            </th>
            <th scope="col" style={{ width: '39%' }}>
              Old
            </th>
            <th scope="col" style={{ width: '39%' }}>
              New
            </th>
          </tr>
        </thead>
        <tbody>
          {keys.length === 0 ? (
            <tr>
              <td colSpan={3} className="text-body-secondary">
                No properties
              </td>
            </tr>
          ) : (
            keys.map((key) => {
              const changed = !deepEqual(oldData[key], newData[key])
              return (
                <tr key={key} className={changed ? 'table-warning' : undefined}>
                  <td>
                    <code>{key}</code>
                  </td>
                  <td>
                    <DiffValue value={oldData[key]} />
                  </td>
                  <td>
                    <DiffValue value={newData[key]} />
                  </td>
                </tr>
              )
            })
          )}
        </tbody>
      </table>
    </div>
  )
}

const PAIR_LABEL = {
  added: 'Added',
  deleted: 'Deleted',
  changed: 'Changed',
}

const PAIR_BADGE = {
  added: 'text-bg-success',
  deleted: 'text-bg-danger',
  changed: 'text-bg-warning',
}

function fieldKey(field, index) {
  if (field?.id != null) return String(field.id)
  return `name:${field?.name || ''}:${index}`
}

function buildFieldDiffs(pair) {
  const { type, old: oldCollection, new: newCollection } = pair
  const oldFields = Array.isArray(oldCollection?.fields) ? oldCollection.fields : []
  const newFields = Array.isArray(newCollection?.fields) ? newCollection.fields : []
  const diffs = []

  if (type === 'added') {
    for (const field of newFields) diffs.push({ type: 'added', newField: field })
    return diffs
  }
  if (type === 'deleted') {
    for (const field of oldFields) diffs.push({ type: 'deleted', oldField: field })
    return diffs
  }

  const oldMap = new Map()
  oldFields.forEach((field, index) => oldMap.set(fieldKey(field, index), field))
  const newMap = new Map()
  newFields.forEach((field, index) => newMap.set(fieldKey(field, index), field))

  for (const [key, field] of oldMap.entries()) {
    if (!newMap.has(key)) diffs.push({ type: 'deleted', oldField: field })
  }
  for (const [key, field] of newMap.entries()) {
    if (!oldMap.has(key)) {
      diffs.push({ type: 'added', newField: field })
    } else {
      const oldField = oldMap.get(key)
      if (!deepEqual(oldField, field)) {
        diffs.push({ type: 'changed', oldField, newField: field })
      }
    }
  }
  return diffs
}

export default function CollectionsDiffTable({ pair }) {
  const { type, old: oldCollection, new: newCollection } = pair
  const displayCollection = newCollection || oldCollection || {}
  const label = PAIR_LABEL[type] || 'Changed'
  const badge = PAIR_BADGE[type] || 'text-bg-secondary'
  const fieldDiffs = buildFieldDiffs(pair)

  return (
    <div className="mb-4">
      <div className="d-flex align-items-center gap-2 flex-wrap mb-2">
        <span className={`badge ${badge}`}>{label}</span>
        <span className="fw-semibold fs-6">{displayCollection.name || '(unnamed)'}</span>
        <code className="small text-body-secondary">{displayCollection.id}</code>
      </div>

      <PropDiffTable
        oldObj={oldCollection}
        newObj={newCollection}
        exclude={['fields', 'created', 'updated']}
      />

      <h6 className="mt-3 mb-2">Fields</h6>
      {fieldDiffs.length === 0 ? (
        <div className="small text-body-secondary">No field changes.</div>
      ) : (
        fieldDiffs.map((fieldDiff, index) => {
          const field = fieldDiff.newField || fieldDiff.oldField || {}
          const fieldLabel = PAIR_LABEL[fieldDiff.type] || 'Changed'
          const fieldBadge = PAIR_BADGE[fieldDiff.type] || 'text-bg-secondary'
          return (
            <div key={`${fieldDiff.type}-${fieldKey(field, index)}`} className="mb-3">
              <div className="d-flex align-items-center gap-2 flex-wrap mb-1">
                <span className="fw-semibold small">
                  Field <code>{field.name || '(unnamed)'}</code>
                </span>
                <span className={`badge ${fieldBadge}`}>{fieldLabel}</span>
                {field.id ? (
                  <span className="small text-body-secondary">
                    id: <code>{field.id}</code>
                  </span>
                ) : null}
              </div>
              {fieldDiff.type === 'deleted' ? (
                <div className="alert alert-danger py-1 px-2 small mb-2">
                  <i className="bi bi-exclamation-triangle-fill me-1" aria-hidden="true" />
                  All stored data related to &apos;{field.name}&apos; will be deleted!
                </div>
              ) : null}
              <PropDiffTable oldObj={fieldDiff.oldField} newObj={fieldDiff.newField} />
            </div>
          )
        })
      )}
    </div>
  )
}
