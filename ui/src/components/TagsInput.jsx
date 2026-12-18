import { useRef, useState } from 'react'

export default function TagsInput({
  id,
  value = [],
  onChange,
  placeholder = 'Type and press Enter or comma...',
  disabled = false,
  className = '',
  name,
}) {
  const [draft, setDraft] = useState('')
  const inputRef = useRef(null)
  const tags = Array.isArray(value) ? value : []

  const addTags = (raw) => {
    const parts = String(raw)
      .split(',')
      .map((part) => part.trim())
      .filter(Boolean)
    if (!parts.length) return
    const next = [...tags]
    for (const part of parts) {
      if (!next.includes(part)) next.push(part)
    }
    onChange?.(next)
  }

  const commit = () => {
    if (draft.trim()) {
      addTags(draft)
      setDraft('')
    }
  }

  const handleKeyDown = (event) => {
    if (event.key === 'Enter' || event.key === ',') {
      event.preventDefault()
      commit()
    } else if (event.key === 'Backspace' && !draft && tags.length) {
      onChange?.(tags.slice(0, -1))
    }
  }

  const handleChange = (event) => {
    const val = event.target.value
    if (val.includes(',')) {
      const [head, ...rest] = val.split(',')
      if (head.trim()) addTags(head)
      setDraft(rest.join(',').trimStart())
    } else {
      setDraft(val)
    }
  }

  const remove = (index) => onChange?.(tags.filter((_, i) => i !== index))

  return (
    <div
      className={`form-control d-flex flex-wrap gap-1 align-items-center nb-tags-input ${
        disabled ? 'disabled' : ''
      } ${className}`}
      onClick={(event) => {
        if (event.target === event.currentTarget) inputRef.current?.focus()
      }}
    >
      {tags.map((tag, index) => (
        <span
          key={`${tag}-${index}`}
          className="badge text-bg-secondary d-inline-flex align-items-center gap-1 fw-normal"
        >
          {tag}
          {!disabled && (
            <button
              type="button"
              className="btn-close btn-close-white nb-tag-remove"
              aria-label={`Remove ${tag}`}
              onClick={(event) => {
                event.stopPropagation()
                remove(index)
              }}
            />
          )}
        </span>
      ))}
      {!disabled && (
        <input
          ref={inputRef}
          id={id}
          name={name}
          type="text"
          className="border-0 flex-grow-1 nb-tags-input-field"
          value={draft}
          onChange={handleChange}
          onKeyDown={handleKeyDown}
          onBlur={commit}
          placeholder={tags.length ? '' : placeholder}
          aria-label={placeholder}
        />
      )}
    </div>
  )
}
