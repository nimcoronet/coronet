import { useEffect, useId, useState } from 'react'
import Field from '../../../components/Field.jsx'
import Modal from '../../../components/Modal.jsx'
import { useToast } from '../../../components/Toasts.jsx'
import { handleApiError, isAbort, pb } from '../../../pb.js'

const MAX_DURATION = 15777000

const EMPTY_FORM = {
  clientId: '',
  teamId: '',
  keyId: '',
  privateKey: '',
  duration: MAX_DURATION,
}

export default function AppleSecretModal({ show, onHide, onGenerate }) {
  const toast = useToast()
  const formId = useId()
  const [form, setForm] = useState(EMPTY_FORM)
  const [errors, setErrors] = useState({})
  const [submitting, setSubmitting] = useState(false)

  useEffect(() => {
    if (!show) return
    setForm({ ...EMPTY_FORM })
    setErrors({})
    setSubmitting(false)
  }, [show])

  const update = (key, value) => {
    setForm((prev) => ({ ...prev, [key]: value }))
    setErrors((prev) => {
      if (!prev || !prev[key]) return prev
      const next = { ...prev }
      delete next[key]
      return next
    })
  }

  const handleSubmit = async (event) => {
    event?.preventDefault?.()
    if (submitting) return
    setSubmitting(true)
    setErrors({})
    const duration = Number(form.duration)
    try {
      const result = await pb.settings.generateAppleClientSecret(
        form.clientId,
        form.teamId,
        form.keyId,
        String(form.privateKey || '').trim(),
        Number.isFinite(duration) ? duration : 0,
        { requestKey: 'apple_generate_client_secret' },
      )
      const secret = result?.secret || ''
      setSubmitting(false)
      toast.success('Successfully generated client secret.')
      onGenerate?.(secret)
      onHide?.()
    } catch (err) {
      setSubmitting(false)
      if (isAbort(err)) return
      handleApiError(err, toast, setErrors, 'Failed to generate client secret.')
    }
  }

  const requestClose = () => {
    if (!submitting) onHide?.()
  }

  return (
    <Modal
      show={show}
      onHide={requestClose}
      title="Generate Apple client secret"
      size="lg"
      footer={
        <>
          <button
            type="button"
            className="btn btn-secondary me-auto"
            onClick={requestClose}
            disabled={submitting}
          >
            Close
          </button>
          <button type="submit" form={formId} className="btn btn-primary" disabled={submitting}>
            {submitting ? (
              <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
            ) : (
              <i className="bi bi-key me-1" aria-hidden="true" />
            )}
            Generate secret
          </button>
        </>
      }
    >
      <form id={formId} onSubmit={handleSubmit}>
        <div className="row g-3">
          <div className="col-md-6">
            <Field label="Client ID" name="clientId" errors={errors} className="mb-0">
              <input
                type="text"
                name="clientId"
                className="form-control"
                value={form.clientId}
                onChange={(event) => update('clientId', event.target.value)}
                required
                autoComplete="off"
                spellCheck={false}
              />
            </Field>
          </div>
          <div className="col-md-6">
            <Field label="Team ID" name="teamId" errors={errors} className="mb-0">
              <input
                type="text"
                name="teamId"
                className="form-control"
                value={form.teamId}
                onChange={(event) => update('teamId', event.target.value)}
                required
                autoComplete="off"
                spellCheck={false}
              />
            </Field>
          </div>
          <div className="col-md-6">
            <Field label="Key ID" name="keyId" errors={errors} className="mb-0">
              <input
                type="text"
                name="keyId"
                className="form-control"
                value={form.keyId}
                onChange={(event) => update('keyId', event.target.value)}
                required
                autoComplete="off"
                spellCheck={false}
              />
            </Field>
          </div>
          <div className="col-md-6">
            <Field
              label="Duration (in seconds)"
              name="duration"
              errors={errors}
              className="mb-0"
              help={`Max ${MAX_DURATION} seconds (~${Math.floor(
                MAX_DURATION / (60 * 60 * 24 * 30),
              )} months).`}
            >
              <input
                type="number"
                name="duration"
                className="form-control"
                min={0}
                max={MAX_DURATION}
                step={1}
                value={form.duration}
                onChange={(event) =>
                  update(
                    'duration',
                    event.target.value === '' ? '' : Number(event.target.value),
                  )
                }
                required
              />
            </Field>
          </div>
          <div className="col-12">
            <Field
              label="Private key"
              name="privateKey"
              errors={errors}
              className="mb-0"
              help="The key is not stored on the server and it is used only for generating the signed JWT."
            >
              <textarea
                name="privateKey"
                className="form-control font-monospace"
                rows={8}
                value={form.privateKey}
                onChange={(event) => update('privateKey', event.target.value)}
                placeholder={'-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----'}
                required
                spellCheck={false}
              />
            </Field>
          </div>
        </div>
      </form>
    </Modal>
  )
}
