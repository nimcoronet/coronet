import { useEffect, useMemo, useRef, useState } from 'react'
import FieldShell from './common.jsx'
import { useToast } from '../components/Toasts.jsx'
import { buildFileUrl } from './fileUtils.js'
import { useFileToken } from './useFileToken.js'
import {
  formatBytes,
  isFileLike,
  isImageName,
  normalizeFileEntries,
} from './utils.js'

function NewFilePreview({ file }) {
  const url = useMemo(() => URL.createObjectURL(file), [file])
  useEffect(() => () => URL.revokeObjectURL(url), [url])
  if (isImageName(file.name, file.type)) {
    return (
      <img
        src={url}
        alt={file.name}
        className="rounded border"
        style={{ width: 40, height: 40, objectFit: 'cover', flex: '0 0 auto' }}
      />
    )
  }
  return (
    <i
      className="bi bi-file-earmark fs-4 text-body-secondary"
      style={{ width: 40, textAlign: 'center', flex: '0 0 auto' }}
      aria-hidden="true"
    />
  )
}

function ExistingFilePreview({ entry, record, collection, field, token }) {
  const image = isImageName(entry)
  const baseOptions = field.protected && token ? { token } : {}
  const href = buildFileUrl(record, collection, entry, {
    ...baseOptions,
    ...(image ? {} : { download: true }),
  })
  const thumb = buildFileUrl(record, collection, entry, {
    ...baseOptions,
    ...(image ? { thumb: '100x100' } : {}),
  })
  const preview = image ? (
    <img
      src={thumb}
      alt={entry}
      className="rounded border"
      style={{ width: 40, height: 40, objectFit: 'cover', flex: '0 0 auto' }}
    />
  ) : (
    <i
      className="bi bi-file-earmark fs-4 text-body-secondary"
      style={{ width: 40, textAlign: 'center', flex: '0 0 auto' }}
      aria-hidden="true"
    />
  )
  return href ? (
    <a href={href} target="_blank" rel="noopener noreferrer" title={`Open ${entry}`}>
      {preview}
    </a>
  ) : (
    preview
  )
}

export default function FileInput({
  field,
  value,
  onChange,
  errors,
  disabled = false,
  record,
  originalRecord,
  collection,
}) {
  const toast = useToast()
  const multiple = Number(field.maxSelect) > 1
  const maxSelect = multiple ? Number(field.maxSelect) || 0 : 1
  const entries = normalizeFileEntries(value, multiple)
  const token = useFileToken(!!field.protected)
  const inputRef = useRef(null)
  const [dragging, setDragging] = useState(false)

  const emit = (nextEntries) => {
    if (multiple) onChange?.(nextEntries)
    else onChange?.(nextEntries[0] ?? '')
  }

  const addFiles = (fileList) => {
    const files = Array.from(fileList || [])
    if (!files.length) return
    if (!multiple) {
      emit([files[0]])
      return
    }
    let next = [...entries, ...files]
    if (maxSelect > 0 && next.length > maxSelect) {
      toast.error(`You can upload a maximum of ${maxSelect} file(s) for "${field.name}".`)
      next = next.slice(0, maxSelect)
    }
    emit(next)
  }

  const handleFileInput = (event) => {
    addFiles(event.target.files)
    event.target.value = ''
  }

  const removeAt = (index) => {
    emit(entries.filter((_, i) => i !== index))
  }

  const atMax = maxSelect > 0 && entries.length >= maxSelect
  const fileRecord = originalRecord?.id
    ? originalRecord
    : record?.id
      ? record
      : null
  const constraints = [
    multiple ? `Up to ${maxSelect || 'many'} files` : '1 file',
    field.maxSize ? `max ${formatBytes(field.maxSize)}` : '',
    Array.isArray(field.mimeTypes) && field.mimeTypes.length
      ? `types: ${field.mimeTypes.join(', ')}`
      : '',
  ]
    .filter(Boolean)
    .join(' · ')

  return (
    <FieldShell field={field} errors={errors} help={field.help}>
      <div
        className={`border rounded p-2 ${dragging ? 'border-primary bg-primary-subtle' : 'bg-body-tertiary'}`}
        style={{ borderStyle: 'dashed' }}
        onDragOver={(event) => {
          if (disabled) return
          event.preventDefault()
          setDragging(true)
        }}
        onDragLeave={() => setDragging(false)}
        onDrop={(event) => {
          if (disabled) return
          event.preventDefault()
          setDragging(false)
          addFiles(event.dataTransfer?.files)
        }}
      >
        {entries.length > 0 && (
          <div className="d-flex flex-column gap-2 mb-2">
            {entries.map((entry, index) => {
              const isNewFile = isFileLike(entry)
              const name = isNewFile ? entry.name : String(entry)
              return (
                <div
                  key={`${name}-${index}`}
                  className="d-flex align-items-center gap-2 bg-body border rounded px-2 py-1"
                >
                  {isNewFile ? (
                    <NewFilePreview file={entry} />
                  ) : (
                    <ExistingFilePreview
                      entry={entry}
                      record={fileRecord}
                      collection={collection}
                      field={field}
                      token={token}
                    />
                  )}
                  <div className="flex-grow-1 min-w-0">
                    <div className="d-flex align-items-center gap-1">
                      <span className="text-truncate small" title={name}>
                        {name}
                      </span>
                      {isNewFile && (
                        <span className="badge text-bg-primary fw-normal">New</span>
                      )}
                    </div>
                    {isNewFile && entry.size ? (
                      <div className="text-body-secondary small">{formatBytes(entry.size)}</div>
                    ) : null}
                  </div>
                  {!isNewFile && fileRecord ? (
                    <a
                      href={buildFileUrl(fileRecord, collection, entry, {
                        ...(field.protected && token ? { token } : {}),
                        ...(isImageName(entry) ? {} : { download: true }),
                      })}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="btn btn-sm btn-outline-secondary"
                      title="Open file"
                      aria-label={`Open ${name}`}
                    >
                      <i className="bi bi-box-arrow-up-right" aria-hidden="true" />
                    </a>
                  ) : null}
                  <button
                    type="button"
                    className="btn btn-sm btn-outline-danger"
                    onClick={() => removeAt(index)}
                    disabled={disabled}
                    title="Remove file"
                    aria-label={`Remove ${name}`}
                  >
                    <i className="bi bi-trash3" aria-hidden="true" />
                  </button>
                </div>
              )
            })}
          </div>
        )}

        <input
          ref={inputRef}
          type="file"
          className="d-none"
          multiple={multiple}
          accept={
            Array.isArray(field.mimeTypes) && field.mimeTypes.length
              ? field.mimeTypes.join(',')
              : undefined
          }
          onChange={handleFileInput}
          disabled={disabled || atMax}
          tabIndex={-1}
        />
        <button
          type="button"
          className="btn btn-sm btn-outline-primary w-100"
          onClick={() => inputRef.current?.click()}
          disabled={disabled || atMax}
          title={atMax ? 'Max allowed files reached' : 'Upload or drop new file'}
        >
          <i className="bi bi-cloud-arrow-up me-1" aria-hidden="true" />
          {atMax ? 'Max allowed files reached' : 'Upload or drop new file'}
        </button>
        <div className="form-text mt-1">{constraints}</div>
      </div>
    </FieldShell>
  )
}

export function FileCell({ value, field, short = true, record, collection }) {
  const token = useFileToken(!!field.protected)
  const names = (Array.isArray(value) ? value : value ? [value] : []).filter(Boolean)
  if (!names.length) return <span className="text-body-secondary">-</span>
  const limit = short ? 5 : 100
  const shown = names.slice(0, limit)
  const more = names.length - shown.length
  const baseOptions = field.protected && token ? { token } : {}

  return (
    <span className="d-inline-flex flex-wrap align-items-center gap-2">
      {shown.map((name) => {
        const image = isImageName(name)
        const href = buildFileUrl(record, collection, name, {
          ...baseOptions,
          ...(image ? {} : { download: true }),
        })
        const thumb = buildFileUrl(record, collection, name, {
          ...baseOptions,
          ...(image ? { thumb: '48x48' } : {}),
        })
        const content = image ? (
          <img
            src={thumb}
            alt={name}
            title={name}
            className="rounded border"
            style={{ width: 28, height: 28, objectFit: 'cover' }}
            loading="lazy"
          />
        ) : (
          <span className="d-inline-flex align-items-center gap-1 small" title={name}>
            <i className="bi bi-file-earmark text-body-secondary" aria-hidden="true" />
            <span className="text-truncate" style={{ maxWidth: 120 }}>
              {name}
            </span>
          </span>
        )
        if (!href) return <span key={name}>{content}</span>
        return (
          <a
            key={name}
            href={href}
            target="_blank"
            rel="noopener noreferrer"
            onClick={(event) => event.stopPropagation()}
            className="text-decoration-none"
            title={image ? `Preview ${name}` : `Download ${name}`}
          >
            {content}
          </a>
        )
      })}
      {more > 0 && (
        <span className="badge text-bg-secondary fw-normal" title={names.slice(limit).join('\n')}>
          +{more}
        </span>
      )}
    </span>
  )
}
