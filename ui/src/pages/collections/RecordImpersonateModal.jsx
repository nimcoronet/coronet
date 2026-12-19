import { useEffect, useState } from 'react'
import Modal from '../../components/Modal.jsx'
import Field from '../../components/Field.jsx'
import CopyButton from '../../components/CopyButton.jsx'
import CodeBlock from '../../components/CodeBlock.jsx'
import Tabs from '../../components/Tabs.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { handleApiError, pb } from '../../pb.js'

function getApiExampleURL() {
  let url = pb.baseURL || ''
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    url = window.location.href
    const start = url.indexOf('/_/')
    if (start >= 0) {
      url = url.substring(0, start)
    } else {
      url = window.location.origin
    }
  }
  return url.replace('//localhost', '//127.0.0.1')
}

export default function RecordImpersonateModal({ show, onHide, collection, record }) {
  const toast = useToast()
  const [duration, setDuration] = useState('')
  const [loading, setLoading] = useState(false)
  const [token, setToken] = useState('')
  const [codeTab, setCodeTab] = useState('js')

  useEffect(() => {
    if (show) {
      setToken('')
      setDuration('')
      setCodeTab('js')
    }
  }, [show, record?.id])

  const targetLabel = record?.email || record?.id || 'record'
  const defaultDuration = collection?.authToken?.duration

  const generate = async () => {
    if (!collection || !record?.id) return
    setLoading(true)
    try {
      const trimmed = String(duration).trim()
      const seconds = trimmed === '' ? undefined : Number(trimmed)
      if (seconds !== undefined && (Number.isNaN(seconds) || seconds < 0)) {
        toast.error('Token duration must be a non-negative number.')
        return
      }
      const client = await pb
        .collection(collection.name || collection.id)
        .impersonate(record.id, seconds, { requestKey: null })
      const newToken = client?.authStore?.token || ''
      if (!newToken) throw new Error('Failed to generate token.')
      setToken(newToken)
      toast.success('Auth token generated.')
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to generate auth token.')
    } finally {
      setLoading(false)
    }
  }

  const baseURL = getApiExampleURL()
  const jsCode = `import PocketBase from 'pocketbase';

const pb = new PocketBase('${baseURL}');

// load the token into the store
const token = '...';
pb.authStore.save(token, null);`
  const dartCode = `import 'package:pocketbase/pocketbase.dart';

final pb = PocketBase('${baseURL}');

// load the token into the store
final token = '...';
pb.authStore.save(token, null);`

  const resetToken = () => {
    setToken('')
    setCodeTab('js')
  }

  return (
    <Modal
      show={show}
      onHide={onHide}
      title={`Generate nonrenewable auth token for ${targetLabel}`}
      size="lg"
      footer={
        <>
          <button type="button" className="btn btn-secondary" onClick={onHide} disabled={loading}>
            Close
          </button>
          {token ? (
            <button
              type="button"
              className="btn btn-outline-primary"
              onClick={resetToken}
              disabled={loading}
            >
              Generate new one
            </button>
          ) : (
            <button type="button" className="btn btn-primary" onClick={generate} disabled={loading}>
              {loading && <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />}
              Generate token
            </button>
          )}
        </>
      }
    >
      {token ? (
        <>
          <div className="alert alert-success d-flex align-items-start justify-content-between gap-2">
            <code className="text-break small">{token}</code>
            <CopyButton text={token} title="Copy token" className="btn btn-sm btn-outline-success" />
          </div>
          <div className="mb-2">
            <Tabs
              tabs={[
                { key: 'js', label: 'JS SDK' },
                { key: 'dart', label: 'Dart SDK' },
              ]}
              active={codeTab}
              onChange={setCodeTab}
              className="mb-2"
            />
            <CodeBlock
              code={codeTab === 'dart' ? dartCode : jsCode}
              language={codeTab === 'dart' ? 'dart' : 'js'}
            />
          </div>
        </>
      ) : (
        <>
          <Field
            label="Token duration (in seconds)"
            name="duration"
            help={
              defaultDuration
                ? `Leave empty to use the collection default (${defaultDuration}s).`
                : 'Leave empty to use the collection default duration.'
            }
          >
            <input
              type="number"
              className="form-control"
              min="0"
              step="1"
              value={duration}
              onChange={(event) => setDuration(event.target.value)}
              placeholder={defaultDuration ? `Default (${defaultDuration}s)` : 'Default duration'}
            />
          </Field>
          <p className="small text-body-secondary mb-0">
            The nonrenewable token can be used to impersonate the selected auth record. It will not be
            refreshed and expires after the specified duration.
          </p>
        </>
      )}
    </Modal>
  )
}
