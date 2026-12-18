import FieldShell from './common.jsx'
import { truncate } from './utils.js'

function MultiSelect({ field, value, onChange, disabled }) {
  const values = Array.isArray(field.values) ? field.values : []
  const selected = Array.isArray(value) ? value.map(String) : value ? [String(value)] : []
  const maxSelect = Number(field.maxSelect) > 0 ? Number(field.maxSelect) : values.length || 1

  const toggle = (option) => {
    let next
    if (selected.includes(option)) {
      next = selected.filter((item) => item !== option)
    } else {
      next = [...selected, option]
      if (next.length > maxSelect) next = next.slice(next.length - maxSelect)
    }
    onChange?.(next)
  }

  return (
    <div>
      <div className="d-flex flex-wrap align-items-center gap-1 border rounded p-2">
        {selected.length === 0 ? (
          <span className="text-body-secondary small pe-2">No selection</span>
        ) : (
          selected.map((item) => (
            <span
              key={item}
              className="badge bg-body-tertiary text-body border d-inline-flex align-items-center gap-1 fw-normal"
            >
              {item}
              {!disabled && (
                <button
                  type="button"
                  className="btn-close nb-tag-remove"
                  aria-label={`Remove ${item}`}
                  onClick={() => onChange?.(selected.filter((v) => v !== item))}
                />
              )}
            </span>
          ))
        )}
        {!disabled && values.length > 0 && (
          <div className="dropdown ms-auto">
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary"
              data-bs-toggle="dropdown"
              data-bs-auto-close="outside"
              aria-expanded="false"
            >
              <i className="bi bi-plus-lg me-1" aria-hidden="true" />
              {selected.length ? 'Add' : 'Select'}
            </button>
            <ul
              className="dropdown-menu dropdown-menu-end p-1"
              style={{ maxHeight: 240, overflowY: 'auto' }}
            >
              {values.map((option) => {
                const active = selected.includes(option)
                return (
                  <li key={option}>
                    <button
                      type="button"
                      className={`dropdown-item d-flex align-items-center gap-2 ${active ? 'active' : ''}`}
                      onClick={() => toggle(option)}
                    >
                      <i
                        className={`bi ${active ? 'bi-check-square-fill' : 'bi-square'}`}
                        aria-hidden="true"
                      />
                      <span className="text-truncate">{option}</span>
                    </button>
                  </li>
                )
              })}
            </ul>
          </div>
        )}
      </div>
      <div className="form-text">
        Selected {selected.length}
        {maxSelect ? ` of ${maxSelect}` : ''}
        {selected.length >= maxSelect ? ' (max reached - new choices replace the oldest)' : ''}
      </div>
    </div>
  )
}

export default function SelectInput({ field, value, onChange, errors, disabled = false }) {
  const multiple = Number(field.maxSelect) > 1
  const values = Array.isArray(field.values) ? field.values : []

  return (
    <FieldShell
      field={field}
      errors={errors}
      help={field.help || (values.length === 0 ? 'No choices configured for this field.' : undefined)}
    >
      {multiple ? (
        <MultiSelect field={field} value={value} onChange={onChange} disabled={disabled} />
      ) : (
        <select
          className="form-select"
          value={value === null || value === undefined ? '' : String(value)}
          onChange={(event) => onChange?.(event.target.value)}
          disabled={disabled || values.length === 0}
        >
          <option value="">- Select -</option>
          {values.map((option) => (
            <option key={option} value={option}>
              {option}
            </option>
          ))}
        </select>
      )}
    </FieldShell>
  )
}

export function SelectCell({ value, short = true }) {
  const list = Array.isArray(value) ? value : value === null || value === undefined || value === '' ? [] : [value]
  if (!list.length) return <span className="text-body-secondary">-</span>
  return (
    <span className="d-inline-flex flex-wrap gap-1">
      {list.map((item, index) => (
        <span
          key={`${item}-${index}`}
          className="badge bg-body-tertiary text-body border fw-normal"
          title={String(item)}
        >
          {short ? truncate(item, 100) : String(item)}
        </span>
      ))}
    </span>
  )
}
