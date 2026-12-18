import { useEffect, useRef } from 'react'
import * as bootstrapBundleModule from 'bootstrap/dist/js/bootstrap.bundle.min.js'
import Dropdown from '../../../components/Dropdown.jsx'
import Field from '../../../components/Field.jsx'
import Offcanvas from '../../../components/Offcanvas.jsx'
import Tabs from '../../../components/Tabs.jsx'
import useCollectionEditor from './useCollectionEditor.js'
import FieldsTab from './FieldsTab.jsx'
import ApiRulesTab from './ApiRulesTab.jsx'
import AuthOptionsTab from './AuthOptionsTab.jsx'
import IndexesTab from './IndexesTab.jsx'
import ViewQueryTab from './ViewQueryTab.jsx'
import EditorFooter from './EditorFooter.jsx'
import ConfirmNameModal from './ConfirmNameModal.jsx'

// Ensure the Bootstrap JS API is available even when the bundle is loaded as a module.
const bootstrapApi = bootstrapBundleModule?.default || bootstrapBundleModule
if (typeof window !== 'undefined' && !window.bootstrap && bootstrapApi?.Modal) {
  window.bootstrap = bootstrapApi
}

const COLLECTION_TYPES = [
  { type: 'base', label: 'Base collection', icon: 'bi-folder' },
  { type: 'auth', label: 'Auth collection', icon: 'bi-people' },
  { type: 'view', label: 'View collection', icon: 'bi-table' },
]

export default function CollectionEditor({ show, collection, onHide, onSaved, onDeleted }) {
  const editor = useCollectionEditor({ show, collection, onHide, onSaved, onDeleted })
  const {
    draft,
    baseline,
    isNew,
    originalId,
    activeTab,
    setActiveTab,
    errors,
    saving,
    dialog,
    closeDialog,
    confirmDialog,
    canvasKey,
    hasChanges,
    canSave,
    tabs,
    collections,
    oauth2Providers,
    applyPatch,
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
  } = editor

  const nameInputRef = useRef(null)

  useEffect(() => {
    if (!show) return undefined
    const timer = window.setTimeout(() => {
      if (!isNew) return
      if (nameInputRef.current && !nameInputRef.current.value) {
        nameInputRef.current.focus()
      }
    }, 200)
    return () => window.clearTimeout(timer)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [show])

  useEffect(() => {
    if (!show) return undefined
    const handleKeyDown = (event) => {
      if (!(event.ctrlKey || event.metaKey) || event.key.toLowerCase() !== 's') return
      event.preventDefault()
      if (document.querySelector('.modal.show')) return
      if (document.activeElement && typeof document.activeElement.blur === 'function') {
        document.activeElement.blur()
      }
      save({ close: false })
    }
    window.addEventListener('keydown', handleKeyDown)
    return () => window.removeEventListener('keydown', handleKeyDown)
  }, [show, save])

  const currentType = COLLECTION_TYPES.find((item) => item.type === draft?.type) || COLLECTION_TYPES[0]
  const typeItems = COLLECTION_TYPES.map((item) => ({
    key: item.type,
    label: item.label,
    icon: item.icon,
    active: item.type === draft?.type,
    onClick: () => switchType(item.type),
  }))

  const title = isNew ? 'Create collection' : `Edit ${draft?.name || ''} collection`
  const editorKey = `${isNew ? 'new' : originalId || 'none'}:${draft?.type || 'base'}`

  let tabContent = null
  if (draft?.type === 'view') {
    if (activeTab === 'query') {
      tabContent = <ViewQueryTab draft={draft} errors={errors} onChange={setViewQuery} />
    } else if (activeTab === 'rules') {
      tabContent = (
        <ApiRulesTab
          key={`rules-${editorKey}`}
          draft={draft}
          errors={errors}
          onChange={applyPatch}
        />
      )
    }
  } else if (activeTab === 'fields') {
    tabContent = (
      <FieldsTab
        key={`fields-${editorKey}`}
        draft={draft}
        baseline={baseline}
        errors={errors}
        collections={collections}
        onFieldChange={changeField}
        onAddField={addField}
        onRemoveField={removeField}
        onRestoreField={restoreField}
        onDuplicateField={duplicateField}
        onMoveField={moveField}
      />
    )
  } else if (activeTab === 'rules') {
    tabContent = (
      <ApiRulesTab
        key={`rules-${editorKey}`}
        draft={draft}
        errors={errors}
        onChange={applyPatch}
      />
    )
  } else if (activeTab === 'options' && draft?.type === 'auth') {
    tabContent = (
      <AuthOptionsTab
        key={`options-${editorKey}`}
        collection={draft}
        errors={errors}
        onChange={applyPatch}
        oauth2Providers={oauth2Providers}
      />
    )
  } else if (activeTab === 'indexes') {
    tabContent = (
      <IndexesTab
        key={`indexes-${editorKey}`}
        draft={draft}
        errors={errors}
        onIndexesChange={setIndexes}
      />
    )
  }

  const footer = (
    <EditorFooter
      isNew={isNew}
      saving={saving}
      canSave={canSave}
      hasChanges={hasChanges}
      errors={errors}
      draft={draft}
      originalId={originalId}
      onSave={() => save({ close: true })}
      onSaveAndContinue={() => save({ close: false })}
      onReset={resetForm}
      onCopyJson={copyJson}
      onDuplicate={duplicate}
      onTruncate={openTruncateDialog}
      onDelete={openDeleteDialog}
      onClose={requestClose}
    />
  )

  return (
    <>
      <Offcanvas
        key={canvasKey}
        show={show}
        onHide={requestClose}
        title={title}
        placement="end"
        width="min(980px, 100vw)"
        className="nb-collection-editor"
        footer={footer}
      >
        <div className="row g-2 align-items-start mb-3">
          <div className="col-md-7">
            <Field
              label={`Name${draft?.system ? ' (system)' : ''}`}
              name="name"
              errors={errors}
              help="Unique collection name used in the API routes."
              className="mb-0"
            >
              <input
                ref={nameInputRef}
                type="text"
                name="name"
                className="form-control font-monospace"
                value={draft?.name ?? ''}
                onChange={(event) => changeName(event.target.value)}
                placeholder="e.g. posts"
                disabled={!isNew && !!draft?.system}
                required
                autoComplete="off"
                spellCheck={false}
              />
            </Field>
          </div>
          <div className="col-md-5">
            <span className="form-label d-block mb-1">Type</span>
            <div>
              <Dropdown
                className="nb-collection-type-selector"
                toggleClassName="btn btn-outline-secondary dropdown-toggle d-inline-flex align-items-center gap-2"
                disabled={!isNew || saving}
                button={
                  <>
                    <i className={`bi ${currentType.icon}`} aria-hidden="true" />
                    <span>Type: {currentType.label}</span>
                  </>
                }
                ariaLabel="Collection type"
                align="start"
                items={typeItems}
              />
            </div>
            {!isNew && (
              <div className="form-text">The collection type cannot be changed after creation.</div>
            )}
          </div>
        </div>

        <Tabs
          tabs={tabs}
          active={activeTab}
          onChange={setActiveTab}
          className="mb-3 flex-nowrap overflow-auto"
        />

        <div className="tab-content">{tabContent}</div>
      </Offcanvas>

      <ConfirmNameModal
        show={dialog?.type === 'truncate'}
        title="Truncate collection"
        message={
          <>
            <i className="bi bi-exclamation-triangle-fill text-warning me-2" aria-hidden="true" />
            Truncate all records from collection <strong>{dialog?.name}</strong>? This will permanently
            delete all its records and cannot be undone.
          </>
        }
        confirmLabel="Truncate"
        danger
        expectedName={dialog?.name || ''}
        busy={!!dialog?.busy}
        onConfirm={confirmDialog}
        onHide={closeDialog}
      />

      <ConfirmNameModal
        show={dialog?.type === 'delete'}
        title="Delete collection"
        message={
          <>
            <i className="bi bi-exclamation-triangle-fill text-warning me-2" aria-hidden="true" />
            Delete collection <strong>{dialog?.name}</strong> and all its records? This action cannot
            be undone.
          </>
        }
        confirmLabel="Delete"
        danger
        expectedName={dialog?.name || ''}
        busy={!!dialog?.busy}
        onConfirm={confirmDialog}
        onHide={closeDialog}
      />
    </>
  )
}
