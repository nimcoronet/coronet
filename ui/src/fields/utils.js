export function truncate(value, max = 150) {
  const text = String(value ?? '')
  if (max <= 0 || text.length <= max) return text
  return `${text.slice(0, max)}...`
}

export function htmlToText(html) {
  const text = String(html ?? '')
  if (!text) return ''
  try {
    if (typeof DOMParser !== 'undefined') {
      const doc = new DOMParser().parseFromString(text, 'text/html')
      return (doc.body?.textContent || '').replace(/\s+/g, ' ').trim()
    }
  } catch {
    // fall through to a simple regex fallback
  }
  return text
    .replace(/<[^>]*>/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
}

export function escapeFilterString(value) {
  return String(value ?? '')
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
}

export function isFileLike(value) {
  return (
    (typeof File !== 'undefined' && value instanceof File) ||
    (typeof Blob !== 'undefined' && value instanceof Blob)
  )
}

export function normalizeFileEntries(value, multiple) {
  let entries
  if (Array.isArray(value)) {
    entries = value.filter((entry) => entry !== null && entry !== undefined && entry !== '')
  } else if (value !== null && value !== undefined && value !== '') {
    entries = [value]
  } else {
    entries = []
  }
  return multiple ? entries : entries.slice(0, 1)
}

const IMAGE_EXT_RE = /\.(png|jpe?g|gif|webp|svg|bmp|avif|ico)$/i

export function isImageName(name, mime) {
  if (mime && String(mime).startsWith('image/')) return true
  return IMAGE_EXT_RE.test(String(name || ''))
}

export function formatBytes(bytes) {
  const num = Number(bytes)
  if (!Number.isFinite(num) || num <= 0) return ''
  if (num < 1024) return `${num} B`
  if (num < 1024 * 1024) return `${(num / 1024).toFixed(1)} KB`
  return `${(num / (1024 * 1024)).toFixed(1)} MB`
}

export function randomString(length = 20) {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
  let out = ''
  try {
    const arr = new Uint32Array(length)
    crypto.getRandomValues(arr)
    for (let i = 0; i < length; i++) out += chars[arr[i] % chars.length]
    return out
  } catch {
    for (let i = 0; i < length; i++) out += chars[Math.floor(Math.random() * chars.length)]
    return out
  }
}

export async function copyTextToClipboard(text) {
  const str = text == null ? '' : String(text)
  if (navigator.clipboard?.writeText) {
    await navigator.clipboard.writeText(str)
    return
  }
  const textarea = document.createElement('textarea')
  textarea.value = str
  textarea.setAttribute('readonly', '')
  textarea.style.position = 'fixed'
  textarea.style.opacity = '0'
  document.body.appendChild(textarea)
  textarea.select()
  try {
    document.execCommand('copy')
  } finally {
    document.body.removeChild(textarea)
  }
}

export function getPresentableFields(collection) {
  const fields = collection?.fields || []
  const presentable = fields
    .filter((field) => field.presentable && field.type !== 'file' && field.type !== 'password')
    .sort((a, b) => (a.summaryPriority ?? 0) - (b.summaryPriority ?? 0))
  if (presentable.length) return presentable
  const priority = ['title', 'name', 'label', 'slug', 'email', 'username']
  const fallback = []
  for (const name of priority) {
    const field = fields.find((item) => item.name === name)
    if (field) fallback.push(field)
  }
  if (!fallback.length) {
    const firstText = fields.find(
      (field) =>
        field.type === 'text' &&
        !field.primaryKey &&
        !field.system &&
        !field.hidden,
    )
    if (firstText) fallback.push(firstText)
  }
  return fallback
}

export function recordLabel(collection, record) {
  if (!record) return ''
  const fields = getPresentableFields(collection)
  for (const field of fields) {
    const value = record[field.name]
    if (value === null || value === undefined || value === '') continue
    if (Array.isArray(value)) {
      if (value.length) return value.map((v) => String(v)).join(', ')
      continue
    }
    if (typeof value === 'object') continue
    return String(value)
  }
  for (const key of ['email', 'title', 'name', 'label', 'slug', 'username']) {
    if (record[key]) return String(record[key])
  }
  return record.id ? String(record.id) : ''
}

export function recordSubLabel(collection, record) {
  if (!record) return ''
  const labelFields = new Set(getPresentableFields(collection).map((field) => field.name))
  const pieces = []
  for (const key of ['email', 'name', 'title', 'label']) {
    if (!labelFields.has(key) && record[key]) pieces.push(String(record[key]))
    if (pieces.length >= 1) break
  }
  if (record.id && !pieces.includes(String(record.id))) pieces.push(String(record.id))
  return pieces.join(' · ')
}
