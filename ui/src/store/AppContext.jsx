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

const ACCENT_STYLE_ID = 'nb-accent-theme'

function normalizeAccentColor(color) {
  const value = String(color || '').trim()
  if (/^#[0-9a-f]{6}$/i.test(value)) return value.toLowerCase()
  if (/^#[0-9a-f]{3}$/i.test(value)) {
    return `#${value[1]}${value[1]}${value[2]}${value[2]}${value[3]}${value[3]}`.toLowerCase()
  }
  return ''
}

function hexToRgb(hex) {
  const value = normalizeAccentColor(hex).slice(1)
  return [
    parseInt(value.slice(0, 2), 16),
    parseInt(value.slice(2, 4), 16),
    parseInt(value.slice(4, 6), 16),
  ]
}

function rgbToHex(rgb) {
  const channel = (n) =>
    Math.max(0, Math.min(255, Math.round(n))).toString(16).padStart(2, '0')
  return `#${rgb.map(channel).join('')}`
}

function mixHex(hex, target, weight) {
  const rgb = hexToRgb(hex)
  const to = target === 'white' ? [255, 255, 255] : [0, 0, 0]
  return rgbToHex(rgb.map((value, index) => value * (1 - weight) + to[index] * weight))
}

function rgbTriplet(hex) {
  return hexToRgb(hex).join(', ')
}

function rgba(hex, alpha) {
  return `rgba(${rgbTriplet(hex)}, ${alpha})`
}

function buildAccentCss(accent) {
  const rgb = rgbTriplet(accent)
  const hover = mixHex(accent, 'black', 0.13)
  const active = mixHex(accent, 'black', 0.2)
  const activeBorder = mixHex(accent, 'black', 0.25)
  const lightText = mixHex(accent, 'white', 0.4)
  const lightHover = mixHex(accent, 'white', 0.55)
  const lightEmphasis = mixHex(accent, 'black', 0.6)
  const lightSubtle = mixHex(accent, 'white', 0.8)
  const lightBorder = mixHex(accent, 'white', 0.6)
  const darkSubtle = mixHex(accent, 'black', 0.8)
  const darkBorder = mixHex(accent, 'black', 0.4)

  return `
:root,
[data-bs-theme="light"] {
  --bs-primary: ${accent};
  --bs-primary-rgb: ${rgb};
  --bs-primary-text-emphasis: ${lightEmphasis};
  --bs-primary-bg-subtle: ${lightSubtle};
  --bs-primary-border-subtle: ${lightBorder};
  --bs-link-color: ${accent};
  --bs-link-color-rgb: ${rgb};
  --bs-link-hover-color: ${hover};
  --bs-link-hover-color-rgb: ${rgbTriplet(hover)};
  --bs-focus-ring-color: ${rgba(accent, 0.25)};
}
[data-bs-theme="dark"] {
  --bs-primary: ${accent};
  --bs-primary-rgb: ${rgb};
  --bs-primary-text-emphasis: ${lightText};
  --bs-primary-bg-subtle: ${darkSubtle};
  --bs-primary-border-subtle: ${darkBorder};
  --bs-link-color: ${lightText};
  --bs-link-color-rgb: ${rgbTriplet(lightText)};
  --bs-link-hover-color: ${lightHover};
  --bs-link-hover-color-rgb: ${rgbTriplet(lightHover)};
  --bs-focus-ring-color: ${rgba(lightText, 0.35)};
}
.btn-primary {
  --bs-btn-bg: ${accent};
  --bs-btn-border-color: ${accent};
  --bs-btn-hover-bg: ${hover};
  --bs-btn-hover-border-color: ${active};
  --bs-btn-active-bg: ${active};
  --bs-btn-active-border-color: ${activeBorder};
  --bs-btn-disabled-bg: ${accent};
  --bs-btn-disabled-border-color: ${accent};
  --bs-btn-focus-shadow-rgb: ${rgb};
}
.btn-outline-primary {
  --bs-btn-color: ${accent};
  --bs-btn-border-color: ${accent};
  --bs-btn-hover-bg: ${accent};
  --bs-btn-hover-border-color: ${accent};
  --bs-btn-active-bg: ${active};
  --bs-btn-active-border-color: ${active};
  --bs-btn-disabled-color: ${accent};
  --bs-btn-disabled-border-color: ${accent};
  --bs-btn-focus-shadow-rgb: ${rgb};
}
[data-bs-theme="dark"] .btn-outline-primary {
  --bs-btn-color: ${lightText};
  --bs-btn-border-color: ${lightText};
  --bs-btn-hover-bg: ${accent};
  --bs-btn-hover-border-color: ${accent};
  --bs-btn-active-bg: ${active};
  --bs-btn-active-border-color: ${active};
  --bs-btn-disabled-color: ${lightText};
  --bs-btn-disabled-border-color: ${lightText};
}
.text-primary {
  color: ${accent} !important;
}
[data-bs-theme="dark"] .text-primary {
  color: ${lightText} !important;
}
.bg-primary {
  background-color: ${accent} !important;
}
.link-primary {
  color: ${accent} !important;
}
.link-primary:hover,
.link-primary:focus {
  color: ${hover} !important;
}
[data-bs-theme="dark"] .link-primary {
  color: ${lightText} !important;
}
[data-bs-theme="dark"] .link-primary:hover,
[data-bs-theme="dark"] .link-primary:focus {
  color: ${lightHover} !important;
}
.form-control:focus,
.form-select:focus {
  border-color: ${accent};
  box-shadow: 0 0 0 0.25rem ${rgba(accent, 0.25)};
}
.form-check-input:focus {
  border-color: ${accent};
  box-shadow: 0 0 0 0.25rem ${rgba(accent, 0.25)};
}
.form-check-input:checked,
.form-check-input[type="checkbox"]:indeterminate {
  background-color: ${accent};
  border-color: ${accent};
}
.nav-pills {
  --bs-nav-pills-link-active-bg: ${accent};
}
.dropdown-menu {
  --bs-dropdown-link-active-bg: ${accent};
}
.pagination {
  --bs-pagination-active-bg: ${accent};
  --bs-pagination-active-border-color: ${accent};
}
.progress {
  --bs-progress-bar-bg: ${accent};
}
.list-group {
  --bs-list-group-active-bg: ${accent};
  --bs-list-group-active-border-color: ${accent};
}
`
}

function ensureThemeColorMeta() {
  let meta = document.head.querySelector('meta[name="theme-color"]')
  if (!meta) {
    meta = document.createElement('meta')
    meta.setAttribute('name', 'theme-color')
    document.head.appendChild(meta)
  }
  return meta
}

export function applyAccentTheme(color, { updateMeta = true } = {}) {
  if (typeof document === 'undefined') return
  const accent = normalizeAccentColor(color)
  const root = document.documentElement
  const existing = document.getElementById(ACCENT_STYLE_ID)
  if (!accent) {
    root.style.removeProperty('--accentColor')
    root.style.removeProperty('--bs-primary')
    root.style.removeProperty('--bs-primary-rgb')
    if (existing) existing.remove()
    if (updateMeta) {
      const meta = document.head.querySelector('meta[name="theme-color"]')
      meta?.removeAttribute('content')
    }
    return
  }
  root.style.setProperty('--accentColor', accent)
  root.style.setProperty('--bs-primary', accent)
  root.style.setProperty('--bs-primary-rgb', rgbTriplet(accent))
  let styleEl = existing
  if (!styleEl) {
    styleEl = document.createElement('style')
    styleEl.id = ACCENT_STYLE_ID
    document.head.appendChild(styleEl)
  }
  styleEl.textContent = buildAccentCss(accent)
  if (updateMeta) {
    ensureThemeColorMeta().setAttribute('content', accent)
  }
}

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

  const accentColor = settings?.meta?.accentColor || ''
  useEffect(() => {
    applyAccentTheme(accentColor)
  }, [accentColor])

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
