export const SQL_HISTORY_KEY = 'pbSQLConsoleHistory'
export const SQL_HISTORY_LIMIT = 10

const DANGEROUS_KEYWORDS = [
  'ALTER ',
  'REPLACE ',
  'INSERT ',
  'CREATE ',
  'UPDATE ',
  'DELETE ',
  'DROP ',
  'DETACH ',
  'PRAGMA ',
]

export function normalizeSqlForHistory(query) {
  return String(query ?? '')
    .replace(/[\s;]+/g, '')
    .toLowerCase()
}

export function loadSqlHistory() {
  try {
    const raw = localStorage.getItem(SQL_HISTORY_KEY)
    if (!raw) return []
    const parsed = JSON.parse(raw)
    if (!Array.isArray(parsed)) return []
    return parsed.filter((item) => typeof item === 'string').slice(0, SQL_HISTORY_LIMIT)
  } catch {
    return []
  }
}

export function saveSqlHistory(history) {
  try {
    localStorage.setItem(SQL_HISTORY_KEY, JSON.stringify(history))
  } catch {
    // ignore storage failures
  }
}

export function addSqlHistory(history, query) {
  const normalized = normalizeSqlForHistory(query)
  const filtered = (history || []).filter(
    (item) => normalizeSqlForHistory(item) !== normalized,
  )
  return [query, ...filtered].slice(0, SQL_HISTORY_LIMIT)
}

export function isDangerousSqlQuery(query) {
  const normalized = `${String(query ?? '')
    .toUpperCase()
    .replace(/[\s;]/g, ' ')} `
  return DANGEROUS_KEYWORDS.some((keyword) => normalized.includes(keyword))
}

export function truncateSqlValue(value, max = 2000) {
  const text = String(value ?? '')
  if (text.length <= max) return text
  return `${text.slice(0, max)}...`
}

function csvCell(value) {
  return `"${String(value ?? '').replace(/"/g, '""')}"`
}

export function buildSqlCsv(columns, rows) {
  const lines = []
  lines.push(columns.map((column) => csvCell(column.name)).join(','))
  for (const row of rows) {
    lines.push((row || []).map((cell) => csvCell(cell ?? '')).join(','))
  }
  return lines.join('\n')
}

export function sqlExportFilename() {
  const timestamp = new Date().toISOString().replace(/[-:.]/g, '')
  return `export_${timestamp}.csv`
}
