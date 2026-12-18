import { useEffect, useRef, useState } from 'react'
import FieldShell from './common.jsx'

export default function NumberInput({ field, value, onChange, errors, disabled = false }) {
  const [text, setText] = useState(value === null || value === undefined ? '' : String(value))
  const lastEmitted = useRef(value)

  useEffect(() => {
    if (value !== lastEmitted.current) {
      lastEmitted.current = value
      setText(value === null || value === undefined ? '' : String(value))
    }
  }, [value])

  const handleChange = (event) => {
    const raw = event.target.value
    setText(raw)
    if (raw.trim() === '') {
      lastEmitted.current = null
      onChange?.(null)
      return
    }
    const num = Number(raw)
    if (!Number.isNaN(num)) {
      lastEmitted.current = num
      onChange?.(num)
    }
  }

  return (
    <FieldShell field={field} errors={errors}>
      <input
        type="number"
        step="any"
        className="form-control"
        value={text}
        onChange={handleChange}
        min={field.min !== undefined && field.min !== null ? field.min : undefined}
        max={field.max !== undefined && field.max !== null ? field.max : undefined}
        disabled={disabled}
        placeholder={field.required && field.min === undefined ? '0' : undefined}
      />
    </FieldShell>
  )
}

export function NumberCell({ value }) {
  if (value === null || value === undefined || value === '') {
    return <span className="text-body-secondary">-</span>
  }
  return <span>{String(value)}</span>
}
