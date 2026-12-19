import { useEffect, useState } from 'react'
import Loader from '../../components/Loader.jsx'
import { useConfirm } from '../../components/Confirm.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { useApp } from '../../store/AppContext.jsx'
import { handleApiError, isAbort, pb } from '../../pb.js'
import ProviderLogo from './editor/ProviderLogo.jsx'

export default function RecordExternalAuths({ collection, recordId }) {
  const confirm = useConfirm()
  const toast = useToast()
  const { oauth2Providers } = useApp()
  const [items, setItems] = useState([])
  const [loading, setLoading] = useState(true)
  const [reloadKey, setReloadKey] = useState(0)
  const [unlinkingId, setUnlinkingId] = useState('')
  const collectionId = collection?.id || ''

  useEffect(() => {
    let alive = true
    if (!collectionId || !recordId) {
      setItems([])
      setLoading(false)
      return undefined
    }
    setLoading(true)
    pb.collection('_externalAuths')
      .getFullList({
        filter: `collectionRef="${collectionId}" && recordRef="${recordId}"`,
        requestKey: null,
      })
      .then((list) => {
        if (!alive) return
        setItems(Array.isArray(list) ? list : [])
      })
      .catch((err) => {
        if (!alive || isAbort(err)) return
        handleApiError(err, toast, null, 'Failed to load external auth providers.')
        setItems([])
      })
      .finally(() => {
        if (alive) setLoading(false)
      })
    return () => {
      alive = false
    }
  }, [collectionId, recordId, reloadKey, toast])

  const providerInfoFor = (providerName) =>
    (oauth2Providers || []).find((item) => item.name === providerName) ||
    { name: providerName, displayName: providerName, logo: '' }

  const handleUnlink = async (externalAuth) => {
    const providerInfo = providerInfoFor(externalAuth.provider)
    const name = providerInfo.displayName || externalAuth.provider || 'OAuth2'
    const ok = await confirm(`Do you really want to unlink the ${name} provider?`, {
      title: 'Unlink provider',
      yesText: 'Unlink',
      danger: true,
    })
    if (!ok) return
    setUnlinkingId(externalAuth.id)
    try {
      await pb.collection('_externalAuths').delete(externalAuth.id, { requestKey: null })
      toast.success(`Successfully unlinked ${name}.`)
      setReloadKey((key) => key + 1)
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, null, 'Failed to unlink provider.')
    } finally {
      setUnlinkingId('')
    }
  }

  if (loading) {
    return <Loader text="Loading external auth providers..." />
  }

  if (!items.length) {
    return (
      <div className="text-center text-body-secondary py-5 small">
        No external auth providers found.
      </div>
    )
  }

  return (
    <div className="d-flex flex-column gap-2">
      {items.map((externalAuth) => {
        const providerInfo = providerInfoFor(externalAuth.provider)
        const name = providerInfo.displayName || externalAuth.provider || 'OAuth2'
        const unlinking = unlinkingId === externalAuth.id
        return (
          <div
            key={externalAuth.id}
            className="d-flex align-items-center gap-3 border rounded p-2"
          >
            <ProviderLogo logo={providerInfo.logo} alt={`${externalAuth.provider} logo`} size={28} />
            <div className="flex-grow-1 min-w-0">
              <div className="fw-semibold text-truncate">{name}</div>
              <div className="small text-body-secondary text-truncate">
                ID: {externalAuth.providerId}
              </div>
            </div>
            <button
              type="button"
              className="btn btn-sm btn-outline-secondary"
              onClick={() => handleUnlink(externalAuth)}
              disabled={unlinking}
              title="Unlink provider"
              aria-label={`Unlink ${name}`}
            >
              <i className={`bi ${unlinking ? 'bi-hourglass-split' : 'bi-x-lg'}`} aria-hidden="true" />
            </button>
          </div>
        )
      })}
    </div>
  )
}
