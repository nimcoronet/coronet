import { useEffect, useRef, useState } from 'react'
import { pb, handleApiError, isAbort, isUnauthorized, clearAuthAndRedirect } from '../../pb.js'
import { useApp } from '../../store/AppContext.jsx'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'
import Modal from '../../components/Modal.jsx'

const EMAIL_TEMPLATES = [
  { value: 'verification', label: 'Verification' },
  { value: 'password-reset', label: 'Password reset' },
  { value: 'email-change', label: 'Confirm email change' },
  { value: 'otp', label: 'OTP' },
  { value: 'login-alert', label: 'Login alert' },
]

export default function MailTestModal({ show, onHide }) {
  const { superuser } = useApp()
  const toast = useToast()
  const [collections, setCollections] = useState([])
  const [loadingCollections, setLoadingCollections] = useState(false)
  const [collection, setCollection] = useState('')
  const [template, setTemplate] = useState('verification')
  const [email, setEmail] = useState('')
  const [errors, setErrors] = useState({})
  const [sending, setSending] = useState(false)
  const timerRef = useRef(null)

  useEffect(() => {
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current)
      pb.cancelRequest('email_test_request')
    }
  }, [])

  useEffect(() => {
    if (!show) return undefined
    let active = true
    setTemplate('verification')
    setCollection('')
    setErrors({})
    setSending(false)
    let storedEmail = ''
    try {
      storedEmail = localStorage.getItem('pbLastTestEmail') || ''
    } catch {
      // ignore storage failures
    }
    setEmail(storedEmail || superuser?.email || '')
    setLoadingCollections(true)
    setCollections([])

    ;(async () => {
      try {
        const list = await pb.collections.getFullList({ requestKey: 'mailTestCollections' })
        if (!active) return
        const authCollections = (list || []).filter((item) => item?.type === 'auth')
        const visible = authCollections.filter(
          (item) => !item.system && !String(item.name || '').startsWith('_'),
        )
        const candidates = (visible.length ? visible : authCollections).sort((a, b) =>
          String(a.name || '').localeCompare(String(b.name || '')),
        )
        setCollections(candidates)
        if (candidates.length) {
          setCollection(candidates[0].id || candidates[0].name)
        }
      } catch (err) {
        if (!active || isAbort(err)) return
        if (isUnauthorized(err)) {
          clearAuthAndRedirect()
          return
        }
        handleApiError(err, toast, setErrors, 'Failed to load auth collections.')
      } finally {
        if (active) setLoadingCollections(false)
      }
    })()

    return () => {
      active = false
      pb.cancelRequest('mailTestCollections')
    }
  }, [show, superuser?.email, toast])

  const canSend =
    !!email.trim() && !!template && !!collection && !sending && !loadingCollections

  const handleSubmit = async () => {
    if (!canSend) return
    const targetEmail = email.trim()
    setSending(true)
    setErrors({})

    try {
      if (targetEmail !== (superuser?.email || '')) {
        localStorage.setItem('pbLastTestEmail', targetEmail)
      } else {
        localStorage.removeItem('pbLastTestEmail')
      }
    } catch {
      // ignore storage failures
    }

    timerRef.current = setTimeout(() => {
      timerRef.current = null
      pb.cancelRequest('email_test_request')
      setSending(false)
      toast.error('Test email send timeout.')
      onHide?.()
    }, 15000)

    try {
      await pb.settings.testEmail(collection, targetEmail, template, {
        requestKey: 'email_test_request',
      })
      if (timerRef.current) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
      setSending(false)
      toast.success('Successfully sent test email.')
      onHide?.()
    } catch (err) {
      if (timerRef.current) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
      setSending(false)
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      handleApiError(err, toast, setErrors, 'Failed to send test email.')
    }
  }

  const handleHide = () => {
    if (sending) return
    onHide?.()
  }

  return (
    <Modal
      show={show}
      onHide={handleHide}
      title="Send test email"
      footer={
        <>
          <button
            type="button"
            className="btn btn-outline-secondary"
            onClick={handleHide}
            disabled={sending}
          >
            Cancel
          </button>
          <button
            type="submit"
            form="mail-test-form"
            className="btn btn-primary"
            disabled={!canSend}
          >
            {sending ? (
              <>
                <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                Sending...
              </>
            ) : (
              'Send'
            )}
          </button>
        </>
      }
    >
      <form
        id="mail-test-form"
        noValidate
        onSubmit={(event) => {
          event.preventDefault()
          handleSubmit()
        }}
      >
        <Field name="template" errors={errors} className="mb-3">
          <fieldset>
            <legend className="form-label fs-6 mb-2">Email template</legend>
            <div className="d-flex flex-column gap-1">
              {EMAIL_TEMPLATES.map((item) => (
                <div className="form-check" key={item.value}>
                  <input
                    className="form-check-input"
                    type="radio"
                    name="template"
                    id={`mail-test-template-${item.value}`}
                    value={item.value}
                    checked={template === item.value}
                    onChange={() => setTemplate(item.value)}
                    disabled={sending}
                  />
                  <label
                    className="form-check-label"
                    htmlFor={`mail-test-template-${item.value}`}
                  >
                    {item.label}
                  </label>
                </div>
              ))}
            </div>
          </fieldset>
        </Field>

        <Field label="Auth collection" name="collection" errors={errors}>
          <select
            className="form-select"
            name="collection"
            value={collection}
            onChange={(event) => setCollection(event.target.value)}
            disabled={loadingCollections || sending}
            required
          >
            <option value="">
              {loadingCollections ? 'Loading auth collections...' : 'Select auth collection'}
            </option>
            {collections.map((item) => (
              <option key={item.id || item.name} value={item.id || item.name}>
                {item.name}
              </option>
            ))}
          </select>
        </Field>
        {!loadingCollections && collections.length === 0 ? (
          <div className="alert alert-warning py-2 px-3 small">
            No auth collections were found. Create an auth collection first to send a test email.
          </div>
        ) : null}

        <Field
          label="To email address"
          name="email"
          errors={errors}
          help="The test email is sent using the currently saved mail settings."
        >
          <input
            type="email"
            className="form-control"
            name="email"
            value={email}
            onChange={(event) => setEmail(event.target.value)}
            autoComplete="off"
            required
            disabled={sending}
          />
        </Field>
      </form>
    </Modal>
  )
}
