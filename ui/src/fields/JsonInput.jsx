import { useEffect, useRef, useState } from 'react'
import FieldShell from './common.jsx'
import { truncate } from './utils.js'

function formatJson(value) {
  if (value === null || value === undefined || value === '') return ''
  try {
    return JSON.stringify(value, null, 2)
  } catch {
    return String(value)
  }
}

export default function JsonInput({
  field,
  value,
  onChange,
  errors,
  disabled = false,
  onValidityChange,
}) {
  const [text, setText] = useState(() => formatJson(value))
  const [invalid, setInvalid] = useState('')
  const lastEmitted = useRef(value)

  useEffect(() => {
    if (value !== lastEmitted.current) {
      lastEmitted.current = value
      setText(formatJson(value))
      setInvalid('')
      onValidityChange?.(field.name, true, '')
    }
  }, [value, field.name, onValidityChange])

  const handleChange = (event) => {
    const raw = event.target.value
    setText(raw)
    const trimmed = raw.trim()
    if (!trimmed) {
      setInvalid('')
      lastEmitted.current = null
      onChange?.(null)
      onValidityChange?.(field.name, true, '')
      return
    }
    try {
      const parsed = JSON.parse(trimmed)
      setInvalid('')
      lastEmitted.current = parsed
      onChange?.(parsed)
      onValidityChange?.(field.name, true, '')
    } catch (err) {
      const message = err?.message || 'Invalid JSON'
      setInvalid(message)
      lastEmitted.current = raw
      onChange?.(raw)
      onValidityChange?.(field.name, false, message)
    }
  }

  return (
    <FieldShell
      field={field}
      errors={errors}
      labelExtra={
        invalid ? (
          <span className="badge text-bg-danger fw-normal">
            <i className="bi bi-exclamation-triangle me-1" aria-hidden="true" />
            Invalid JSON
          </span>
        ) : text.trim() ? (
          <span className="badge text-bg-success fw-normal">
            <i className="bi bi-check2 me-1" aria-hidden="true" />
            Valid JSON
          </span>
        ) : null
      }
      help={field.help}
    >
      <textarea
        className={`form-control font-monospace ${invalid ? 'is-invalid' : ''}`}
        rows={6}
        value={text}
        onChange={handleChange}
        disabled={disabled}
        spellCheck={false}
        placeholder='{"example": 123}'
      />
      {invalid ? (
        <div className="invalid-feedback d-block nb-field-error">Invalid JSON: {invalid}</div>
      ) : null}
    </FieldShell>
  )
}

export function JsonCell({ value, short = true }) {
  if (value === null || value === undefined || value === '') {
    return <span className="text-body-secondary">-</span>
  }
  let formatted
  try {
    formatted = JSON.stringify(value, null, short ? 0 : 2)
  } catch {
    formatted = String(value)
  }
  if (short) return <code className="small">{truncate(formatted, 150)}</code>
  return (
    <pre className="mb-0 small" style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-word' }}>
      {formatted}
    </pre>
  )
}
