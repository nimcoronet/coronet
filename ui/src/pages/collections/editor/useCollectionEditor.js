import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { pb, getApiErrorData, isAbort, isUnauthorized, clearAuthAndRedirect, formatApiError } from '../../../pb.js'
import { useApp } from '../../../store/AppContext.jsx'
import { useToast } from '../../../components/Toasts.jsx'
import { useConfirm } from '../../../components/Confirm.jsx'
import {
  collectionsEqual,
  deepClone,
  duplicateCollectionModel,
  duplicateFieldDraft,
  createFieldDraft,
  getNewCollectionDraft,
  prepareCollectionForUi,
  remapFieldErrors,
  buildFieldIndexMapping,
  serializeCollection,
  serializeForSave,
  slugifyName,
  replaceIndexColumn,
  switchCollectionType,
} from './utils.js'

function hasValue(value) {
  if (value == null || value === '') return false
  if (typeof value === 'object') return Object.keys(value).length > 0
  return true
}

export function computeErrorTabs(type, errors) {
  const has = (key) => hasValue(errors?.[key])
  const optionsKeys = [
    'passwordAuth',
    'oauth2',
    'otp',
    'mfa',
    'authAlert',
    'verificationTemplate',
    'resetPasswordTemplate',
    'confirmEmailChangeTemplate',
    'authToken',
    'passwordResetToken',
    'emailChangeToken',
    'verificationToken',
    'fileToken',
  ]
  return {
    fields: has('fields'),
    rules: ['listRule', 'viewRule', 'createRule', 'updateRule', 'deleteRule', 'authRule', 'manageRule'].some(has),
    options: optionsKeys.some(has),
    indexes: has('indexes'),
    query: has('viewQuery') || (type === 'view' && has('fields')),
  }
}

export function buildCollectionTabs(type, errors, fields, indexes) {
  const flags = computeErrorTabs(type, errors)
  if (type === 'view') {
    return [
      { key: 'query', label: 'Query', icon: 'bi-terminal', error: flags.query },
      { key: 'rules', label: 'API Rules', icon: 'bi-shield-lock', error: flags.rules },
    ]
  }
  const tabs = [
    {
      key: 'fields',
      label: 'Fields',
      icon: 'bi-list-ul',
      badge: Array.isArray(fields) ? fields.filter((f) => !f?.['@ToDelete']).length : undefined,
      error: flags.fields,
    },
    { key: 'rules', label: 'API Rules', icon: 'bi-shield-lock', error: flags.rules },
  ]
  if (type === 'auth') {
    tabs.push({ key: 'options', label: 'Options', icon: 'bi-sliders', error: flags.options })
  }
  tabs.push({
    key: 'indexes',
    label: 'Indexes',
    icon: 'bi-lightning-charge',
    badge: Array.isArray(indexes) ? indexes.length : undefined,
    error: flags.indexes,
  })
  return tabs
}

function buildInitialState(collection, scaffolds) {
  if (!collection) {
    const fresh = getNewCollectionDraft('base', scaffolds)
    return {
      draft: fresh,
      baseline: serializeCollection(fresh),
      isNew: true,
      originalId: null,
      activeTab: 'fields',
    }
  }
  if (!collection.id) {
    const fresh = prepareCollectionForUi(collection)
    return {
      draft: fresh,
      baseline: serializeCollection(fresh),
      isNew: true,
      originalId: null,
      activeTab: fresh.type === 'view' ? 'query' : 'fields',
    }
  }
  const copy = deepClone(collection)
  const fresh = prepareCollectionForUi(copy)
  return {
    draft: fresh,
    baseline: serializeCollection(copy),
    isNew: false,
    originalId: collection.id,
    activeTab: fresh.type === 'view' ? 'query' : 'fields',
  }
}

export default function useCollectionEditor({ show, collection, onHide, onSaved, onDeleted }) {
  const {
    scaffolds,
    collections,
    oauth2Providers,
    addOrUpdateCollection,
    removeCollection,
    reloadCollections,
  } = useApp()
  const toast = useToast()
  const confirm = useConfirm()

  const init0Ref = useRef(null)
  if (!init0Ref.current) init0Ref.current = buildInitialState(collection, scaffolds)

  const [draft, setDraft] = useState(init0Ref.current.draft)
  const [baseline, setBaseline] = useState(init0Ref.current.baseline)
  const [isNew, setIsNew] = useState(init0Ref.current.isNew)
  const [originalId, setOriginalId] = useState(init0Ref.current.originalId)
  const [activeTab, setActiveTab] = useState(init0Ref.current.activeTab)
  const [errors, setErrors] = useState({})
  const [saving, setSaving] = useState(false)
  const [dialog, setDialog] = useState(null)
  const [canvasKey, setCanvasKey] = useState(0)
  const savingRef = useRef(false)
  const initKeyRef = useRef(null)

  useEffect(() => {
    if (!show) {
      initKeyRef.current = null
      return
    }
    const key = collection?.id
      ? `edit:${collection.id}`
      : `new:${collection?.type || 'base'}:${collection?.name || ''}`
    if (initKeyRef.current === key) return
    initKeyRef.current = key
    const next = buildInitialState(collection, scaffolds)
    setDraft(next.draft)
    setBaseline(next.baseline)
    setIsNew(next.isNew)
    setOriginalId(next.originalId)
    setActiveTab(next.activeTab)
    setErrors({})
    setSaving(false)
    savingRef.current = false
    setDialog(null)
  }, [show, collection, scaffolds])

  const hasChanges = useMemo(() => !collectionsEqual(draft, baseline), [draft, baseline])
  const canSave = !saving && (isNew || hasChanges)
  const tabs = useMemo(
    () => buildCollectionTabs(draft?.type, errors, draft?.fields, draft?.indexes),
    [draft?.type, draft?.fields, draft?.indexes, errors],
  )

  useEffect(() => {
    if (!tabs.some((tab) => tab.key === activeTab)) {
      setActiveTab(tabs[0]?.key || 'fields')
    }
  }, [tabs, activeTab])

  const clearErrorKey = useCallback((key) => {
    setErrors((prev) => {
      if (!prev || !Object.prototype.hasOwnProperty.call(prev, key)) return prev
      const next = { ...prev }
      delete next[key]
      return next
    })
  }, [])

  const clearFieldError = useCallback((index) => {
    setErrors((prev) => {
      if (!prev?.fields || typeof prev.fields !== 'object') return prev
      const fieldKey = String(index)
      if (!Object.prototype.hasOwnProperty.call(prev.fields, fieldKey)) return prev
      let nextFields
      if (Array.isArray(prev.fields)) {
        nextFields = prev.fields.slice()
        delete nextFields[index]
      } else {
        nextFields = { ...prev.fields }
        delete nextFields[fieldKey]
      }
      if (!nextFields || Object.keys(nextFields).length === 0) {
        const { fields: _fields, ...rest } = prev
        return rest
      }
      return { ...prev, fields: nextFields }
    })
  }, [])

  const clearAllFieldErrors = useCallback(() => {
    clearErrorKey('fields')
  }, [clearErrorKey])

  const applyPatch = useCallback((patch, clearKeys) => {
    setDraft((prev) => ({ ...prev, ...patch }))
    const keys = clearKeys || Object.keys(patch || {})
    setErrors((prev) => {
      if (!prev) return prev
      let next = prev
      let changed = false
      for (const key of keys) {
        if (Object.prototype.hasOwnProperty.call(next, key)) {
          if (!changed) {
            next = { ...prev }
            changed = true
          }
          delete next[key]
        }
      }
      return changed ? next : prev
    })
  }, [])

  const changeName = useCallback(
    (value) => {
      applyPatch({ name: slugifyName(value) })
    },
    [applyPatch],
  )

  const switchType = useCallback(
    (type) => {
      if (!isNew || !draft || draft.type === type) return
      const next = switchCollectionType(draft, type, scaffolds)
      setDraft(next)
      setErrors({})
      setActiveTab(type === 'view' ? 'query' : 'fields')
    },
    [draft, isNew, scaffolds],
  )

  const changeField = useCallback(
    (index, patch) => {
      setDraft((prev) => {
        const fields = [...(prev.fields || [])]
        const current = fields[index]
        if (!current) return prev
        const nextField = { ...current, ...patch }
        if (patch.hidden === true && !Object.prototype.hasOwnProperty.call(patch, 'presentable')) {
          nextField.presentable = false
        }
        let next = prev
        if (patch.name !== undefined && patch.name !== current.name) {
          const refName = current.__indexName ?? current.name
          if (!current.__indexName) nextField.__indexName = current.name
          const candidate = patch.name
          if (candidate && /^\w+$/.test(candidate)) {
            const otherNames = fields
              .filter((field, i) => i !== index && field && !field['@toDelete'])
              .map((field) => field.name)
            if (refName && !otherNames.includes(refName)) {
              next = { ...prev }
              if (Array.isArray(prev.indexes) && prev.indexes.length) {
                next.indexes = prev.indexes.map((sql) =>
                  replaceIndexColumn(sql, refName, candidate, prev.name),
                )
              }
              if (
                prev.passwordAuth &&
                Array.isArray(prev.passwordAuth.identityFields) &&
                prev.passwordAuth.identityFields.includes(refName)
              ) {
                next.passwordAuth = {
                  ...prev.passwordAuth,
                  identityFields: prev.passwordAuth.identityFields.map((item) =>
                    item === refName ? candidate : item,
                  ),
                }
              }
            }
            nextField.__indexName = candidate
          }
        }
        fields[index] = nextField
        return { ...next, fields }
      })
      clearFieldError(index)
    },
    [clearFieldError],
  )

  const addField = useCallback(
    (type) => {
      const currentFields = draft?.fields || []
      const field = createFieldDraft(type, currentFields)
      setDraft((prev) => {
        const fields = [...(prev.fields || [])]
        if (type === 'autodate') {
          fields.push(field)
        } else {
          let lastNonAutodate = -1
          fields.forEach((item, i) => {
            if (item && item.type !== 'autodate' && !item['@toDelete']) lastNonAutodate = i
          })
          fields.splice(lastNonAutodate + 1, 0, field)
        }
        return { ...prev, fields }
      })
      clearAllFieldErrors()
      return field.__key
    },
    [draft?.fields, clearAllFieldErrors],
  )

  const removeField = useCallback(
    (index) => {
      const field = draft?.fields?.[index]
      if (!field) return
      if (!field.id) {
        setDraft((prev) => {
          const fields = [...(prev.fields || [])]
          fields.splice(index, 1)
          return { ...prev, fields }
        })
        clearAllFieldErrors()
        return
      }
      const original = (baseline?.fields || []).find((item) => item?.id === field.id)
      setDraft((prev) => {
        const fields = [...(prev.fields || [])]
        const current = fields[index]
        if (!current) return prev
        const nextField = { ...current, '@toDelete': true }
        if (original?.name) nextField.name = original.name
        fields[index] = nextField
        return { ...prev, fields }
      })
      clearFieldError(index)
    },
    [baseline?.fields, clearAllFieldErrors, clearFieldError, draft?.fields],
  )

  const restoreField = useCallback(
    (index) => {
      setDraft((prev) => {
        const fields = [...(prev.fields || [])]
        const current = fields[index]
        if (!current) return prev
        const nextField = { ...current }
        delete nextField['@ToDelete']
        fields[index] = nextField
        return { ...prev, fields }
      })
      clearFieldError(index)
    },
    [clearFieldError],
  )

  const duplicateField = useCallback(
    (index) => {
      const field = draft?.fields?.[index]
      if (!field) return null
      const copy = duplicateFieldDraft(field, draft?.fields || [])
      setDraft((prev) => {
        const fields = [...(prev.fields || [])]
        fields.splice(index + 1, 0, copy)
        return { ...prev, fields }
      })
      clearAllFieldErrors()
      return copy.__key
    },
    [draft?.fields, clearAllFieldErrors],
  )

  const moveField = useCallback(
    (from, to) => {
      setDraft((prev) => {
        const fields = [...(prev.fields || [])]
        if (
          from < 0 ||
          to < 0 ||
          from >= fields.length ||
          to >= fields.length ||
          from === to
        ) {
          return prev
        }
        const [item] = fields.splice(from, 1)
        fields.splice(to, 0, item)
        return { ...prev, fields }
      })
      clearAllFieldErrors()
    },
    [clearAllFieldErrors],
  )

  const setIndexes = useCallback(
    (nextIndexes) => {
      setDraft((prev) => ({ ...prev, indexes: nextIndexes }))
      clearErrorKey('indexes')
    },
    [clearErrorKey],
  )

  const setViewQuery = useCallback(
    (query) => {
      setDraft((prev) => ({ ...prev, viewQuery: query }))
      setErrors((prev) => {
        if (!prev) return prev
        if (!Object.prototype.hasOwnProperty.call(prev, 'viewQuery') && !(draft?.type === 'view' && prev.fields)) {
          return prev
        }
        const next = { ...prev }
        delete next.viewQuery
        if (draft?.type === 'view') delete next.fields
        return next
      })
    },
    [draft?.type],
  )

  const resetForm = useCallback(() => {
    const fresh = prepareCollectionForUi(baseline)
    setDraft(fresh)
    setErrors({})
    setActiveTab(fresh.type === 'view' ? 'query' : 'fields')
  }, [baseline])

  const save = useCallback(
    async ({ close = true } = {}) => {
      if (savingRef.current) return
      if (!isNew && !hasChanges) return
      savingRef.current = true
      setSaving(true)
      const wasNew = isNew
      const mapping = buildFieldIndexMapping(draft)
      const payload = serializeForSave(draft, { isNew: wasNew })
      try {
        const saved = wasNew
          ? await pb.collections.create(payload, { requestKey: 'collectionEditor.save' })
          : await pb.collections.update(originalId, payload, { requestKey: 'collectionEditor.save' })
        const oldFields = draft.fields
        const savedDraft = prepareCollectionForUi(saved, oldFields)
        setDraft(savedDraft)
        setBaseline(serializeCollection(saved))
        setIsNew(false)
        setOriginalId(saved.id)
        setErrors({})
        addOrUpdateCollection(saved)
        onSaved?.(saved)
        toast.success(
          `Successfully ${wasNew ? 'created' : 'updated'} collection "${saved.name || payload.name}".`,
        )
        if (close) onHide?.()
      } catch (err) {
        if (isAbort(err)) return
        if (isUnauthorized(err)) {
          clearAuthAndRedirect()
          return
        }
        const mapped = remapFieldErrors(getApiErrorData(err), mapping)
        setErrors(mapped)
        toast.error(formatApiError(err, 'Failed to save collection.'))
        const errorTabs = buildCollectionTabs(draft.type, mapped, draft.fields, draft.indexes)
        const currentHasError = errorTabs.find((tab) => tab.key === activeTab)?.error
        const firstErrorTab = errorTabs.find((tab) => tab.error)
        if (!currentHasError && firstErrorTab) setActiveTab(firstErrorTab.key)
      } finally {
        savingRef.current = false
        setSaving(false)
      }
    },
    [
      activeTab,
      addOrUpdateCollection,
      draft,
      hasChanges,
      isNew,
      onHide,
      onSaved,
      originalId,
      toast,
    ],
  )

  const duplicate = useCallback(async () => {
    if (savingRef.current || !baseline) return
    if (hasChanges) {
      const ok = await confirm(
        'You have unsaved changes. Do you really want to discard them?',
        { yesText: 'Discard', danger: true },
      )
      if (!ok) return
    }
    const dup = duplicateCollectionModel(baseline, collections)
    const dupBaseline = serializeCollection(dup)
    setDraft(dup)
    setBaseline(dupBaseline)
    setIsNew(true)
    setOriginalId(null)
    setErrors({})
    setActiveTab(dup.type === 'view' ? 'query' : 'fields')
    toast.info(`Created a new collection draft from "${baseline.name}".`)
  }, [baseline, collections, confirm, hasChanges, toast])

  const requestClose = useCallback(async () => {
    if (savingRef.current) return
    if (!hasChanges) {
      onHide?.()
      return
    }
    const ok = await confirm('You have unsaved changes. Do you really want to discard them?', {
      yesText: 'Discard',
      danger: true,
    })
    if (ok) {
      onHide?.()
      return
    }
    const sheet = document.querySelector('.nb-collection-editor')
    if (sheet && !sheet.classList.contains('show')) {
      setCanvasKey((value) => value + 1)
    }
  }, [confirm, hasChanges, onHide])

  const openTruncateDialog = useCallback(() => {
    setDialog({ type: 'truncate', name: baseline?.name || draft?.name || '', busy: false })
  }, [baseline?.name, draft?.name])

  const openDeleteDialog = useCallback(() => {
    setDialog({ type: 'delete', name: baseline?.name || draft?.name || '', busy: false })
  }, [baseline?.name, draft?.name])

  const closeDialog = useCallback(() => {
    setDialog((prev) => (prev?.busy ? prev : null))
  }, [])

  const executeTruncate = useCallback(async () => {
    if (dialog?.busy) return
    setDialog((prev) => (prev ? { ...prev, busy: true } : prev))
    try {
      const target = originalId || baseline?.id || baseline?.name || draft?.name
      await pb.collections.truncate(target, { requestKey: 'collectionEditor.truncate' })
      toast.success(`Successfully truncated collection "${dialog?.name || draft?.name}".`)
      setDialog(null)
      reloadCollections?.()
    } catch (err) {
      if (isAbort(err)) {
        setDialog((prev) => (prev ? { ...prev, busy: false } : prev))
        return
      }
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      toast.error(formatApiError(err, 'Failed to truncate collection.'))
      setDialog((prev) => (prev ? { ...prev, busy: false } : prev))
    }
  }, [baseline?.id, baseline?.name, dialog?.busy, dialog?.name, draft?.name, originalId, reloadCollections, toast])

  const executeDelete = useCallback(async () => {
    if (dialog?.busy) return
    setDialog((prev) => (prev ? { ...prev, busy: true } : prev))
    try {
      const target = originalId || baseline?.id || baseline?.name
      const deletedId = originalId || baseline?.id || target
      await pb.collections.delete(target, { requestKey: 'collectionEditor.delete' })
      toast.success(`Successfully deleted collection "${dialog?.name || draft?.name}".`)
      removeCollection(deletedId)
      setDialog(null)
      onDeleted?.(deletedId)
      onHide?.()
    } catch (err) {
      if (isAbort(err)) {
        setDialog((prev) => (prev ? { ...prev, busy: false } : prev))
        return
      }
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      toast.error(formatApiError(err, 'Failed to delete collection.'))
      setDialog((prev) => (prev ? { ...prev, busy: false } : prev))
    }
  }, [baseline?.id, baseline?.name, dialog?.busy, dialog?.name, draft?.name, onDeleted, onHide, originalId, removeCollection, toast])

  const copyJson = useCallback(async () => {
    const json = JSON.stringify(serializeCollection(draft), null, 2)
    try {
      if (navigator.clipboard?.writeText) {
        await navigator.clipboard.writeText(json)
      } else {
        const textarea = document.createElement('textarea')
        textarea.value = json
        textarea.style.position = 'fixed'
        textarea.style.opacity = '0'
        document.body.appendChild(textarea)
        textarea.select()
        document.execCommand('copy')
        document.body.removeChild(textarea)
      }
      toast.success('Collection copied to clipboard!')
    } catch {
      toast.error('Failed to copy collection JSON.')
    }
  }, [draft, toast])

  return {
    draft,
    baseline,
    isNew,
    originalId,
    activeTab,
    setActiveTab,
    errors,
    setErrors,
    saving,
    confirmDialog: dialog?.type === 'truncate' ? executeTruncate : executeDelete,
    dialog,
    closeDialog,
    canvasKey,
    hasChanges,
    canSave,
    tabs,
    collections,
    oauth2Providers,
    applyPatch,
    clearErrorKey,
    changeName,
    switchType,
    changeField,
    addField,
    removeField,
    restoreField,
    duplicateField,
    moveField,
    setIndexes,
    setViewQuery,
    resetForm,
    save,
    duplicate,
    requestClose,
    openTruncateDialog,
    openDeleteDialog,
    copyJson,
  }
}
