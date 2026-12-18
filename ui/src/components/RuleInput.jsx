import { useEffect, useRef } from 'react'

export default function RuleInput({
  id,
  name,
  value,
  onChange,
  label = 'Rule',
  nullable = true,
  disabled = false,
  placeholder = 'Leave empty to grant everyone access...',
  help,
  rows = 2,
  className = '',
}) {
  const locked = value === null
  const previousRef = useRef(typeof value === 'string' ? value : '')

  useEffect(() => {
    if (typeof value === 'string') previousRef.current = value
  }, [value])

  const unlock = () => {
    onChange?.(previousRef.current || '')
  }

  const lock = () => {
    previousRef.current = value ?? ''
    onChange?.(null)
  }

  const inputId = id || name

  return (
    <div className={`mb-3 ${className}`}>
      <div className="d-flex align-items-center justify-content-between gap-2 mb-1">
        {label ? (
          <label className="form-label mb-0" htmlFor={locked ? undefined : inputId}>
            {label}
            {locked && <span className="text-body-secondary fw-normal"> (Superusers only)</span>}
          </label>
        ) : (
          <span />
        )}
        {!locked && nullable && !disabled && (
          <button
            type="button"
            className="btn btn-sm btn-outline-secondary"
            onClick={lock}
            title="Set superusers only"
          >
            <i className="bi bi-lock me-1" aria-hidden="true" />
            Set superusers only
          </button>
        )}
      </div>

      {locked ? (
        <div className="border rounded p-3 bg-body-tertiary d-flex align-items-center justify-content-between gap-2 flex-wrap nb-rule-locked">
          <span className="text-body-secondary">
            <i className="bi bi-lock-fill me-2" aria-hidden="true" />
            Superusers only
          </span>
          {!disabled && (
            <button
              type="button"
              className="btn btn-sm btn-outline-primary"
              onClick={unlock}
            >
              <i className="bi bi-unlock me-1" aria-hidden="true" />
              Unlock and set custom rule
            </button>
          )}
        </div>
      ) : (
        <textarea
          id={inputId}
          name={name}
          className="form-control font-monospace"
          rows={rows}
          value={value ?? ''}
          onChange={(event) => onChange?.(event.target.value)}
          placeholder={placeholder}
          disabled={disabled}
          spellCheck={false}
        />
      )}

      {help ? <div className="form-text">{help}</div> : null}
    </div>
  )
}
