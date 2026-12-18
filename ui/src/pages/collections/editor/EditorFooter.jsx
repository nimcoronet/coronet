import Dropdown from '../../../components/Dropdown.jsx'

export default function EditorFooter({
  isNew,
  saving,
  canSave,
  hasChanges,
  errors,
  draft,
  originalId,
  onSave,
  onSaveAndContinue,
  onReset,
  onCopyJson,
  onDuplicate,
  onTruncate,
  onDelete,
  onClose,
}) {
  const errorCount = errors && typeof errors === 'object' ? Object.keys(errors).length : 0
  const canTruncate = !!originalId && draft?.type !== 'view'
  const canDelete = !!originalId && !draft?.system
  const canDuplicate = !!originalId

  const items = [
    {
      key: 'save-continue',
      label: 'Save and continue (Ctrl+S)',
      icon: 'bi-check2',
      disabled: !canSave,
      onClick: onSaveAndContinue,
    },
    {
      key: 'reset',
      label: 'Reset form',
      icon: 'bi-arrow-counterclockwise',
      disabled: saving,
      onClick: onReset,
    },
    { divider: true },
    {
      key: 'copy-json',
      label: 'Copy JSON',
      icon: 'bi-clipboard',
      onClick: onCopyJson,
    },
  ]

  if (canDuplicate) {
    items.push({ key: 'duplicate', label: 'Duplicate', icon: 'bi-copy', onClick: onDuplicate })
  }
  if (canTruncate || canDelete) {
    items.push({ divider: true })
  }
  if (canTruncate) {
    items.push({
      key: 'truncate',
      label: 'Truncate records...',
      icon: 'bi-eraser',
      onClick: onTruncate,
    })
  }
  if (canDelete) {
    items.push({
      key: 'delete',
      label: 'Delete collection...',
      icon: 'bi-trash',
      danger: true,
      onClick: onDelete,
    })
  }

  return (
    <div className="d-flex align-items-center justify-content-between gap-2 w-100 flex-wrap">
      <div className="d-flex align-items-center gap-2">
        <button
          type="button"
          className="btn btn-outline-secondary"
          onClick={onClose}
          disabled={saving}
        >
          Close
        </button>
        {hasChanges && (
          <span className="small text-body-secondary d-none d-sm-inline">Unsaved changes</span>
        )}
      </div>

      <div className="d-flex align-items-center gap-2">
        {errorCount > 0 && (
          <span
            className="text-danger"
            title={`Raw errors:\n${JSON.stringify(errors, null, 2)}`}
            aria-label="Collection has validation errors"
          >
            <i className="bi bi-exclamation-triangle-fill" aria-hidden="true" />
          </span>
        )}

        <Dropdown
          label="More"
          icon="bi-three-dots"
          align="end"
          items={items}
          toggleClassName="btn btn-outline-secondary dropdown-toggle d-inline-flex align-items-center gap-1"
        />

        <button
          type="button"
          className="btn btn-primary"
          onClick={onSave}
          disabled={!canSave}
          title={isNew ? 'Create collection' : 'Save collection changes'}
        >
          {saving && <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />}
          {saving ? 'Saving...' : 'Save'}
        </button>
      </div>
    </div>
  )
}
