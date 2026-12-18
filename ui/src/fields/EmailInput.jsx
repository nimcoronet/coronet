import FieldShell from './common.jsx'
import { truncate } from './utils.js'

export default function EmailInput({ field, value, onChange, errors, disabled = false }) {
  return (
    <FieldShell field={field} errors={errors}>
      <input
        type="email"
        className="form-control"
        value={value ?? ''}
        onChange={(event) => onChange?.(event.target.value)}
        spellCheck={false}
        autoComplete="off"
        disabled={disabled}
        placeholder="name@example.com"
      />
    </FieldShell>
  )
}

export function EmailCell({ value, short = true }) {
  const text = value === null || value === undefined ? '' : String(value)
  if (!text) return <span className="text-body-secondary">-</span>
  return (
    <a
      href={`mailto:${text}`}
      onClick={(event) => event.stopPropagation()}
      title={text}
      className="text-decoration-none"
    >
      {short ? truncate(text, 150) : text}
    </a>
  )
}
