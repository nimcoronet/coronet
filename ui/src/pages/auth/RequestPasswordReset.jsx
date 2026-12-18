import { useState } from 'react'
import { Link } from 'react-router-dom'
import { pb, handleApiError, isAbort } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'

export default function RequestPasswordReset() {
  const toast = useToast()
  const [email, setEmail] = useState('')
  const [errors, setErrors] = useState({})
  const [busy, setBusy] = useState(false)
  const [sent, setSent] = useState(false)

  const submit = async (event) => {
    event.preventDefault()
    setErrors({})
    setBusy(true)
    try {
      await pb
        .collection('_superusers')
        .requestPasswordReset(email.trim(), { requestKey: null })
      setSent(true)
    } catch (err) {
      if (isAbort(err)) return
      handleApiError(err, toast, setErrors, 'Failed to send password reset email.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <>
      <h2 className="h5 text-center mb-4">Forgotten superuser password</h2>

      {sent ? (
        <div className="alert alert-success" role="alert">
          <div>
            Check <strong>{email.trim()}</strong> for the recovery link!
          </div>
          <div className="mt-2">
            <Link to="/login" className="alert-link">
              Back to login
            </Link>
          </div>
        </div>
      ) : (
        <form onSubmit={submit}>
          <Field label="Email" name="email" errors={errors}>
            <input
              id="email"
              name="email"
              type="email"
              className="form-control"
              value={email}
              onChange={(event) => setEmail(event.target.value)}
              required
              autoFocus
              autoComplete="email"
              disabled={busy}
            />
          </Field>
          <button type="submit" className="btn btn-primary w-100" disabled={busy}>
            {busy ? (
              <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
            ) : (
              <i className="bi bi-envelope me-2" aria-hidden="true" />
            )}
            Send recovery link
          </button>
          <div className="text-center mt-3">
            <Link to="/login" className="small text-decoration-none">
              Back to login
            </Link>
          </div>
        </form>
      )}
    </>
  )
}
