import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import Offcanvas from '../../components/Offcanvas.jsx'
import Loader from '../../components/Loader.jsx'
import Dropdown from '../../components/Dropdown.jsx'
import Tabs from '../../components/Tabs.jsx'
import { useToast } from '../../components/Toasts.jsx'
import { useConfirm } from '../../components/Confirm.jsx'
import { useApp } from '../../store/AppContext.jsx'
import { getApiErrorData, handleApiError, isAbort, pb } from '../../pb.js'
import { copyTextToClipboard, randomString } from '../../fields/utils.js'
import RecordFormFields from './RecordFormFields.jsx'
import RecordImpersonateModal from './RecordImpersonateModal.jsx'
import RecordExternalAuths from './RecordExternalAuths.jsx'
import {
  buildDraft,
  buildSavePayload,
  draftStorageKey,
  duplicateFormValues,
  prepareLoadedRecord,
  readDraft,
  recordSignature,
  redactRecordForJson,
  removeDraft,
  writeDraft,
} from './recordHelpers.js'

export default function RecordEditor({
  show,
  collection,
  record,
  onHide,
  onSaved,
  onDeleted,
}) {
  const toast = useToast()
  const confirm = useConfirm()
  const { settings } = useApp()
  const hideControls = !!settings?.meta?.hideControls
  const bodyRef = useRef(null)
  const loadSeqRef = useRef(0)

  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [locked, setLocked] = useState(false)
  const [errors, setErrors] = useState({})
  const [original, setOriginal] = useState({})
  const [form, setForm] = useState({})
  const [isNew, setIsNew] = useState(true)
  const [sourceRecord, setSourceRecord] = useState(null)
  const [draftInfo, setDraftInfo] = useState(null)
  const [draftChecked, setDraftChecked] = useState(false)
  const [jsonValidity, setJsonValidity] = useState({})
  const [impersonateOpen, setImpersonateOpen] = useState(false)
  const [activeTab, setActiveTab] = useState('main')

  const editorKey = `${collection?.id || ''}:${record?.id || ''}`
  const targetId = original?.id || record?.id || form?.id || ''
  const isAuth = collection?.type === 'auth'

  const initializeDraft = (formData, model, recordId) => {
    const key = draftStorageKey(model.id, recordId)
    const stored = readDraft(key)
    if (stored) {
      const current = buildDraft(formData, model)
      if (JSON.stringify(stored) !== JSON.stringify(current)) {
        setDraftInfo({ key, data: stored })
        setDraftChecked(false)
        return
      }
      removeDraft(key)
    }
    setDraftInfo(null)
    setDraftChecked(true)
  }

  useEffect(() => {
    if (!show) return
    setLocked(!!(record?.id && hideControls))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [show, editorKey, hideControls])

  useEffect(() => {
    if (!show || !collection) return undefined
    let alive = true
    const seq = ++loadSeqRef.current
    setErrors({})
    setJsonValidity({})
    setActiveTab('main')
    setDraftInfo(null)
    setDraftChecked(false)
    setImpersonateOpen(false)
    setSaving(false)
    setSourceRecord(record && typeof record === 'object' ? record : null)

    if (record?.id) {
      setLoading(true)
      setIsNew(false)
      pb.collection(collection.name || collection.id)
        .getOne(record.id, { requestKey: null })
        .then((loaded) => {
          if (!alive || seq !== loadSeqRef.current) return
          const prepared = prepareLoadedRecord(loaded, collection)
          setOriginal(prepared)
          setForm(prepared)
          initializeDraft(prepared, collection, record.id)
        })
        .catch((err) => {
          if (!alive || seq !== loadSeqRef.current || isAbort(err)) return
          handleApiError(err, toast, null, 'Failed to load record.')
          onHide?.()
        })
        .finally(() => {
          if (alive && seq === loadSeqRef.current) setLoading(false)
        })
    } else {
      const prepared = prepareLoadedRecord(record || {}, collection)
      setLoading(false)
      setIsNew(true)
      setOriginal({})
      setForm(prepared)
      initializeDraft(prepared, collection, '')
    }
    return () => {
      alive = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [show, editorKey])

  const formSig = useMemo(
    () => (collection ? recordSignature(form, collection) : ''),
    [form, collection],
  )
  const originalSig = useMemo(
    () => (collection ? recordSignature(original, collection) : ''),
    [original, collection],
  )
  const hasChanges = formSig !== originalSig
  const canSave = (isNew || hasChanges) && !loading && !saving && !locked
  const showTabs = !isNew && isAuth && collection?.name !== '_superusers'

  useEffect(() => {
    if (!show || !collection || loading || !draftChecked || draftInfo) return undefined
    const key = draftStorageKey(collection.id, isNew ? '' : targetId)
    if (!key) return undefined
    const timer = setTimeout(() => {
      if (hasChanges) writeDraft(key, buildDraft(form, collection))
      else removeDraft(key)
    }, 300)
    return () => clearTimeout(timer)
  }, [show, collection, loading, draftChecked, draftInfo, hasChanges, form, isNew, targetId])

  const updateField = useCallback((name, value) => {
    setForm((prev) => ({ ...prev, [name]: value }))
    setErrors((prev) => {
      if (!prev || !prev[name]) return prev
      const next = { ...prev }
      delete next[name]
      return next
    })
  }, [])

  const handleJsonValidity = useCallback((name, ok, message) => {
    setJsonValidity((prev) => {
      const current = prev[name]
      if (ok) {
        if (!current) return prev
        const next = { ...prev }
        delete next[name]
        return next
      }
      if (current && current.ok === false && current.message === message) return prev
      return { ...prev, [name]: { ok: false, message } }
    })
  }, [])

  const restoreDraft = () => {
    if (!draftInfo) return
    setForm({ ...original, ...draftInfo.data })
    setDraftInfo(null)
    setDraftChecked(true)
    setErrors({})
  }

  const discardDraft = () => {
    if (draftInfo) removeDraft(draftInfo.key)
    setDraftInfo(null)
    setDraftChecked(true)
  }

  const resetForm = () => {
    setForm({ ...original, password: '', passwordConfirm: '' })
    setErrors({})
    setJsonValidity({})
    removeDraft(draftStorageKey(collection?.id, isNew ? '' : targetId))
    toast.info('Form reset.')
  }

  const requestClose = useCallback(async () => {
    if (saving || loading) return
    if (hasChanges) {
      const ok = await confirm('You have unsaved changes. Do you really want to discard them?', {
        title: 'Discard changes',
        yesText: 'Discard',
        danger: true,
      })
      if (!ok) {
        setTimeout(() => {
          const el = bodyRef.current?.closest('.offcanvas')
          if (el && !el.classList.contains('show') && window.bootstrap?.Offcanvas) {
            try {
              window.bootstrap.Offcanvas.getOrCreateInstance(el).show()
            } catch {
              // ignore
            }
          }
        }, 0)
        return
      }
    }
    removeDraft(draftStorageKey(collection?.id, isNew ? '' : targetId))
    onHide?.()
  }, [saving, loading, hasChanges, confirm, collection?.id, isNew, targetId, onHide])

  const save = useCallback(
    async (keepOpen = false) => {
      if (!collection || saving || loading || locked) return
      if (!isNew && !hasChanges) return
      const invalidEntries = Object.entries(jsonValidity).filter(([, item]) => item && item.ok === false)
      if (invalidEntries.length) {
        const nextErrors = {}
        for (const [name, item] of invalidEntries) {
          nextErrors[name] = { message: `Invalid JSON: ${item.message || 'Invalid JSON'}` }
        }
        setErrors((prev) => ({ ...(prev || {}), ...nextErrors }))
        toast.error('Invalid JSON data.')
        return
      }
      if (collection.type === 'auth' && (form.password || form.passwordConfirm)) {
        if ((form.password || '') !== (form.passwordConfirm || '')) {
          setErrors((prev) => ({
            ...(prev || {}),
            passwordConfirm: { message: 'Passwords do not match.' },
          }))
          toast.error('Passwords do not match.')
          return
        }
      }
      setSaving(true)
      setErrors({})
      const payload = buildSavePayload(form, collection, isNew)
      const previousId = isNew ? '' : targetId
      try {
        const service = pb.collection(collection.name || collection.id)
        const saved = isNew
          ? await service.create(payload, { requestKey: null })
          : await service.update(previousId, payload, { requestKey: null })
        removeDraft(draftStorageKey(collection.id, previousId))
        removeDraft(draftStorageKey(collection.id, saved.id))
        const prepared = prepareLoadedRecord(saved, collection)
        setSourceRecord(null)
        setOriginal(prepared)
        setForm(prepared)
        setJsonValidity({})
        setIsNew(false)
        setDraftInfo(null)
        setDraftChecked(true)
        const wasNew = isNew
        toast.success(
          `Successfully ${wasNew ? 'created' : 'updated'} ${collection.name} "${saved.id}".`,
        )
        onSaved?.(saved, wasNew, keepOpen)
        if (!keepOpen) onHide?.()
      } catch (err) {
        if (isAbort(err)) return
        setErrors(getApiErrorData(err))
        handleApiError(err, toast, setErrors, 'Failed to save record.')
      } finally {
        setSaving(false)
      }
    },
    [collection, saving, loading, locked, isNew, hasChanges, jsonValidity, form, targetId, toast, onSaved, onHide],
  )

  useEffect(() => {
    if (!show) return undefined
    const handler = (event) => {
      if (!(event.ctrlKey || event.metaKey) || String(event.key).toLowerCase() !== 's') return
      if (document.querySelector('.modal.show')) return
      const el = bodyRef.current?.closest('.offcanvas')
      if (!el || !el.classList.contains('show')) return
      const canvases = document.querySelectorAll('.offcanvas.show')
      if (canvases.length && canvases[canvases.length - 1] !== el) return
      event.preventDefault()
      save(true)
    }
    window.addEventListener('keydown', handler)
    return () => window.removeEventListener('keydown', handler)
  }, [show, save])

  const handleCopyJson = async () => {
    try {
      await copyTextToClipboard(JSON.stringify(redactRecordForJson(form, collection), null, 2))
      toast.success('Record copied to clipboard!')
    } catch {
      toast.error('Failed to copy record JSON.')
    }
  }

  const handleDuplicate = () => {
    if (!collection) return
    removeDraft(draftStorageKey(collection.id, targetId))
    const clone = duplicateFormValues(form, collection)
    setOriginal({})
    setForm(clone)
    setIsNew(true)
    setSourceRecord(null)
    setLocked(false)
    setActiveTab('main')
    setErrors({})
    setJsonValidity({})
    setDraftInfo(null)
    setDraftChecked(true)
  }

  const handleDelete = async () => {
    if (isNew || !targetId) return
    const ok = await confirm('Do you really want to delete the selected record?', {
      title: 'Delete record',
      yesText: 'Delete record',
      danger: true,
    })
    if (!ok) return
    setSaving(true)
    try {
      await pb.collection(collection.name || collection.id).delete(targetId, { requestKey: null })
      removeDraft(draftStorageKey(collection.id, targetId))
      removeDraft(draftStorageKey(collection.id, ''))
      toast.success(`Successfully deleted ${collection.name} "${targetId}".`)
      onDeleted?.(targetId, collection)
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, setErrors, 'Failed to delete record.')
    } finally {
      setSaving(false)
    }
  }

  const handleSendVerification = async () => {
    if (!form.email) return
    const ok = await confirm(`Do you really want to send verification email to ${form.email}?`, {
      title: 'Send verification email',
      yesText: 'Send',
    })
    if (!ok) return
    try {
      await pb.collection(collection.name || collection.id).requestVerification(form.email, {
        requestKey: null,
      })
      toast.success('Verification email sent.')
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, null, 'Failed to send verification email.')
    }
  }

  const handleSendPasswordReset = async () => {
    if (!form.email) return
    const ok = await confirm(`Do you really want to send password reset email to ${form.email}?`, {
      title: 'Send password reset email',
      yesText: 'Send',
    })
    if (!ok) return
    try {
      await pb.collection(collection.name || collection.id).requestPasswordReset(form.email, {
        requestKey: null,
      })
      toast.success('Password reset email sent.')
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, null, 'Failed to send password reset email.')
    }
  }

  const handleResetTokens = async () => {
    if (isNew || !targetId) return
    const ok = await confirm(
      'Do you really want to reset all issued tokens for the selected auth record?',
      { title: 'Reset issued tokens', yesText: 'Reset all tokens' },
    )
    if (!ok) return
    const tokenField = (collection.fields || []).find((field) => field.name === 'tokenKey')
    const min = Number(tokenField?.min) > 0 ? Number(tokenField.min) : 30
    const max = Number(tokenField?.max) > 0 ? Number(tokenField.max) : 60
    const length = Math.min(Math.max(50, min), max)
    setSaving(true)
    try {
      const saved = await pb
        .collection(collection.name || collection.id)
        .update(targetId, { tokenKey: randomString(length) }, { requestKey: null })
      setForm((prev) => ({ ...prev, created: saved.created, updated: saved.updated }))
      setOriginal((prev) => ({ ...prev, created: saved.created, updated: saved.updated }))
      toast.success('Successfully reset all tokens for the selected record.')
    } catch (err) {
      if (!isAbort(err)) handleApiError(err, toast, setErrors, 'Failed to reset tokens.')
    } finally {
      setSaving(false)
    }
  }

  const actionItems = []
  if (!isNew && isAuth && collection?.name !== '_superusers') {
    if (!form.verified && form.email) {
      actionItems.push({
        label: 'Send verification email',
        icon: 'bi-envelope-check',
        onClick: handleSendVerification,
        disabled: saving,
      })
    }
    if (form.email) {
      actionItems.push({
        label: 'Send password reset email',
        icon: 'bi-key',
        onClick: handleSendPasswordReset,
        disabled: saving,
      })
    }
    actionItems.push({
      label: 'Impersonate',
      icon: 'bi-person-badge',
      onClick: () => setImpersonateOpen(true),
      disabled: saving,
    })
    actionItems.push({
      label: 'Reset issued tokens',
      icon: 'bi-arrow-repeat',
      onClick: handleResetTokens,
      disabled: saving,
    })
    actionItems.push({ divider: true })
  }
  actionItems.push({
    label: 'Copy JSON',
    icon: 'bi-clipboard',
    onClick: handleCopyJson,
    disabled: loading,
  })
  if (collection?.type !== 'view') {
    actionItems.push({
      label: 'Duplicate',
      icon: 'bi-copy',
      onClick: handleDuplicate,
      disabled: loading || saving,
    })
  }
  if (!isNew) {
    actionItems.push({ divider: true })
    actionItems.push({
      label: 'Delete',
      icon: 'bi-trash3',
      onClick: handleDelete,
      danger: true,
      disabled: saving,
    })
  }

  const title = collection
    ? `${isNew ? 'Create' : 'Edit'} ${collection.name} record`
    : 'Record'

  return (
    <>
      <Offcanvas
        show={show}
        onHide={requestClose}
        title={title}
        width={720}
        footer={
          <>
            <button
              type="button"
              className="btn btn-secondary"
              onClick={requestClose}
              disabled={saving || loading}
            >
              Close
            </button>
            {locked ? (
              <button
                type="button"
                className="btn btn-outline-secondary"
                onClick={() => setLocked(false)}
                disabled={loading || saving}
              >
                <i className="bi bi-unlock me-1" aria-hidden="true" />
                Unlock to save
              </button>
            ) : (
              <div className="btn-group">
                <button
                  type="button"
                  className="btn btn-primary"
                  onClick={() => save(false)}
                  disabled={!canSave}
                >
                  {saving && (
                    <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                  )}
                  {isNew ? 'Create' : 'Save changes'}
                </button>
                <button
                  type="button"
                  className="btn btn-primary dropdown-toggle dropdown-toggle-split"
                  data-bs-toggle="dropdown"
                  aria-expanded="false"
                  disabled={saving || loading}
                  aria-label="Save options"
                >
                  <span className="visually-hidden">Save options</span>
                </button>
                <ul className="dropdown-menu dropdown-menu-end">
                  <li>
                    <button
                      type="button"
                      className="dropdown-item"
                      onClick={() => save(true)}
                      disabled={!canSave}
                    >
                      Save and continue (Ctrl+S)
                    </button>
                  </li>
                  <li>
                    <button
                      type="button"
                      className="dropdown-item"
                      onClick={resetForm}
                      disabled={saving || loading || (!hasChanges && !isNew)}
                    >
                      Reset form
                    </button>
                  </li>
                </ul>
              </div>
            )}
          </>
        }
      >
        <div ref={bodyRef}>
          {loading ? (
            <Loader text="Loading record..." />
          ) : (
            <>
              <div className="d-flex align-items-center justify-content-between gap-2 mb-3 flex-wrap">
                <div className="small text-body-secondary">
                  {isNew ? (
                    <span>
                      <i className="bi bi-plus-circle me-1" aria-hidden="true" />
                      New record
                    </span>
                  ) : (
                    <span>
                      ID: <code>{targetId}</code>
                    </span>
                  )}
                  {collection?.type && (
                    <span className="badge text-bg-secondary fw-normal ms-2">
                      {collection.type}
                    </span>
                  )}
                </div>
                <Dropdown
                  align="end"
                  toggleClassName="btn btn-sm btn-outline-secondary d-inline-flex align-items-center gap-1"
                  button={
                    <>
                      <i className="bi bi-three-dots-vertical" aria-hidden="true" />
                      <span>More options</span>
                    </>
                  }
                  items={actionItems}
                  disabled={loading}
                />
              </div>

              {showTabs && (
                <Tabs
                  tabs={[
                    { key: 'main', label: 'Account', disabled: loading || saving },
                    { key: 'authProviders', label: 'Auth providers', disabled: loading || saving },
                  ]}
                  active={activeTab}
                  onChange={setActiveTab}
                  className="mb-3"
                />
              )}

              {draftInfo && activeTab === 'main' && (
                <div className="alert alert-warning d-flex align-items-center justify-content-between gap-2 py-2 flex-wrap">
                  <span className="small">
                    <i className="bi bi-clock-history me-1" aria-hidden="true" />
                    The record has previous unsaved changes.
                  </span>
                  <div className="d-flex gap-1">
                    <button type="button" className="btn btn-sm btn-warning" onClick={restoreDraft}>
                      Restore draft
                    </button>
                    <button
                      type="button"
                      className="btn btn-sm btn-outline-secondary"
                      onClick={discardDraft}
                    >
                      Discard
                    </button>
                  </div>
                </div>
              )}

              {collection &&
                (showTabs && activeTab === 'authProviders' ? (
                  <RecordExternalAuths collection={collection} recordId={targetId} />
                ) : (
                  <RecordFormFields
                    collection={collection}
                    form={form}
                    sourceRecord={sourceRecord}
                    errors={errors}
                    isNew={isNew}
                    disabled={saving}
                    onChange={updateField}
                    onJsonValidity={handleJsonValidity}
                  />
                ))}
            </>
          )}
        </div>
      </Offcanvas>

      <RecordImpersonateModal
        show={impersonateOpen}
        onHide={() => setImpersonateOpen(false)}
        collection={collection}
        record={{
          ...form,
          id: targetId,
          email: form.email,
        }}
      />
    </>
  )
}
