import { pb } from '../../pb.js'

export const LOG_LEVELS = {
  '-4': { label: 'DEBUG', badge: 'text-bg-secondary' },
  0: { label: 'INFO', badge: 'text-bg-success' },
  4: { label: 'WARN', badge: 'text-bg-warning' },
  8: { label: 'ERROR', badge: 'text-bg-danger' },
}

export const LOG_LEVEL_OPTIONS = [
  { value: '', label: 'All levels' },
  { value: '-4', label: 'Debug (-4)' },
  { value: '0', label: 'Info (0)' },
  { value: '4', label: 'Warn (4)' },
  { value: '8', label: 'Error (8)' },
]

export function getLogLevelInfo(level) {
  const info = LOG_LEVELS[level]
  if (info) return info
  return { label: 'UNKN', badge: 'text-bg-dark' }
}

export function formatExecTime(value) {
  if (value === undefined || value === null || value === '') return 'N/A'
  const num = Number(value)
  if (Number.isFinite(num)) {
    return `${Math.round(num * 100) / 100}ms`
  }
  return `${value}ms`
}

export function displayValue(value, max = 1000) {
  if (value === undefined || value === null || value === '') return 'N/A'
  let str
  if (typeof value === 'object') {
    try {
      str = JSON.stringify(value)
    } catch {
      str = String(value)
    }
  } else {
    str = String(value)
  }
  if (max && str.length > max) return `${str.slice(0, max)}...`
  return str
}

export function normalizeSearchFilter(searchTerm) {
  let term = (searchTerm || '').trim()
  if (!term) return ''
  const opChars = ['=', '~', '>', '<']
  for (const op of opChars) {
    if (term.includes(op)) return term
  }
  if (isNaN(term) && term !== 'true' && term !== 'false') {
    term = term.replace(/^["'`]|["'`]$/gm, '')
  }
  return ['level', 'message', 'data']
    .map((field) => pb.filter(`${field}?~{:searchTerm}`, { searchTerm: term }))
    .join('||')
}

export function buildLogFilter({ filter = '', includeSuperusers = false, level = '' } = {}) {
  const parts = []
  if (!includeSuperusers) parts.push("data.auth!='_superusers'")
  if (level !== '' && level !== null && level !== undefined) {
    const num = Number(level)
    if (Number.isFinite(num)) parts.push(`level = ${num}`)
  }
  const normalized = normalizeSearchFilter(filter)
  if (normalized) parts.push(`(${normalized})`)
  return parts.map((part) => `(${part})`).join(' && ')
}

export function parseLogDate(value) {
  if (!value) return null
  if (value instanceof Date) return Number.isNaN(value.getTime()) ? null : value
  const str = String(value)
  const date = new Date(str.includes('T') ? str : str.replace(' ', 'T'))
  return Number.isNaN(date.getTime()) ? null : date
}

const pad2 = (n) => String(n).padStart(2, '0')

export function formatBucketLabel(value) {
  const date = parseLogDate(value)
  if (!date) return ''
  const month = date.toLocaleString(undefined, { month: 'short' })
  // UTC hour buckets start at :30/:45 local time in half/quarter-hour zones
  return `${month} ${pad2(date.getDate())}, ${pad2(date.getHours())}:${pad2(date.getMinutes())}`
}

export function formatAxisLabel(value) {
  const date = parseLogDate(value)
  if (!date) return ''
  const mins = date.getMinutes()
  const time = mins ? `${pad2(date.getHours())}:${pad2(mins)}` : `${pad2(date.getHours())}h`
  return `${pad2(date.getMonth() + 1)}/${pad2(date.getDate())} ${time}`
}

export const LOG_DATA_PRIORITY_KEYS = [
  'execTime',
  'type',
  'auth',
  'authId',
  'status',
  'method',
  'url',
  'referer',
  'remoteIP',
  'userIP',
  'userAgent',
  'error',
  'details',
]

export function orderedDataKeys(data) {
  const obj = data && typeof data === 'object' ? data : {}
  const seen = new Set()
  const ordered = []
  for (const key of LOG_DATA_PRIORITY_KEYS) {
    if (Object.prototype.hasOwnProperty.call(obj, key)) {
      ordered.push(key)
      seen.add(key)
    }
  }
  for (const key of Object.keys(obj)) {
    if (!seen.has(key)) ordered.push(key)
  }
  return ordered
}

export function getLogHighlights(log) {
  const data = log?.data && typeof log.data === 'object' ? log.data : {}
  const out = []
  const push = (key) => {
    const value = data[key]
    if (value === undefined || value === null || value === '') return
    out.push({
      key,
      value,
      display: key === 'execTime' ? formatExecTime(value) : displayValue(value, 80),
    })
  }

  if (data.type === 'request') {
    push('method')
    push('url')
    push('status')
    push('execTime')
    push('auth')
    push('authId')
    push('userIP')
    if (data.referer) {
      let currentHost = ''
      try {
        currentHost = window.location.host
      } catch {
        currentHost = ''
      }
      if (!currentHost || !String(data.referer).includes(currentHost)) {
        push('referer')
      }
    }
    push('error')
    push('details')
  } else {
    const keys = Object.keys(data)
      .filter((key) => key !== 'error' && key !== 'details' && key !== '__pb_truncated__')
      .slice(0, 6)
    keys.forEach(push)
    push('error')
    push('details')
  }
  return out
}

export function highlightBadgeClass(key, value) {
  if (key === 'error') return 'text-bg-danger'
  if (key === 'details') return 'text-bg-warning'
  if (key === 'status') {
    const num = Number(value)
    if (Number.isFinite(num)) {
      if (num >= 500) return 'text-bg-danger'
      if (num >= 400) return 'text-bg-warning'
      if (num >= 300) return 'text-bg-info'
      return 'text-bg-success'
    }
  }
  if (key === 'method') return 'text-bg-primary'
  return 'bg-body-tertiary text-body border fw-normal'
}

export function formatLogFilename(log) {
  const created = String(log?.created || '')
    .replace(' ', 'T')
    .replace(/[-:. ]/g, '')
  const suffix = created || log?.id || 'log'
  return `log_${suffix}.json`
}
