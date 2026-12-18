import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { pb, handleApiError } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'
import { SettingsPage } from './settingsCommon.jsx'
import ImportReviewModal from './ImportReviewModal.jsx'
import {
  stripCollection,
  parseImportedCollections,
  isValidCollectionsList,
  computeCollectionsDiff,
  hasIdReplacements,
  replaceImportedIds,
} from './collectionHelpers.js'

export default function SettingsImportCollections() {
  const toast = useToast()
  const [text, setText] = useState('')
  const [oldCollections, setOldCollections] = useState([])
  const [oldLoading, setOldLoading] = useState(true)
  const [deleteMissing, setDeleteMissing] = useState(true)
  const [showReview, setShowReview] = useState(false)
  const fileInputRef = useRef(null)

  const loadOldCollections = useCallback(async () => {
    setOldLoading(true)
    try {
      const list = await pb.collections.getFullList({
        requestKey: 'settingsImport.old',
      })
      setOldCollections((list || []).map(stripCollection))
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to load existing collections.')
    } finally {
      setOldLoading(false)
    }
  }, [toast])

  useEffect(() => {
    loadOldCollections()
  }, [loadOldCollections])

  const parsed = useMemo(() => parseImportedCollections(text), [text])
  const rawValid = isValidCollectionsList(parsed.collections)

  const diff = useMemo(() => {
    if (!rawValid) {
      return { added: [], changed: [], deleted: [], pairs: [], hasChanges: false }
    }
    return computeCollectionsDiff(oldCollections, parsed.collections, deleteMissing)
  }, [rawValid, oldCollections, parsed.collections, deleteMissing])

  const replacementsNeeded = useMemo(
    () => rawValid && hasIdReplacements(parsed.collections, oldCollections),
    [rawValid, parsed.collections, oldCollections],
  )

  const canReview = rawValid && diff.hasChanges && !oldLoading

  const handleFileLoad = async (event) => {
    const file = event.target.files?.[0]
    event.target.value = ''
    if (!file) return
    let content
    try {
      content = await file.text()
    } catch {
      toast.error('Failed to load the imported JSON.')
      return
    }
    if (!content.trim()) {
      toast.error('Invalid collections configuration.')
      setText('')
      return
    }
    try {
      const data = JSON.parse(content)
      if (!Array.isArray(data)) {
        toast.error('Invalid collections configuration.')
        setText('')
        return
      }
    } catch {
      toast.error('Invalid collections configuration.')
      setText('')
      return
    }
    setText(content)
  }

  const handleReplaceIds = () => {
    const result = replaceImportedIds(parsed.collections, oldCollections)
    if (!result.changed) return
    setText(JSON.stringify(result.collections, null, 2))
    toast.info('Replaced imported IDs with the original IDs.')
  }

  const handleImported = () => {
    setText('')
    loadOldCollections()
  }

  const hasText = !!text.trim()
  const invalidText = hasText && !!parsed.error

  return (
    <SettingsPage
      title="Import collections"
      description="Import collection schemas from a JSON export."
    >
      <div className="alert alert-info small">
        <p className="mb-1">
          Paste an exported <code>pb_schema.json</code> below or load it from a file. Collections
          with the same ID are updated, new collections are added, and missing collections or
          fields can be deleted or kept depending on the delete missing option.
        </p>
        <p className="mb-0">
          You will be able to review all changes before the import is applied.
        </p>
      </div>

      <div className="d-flex align-items-center gap-2 flex-wrap mb-3">
        <button
          type="button"
          className="btn btn-outline-secondary btn-sm"
          onClick={() => fileInputRef.current?.click()}
        >
          <i className="bi bi-file-earmark-arrow-up me-1" aria-hidden="true" />
          Load from JSON file
        </button>
        <input
          ref={fileInputRef}
          type="file"
          accept=".json,application/json"
          className="d-none"
          onChange={handleFileLoad}
          aria-label="Load collections JSON file"
        />
        {hasText ? (
          <button
            type="button"
            className="btn btn-outline-secondary btn-sm"
            onClick={() => setText('')}
          >
            Clear
          </button>
        ) : null}
        {oldLoading ? (
          <span className="small text-body-secondary d-inline-flex align-items-center gap-2">
            <span className="spinner-border spinner-border-sm" aria-hidden="true" />
            Loading existing collections...
          </span>
        ) : null}
      </div>

      <Field
        label="Collections JSON"
        name="collections"
        help="The JSON must be an array of collection objects (same format as the export file)."
      >
        <textarea
          name="collections"
          className="form-control font-monospace"
          rows={12}
          value={text}
          onChange={(event) => setText(event.target.value)}
          spellCheck={false}
          style={{ minHeight: 240 }}
        />
      </Field>

      {invalidText ? (
        <div className="alert alert-danger py-2 px-3 small">
          <i className="bi bi-exclamation-triangle-fill me-1" aria-hidden="true" />
          {parsed.error}
        </div>
      ) : null}
      {hasText && !parsed.error && rawValid === false ? (
        <div className="alert alert-warning py-2 px-3 small">
          Every imported collection must have a non-empty <code>id</code> and <code>name</code>.
        </div>
      ) : null}

      <div className="mb-3">
        <Field name="deleteMissing" className="mb-1">
          <Toggle
            id="import-delete-missing"
            label="Delete missing collections and fields"
            checked={deleteMissing}
            onChange={setDeleteMissing}
          />
        </Field>
        <div className="form-text">
          When enabled, existing collections and fields that are not present in the imported JSON
          will be deleted (including their stored data). Disable to merge and keep them.
        </div>
      </div>

      {rawValid && replacementsNeeded ? (
        <div className="alert alert-warning small">
          <div className="d-flex align-items-start gap-2 flex-wrap">
            <i className="bi bi-exclamation-triangle-fill mt-1" aria-hidden="true" />
            <div className="flex-grow-1">
              Some imported collections or fields share a name with existing ones but use different
              IDs. Replace the imported IDs with the existing ones to keep existing records linked.
            </div>
            <button
              type="button"
              className="btn btn-sm btn-outline-warning"
              onClick={handleReplaceIds}
            >
              Replace with original IDs
            </button>
          </div>
        </div>
      ) : null}

      {rawValid && !oldLoading ? (
        diff.hasChanges ? (
          <div className="card mb-3">
            <div className="card-header fw-semibold">Detected changes</div>
            <div className="list-group list-group-flush">
              {diff.deleted.map((collection) => (
                <div
                  key={`deleted-${collection.id}`}
                  className="list-group-item d-flex align-items-center gap-2 flex-wrap"
                >
                  <span className="badge text-bg-danger">Deleted</span>
                  <span className="fw-semibold">{collection.name}</span>
                  <code className="small text-body-secondary">{collection.id}</code>
                </div>
              ))}
              {diff.changed.map((item) => (
                <div
                  key={`changed-${item.new.id}`}
                  className="list-group-item d-flex align-items-center gap-2 flex-wrap"
                >
                  <span className="badge text-bg-warning">Changed</span>
                  <span className="fw-semibold">{item.new.name}</span>
                  <code className="small text-body-secondary">{item.new.id}</code>
                </div>
              ))}
              {diff.added.map((collection) => (
                <div
                  key={`added-${collection.id}`}
                  className="list-group-item d-flex align-items-center gap-2 flex-wrap"
                >
                  <span className="badge text-bg-success">Added</span>
                  <span className="fw-semibold">{collection.name}</span>
                  <code className="small text-body-secondary">{collection.id}</code>
                </div>
              ))}
            </div>
          </div>
        ) : (
          <div className="alert alert-success py-2 px-3 small">
            <i className="bi bi-check-circle-fill me-1" aria-hidden="true" />
            Your collections configuration is already up-to-date!
          </div>
        )
      ) : null}

      <div className="d-flex justify-content-end gap-2">
        <button
          type="button"
          className="btn btn-primary"
          onClick={() => setShowReview(true)}
          disabled={!canReview}
        >
          <i className="bi bi-eye me-1" aria-hidden="true" />
          Review
        </button>
      </div>

      <ImportReviewModal
        show={showReview}
        onHide={() => setShowReview(false)}
        oldCollections={oldCollections}
        newCollections={parsed.collections}
        deleteMissing={deleteMissing}
        onImported={handleImported}
      />
    </SettingsPage>
  )
}
