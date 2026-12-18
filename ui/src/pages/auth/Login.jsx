import { useEffect, useState } from 'react'
import { Link, useNavigate, useSearchParams } from 'react-router-dom'
import { pb, getApiErrorData, handleApiError, isAbort, isUnauthorized } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'
import Loader from '../../components/Loader.jsx'

function sentenize(value) {
  const text = String(value || '')
  return text ? text.charAt(0).toUpperCase() + text.slice(1) : text
}

export default function Login() {
  const toast = useToast()
  const navigate = useNavigate()
  const [searchParams] = useSearchParams()

  const [methods, setMethods] = useState(null)
  const [loadingMethods, setLoadingMethods] = useState(true)

  const [identity, setIdentity] = useState(searchParams.get('demoEmail') || '')
  const [password, setPassword] = useState(searchParams.get('demoPassword') || '')
  const [showPassword, setShowPassword] = useState(false)

  const [mfaId, setMfaId] = useState('')
  const [otpId, setOtpId] = useState('')
  const [lastOtpId, setLastOtpId] = useState('')
  const [otpEmail, setOtpEmail] = useState('')
  const [otpRequestEmail, setOtpRequestEmail] = useState(searchParams.get('demoEmail') || '')
  const [otpPassword, setOtpPassword] = useState('')
  const [showOtpPassword, setShowOtpPassword] = useState(false)

  const [errors, setErrors] = useState({})
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    let active = true

    async function loadMethods() {
      try {
        let result
        try {
          result = await pb.collection('_superusers').listAuthMethods({ requestKey: null })
        } catch (err) {
          if (isUnauthorized(err) && pb.authStore.token) {
            pb.authStore.clear()
            result = await pb.collection('_superusers').listAuthMethods({ requestKey: null })
          } else {
            throw err
          }
        }
        if (active) setMethods(result)
      } catch (err) {
        if (!active || isAbort(err)) return
        handleApiError(err, toast, null, 'Failed to load authentication methods.')
        if (active) {
          setMethods({ password: { enabled: true, identityFields: ['email'] } })
        }
      } finally {
        if (active) setLoadingMethods(false)
      }
    }

    loadMethods()
    return () => {
      active = false
    }
  }, [toast])

  const requestOtp = async (email) => {
    setErrors({})
    setBusy(true)
    try {
      const result = await pb
        .collection('_superusers')
        .requestOTP(String(email || '').trim(), { requestKey: null })
      setOtpId(result.otpId)
      setLastOtpId(result.otpId)
      setOtpEmail(String(email || '').trim())
    } catch (err) {
      if (isAbort(err)) return
      if (err?.status === 429) setOtpId(lastOtpId)
      handleApiError(err, toast, setErrors, 'Failed to send OTP.')
    } finally {
      setBusy(false)
    }
  }

  const submitPassword = async (event) => {
    event.preventDefault()
    setErrors({})
    setBusy(true)
    try {
      await pb
        .collection('_superusers')
        .authWithPassword(identity.trim(), password, { requestKey: null })
      navigate('/', { replace: true })
    } catch (err) {
      if (isAbort(err)) return
      if (err?.status === 401 && err?.response?.mfaId) {
        setMfaId(err.response.mfaId)
        const email = identity.trim()
        const identityFields = methods?.password?.identityFields || []
        if (identityFields.length === 1 && identityFields[0] === 'email') {
          setOtpRequestEmail(email)
          setOtpEmail(email)
          await requestOtp(email)
        } else if (/^[^@\s]+@[^@\s]+$/.test(email)) {
          setOtpRequestEmail(email)
          setOtpEmail(email)
        }
      } else if (err?.status === 400) {
        setErrors(getApiErrorData(err))
        toast.error('Invalid login credentials.')
      } else {
        handleApiError(err, toast, setErrors, 'Failed to authenticate.')
      }
    } finally {
      setBusy(false)
    }
  }

  const submitOtpRequest = async (event) => {
    event.preventDefault()
    await requestOtp(otpRequestEmail)
  }

  const submitOtp = async (event) => {
    event.preventDefault()
    setErrors({})
    setBusy(true)
    try {
      await pb.collection('_superusers').authWithOTP(otpId || lastOtpId, otpPassword, {
        mfaId: mfaId || undefined,
        requestKey: null,
      })
      navigate('/', { replace: true })
    } catch (err) {
      if (isAbort(err)) return
      handleApiError(err, toast, setErrors, 'Failed to authenticate.')
    } finally {
      setBusy(false)
    }
  }

  if (loadingMethods) {
    return (
      <>
        <h2 className="h5 text-center mb-3">Superuser login</h2>
        <Loader text="Loading..." />
      </>
    )
  }

  const passwordEnabled = !!methods?.password?.enabled
  const otpEnabled = !!methods?.otp?.enabled
  const totalSteps = 1 + (methods?.mfa?.enabled && otpEnabled ? 2 : 0)
  const currentStep = 1 + (mfaId ? 1 : 0) + (otpId ? 1 : 0)

  let mode = 'password'
  if (passwordEnabled && !mfaId) {
    mode = 'password'
  } else if (otpEnabled) {
    mode = otpId ? 'otp-auth' : 'otp-request'
  } else {
    mode = 'password'
  }

  const heading =
    totalSteps > 1
      ? `Superuser login (${Math.min(currentStep, totalSteps)}/${totalSteps})`
      : 'Superuser login'

  const identityFields = methods?.password?.identityFields || ['email']
  const identityLabel =
    identityFields.length === 1
      ? sentenize(identityFields[0])
      : identityFields.map(sentenize).join(' or ')
  const identityType =
    identityFields.length === 1 && identityFields[0] === 'email' ? 'email' : 'text'

  return (
    <>
      <h2 className="h5 text-center mb-4">{heading}</h2>

      {mode === 'password' && (
        <form onSubmit={submitPassword} noValidate={false}>
          <Field label={identityLabel} name="identity" errors={errors}>
            <input
              id="identity"
              name="identity"
              type={identityType}
              className="form-control"
              value={identity}
              onChange={(event) => setIdentity(event.target.value)}
              required
              autoFocus
              autoComplete="username"
              disabled={busy}
            />
          </Field>

          <Field
            label="Password"
            name="password"
            errors={errors}
            labelExtra={
              <Link to="/request-password-reset" className="small text-decoration-none">
                Forgotten password
              </Link>
            }
          >
            <div className="input-group">
              <input
                id="password"
                name="password"
                type={showPassword ? 'text' : 'password'}
                className="form-control"
                value={password}
                onChange={(event) => setPassword(event.target.value)}
                required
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
                <i className={`bi ${showPassword ? 'bi-eye-slash' : 'bi-eye'}`} aria-hidden="true" />
              </button>
            </div>
          </Field>

          <button type="submit" className="btn btn-primary w-100" disabled={busy}>
            {busy ? (
              <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
            ) : null}
            {totalSteps > 1 ? 'Next' : 'Login'}
            {!busy && <i className="bi bi-arrow-right ms-2" aria-hidden="true" />}
          </button>
        </form>
      )}

      {mode === 'otp-request' && (
        <form onSubmit={submitOtpRequest}>
          <p className="small text-body-secondary">
            {otpEmail
              ? `Enter your email address to receive a one-time password for ${otpEmail}.`
              : 'Enter your email address to receive a one-time password.'}
          </p>
          <Field label="Email" name="email" errors={errors}>
            <input
              id="email"
              name="email"
              type="email"
              className="form-control"
              value={otpRequestEmail}
              onChange={(event) => setOtpRequestEmail(event.target.value)}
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
            Send OTP
          </button>
          <div className="text-center mt-3">
            <button
              type="button"
              className="btn btn-link btn-sm p-0"
              onClick={() => {
                setMfaId('')
                setOtpId('')
                setErrors({})
              }}
            >
              Back to login
            </button>
          </div>
        </form>
      )}

      {mode === 'otp-auth' && (
        <form onSubmit={submitOtp}>
          {otpEmail && (
            <p className="small text-body-secondary">
              Check your <strong>{otpEmail}</strong> inbox and enter below the received One-time
              password (OTP).
            </p>
          )}
          <Field label="OTP id" name="otpId" errors={errors}>
            <input
              id="otpId"
              name="otpId"
              type="text"
              className="form-control"
              value={otpId}
              onChange={(event) => setOtpId(event.target.value)}
              placeholder={lastOtpId || ''}
              required
              autoFocus
              disabled={busy}
            />
          </Field>
          <Field label="One-time password" name="password" errors={errors}>
            <div className="input-group">
              <input
                id="password"
                name="password"
                type={showOtpPassword ? 'text' : 'password'}
                className="form-control"
                value={otpPassword}
                onChange={(event) => setOtpPassword(event.target.value)}
                required
                autoComplete="one-time-code"
                disabled={busy}
              />
              <button
                type="button"
                className="btn btn-outline-secondary"
                onClick={() => setShowOtpPassword((value) => !value)}
                title={showOtpPassword ? 'Hide password' : 'Show password'}
                aria-label={showOtpPassword ? 'Hide password' : 'Show password'}
                disabled={busy}
              >
                <i
                  className={`bi ${showOtpPassword ? 'bi-eye-slash' : 'bi-eye'}`}
                  aria-hidden="true"
                />
              </button>
            </div>
          </Field>
          <button type="submit" className="btn btn-primary w-100" disabled={busy}>
            {busy ? (
              <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
            ) : (
              <i className="bi bi-box-arrow-in-right me-2" aria-hidden="true" />
            )}
            Login
          </button>
          <div className="text-center mt-3 d-flex flex-column gap-1">
            <button
              type="button"
              className="btn btn-link btn-sm p-0"
              onClick={() => {
                setOtpId('')
                setOtpPassword('')
                setErrors({})
              }}
            >
              Request another OTP
            </button>
            <button
              type="button"
              className="btn btn-link btn-sm p-0 text-body-secondary"
              onClick={() => {
                setMfaId('')
                setOtpId('')
                setOtpPassword('')
                setErrors({})
              }}
            >
              Back to login
            </button>
          </div>
        </form>
      )}
    </>
  )
}
