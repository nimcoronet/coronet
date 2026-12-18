import FieldShell from './common.jsx'
import { truncate } from './utils.js'

export default function UrlInput({ field, value, onChange, errors, disabled = false }) {
  return (
    <FieldShell field={field} errors={errors}>
      <input
        type="url"
        className="form-control"
        value={value ?? ''}
        onChange={(event) => onChange?.(event.target.value)}
        spellCheck={false}
        autoComplete="off"
        disabled={disabled}
        placeholder="https://example.com"
      />
    </FieldShell>
  )
}

export function UrlCell({ value, short = true }) {
  const text = value === null || value === undefined ? '' : String(value)
  if (!text) return <span className="text-body-secondary">-</span>
  return (
    <a
      href={text}
      target="_blank"
      rel="noopener noreferrer"
      onClick={(event) => event.stopPropagation()}
      title="Open in new tab"
      className="text-decoration-none"
    >
      {short ? truncate(text, 150) : text}
    </a>
  )
}
