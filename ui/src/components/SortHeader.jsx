export default function SortHeader({
  field,
  label,
  sort = '',
  onSort,
  children,
  className = '',
  ...rest
}) {
  const isAsc = sort === field
  const isDesc = sort === `-${field}`
  const active = isAsc || isDesc
  const next = isDesc ? field : `-${field}`

  const toggle = () => onSort?.(next)

  return (
    <th
      className={`nb-sort-th ${active ? 'sort-active' : ''} ${className}`}
      onClick={toggle}
      onKeyDown={(event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault()
          toggle()
        }
      }}
      tabIndex={0}
      title="Toggle sort"
      aria-sort={isAsc ? 'ascending' : isDesc ? 'descending' : 'none'}
      {...rest}
    >
      {children ?? label ?? field}
      <i
        className={`bi ${
          isAsc ? 'bi-caret-up-fill' : isDesc ? 'bi-caret-down-fill' : 'bi-arrow-down-up'
        } nb-sort-icon`}
        aria-hidden="true"
      />
    </th>
  )
}
