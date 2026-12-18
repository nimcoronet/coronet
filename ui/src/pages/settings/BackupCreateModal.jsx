import { useEffect, useRef, useState } from 'react'
import { pb, handleApiError, isAbort, isUnauthorized, clearAuthAndRedirect } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'
import Modal from '../../components/Modal.jsx'

const BACKUP_NAME_PATTERN = /^[a-z0-9_-]+\.zip$/

export default function BackupCreateModal({ show, onHide, onCreated }) {
  const toast = useToast()
  const [name, setName] = useState('')
  const [errors, setErrors] = useState({})
  const [submitting, setSubmitting] = useState(false)
  const timerRef = useRef(null)

  useEffect(() => {
    if (show) {
      setName('')
      setErrors({})
      setSubmitting(false)
    }
  }, [show])

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current)
    }
  }, [])

  const handleSubmit = async () => {
    if (submitting) return
    const trimmed = name.trim()
    if (trimmed && !BACKUP_NAME_PATTERN.test(trimmed)) {
      setErrors({ name: { message: 'Must be in the format [a-z0-9_-].zip' } })
      return
    }

    setSubmitting(true)
    setErrors({})
    let settled = false
    let closedOptimistically = false

    timerRef.current = setTimeout(() => {
      timerRef.current = null
      if (settled) return
      closedOptimistically = true
      toast.info(
        'The backup was started but may take a while to complete. You can come back later.',
      )
      onHide?.()
    }, 1500)

    try {
      await pb.backups.create(trimmed, { requestKey: 'backup_create' })
      settled = true
      if (timerRef.current) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
      setSubmitting(false)
      toast.success('Successfully generated new backup.')
      onCreated?.()
      onHide?.()
    } catch (err) {
      settled = true
      if (timerRef.current) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
      setSubmitting(false)
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      if (closedOptimistically) {
        toast.error(err?.response?.message || err?.message || 'Failed to start backup.')
      } else {
        handleApiError(err, toast, setErrors, 'Failed to start backup.')
      }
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
      title="Initialize new backup"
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
            className="btn btn-primary"
            onClick={handleSubmit}
            disabled={submitting}
          >
            {submitting ? (
              <>
                <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                Starting...
              </>
            ) : (
              'Start backup'
            )}
          </button>
        </>
      }
    >
      <div className="alert alert-warning small">
        <div className="d-flex gap-2">
          <i className="bi bi-exclamation-triangle-fill mt-1" aria-hidden="true" />
          <div>
            Creating a backup may temporarily degrade performance while the database is being
            archived. Files stored in S3 storage are not included in the backup.
          </div>
        </div>
      </div>
      <Field
        label="Backup name"
        name="name"
        errors={errors}
        help="Must be in the format [a-z0-9_-].zip. Leave empty to autogenerate."
      >
        <input
          type="text"
          className="form-control font-monospace"
          name="name"
          value={name}
          onChange={(event) => setName(event.target.value)}
          placeholder="Leave empty to autogenerate"
          autoComplete="off"
          disabled={submitting}
        />
      </Field>
    </Modal>
  )
}
