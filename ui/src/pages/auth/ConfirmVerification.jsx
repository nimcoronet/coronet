import { useEffect, useMemo, useRef, useState } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import PocketBase, { getTokenPayload } from 'pocketbase'
import { handleApiError, isAbort } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'

export default function ConfirmVerification() {
  const { token } = useParams()
  const navigate = useNavigate()
  const toast = useToast()

  const payload = useMemo(() => {
    try {
      const data = getTokenPayload(token)
      if (!data || !data.email || !data.collectionId) return null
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

  const [confirming, setConfirming] = useState(true)
  const [confirmed, setConfirmed] = useState(false)
  const [resending, setResending] = useState(false)
  const [resent, setResent] = useState(false)
  const startedTokenRef = useRef('')

  useEffect(() => {
    if (!payload) {
      toast.error('Invalid or expired verification token.')
      navigate('/', { replace: true })
    }
  }, [payload, navigate, toast])

  useEffect(() => {
    if (!payload || startedTokenRef.current === token) return
    startedTokenRef.current = token
    setConfirming(true)
    client
      .collection(payload.collectionId)
      .confirmVerification(token, { requestKey: null })
      .then(() => setConfirmed(true))
      .catch(() => setConfirmed(false))
      .finally(() => setConfirming(false))
  }, [payload, token, client])

  if (!payload) return null

  const resend = async () => {
    if (resending) return
    setResending(true)
    setResent(false)
    try {
      await client
        .collection(payload.collectionId)
        .requestVerification(payload.email, { requestKey: null })
      setResent(true)
    } catch (err) {
      if (!isAbort(err)) {
        handleApiError(err, toast, null, 'Failed to resend verification email.')
      }
    } finally {
      setResending(false)
    }
  }

  return (
    <>
      <h2 className="h5 text-center mb-4">Confirm verification</h2>

      {confirming ? (
        <div className="text-center text-body-secondary py-3">
          <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
          Please wait...
        </div>
      ) : confirmed ? (
        <div className="alert alert-success mb-0 text-center" role="alert">
          Successfully verified <strong>{payload.email}</strong>.
        </div>
      ) : resent ? (
        <div className="alert alert-success mb-0 text-center" role="alert">
          Please check your email for the new verification link.
        </div>
      ) : (
        <>
          <div className="alert alert-danger text-center" role="alert">
            Invalid or expired verification token.
          </div>
          <button
            type="button"
            className="btn btn-outline-secondary w-100"
            onClick={resend}
            disabled={resending}
          >
            {resending ? (
              <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
            ) : null}
            Resend
          </button>
        </>
      )}
    </>
  )
}
