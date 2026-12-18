import { useEffect, useRef, useState } from 'react'
import Modal from '../../components/Modal.jsx'
import Loader from '../../components/Loader.jsx'
import FormattedDate from '../../components/FormattedDate.jsx'
import CodeBlock from '../../components/CodeBlock.jsx'
import EmptyState from '../../components/EmptyState.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { pb, handleApiError } from '../../pb.js'
import {
  displayValue,
  formatExecTime,
  formatLogFilename,
  getLogLevelInfo,
  orderedDataKeys,
} from './logUtils.js'

async function writeClipboard(text) {
  if (navigator.clipboard?.writeText) {
    await navigator.clipboard.writeText(text)
    return
  }
  const textarea = document.createElement('textarea')
  textarea.value = text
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

function downloadLog(log) {
  try {
    const blob = new Blob([JSON.stringify(log, null, 2)], { type: 'application/json' })
    const url = URL.createObjectURL(blob)
    const link = document.createElement('a')
    link.href = url
    link.download = formatLogFilename(log)
    document.body.appendChild(link)
    link.click()
    link.remove()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  } catch {
    // ignore download failures
  }
}

function DataValue({ dataKey, value }) {
  if (value === undefined || value === null || value === '') {
    return <span className="text-body-secondary fst-italic">N/A</span>
  }
  if (typeof value === 'object') {
    return (
      <pre className="mb-0 small bg-body-tertiary border rounded p-2" style={{ whiteSpace: 'pre-wrap' }}>
        {JSON.stringify(value, null, 2)}
      </pre>
    )
  }
  const text =
    dataKey === 'execTime'
      ? formatExecTime(value)
      : displayValue(value, 1000)
  const cls =
    dataKey === 'error' ? 'text-danger' : dataKey === 'details' ? 'text-warning-emphasis' : ''
  return (
    <span className={`text-break font-monospace small ${cls}`} style={{ whiteSpace: 'pre-wrap' }}>
      {text}
    </span>
  )
}

export default function LogDetailModal({ logId, onHide }) {
  const toast = useToast()
  const [log, setLog] = useState(null)
  const [loading, setLoading] = useState(false)
  const onHideRef = useRef(onHide)
  onHideRef.current = onHide

  useEffect(() => {
    if (!logId) {
      setLog(null)
      setLoading(false)
      return undefined
    }
    let cancelled = false
    setLog(null)
    setLoading(true)
    pb.logs
      .getOne(logId, { requestKey: null })
      .then((result) => {
        if (cancelled) return
        setLog(result)
        setLoading(false)
      })
      .catch((err) => {
        if (cancelled) return
        setLoading(false)
        handleApiError(err, toast)
        onHideRef.current?.()
      })
    return () => {
      cancelled = true
    }
  }, [logId, toast])

  const copyJson = async () => {
    if (!log) return
    try {
      await writeClipboard(JSON.stringify(log, null, 2))
      toast.success('Log copied to clipboard!')
    } catch {
      toast.error('Failed to copy log to clipboard.')
    }
  }

  const data = log?.data && typeof log.data === 'object' ? log.data : {}
  const dataKeys = orderedDataKeys(data)

  const footer = (
    <>
      <button type="button" className="btn btn-outline-secondary" onClick={() => onHide?.()}>
        Close
      </button>
      {log && (
        <button type="button" className="btn btn-primary" onClick={() => downloadLog(log)}>
          <i className="bi bi-download me-1" aria-hidden="true" />
          Download JSON
        </button>
      )}
    </>
  )

  return (
    <Modal show={Boolean(logId)} onHide={onHide} title="Log details" size="lg" scrollable footer={footer}>
      {loading && <Loader text="Loading log details..." />}

      {!loading && !log && (
        <EmptyState icon="bi-journal-x" title="Log not found." message="The requested log entry could not be loaded." />
      )}

      {!loading && log && (
        <div className="d-flex flex-column gap-3">
          <div className="d-flex justify-content-end">
            <button type="button" className="btn btn-sm btn-outline-secondary" onClick={copyJson}>
              <i className="bi bi-clipboard me-1" aria-hidden="true" />
              Copy JSON
            </button>
          </div>

          <dl className="row mb-0 small gy-2">
            <dt className="col-sm-3 text-body-secondary fw-normal">id</dt>
            <dd className="col-sm-9 mb-0 font-monospace text-break">{log.id}</dd>

            <dt className="col-sm-3 text-body-secondary fw-normal">level</dt>
            <dd className="col-sm-9 mb-0">
              <span className={`badge ${getLogLevelInfo(log.level).badge}`}>
                {getLogLevelInfo(log.level).label} ({log.level})
              </span>
            </dd>

            <dt className="col-sm-3 text-body-secondary fw-normal">created</dt>
            <dd className="col-sm-9 mb-0">
              <FormattedDate value={log.created} />
            </dd>

            <dt className="col-sm-3 text-body-secondary fw-normal">message</dt>
            <dd className="col-sm-9 mb-0 text-break" style={{ whiteSpace: 'pre-wrap' }}>
              {displayValue(log.message, 1000)}
            </dd>

            {dataKeys.map((key) => (
              <FragmentRow key={key} dataKey={key} value={data[key]} />
            ))}
          </dl>

          <div>
            <div className="small fw-semibold mb-1">data (pretty JSON)</div>
            <CodeBlock code={log.data ?? {}} />
          </div>
        </div>
      )}
    </Modal>
  )
}

function FragmentRow({ dataKey, value }) {
  return (
    <>
      <dt className="col-sm-3 text-body-secondary fw-normal font-monospace text-break">
        data.{dataKey}
      </dt>
      <dd className="col-sm-9 mb-0">
        <DataValue dataKey={dataKey} value={value} />
      </dd>
    </>
  )
}
