import { useState } from 'react'
import FieldShell from './common.jsx'
import { htmlToText, truncate } from './utils.js'

export default function EditorInput({ field, value, onChange, errors, disabled = false }) {
  const [preview, setPreview] = useState(false)
  const html = value === null || value === undefined ? '' : String(value)

  return (
    <FieldShell
      field={field}
      errors={errors}
      labelExtra={
        <button
          type="button"
          className={`btn btn-sm ${preview ? 'btn-secondary' : 'btn-outline-secondary'}`}
          onClick={() => setPreview((prev) => !prev)}
          aria-pressed={preview}
        >
          <i className={`bi ${preview ? 'bi-pencil-square' : 'bi-eye'} me-1`} aria-hidden="true" />
          {preview ? 'Edit HTML' : 'Preview'}
        </button>
      }
      help={field.help}
    >
      {preview ? (
        <div className="border rounded bg-body">
          {html.trim() ? (
            <iframe
              title={`${field.name} preview`}
              sandbox=""
              srcDoc={html}
              className="w-100 border-0 rounded"
              style={{ height: 240 }}
            />
          ) : (
            <div className="p-3 text-body-secondary small">Nothing to preview.</div>
          )}
        </div>
      ) : (
        <textarea
          className="form-control font-monospace"
          rows={6}
          value={html}
          onChange={(event) => onChange?.(event.target.value)}
          disabled={disabled}
          spellCheck={false}
          placeholder="<p>Write HTML here...</p>"
        />
      )}
      {!preview && html ? (
        <div className="form-text text-end">{html.length} chars</div>
      ) : null}
    </FieldShell>
  )
}

export function EditorCell({ value, short = true }) {
  const text = htmlToText(value)
  if (!text) return <span className="text-body-secondary">-</span>
  return (
    <span
      style={short ? undefined : { whiteSpace: 'pre-wrap' }}
      title={text.length > 80 ? text : undefined}
    >
      {short ? truncate(text, 200) : text}
    </span>
  )
}
