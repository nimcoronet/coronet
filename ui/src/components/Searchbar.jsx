import { useEffect, useState } from 'react'

export default function Searchbar({
  value = '',
  onSearch,
  placeholder = 'Search...',
  disabled = false,
  loading = false,
  className = '',
  id,
  autoFocus = false,
}) {
  const [local, setLocal] = useState(value || '')

  useEffect(() => {
    setLocal(value || '')
  }, [value])

  const submit = (event) => {
    event.preventDefault()
    if (disabled) return
    onSearch?.(local.trim())
  }

  const clear = () => {
    setLocal('')
    onSearch?.('')
  }

  return (
    <form className={`nb-searchbar ${className}`} onSubmit={submit} role="search">
      <div className="input-group">
        <span className="input-group-text bg-body">
          <i className="bi bi-search" aria-hidden="true" />
        </span>
        <input
          id={id}
          type="text"
          className="form-control"
          value={local}
          onChange={(event) => setLocal(event.target.value)}
          placeholder={placeholder}
          disabled={disabled}
          autoFocus={autoFocus}
          aria-label={placeholder}
        />
        {local && !disabled && (
          <button
            type="button"
            className="btn btn-outline-secondary"
            onClick={clear}
            title="Clear"
            aria-label="Clear search"
          >
            <i className="bi bi-x-lg" aria-hidden="true" />
          </button>
        )}
        <button
          type="submit"
          className="btn btn-outline-primary"
          disabled={disabled || loading}
          title="Search"
          aria-label="Search"
        >
          {loading ? (
            <span className="spinner-border spinner-border-sm" aria-hidden="true" />
          ) : (
            <i className="bi bi-arrow-return-left" aria-hidden="true" />
          )}
        </button>
      </div>
    </form>
  )
}
