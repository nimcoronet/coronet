import { useEffect, useMemo, useState } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import PocketBase, { getTokenPayload } from 'pocketbase'
import { handleApiError, isAbort } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'

export default function ConfirmEmailChange() {
  const { token } = useParams()
  const navigate = useNavigate()
  const toast = useToast()

  const payload = useMemo(() => {
    try {
      const data = getTokenPayload(token)
      if (!data || !data.newEmail || !data.collectionId) return null
      return data
    } catch {
      return null
    }
  }, [token])

  // Separate client so confirming doesn't touch the superuser auth store.
  const client = useMemo(
    () => new PocketBase(import.meta.env.VITE_BACKEND_URL || '../'),
    [],
  )

  const [password, setPassword] = useState('')
  const [showPassword, setShowPassword] = useState(false)
  const [errors, setErrors] = useState({})
  const [busy, setBusy] = useState(false)
  const [done, setDone] = useState(false)

  useEffect(() => {
    if (!payload) {
      toast.error('Invalid or expired email change token.')
      navigate('/', { replace: true })
    }
  }, [payload, navigate, toast])

  if (!payload) return null

  const submit = async (event) => {
    event.preventDefault()
    setErrors({})
    setBusy(true)
    try {
      await client
        .collection(payload.collectionId)
        .confirmEmailChange(token, password, { requestKey: null })
      setDone(true)
    } catch (err) {
      if (isAbort(err)) return
      handleApiError(err, toast, setErrors, 'Failed to confirm email change.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <>
      <h2 className="h5 text-center mb-4">Confirm email change</h2>

      {done ? (
        <div className="alert alert-success mb-0" role="alert">
          <div className="fw-semibold">The email was successfully changed.</div>
          <div className="small mt-1">
            You can go back and sign in with your new email address.
          </div>
        </div>
      ) : (
        <>
          <p className="small text-body-secondary">
            Type your password to confirm changing your email address to{' '}
            <strong>{payload.newEmail}</strong>:
          </p>
          <form onSubmit={submit}>
            <Field label="Password" name="password" errors={errors}>
              <div className="input-group">
                <input
                  id="password_confirm"
                  name="password"
                  type={showPassword ? 'text' : 'password'}
                  className="form-control"
                  value={password}
                  onChange={(event) => setPassword(event.target.value)}
                  required
                  autoFocus
                  autoComplete="current-password"
                  disabled={busy}
                />
                <button
                  type="button"
                  className="btn btn-outline-secondary"
                  onClick={() => setShowPassword((value) => !value)}
                  title={showPassword ? 'Hide password' : 'Show password'}
                  aria-label={showPassword ? 'Hide password' : 'Show password'}
                  disabled={busy}
                >
                  <i
                    className={`bi ${showPassword ? 'bi-eye-slash' : 'bi-eye'}`}
                    aria-hidden="true"
                  />
                </button>
              </div>
            </Field>

            <button type="submit" className="btn btn-primary w-100" disabled={busy}>
              {busy ? (
                <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
              ) : null}
              Confirm new email
            </button>
          </form>
        </>
      )}
    </>
  )
}
