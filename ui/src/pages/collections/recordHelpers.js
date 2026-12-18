import { isFileLike, normalizeFileEntries } from '../../fields/utils.js'

const META_KEYS = new Set(['collectionId', 'collectionName', 'expand'])

export function prepareLoadedRecord(record, collection) {
  const out = {}
  if (!record || typeof record !== 'object') return out
  for (const [key, value] of Object.entries(record)) {
    if (META_KEYS.has(key) || key.startsWith('@@')) continue
    if (key === 'tokenKey' || key === 'password' || key === 'passwordConfirm') continue
    out[key] = value
  }
  if (collection?.type !== 'auth') {
    // keep any extra fields untouched
  }
  return out
}

function isMultipleFile(field) {
  return Number(field?.maxSelect) > 1
}

export function fileFieldShape(entries, multiple) {
  return multiple ? entries : entries[0] ?? ''
}

export function recordSignature(form, collection) {
  const fields = collection?.fields || []
  const parts = []
  for (const field of fields) {
    if (!field) continue
    if (field.type === 'autodate') continue
    if (field.type === 'password') continue
    if (field.name === 'tokenKey' || field.name === 'password' || field.name === 'passwordConfirm') {
      continue
    }
    const value = form?.[field.name]
    let norm = value
    if (field.type === 'file') {
      const entries = normalizeFileEntries(value, isMultipleFile(field))
      norm = entries.map((entry) => {
        if (typeof entry === 'string') return `s:${entry}`
        if (isFileLike(entry)) {
          return `f:${entry.name || ''}:${entry.size || 0}:${entry.lastModified || 0}`
        }
        return `o:${String(entry)}`
      })
    } else if (field.type === 'geoPoint') {
      norm =
        value && typeof value === 'object'
          ? { lon: value.lon ?? 0, lat: value.lat ?? 0 }
          : null
    } else if (value === undefined) {
      norm = null
    }
    parts.push([field.name, norm])
  }
  parts.push(['__password', form?.password || ''])
  parts.push(['__passwordConfirm', form?.passwordConfirm || ''])
  return JSON.stringify(parts)
}

export function buildDraft(form, collection) {
  const out = {}
  const fields = collection?.fields || []
  for (const field of fields) {
    if (!field) continue
    if (field.type === 'autodate' || field.type === 'password') continue
    if (field.name === 'tokenKey' || field.name === 'passwordConfirm') continue
    if (!(field.name in (form || {}))) continue
    if (field.type === 'file') {
      const multiple = isMultipleFile(field)
      const entries = normalizeFileEntries(form[field.name], multiple).filter(
        (entry) => typeof entry === 'string',
      )
      out[field.name] = fileFieldShape(entries, multiple)
    } else {
      out[field.name] = form[field.name]
    }
  }
  return out
}

export function buildSavePayload(form, collection, isNew) {
  const payload = {}
  const fields = collection?.fields || []
  for (const field of fields) {
    if (!field) continue
    if (field.type === 'autodate') continue
    if (field.type === 'password') continue
    if (field.name === 'tokenKey' || field.name === 'password' || field.name === 'passwordConfirm') {
      continue
    }
    if (field.primaryKey && !isNew) continue
    if (!(field.name in (form || {}))) continue
    let value = form[field.name]
    if (field.type === 'file') {
      const multiple = isMultipleFile(field)
      const entries = normalizeFileEntries(value, multiple)
      if (isNew && entries.length === 0) {
        // omit so the server stores an empty default
        continue
      }
      value = fileFieldShape(entries, multiple)
    } else if (field.type === 'json') {
      if (value === undefined) value = null
    } else if (value === undefined) {
      value = null
    }
    if (field.primaryKey && isNew && !value) continue
    payload[field.name] = value
  }
  if (form?.password || form?.passwordConfirm) {
    payload.password = form.password || ''
    payload.passwordConfirm = form.passwordConfirm || ''
  }
  return payload
}

export function duplicateFormValues(form, collection) {
  const clone = prepareLoadedRecord(form, collection)
  delete clone.id
  const fields = collection?.fields || []
  for (const field of fields) {
    if (!field) continue
    if (field.type === 'autodate' || field.type === 'password' || field.primaryKey) {
      delete clone[field.name]
    }
    if (field.name === 'tokenKey' || field.name === 'passwordConfirm') delete clone[field.name]
  }
  delete clone.password
  delete clone.passwordConfirm
  return clone
}

export function redactRecordForJson(record, collection) {
  const copy = stripMeta(record)
  delete copy.expand
  delete copy.password
  delete copy.passwordConfirm
  delete copy.tokenKey
  if (collection?.type === 'auth') {
    // tokenKey is already removed; keep the remaining visible fields
  }
  return copy
}

function stripMeta(record) {
  if (!record || typeof record !== 'object') return record || {}
  const copy = { ...record }
  delete copy.collectionId
  delete copy.collectionName
  return copy
}

export function draftStorageKey(collectionId, recordId) {
  if (!collectionId) return ''
  return `draft_${collectionId}_${recordId || ''}`
}

export function readDraft(key) {
  if (!key) return null
  try {
    const raw = localStorage.getItem(key)
    if (!raw) return null
    const parsed = JSON.parse(raw)
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null
    return parsed
  } catch {
    return null
  }
}

export function writeDraft(key, data) {
  if (!key) return
  try {
    localStorage.setItem(key, JSON.stringify(data))
  } catch {
    try {
      localStorage.removeItem(key)
    } catch {
      // ignore
    }
  }
}

export function removeDraft(key) {
  if (!key) return
  try {
    localStorage.removeItem(key)
  } catch {
    // ignore
  }
}
