import { useId } from 'react'

export default function Toggle({
  id,
  label,
  checked = false,
  onChange,
  disabled = false,
  className = '',
  reverse = false,
}) {
  const generatedId = useId()
  const inputId = id || generatedId
  return (
    <div className={`form-check form-switch ${reverse ? 'form-check-reverse' : ''} ${className}`}>
      <input
        className="form-check-input"
        type="checkbox"
        role="switch"
        id={inputId}
        checked={!!checked}
        onChange={(event) => onChange?.(event.target.checked, event)}
        disabled={disabled}
      />
      {label && (
        <label className="form-check-label" htmlFor={inputId}>
          {label}
        </label>
      )}
    </div>
  )
}
