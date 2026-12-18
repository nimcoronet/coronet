import { useEffect, useId, useRef, useState } from 'react'
import CopyButton from '../../../components/CopyButton.jsx'
import Field from '../../../components/Field.jsx'
import Modal from '../../../components/Modal.jsx'

export default function ConfirmNameModal({
  show,
  title,
  message,
  confirmLabel = 'Delete',
  danger = true,
  expectedName = '',
  busy = false,
  onConfirm,
  onHide,
}) {
  const [value, setValue] = useState('')
  const inputRef = useRef(null)
  const inputId = useId()

  useEffect(() => {
    if (!show) return undefined
    setValue('')
    const timer = window.setTimeout(() => inputRef.current?.focus(), 250)
    return () => window.clearTimeout(timer)
  }, [show, expectedName])

  const matches = expectedName !== '' && value === expectedName

  const handleHide = () => {
    if (!busy) onHide?.()
  }

  const handleConfirm = () => {
    if (matches && !busy) onConfirm?.()
  }

  const footer = (
    <>
      <button type="button" className="btn btn-secondary" onClick={handleHide} disabled={busy}>
        Cancel
      </button>
      <button
        type="button"
        className={`btn ${danger ? 'btn-danger' : 'btn-primary'}`}
        onClick={handleConfirm}
        disabled={!matches || busy}
      >
        {busy && <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />}
        {confirmLabel}
      </button>
    </>
  )

  return (
    <Modal
      show={show}
      onHide={handleHide}
      title={title}
      backdrop="static"
      keyboard={false}
      footer={footer}
    >
      <div className="mb-3">{message}</div>
      <div className="d-flex align-items-center gap-2 mb-3">
        <code className="fs-6">{expectedName}</code>
        <CopyButton text={expectedName} title="Copy collection name" />
      </div>
      <Field
        id={inputId}
        label={`Type "${expectedName}" to confirm`}
        name="confirm_collection_name"
        className="mb-0"
      >
        <input
          ref={inputRef}
          type="text"
          id={inputId}
          className="form-control"
          value={value}
          onChange={(event) => setValue(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === 'Enter') {
              event.preventDefault()
              handleConfirm()
            }
          }}
          autoComplete="off"
          spellCheck={false}
          disabled={busy}
        />
      </Field>
    </Modal>
  )
}
