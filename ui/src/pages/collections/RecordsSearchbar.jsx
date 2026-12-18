import { useEffect, useMemo, useState } from 'react'
import Searchbar from '../../components/Searchbar.jsx'
import Dropdown from '../../components/Dropdown.jsx'
import { truncate } from '../../fields/utils.js'

function historyKey(collectionId) {
  return collectionId ? `pbRecordsSearchHistory_${collectionId}` : ''
}

function readHistory(key) {
  if (!key) return []
  try {
    const raw = localStorage.getItem(key)
    if (!raw) return []
    const parsed = JSON.parse(raw)
    return Array.isArray(parsed) ? parsed.filter((item) => typeof item === 'string' && item) : []
  } catch {
    return []
  }
}

export default function RecordsSearchbar({
  value = '',
  onSearch,
  collection,
  loading = false,
  disabled = false,
}) {
  const key = historyKey(collection?.id)
  const [history, setHistory] = useState(() => readHistory(key))

  useEffect(() => {
    setHistory(readHistory(key))
  }, [key])

  const saveHistory = (text) => {
    const query = String(text || '').trim()
    if (!query || !key) return
    const next = [query, ...history.filter((item) => item !== query)].slice(0, 15)
    setHistory(next)
    try {
      localStorage.setItem(key, JSON.stringify(next))
    } catch {
      // ignore storage failures
    }
  }

  const submit = (text) => {
    const query = String(text || '').trim()
    saveHistory(query)
    onSearch?.(query)
  }

  const items = useMemo(() => {
    if (!history.length) {
      return [
        { header: 'Search history' },
        { label: 'Your recent searches will show up here.', disabled: true, key: 'empty' },
      ]
    }
    return [
      { header: 'Search history' },
      ...history.map((query, index) => ({
        key: `${query}-${index}`,
        label: truncate(query, 60),
        icon: 'bi-clock-history',
        onClick: () => submit(query),
      })),
    ]
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [history, key])

  return (
    <div className="d-flex align-items-center gap-2 flex-grow-1">
      <Dropdown
        align="start"
        toggleClassName="btn btn-outline-secondary d-inline-flex align-items-center"
        button={<i className="bi bi-clock-history" aria-hidden="true" />}
        title="Search history"
        ariaLabel="Search history"
        items={items}
        disabled={disabled}
        menuClassName="nb-search-history-menu"
      />
      <Searchbar
        value={value}
        onSearch={submit}
        placeholder="Search term or filter..."
        disabled={disabled}
        loading={loading}
        className="flex-grow-1"
      />
    </div>
  )
}
