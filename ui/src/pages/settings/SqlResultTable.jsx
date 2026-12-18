import { useEffect, useMemo, useState } from 'react'
import SortHeader from '../../components/SortHeader.jsx'
import { downloadBlob } from './settingsCommon.jsx'
import {
  truncateSqlValue,
  buildSqlCsv,
  sqlExportFilename,
} from './sqlUtils.js'

export default function SqlResultTable({ result }) {
  const [sort, setSort] = useState(null)
  const [maxRows, setMaxRows] = useState(250)

  useEffect(() => {
    setSort(null)
    setMaxRows(250)
  }, [result])

  const columns = Array.isArray(result?.columns) ? result.columns : []
  const rows = Array.isArray(result?.rows) ? result.rows : []

  const sortedRows = useMemo(() => {
    if (!sort) return rows
    const dir = sort.dir === 'desc' ? -1 : 1
    const index = sort.index
    return rows
      .map((row, originalIndex) => ({ row, originalIndex }))
      .sort((a, b) => {
        const aValue = a.row?.[index]
        const bValue = b.row?.[index]
        const aNull = aValue === null || aValue === undefined
        const bNull = bValue === null || bValue === undefined
        let comparison = 0
        if (aNull && bNull) comparison = 0
        else if (aNull) comparison = -1 * dir
        else if (bNull) comparison = 1 * dir
        else comparison = String(aValue).localeCompare(String(bValue)) * dir
        return comparison || a.originalIndex - b.originalIndex
      })
      .map((item) => item.row)
  }, [rows, sort])

  const execTime = result?.execTime ?? 0

  if (!columns.length) {
    return (
      <div className="card">
        <div className="card-body">
          <div className="alert alert-success mb-0">
            <div>Query executed successfully!</div>
            {result?.affectedRows ? <div>Affected rows: {result.affectedRows}</div> : null}
          </div>
        </div>
        <div className="card-footer small text-body-secondary">Time: {execTime}ms</div>
      </div>
    )
  }

  const displayedRows = sortedRows.slice(0, maxRows)
  const remaining = sortedRows.length - displayedRows.length

  const handleExportCsv = () => {
    const csv = buildSqlCsv(columns, sortedRows)
    downloadBlob(
      sqlExportFilename(),
      new Blob([csv], { type: 'text/csv;charset=utf-8' }),
    )
  }

  return (
    <div className="card">
      <div className="table-responsive nb-sql-result">
        <table className="table table-sm table-striped table-hover align-top mb-0">
          <thead>
            <tr>
              {columns.map((column, index) => {
                const sortValue = sort
                  ? `${sort.dir === 'desc' ? '-' : ''}${sort.index}`
                  : ''
                return (
                  <SortHeader
                    key={`${column.name}-${index}`}
                    field={String(index)}
                    sort={sortValue}
                    onSort={(value) => {
                      const desc = value.startsWith('-')
                      setSort({
                        index: Number(value.replace('-', '')),
                        dir: desc ? 'desc' : 'asc',
                      })
                    }}
                  >
                    <span
                      className="font-monospace"
                      title={`${column.name}${column.type ? ` (${column.type})` : ''}${
                        column.nullable ? ' nullable' : ''
                      }`}
                    >
                      {column.name}
                    </span>
                  </SortHeader>
                )
              })}
            </tr>
          </thead>
          <tbody>
            {displayedRows.length === 0 ? (
              <tr>
                <td colSpan={columns.length} className="text-center text-body-secondary py-4">
                  No rows found.
                </td>
              </tr>
            ) : (
              displayedRows.map((row, rowIndex) => (
                <tr key={rowIndex}>
                  {columns.map((column, columnIndex) => {
                    const value = row?.[columnIndex]
                    const isNull = value === null || value === undefined
                    return (
                      <td key={`${rowIndex}-${columnIndex}`} className="nb-sql-cell">
                        {isNull ? (
                          <span className="text-body-secondary fst-italic">NULL</span>
                        ) : (
                          truncateSqlValue(value, 2000)
                        )}
                      </td>
                    )
                  })}
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>

      {remaining > 0 ? (
        <div className="card-body py-2 text-center border-top">
          <button
            type="button"
            className="btn btn-sm btn-outline-primary"
            onClick={() => setMaxRows(sortedRows.length)}
          >
            Load remaining ({remaining})
          </button>
        </div>
      ) : null}

      <div className="card-footer d-flex align-items-center justify-content-between gap-2 flex-wrap small text-body-secondary">
        <span>Time: {execTime}ms</span>
        <span>
          Rows: {sortedRows.length}{' '}
          <button
            type="button"
            className="btn btn-link btn-sm p-0 align-baseline"
            onClick={handleExportCsv}
          >
            (Export as CSV)
          </button>
        </span>
      </div>
    </div>
  )
}
