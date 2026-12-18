import { useEffect, useState } from 'react'
import Modal from '../../components/Modal.jsx'
import Loader from '../../components/Loader.jsx'
import CopyButton from '../../components/CopyButton.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { handleApiError, isAbort, pb } from '../../pb.js'
import { getFieldIcon } from '../../fields/icons.js'
import { getFieldType } from '../../fields/index.js'
import { downloadJson, relationExpandNames, stripExpand } from './recordsUtils.js'

export default function RecordPreviewModal({ show, onHide, collection, record }) {
  const toast = useToast()
  const [data, setData] = useState(null)
  const [loading, setLoading] = useState(false)
  const recordId = record?.id || record
  const collectionKey = collection?.id || collection?.name || ''

  useEffect(() => {
    if (!show) return undefined
    if (!collection || !recordId) {
      setData(record && typeof record === 'object' ? record : null)
      return undefined
    }
    let alive = true
    setLoading(true)
    setData(record && typeof record === 'object' && record.id ? record : null)
    const expand = relationExpandNames(collection)
    pb.collection(collection.name || collection.id)
      .getOne(recordId, { expand: expand || undefined, requestKey: null })
      .then((result) => {
        if (alive) setData(result)
      })
      .catch((err) => {
        if (!alive || isAbort(err)) return
        handleApiError(err, toast, null, 'Failed to load record.')
        onHide?.()
      })
      .finally(() => {
        if (alive) setLoading(false)
      })
    return () => {
      alive = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [show, collectionKey, recordId])

  const fields = (collection?.fields || []).filter((field) => field && field.type !== 'password')
  if (collection && !fields.some((field) => field.name === 'id') && !fields.some((field) => field.primaryKey)) {
    fields.unshift({ id: '__id', name: 'id', type: 'text', primaryKey: true, system: true })
  }

  const handleDownload = () => {
    if (!data) return
    const stripped = stripExpand(data)
    const filename = `${collection?.name || 'record'}_${data.id || recordId || 'record'}.json`
    downloadJson(filename, stripped)
  }

  return (
    <Modal
      show={show}
      onHide={onHide}
      title={
        <span className="d-inline-flex align-items-center gap-2">
          <i className={`bi ${collection?.type === 'view' ? 'bi-table' : 'bi-eye'} text-primary`} aria-hidden="true" />
          <span>{collection?.name || 'Collection'} record preview</span>
        </span>
      }
      size="lg"
      scrollable
      footer={
        <>
          <button type="button" className="btn btn-secondary" onClick={onHide}>
            Close
          </button>
          <button type="button" className="btn btn-outline-primary" onClick={handleDownload} disabled={!data}>
            <i className="bi bi-download me-1" aria-hidden="true" />
            Download JSON
          </button>
        </>
      }
    >
      {loading && !data ? (
        <Loader text="Loading record..." />
      ) : !data ? (
        <div className="text-body-secondary">No record data available.</div>
      ) : (
        <>
          <div className="d-flex justify-content-end gap-2 mb-2">
            <CopyButton
              text={() => JSON.stringify(stripExpand(data), null, 2)}
              label="Copy JSON"
              title="Copy JSON"
              className="btn btn-sm btn-outline-secondary"
            />
          </div>
          <div className="table-responsive">
            <table className="table table-sm align-middle mb-0">
              <tbody>
                {fields.map((field) => {
                  const { Cell } = getFieldType(field.type)
                  const value = data[field.name]
                  return (
                    <tr key={field.id || field.name}>
                      <th
                        scope="row"
                        className="text-body-secondary fw-normal"
                        style={{ width: '28%', verticalAlign: 'top' }}
                      >
                        <span className="d-inline-flex align-items-center gap-1">
                          <i
                            className={`bi ${field.primaryKey ? 'bi-key' : getFieldIcon(field.type)}`}
                            aria-hidden="true"
                          />
                          <span>{field.name}</span>
                        </span>
                      </th>
                      <td style={{ verticalAlign: 'top' }}>
                        <Cell
                          value={value}
                          record={data}
                          field={field}
                          collection={collection}
                          short={false}
                        />
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        </>
      )}
    </Modal>
  )
}
