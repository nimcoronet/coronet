import { useEffect, useRef, useState } from 'react'
import {
  pb,
  handleApiError,
  formatApiError,
  isAbort,
  isUnauthorized,
  clearAuthAndRedirect,
} from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import CopyButton from '../../components/CopyButton.jsx'
import Field from '../../components/Field.jsx'
import Modal from '../../components/Modal.jsx'

export default function BackupRestoreModal({ show, backupKey, onHide }) {
  const toast = useToast()
  const [confirmText, setConfirmText] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [errorMessage, setErrorMessage] = useState('')
  const timerRef = useRef(null)

  useEffect(() => {
    if (show) {
      setConfirmText('')
      setSubmitting(false)
      setErrorMessage('')
    }
  }, [show, backupKey])

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current)
    }
  }, [])

  const matches = !!backupKey && confirmText === backupKey

  const handleRestore = async () => {
    if (!matches || submitting) return
    setSubmitting(true)
    setErrorMessage('')
    try {
      await pb.backups.restore(backupKey, { requestKey: 'backup_restore' })
      toast.success('Backup restore started. Reloading...')
      timerRef.current = setTimeout(() => {
        timerRef.current = null
        window.location.reload()
      }, 2000)
    } catch (err) {
      setSubmitting(false)
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      setErrorMessage(formatApiError(err, 'Failed to restore backup.'))
      handleApiError(err, toast, null, 'Failed to restore backup.')
    }
  }

  const handleHide = () => {
    if (submitting) return
    onHide?.()
  }

  return (
    <Modal
      show={show}
      onHide={handleHide}
      title={backupKey ? `Restore ${backupKey}` : 'Restore backup'}
      backdrop="static"
      keyboard={false}
      footer={
        <>
          <button
            type="button"
            className="btn btn-outline-secondary"
            onClick={handleHide}
            disabled={submitting}
          >
            Cancel
          </button>
          <button
            type="button"
            className="btn btn-danger"
            onClick={handleRestore}
            disabled={!matches || submitting}
          >
            {submitting ? (
              <>
                <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                Restoring...
              </>
            ) : (
              'Restore backup'
            )}
          </button>
        </>
      }
    >
      <div className="alert alert-danger small">
        <h6 className="alert-heading">
          <i className="bi bi-exclamation-octagon-fill me-1" aria-hidden="true" />
          Important restore warnings
        </h6>
        <ul className="mb-2 ps-3">
          <li>Only restore backups from sources that you fully trust.</li>
          <li>Backup restore is currently supported only on UNIX systems (Linux/macOS).</li>
          <li>
            Restoring replaces the entire <code>pb_data</code> directory, including application
            settings, users, superusers and all collections and records.
          </li>
          <li>
            If the backup is invalid or the restore fails, the application may become unusable.
            Keep another recent backup before proceeding.
          </li>
        </ul>
        <div className="fw-semibold mb-1">The restore process will:</div>
        <ol className="mb-0 ps-3">
          <li>Replace the current pb_data with the backup data</li>
          <li>Restart the application</li>
          <li>Run any pending database migrations</li>
          <li>Re-initialize the server</li>
        </ol>
      </div>

      {errorMessage ? (
        <div className="alert alert-danger small">
          <pre className="mb-0" style={{ whiteSpace: 'pre-wrap' }}>
            {errorMessage}
          </pre>
        </div>
      ) : null}

      <Field
        label="Type the backup name to confirm"
        name="confirm"
        labelExtra={<CopyButton text={backupKey || ''} title="Copy backup name" />}
        help={`Type "${backupKey || ''}" exactly to enable the restore button.`}
      >
        <input
          type="text"
          className="form-control font-monospace"
          value={confirmText}
          onChange={(event) => setConfirmText(event.target.value)}
          placeholder={backupKey || ''}
          autoComplete="off"
          spellCheck={false}
          disabled={submitting}
          aria-label="Confirm backup name"
        />
      </Field>
    </Modal>
  )
}
