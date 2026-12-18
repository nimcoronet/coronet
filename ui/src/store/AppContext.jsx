import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
} from 'react'
import { pb, handleApiError, isAbort } from '../pb.js'
import { useToast } from '../components/Toasts.jsx'

const AppContext = createContext(null)

const typeOrder = { auth: 0, base: 1, view: 2 }

function sortCollections(list) {
  return [...(list || [])].sort((a, b) => {
    const typeDiff = (typeOrder[a?.type] ?? 9) - (typeOrder[b?.type] ?? 9)
    if (typeDiff !== 0) return typeDiff
    const aSystem = a?.system || String(a?.name || '').startsWith('_') ? 1 : 0
    const bSystem = b?.system || String(b?.name || '').startsWith('_') ? 1 : 0
    if (aSystem !== bSystem) return aSystem - bSystem
    return String(a?.name || '').localeCompare(String(b?.name || ''))
  })
}

function readSuperuser() {
  if (!pb.authStore.isValid) return null
  const record = pb.authStore.record
  if (!record) return null
  if (record.collectionName && record.collectionName !== '_superusers') return null
  return record
}

function readStoredColorScheme() {
  try {
    const value = localStorage.getItem('nbColorScheme')
    if (value === 'light' || value === 'dark' || value === 'auto') return value
  } catch {
    // ignore storage failures
  }
  return 'auto'
}

export function AppProvider({ children }) {
  const toast = useToast()

  const [superuser, setSuperuser] = useState(readSuperuser)
  const [settings, setSettings] = useState(null)
  const [collections, setCollections] = useState([])
  const [scaffolds, setScaffolds] = useState({})
  const [oauth2Providers, setOauth2Providers] = useState([])
  const [activeCollectionKey, setActiveCollectionKey] = useState(null)
  const [loadingCollections, setLoadingCollections] = useState(false)

  const [colorScheme, setColorSchemeState] = useState(readStoredColorScheme)
  const [systemDark, setSystemDark] = useState(() => {
    try {
      return !!window.matchMedia?.('(prefers-color-scheme: dark)')?.matches
    } catch {
      return false
    }
  })

  useEffect(() => {
    const update = () => setSuperuser(readSuperuser())
    update()
    const unsubscribe = pb.authStore.onChange(update)
    return () => {
      if (typeof unsubscribe === 'function') unsubscribe()
    }
  }, [])

  useEffect(() => {
    let media
    try {
      media = window.matchMedia('(prefers-color-scheme: dark)')
    } catch {
      return undefined
    }
    if (!media) return undefined
    const handleChange = (event) => setSystemDark(event.matches)
    setSystemDark(media.matches)
    media.addEventListener?.('change', handleChange)
    return () => media.removeEventListener?.('change', handleChange)
  }, [])

  const resolvedColorScheme = colorScheme === 'auto' ? (systemDark ? 'dark' : 'light') : colorScheme

  useEffect(() => {
    document.documentElement.setAttribute('data-bs-theme', resolvedColorScheme)
  }, [resolvedColorScheme])

  const setColorScheme = useCallback((scheme) => {
    const next = scheme === 'light' || scheme === 'dark' || scheme === 'auto' ? scheme : 'auto'
    setColorSchemeState(next)
    try {
      localStorage.setItem('nbColorScheme', next)
    } catch {
      // ignore storage failures
    }
  }, [])

  const loadSettings = useCallback(async () => {
    try {
      const result = await pb.settings.getAll({ requestKey: 'appStore.loadSettings' })
      setSettings(result || null)
      return result
    } catch (err) {
      if (isAbort(err)) return null
      handleApiError(err, toast, null, 'Failed to load settings.')
      return null
    }
  }, [toast])

  const loadCollections = useCallback(
    async (activeIdOrName) => {
      setLoadingCollections(true)
      try {
        const [scaffoldsResult, list] = await Promise.all([
          pb.collections.getScaffolds({ requestKey: 'appStore.loadScaffolds' }),
          pb.collections.getFullList({ requestKey: 'appStore.loadCollections' }),
        ])
        const sorted = sortCollections(list)
        setScaffolds(scaffoldsResult || {})
        setCollections(sorted)
        if (activeIdOrName != null && activeIdOrName !== '') {
          setActiveCollectionKey(activeIdOrName)
        } else {
          setActiveCollectionKey((prev) => {
            if (prev && sorted.some((item) => item.id === prev || item.name === prev)) return prev
            return sorted[0]?.id || sorted[0]?.name || null
          })
        }
      } catch (err) {
        if (isAbort(err)) return
        handleApiError(err, toast, null, 'Failed to load collections.')
      } finally {
        setLoadingCollections(false)
      }
    },
    [toast],
  )

  const reloadCollections = useCallback(async () => {
    try {
      const list = await pb.collections.getFullList({ requestKey: 'appStore.reloadCollections' })
      const sorted = sortCollections(list)
      setCollections(sorted)
      return sorted
    } catch (err) {
      if (isAbort(err)) return null
      handleApiError(err, toast, null, 'Failed to reload collections.')
      return null
    }
  }, [toast])

  const loadOauth2Providers = useCallback(async () => {
    try {
      const providers = await pb.collections.getAllOAuth2Providers({
        requestKey: 'appStore.oauth2Providers',
      })
      setOauth2Providers(Array.isArray(providers) ? providers : [])
    } catch (err) {
      if (isAbort(err)) return
      handleApiError(err, toast, null, 'Failed to load OAuth2 providers.')
    }
  }, [toast])

  const addOrUpdateCollection = useCallback((collection) => {
    if (!collection) return
    setCollections((prev) => {
      const exists = prev.some((item) => item.id === collection.id)
      const next = exists
        ? prev.map((item) => (item.id === collection.id ? collection : item))
        : [...prev, collection]
      return sortCollections(next)
    })
  }, [])

  const removeCollection = useCallback((id) => {
    setCollections((prev) => prev.filter((item) => item.id !== id))
  }, [])

  const setActiveCollection = useCallback((idOrName) => {
    setActiveCollectionKey(idOrName)
  }, [])

  const activeCollection = useMemo(() => {
    if (!collections.length) return null
    const found = collections.find(
      (item) => item.id === activeCollectionKey || item.name === activeCollectionKey,
    )
    return found || collections[0]
  }, [collections, activeCollectionKey])

  const isAuthed = !!superuser

  useEffect(() => {
    if (!isAuthed) {
      setSettings(null)
      setCollections([])
      setScaffolds({})
      setOauth2Providers([])
      setActiveCollectionKey(null)
      return
    }
    loadSettings()
    loadCollections()
    loadOauth2Providers()
  }, [isAuthed, loadSettings, loadCollections, loadOauth2Providers])

  const value = useMemo(
    () => ({
      superuser,
      settings,
      collections,
      scaffolds,
      oauth2Providers,
      activeCollection,
      loadingCollections,
      loadSettings,
      loadCollections,
      reloadCollections,
      addOrUpdateCollection,
      removeCollection,
      setActiveCollection,
      colorScheme,
      resolvedColorScheme,
      setColorScheme,
    }),
    [
      superuser,
      settings,
      collections,
      scaffolds,
      oauth2Providers,
      activeCollection,
      loadingCollections,
      loadSettings,
      loadCollections,
      reloadCollections,
      addOrUpdateCollection,
      removeCollection,
      setActiveCollection,
      colorScheme,
      resolvedColorScheme,
      setColorScheme,
    ],
  )

  return <AppContext.Provider value={value}>{children}</AppContext.Provider>
}

export function useApp() {
  const ctx = useContext(AppContext)
  if (!ctx) throw new Error('useApp must be used within an AppProvider')
  return ctx
}

export default AppContext
