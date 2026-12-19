import { useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import { getTokenPayload, isTokenExpired } from 'pocketbase'
import { pb, handleApiError, isAbort } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import { useConfirm } from '../../components/Confirm.jsx'
import Field from '../../components/Field.jsx'

export default function Installer() {
  const { token } = useParams()
  const navigate = useNavigate()
  const toast = useToast()
  const confirm = useConfirm()

  const payload = useMemo(() => {
    try {
      const data = getTokenPayload(token)
      if (!data || data.type !== 'auth' || isTokenExpired(token)) return null
      return data
    } catch {
      return null
    }
  }, [token])

  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [passwordConfirm, setPasswordConfirm] = useState('')
  const [showPassword, setShowPassword] = useState(false)
  const [showConfirm, setShowConfirm] = useState(false)
  const [errors, setErrors] = useState({})
  const [busy, setBusy] = useState(false)
  const fileInputRef = useRef(null)

  useEffect(() => {
    if (!payload) {
      toast.error('The installer token is invalid or has expired.')
      navigate('/', { replace: true })
    }
  }, [payload, navigate, toast])

  if (!payload) return null

  const submit = async (event) => {
    event.preventDefault()
    setErrors({})
    setBusy(true)
    try {
      await pb.collection('_superusers').create(
        { email: email.trim(), password, passwordConfirm },
        { headers: { Authorization: token }, requestKey: null },
      )
      await pb.collection('_superusers').authWithPassword(email.trim(), password, {
        requestKey: null,
      })
      navigate('/', { replace: true })
    } catch (err) {
      if (isAbort(err)) return
      handleApiError(err, toast, setErrors, 'Failed to create superuser.')
    } finally {
      setBusy(false)
    }
  }

  const handleBackupFile = async (event) => {
    const file = event.target.files?.[0]
    event.target.value = ''
    if (!file || busy) return

    const ok = await confirm(
      `Do you really want to upload and initialize "${file.name}"?`,
      { yesText: 'Yes', danger: true },
    )
    if (!ok || !payload) return

    setBusy(true)
    try {
      await pb.backups.upload({ file }, { headers: { Authorization: token }, requestKey: null })
      await pb.backups.restore(file.name, {
        headers: { Authorization: token },
        requestKey: null,
      })
      toast.info('Please wait while extracting the uploaded archive!')
      window.setTimeout(() => {
        window.location.hash = '#/'
      }, 3000)
    } catch (err) {
      if (isAbort(err)) return
      handleApiError(err, toast, null, 'Failed to initialize from backup.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <>
      <h2 className="h5 text-center mb-2">Setup your Coronet instance</h2>
      <p className="text-body-secondary small text-center mb-4">
        Create your first superuser account in order to continue:
      </p>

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
            autoComplete="off"
            disabled={busy}
          />
        </Field>

        <Field
          label="Password"
          name="password"
          errors={errors}
          help="Recommended at least 10 characters."
        >
          <div className="input-group">
            <input
              id="superuser_password"
              name="password"
              type={showPassword ? 'text' : 'password'}
              className="form-control"
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              required
              minLength={10}
              autoComplete="new-password"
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
              <i className={`bi ${showPassword ? 'bi-eye-slash' : 'bi-eye'}`} aria-hidden="true" />
            </button>
          </div>
        </Field>

        <Field label="Confirm password" name="passwordConfirm" errors={errors}>
          <div className="input-group">
            <input
              id="superuser_password_confirm"
              name="passwordConfirm"
              type={showConfirm ? 'text' : 'password'}
              className="form-control"
              value={passwordConfirm}
              onChange={(event) => setPasswordConfirm(event.target.value)}
              required
              autoComplete="new-password"
              disabled={busy}
            />
            <button
              type="button"
              className="btn btn-outline-secondary"
              onClick={() => setShowConfirm((value) => !value)}
              title={showConfirm ? 'Hide password' : 'Show password'}
              aria-label={showConfirm ? 'Hide password' : 'Show password'}
              disabled={busy}
            >
              <i className={`bi ${showConfirm ? 'bi-eye-slash' : 'bi-eye'}`} aria-hidden="true" />
            </button>
          </div>
        </Field>

        <button type="submit" className="btn btn-primary w-100 mt-2" disabled={busy}>
          {busy ? (
            <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
          ) : null}
          Create superuser and login
          {!busy && <i className="bi bi-arrow-right ms-2" aria-hidden="true" />}
        </button>
      </form>

      <hr className="my-4" />

      <div className="text-center">
        <input
          ref={fileInputRef}
          id="installer-backup-file"
          type="file"
          accept=".zip"
          className="d-none"
          onChange={handleBackupFile}
          disabled={busy}
        />
        <label
          htmlFor="installer-backup-file"
          className={`btn btn-outline-secondary btn-sm ${busy ? 'disabled' : ''}`}
        >
          <i className="bi bi-upload me-1" aria-hidden="true" />
          Or initialize from backup
        </label>
      </div>
    </>
  )
}
