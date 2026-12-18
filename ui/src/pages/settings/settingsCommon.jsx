import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { pb, handleApiError } from '../../pb.js'
import { useApp } from '../../store/AppContext.jsx'
import { useToast } from '../../components/Toasts.jsx'
import Loader from '../../components/Loader.jsx'

export function cloneDeep(value) {
  if (value === undefined) return undefined
  return JSON.parse(JSON.stringify(value))
}

export function isEqual(a, b) {
  return JSON.stringify(a) === JSON.stringify(b)
}

/**
 * Strips redacted placeholder values so that PATCH /api/settings does not
 * overwrite an existing secret with "******" or undefined.
 */
export function filterRedactedProps(value) {
  if (Array.isArray(value)) {
    return value.map(filterRedactedProps)
  }
  if (value && typeof value === 'object') {
    const result = {}
    for (const [key, val] of Object.entries(value)) {
      if (val === undefined || val === '******') continue
      result[key] = filterRedactedProps(val)
    }
    return result
  }
  return value
}

export function splitList(value) {
  if (Array.isArray(value)) {
    return value.map((item) => String(item).trim()).filter(Boolean)
  }
  return String(value ?? '')
    .split(',')
    .map((item) => item.trim())
    .filter(Boolean)
}

export function joinList(value) {
  if (Array.isArray(value)) return value.join(', ')
  return String(value ?? '')
}

export function getPath(obj, path) {
  if (obj == null) return undefined
  const keys = Array.isArray(path) ? path : String(path).split('.')
  return keys.reduce((acc, key) => (acc == null ? undefined : acc[key]), obj)
}

export function setPath(obj, path, value) {
  const keys = Array.isArray(path) ? path : String(path).split('.')
  const root = Array.isArray(obj) ? [...obj] : { ...(obj || {}) }
  let cursor = root
  for (let i = 0; i < keys.length - 1; i += 1) {
    const key = keys[i]
    const child = cursor[key]
    cursor[key] = Array.isArray(child) ? [...child] : { ...(child || {}) }
    cursor = cursor[key]
  }
  cursor[keys[keys.length - 1]] = value
  return root
}

export function hasErrorsAt(errors, path) {
  if (!errors) return false
  const value = getPath(errors, path)
  return value !== undefined && value !== null && value !== ''
}

export function normalizeS3Config(s3) {
  return {
    enabled: false,
    endpoint: '',
    bucket: '',
    region: '',
    accessKey: '',
    forcePathStyle: false,
    ...(s3 || {}),
  }
}

export function formatFileSize(bytes) {
  const size = Number(bytes)
  if (!Number.isFinite(size) || size < 0) return '-'
  if (size < 1024) return `${size} B`
  const units = ['KB', 'MB', 'GB', 'TB']
  let value = size / 1024
  let unit = units[0]
  for (let i = 1; i < units.length && value >= 1024; i += 1) {
    value /= 1024
    unit = units[i]
  }
  return `${value.toFixed(value >= 10 ? 0 : 1)} ${unit}`
}

export function downloadBlob(filename, blob) {
  const url = URL.createObjectURL(blob)
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = filename
  document.body.appendChild(anchor)
  anchor.click()
  anchor.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

export function downloadJSON(filename, data) {
  const name = filename.toLowerCase().endsWith('.json') ? filename : `${filename}.json`
  const blob = new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' })
  downloadBlob(name, blob)
}

export function SettingsPage({ title, description, actions, children, maxWidth = 1040 }) {
  return (
    <div className="nb-page nb-settings-page mx-auto w-100" style={maxWidth ? { maxWidth } : undefined}>
      <nav aria-label="breadcrumb">
        <ol className="breadcrumb mb-1 small">
          <li className="breadcrumb-item">
            <Link to="/settings">Settings</Link>
          </li>
          <li className="breadcrumb-item active" aria-current="page">
            {title}
          </li>
        </ol>
      </nav>
      <div className="d-flex align-items-start justify-content-between gap-3 flex-wrap mb-3">
        <div>
          <h1 className="h3 mb-1">{title}</h1>
          {description ? <p className="text-body-secondary mb-0">{description}</p> : null}
        </div>
        {actions ? <div className="d-flex align-items-center gap-2 flex-wrap">{actions}</div> : null}
      </div>
      {children}
    </div>
  )
}

export function SettingsLoader({ title = 'Settings', text = 'Loading settings...' }) {
  return (
    <SettingsPage title={title}>
      <Loader text={text} fullPage />
    </SettingsPage>
  )
}

export function SaveFooter({ dirty, saving, onCancel, onSave, saveLabel = 'Save changes', extra }) {
  return (
    <div className="d-flex align-items-center justify-content-end gap-2 flex-wrap mt-3">
      {extra}
      {dirty ? (
        <button type="button" className="btn btn-outline-secondary" onClick={onCancel} disabled={saving}>
          Cancel
        </button>
      ) : null}
      <button
        type="button"
        className="btn btn-primary"
        onClick={onSave}
        disabled={saving || !dirty}
      >
        {saving ? (
          <>
            <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
            Saving...
          </>
        ) : (
          saveLabel
        )}
      </button>
    </div>
  )
}

/**
 * Shared settings form state:
 *  - loads pb.settings.getAll()
 *  - normalizes into an editable shape
 *  - saves only the changed top-level sections using pb.settings.update()
 *  - refreshes AppContext settings afterwards
 */
export function useSettingsForm(normalize, toServer, sectionKeys) {
  const { loadSettings } = useApp()
  const toast = useToast()
  const normalizeRef = useRef(normalize)
  const toServerRef = useRef(toServer)
  normalizeRef.current = normalize
  toServerRef.current = toServer

  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [form, setForm] = useState(null)
  const [baseline, setBaseline] = useState(null)
  const [errors, setErrors] = useState({})
  const baselineRef = useRef(null)

  const applyLoaded = useCallback((data) => {
    const normalized = normalizeRef.current(data || {})
    baselineRef.current = cloneDeep(normalized)
    setBaseline(cloneDeep(normalized))
    setForm(cloneDeep(normalized))
  }, [])

  const reload = useCallback(async () => {
    setLoading(true)
    try {
      const data = await pb.settings.getAll({ requestKey: 'settingsPage.load' })
      applyLoaded(data)
      setErrors({})
      return data
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to load settings.')
      return null
    } finally {
      setLoading(false)
    }
  }, [applyLoaded, toast])

  useEffect(() => {
    reload()
  }, [reload])

  const changedSections = useMemo(() => {
    if (!form || !baseline) return []
    return sectionKeys.filter((key) => !isEqual(form[key], baseline[key]))
  }, [form, baseline, sectionKeys])

  const setField = useCallback((path, value) => {
    setForm((prev) => (prev ? setPath(prev, path, value) : prev))
  }, [])

  const reset = useCallback(() => {
    if (!baseline) return
    setForm(cloneDeep(baseline))
    setErrors({})
  }, [baseline])

  const save = useCallback(
    async ({ sections, successMessage, afterSave } = {}) => {
      if (!form || !baseline) return null
      const chosen = sections
        ? sections.filter((key) => changedSections.includes(key))
        : [...changedSections]
      if (!chosen.length) return null
      const built = toServerRef.current
        ? toServerRef.current(form, chosen)
        : Object.fromEntries(chosen.map((key) => [key, form[key]]))
      const payload = filterRedactedProps(built || {})
      if (!Object.keys(payload).length) return null

      setSaving(true)
      setErrors({})
      try {
        const response = await pb.settings.update(payload, { requestKey: 'settingsPage.save' })
        const next =
          response && typeof response === 'object'
            ? response
            : await pb.settings.getAll({ requestKey: 'settingsPage.reload' })
        const normalized = normalizeRef.current(next || {})
        baselineRef.current = cloneDeep(normalized)
        setBaseline(cloneDeep(normalized))
        setForm(cloneDeep(normalized))
        try {
          await loadSettings()
        } catch {
          // context reload failure is non-fatal for the save flow
        }
        if (successMessage) toast.success(successMessage)
        if (afterSave) {
          try {
            await afterSave(normalized)
          } catch {
            // list reload errors are handled by the caller
          }
        }
        return normalized
      } catch (err) {
        handleApiError(err, toast, setErrors, 'Failed to save settings.')
        return null
      } finally {
        setSaving(false)
      }
    },
    [baseline, changedSections, form, loadSettings, toast],
  )

  return {
    loading,
    saving,
    form,
    baseline,
    errors,
    setErrors,
    setForm,
    setField,
    dirty: changedSections.length > 0,
    changedSections,
    save,
    reset,
    reload,
  }
}
