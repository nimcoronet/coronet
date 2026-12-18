function parseDate(value) {
  if (value instanceof Date) return value
  if (value == null || value === '') return null
  if (typeof value === 'string') {
    // API returns UTC strings like "2024-01-02 15:04:05.000Z"
    const date = new Date(value.includes('T') ? value : value.replace(' ', 'T'))
    if (!Number.isNaN(date.getTime())) return date
  }
  const date = new Date(value)
  return Number.isNaN(date.getTime()) ? null : date
}

const pad = (n) => String(n).padStart(2, '0')

export function formatLocalDate(value, short = false) {
  const date = parseDate(value)
  if (!date) return '-'
  const year = date.getFullYear()
  const month = pad(date.getMonth() + 1)
  const day = pad(date.getDate())
  const hours = pad(date.getHours())
  const minutes = pad(date.getMinutes())
  const seconds = pad(date.getSeconds())
  if (short) return `${year}-${month}-${day} ${hours}:${minutes}`
  return `${year}-${month}-${day} ${hours}:${minutes}:${seconds}`
}

export default function FormattedDate({ value, short = false, className = '' }) {
  const date = parseDate(value)
  if (!date) {
    return <span className={className}>{value ? String(value) : '-'}</span>
  }
  const local = formatLocalDate(date, short)
  return (
    <span className={className} title={`UTC: ${typeof value === 'string' ? value : date.toISOString()}`}>
      {local}
    </span>
  )
}
