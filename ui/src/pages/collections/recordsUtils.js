import { escapeFilterString } from '../../fields/utils.js'

export const PER_PAGE = 40

const SEARCHABLE_TYPES = new Set(['text', 'email', 'url', 'editor', 'select', 'relation'])
const RAW_FILTER_RE =
  /(~|!=|>=|<=|&&|\|\||[=<>()]|@(?:request|collection|now|rowid|year|month|day|hour|minute|second)\b)/

export function isRawFilter(text) {
  return RAW_FILTER_RE.test(String(text || ''))
}

export function searchableFields(collection) {
  const fields = collection?.fields || []
  const list = fields.filter(
    (field) =>
      field &&
      !field.hidden &&
      SEARCHABLE_TYPES.has(field.type) &&
      field.name !== 'password' &&
      field.name !== 'tokenKey',
  )
  if (!list.length) {
    const idField = fields.find((field) => field.name === 'id' || field.primaryKey)
    if (idField) return [idField]
    return [{ name: 'id', type: 'text' }]
  }
  return list
}

export function normalizeSearchFilter(text, collection) {
  const raw = String(text ?? '').trim()
  if (!raw) return ''
  if (isRawFilter(raw)) return raw
  const term = `"${escapeFilterString(raw)}"`
  const clauses = searchableFields(collection).map((field) => `${field.name}~${term}`)
  if (!clauses.length) return `id~${term}`
  return `(${clauses.join(' || ')})`
}

export function normalizeSort(sort, collection) {
  const raw = String(sort ?? '').trim()
  if (raw && /^[+-]?(@rowid|[A-Za-z_][A-Za-z0-9_]*)$/.test(raw)) return raw
  if (collection?.type === 'view') return ''
  return '-@rowid'
}

export function relationExpandNames(collection) {
  return (collection?.fields || [])
    .filter(
      (field) =>
        field &&
        field.type === 'relation' &&
        !field.hidden &&
        field.name !== 'password' &&
        field.name !== 'tokenKey',
    )
    .map((field) => field.name)
    .join(',')
}

export function stripExpand(record) {
  if (!record || typeof record !== 'object') return record
  const copy = { ...record }
  delete copy.expand
  return copy
}

export function downloadJson(filename, data) {
  const blob = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' })
  const url = URL.createObjectURL(blob)
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = filename
  document.body.appendChild(anchor)
  anchor.click()
  document.body.removeChild(anchor)
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

export function normalizeUrlFilterError(err) {
  return err?.response?.message || err?.message || 'Failed to load records.'
}
