const pad = (n, len = 2) => String(n).padStart(len, '0')

export function parseDateValue(value) {
  if (value instanceof Date) return value
  if (value === null || value === undefined || value === '') return null
  if (typeof value === 'string') {
    const isoish = value.includes('T') ? value : value.replace(' ', 'T')
    const date = new Date(isoish)
    if (!Number.isNaN(date.getTime())) return date
  }
  const date = new Date(value)
  return Number.isNaN(date.getTime()) ? null : date
}

export function utcToLocalInput(value) {
  const date = parseDateValue(value)
  if (!date) return ''
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(
    date.getHours(),
  )}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`
}

export function localInputToUtc(value) {
  if (!value) return ''
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return ''
  return date.toISOString().replace('T', ' ')
}

export function localTimezoneLabel() {
  try {
    const tz = Intl.DateTimeFormat().resolvedOptions().timeZone
    if (tz) return tz
  } catch {
    // ignore
  }
  const offset = -new Date().getTimezoneOffset()
  const sign = offset >= 0 ? '+' : '-'
  const abs = Math.abs(offset)
  return `UTC${sign}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`
}
