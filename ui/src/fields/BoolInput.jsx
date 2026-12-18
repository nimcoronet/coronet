import FieldShell from './common.jsx'

export default function BoolInput({ field, value, onChange, errors, disabled = false }) {
  return (
    <FieldShell field={field} errors={errors}>
      <div className="form-check form-switch">
        <input
          className="form-check-input"
          type="checkbox"
          role="switch"
          checked={!!value}
          onChange={(event) => onChange?.(event.target.checked)}
          disabled={disabled}
          aria-label={field.name}
        />
      </div>
    </FieldShell>
  )
}

export function BoolCell({ value }) {
  return (
    <span className={value ? 'text-success fw-semibold' : 'text-body-secondary'}>
      {value ? 'True' : 'False'}
    </span>
  )
}
