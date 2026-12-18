import { useEffect, useMemo, useState } from 'react'
import { pb, handleApiError, formatApiError, isAbort, isUnauthorized, clearAuthAndRedirect } from '../../pb.js'
import { useApp } from '../../store/AppContext.jsx'
import { useConfirm } from '../../components/Confirm.jsx'
import { useToast } from '../../components/Toasts.jsx'
import Modal from '../../components/Modal.jsx'
import CollectionsDiffTable from './CollectionsDiffTable.jsx'
import {
  computeCollectionsDiff,
  getDeletedItems,
} from './collectionHelpers.js'

export default function ImportReviewModal({
  show,
  onHide,
  oldCollections,
  newCollections,
  deleteMissing,
  onImported,
}) {
  const { loadCollections } = useApp()
  const confirm = useConfirm()
  const toast = useToast()
  const [submitting, setSubmitting] = useState(false)
  const [errorMessage, setErrorMessage] = useState('')

  useEffect(() => {
    if (show) {
      setSubmitting(false)
      setErrorMessage('')
    }
  }, [show])

  const diff = useMemo(
    () => computeCollectionsDiff(oldCollections, newCollections, deleteMissing),
    [oldCollections, newCollections, deleteMissing],
  )
  const deletedItems = useMemo(
    () => getDeletedItems(oldCollections, newCollections, deleteMissing),
    [oldCollections, newCollections, deleteMissing],
  )

  const handleImport = async () => {
    if (submitting) return
    if (deleteMissing && deletedItems.length > 0) {
      const ok = await confirm(
        `You are about to delete the following collections and fields:\n\n${deletedItems.join(
          '\n',
        )}\n\nAll stored data related to them will be permanently deleted. Do you really want to import?`,
        {
          title: 'Confirm collections import',
          yesText: 'Yes, delete and import',
          noText: 'Cancel',
          danger: true,
        },
      )
      if (!ok) return
    }

    setSubmitting(true)
    setErrorMessage('')
    try {
      await pb.collections.import(newCollections, deleteMissing, {
        requestKey: 'collectionsImport',
      })
      await loadCollections()
      toast.success('Successfully imported collections configuration.')
      setSubmitting(false)
      onImported?.()
      onHide?.()
    } catch (err) {
      setSubmitting(false)
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      setErrorMessage(formatApiError(err, 'Failed to import collections.'))
      handleApiError(err, toast, null, 'Failed to import collections.')
    }
  }

  const handleHide = () => {
    if (submitting) return
    onHide?.()
  }

  const counts = `${diff.added.length} added, ${diff.changed.length} changed, ${diff.deleted.length} deleted`

  return (
    <Modal
      show={show}
      onHide={handleHide}
      title="Import collections review"
      size="xl"
      scrollable
      footer={
        show ? (
          <>
            <button
              type="button"
              className="btn btn-outline-secondary"
              onClick={handleHide}
              disabled={submitting}
            >
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              onClick={handleImport}
              disabled={submitting || diff.pairs.length === 0}
            >
              {submitting ? (
                <>
                  <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
                  Importing...
                </>
              ) : (
                'Confirm and import'
              )}
            </button>
          </>
        ) : null
      }
    >
      {show ? (
        <>
          <div className="alert alert-info py-2 px-3 small">
            Review the changes below before importing. Summary: {counts}.
            {!deleteMissing
              ? ' Existing collections and fields that are not present in the imported configuration will be kept.'
              : ' Existing collections and fields that are not present in the imported configuration will be deleted.'}
          </div>

          {errorMessage ? (
            <div className="alert alert-danger small">
              <pre className="mb-0" style={{ whiteSpace: 'pre-wrap' }}>
                {errorMessage}
              </pre>
            </div>
          ) : null}

          {diff.pairs.length === 0 ? (
            <div className="text-body-secondary">No changes to review.</div>
          ) : (
            diff.pairs.map((pair, index) => (
              <CollectionsDiffTable
                key={`${pair.type}-${pair.old?.id || pair.new?.id || index}`}
                pair={pair}
              />
            ))
          )}
        </>
      ) : null}
    </Modal>
  )
}
