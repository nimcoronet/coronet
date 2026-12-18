import { useCallback, useEffect, useMemo, useState } from 'react'
import Dropdown from '../../../components/Dropdown.jsx'
import EmptyState from '../../../components/EmptyState.jsx'
import { FIELD_TYPES } from '../../../fields/options/index.js'
import FieldCard from './FieldCard.jsx'

export default function FieldsTab({
  draft,
  baseline,
  errors,
  collections,
  onFieldChange,
  onAddField,
  onRemoveField,
  onRestoreField,
  onDuplicateField,
  onMoveField,
}) {
  const fields = draft?.fields || []
  const [openKeys, setOpenKeys] = useState(() => new Set())
  const [focusKey, setFocusKey] = useState(null)
  const [dragIndex, setDragIndex] = useState(null)
  const [overIndex, setOverIndex] = useState(null)

  const toggleOpen = useCallback((key) => {
    setOpenKeys((prev) => {
      const next = new Set(prev)
      if (next.has(key)) next.delete(key)
      else next.add(key)
      return next
    })
  }, [])

  useEffect(() => {
    if (!errors?.fields || typeof errors.fields !== 'object') return
    const errorIndexes = Object.keys(errors.fields).filter((key) => /^\d+$/.test(key))
    if (!errorIndexes.length) return
    setOpenKeys((prev) => {
      let changed = false
      const next = new Set(prev)
      for (const key of errorIndexes) {
        const field = fields[Number(key)]
        if (field?.__key && !next.has(field.__key)) {
          next.add(field.__key)
          changed = true
        }
      }
      return changed ? next : prev
    })
  }, [errors?.fields, fields])

  const addField = (type) => {
    const key = onAddField(type)
    if (key) {
      setOpenKeys((prev) => new Set(prev).add(key))
      setFocusKey(key)
    }
  }

  const duplicateField = (index) => {
    const key = onDuplicateField(index)
    if (key) {
      setOpenKeys((prev) => new Set(prev).add(key))
      setFocusKey(key)
    }
  }

  const handleDragStart = (index, event) => {
    setDragIndex(index)
    if (event.dataTransfer) {
      event.dataTransfer.effectAllowed = 'move'
      try {
        event.dataTransfer.setData('text/plain', String(index))
      } catch {
        // ignore browsers that restrict dataTransfer
      }
    }
  }

  const handleDragEnd = () => {
    setDragIndex(null)
    setOverIndex(null)
  }

  const handleDragOver = (index, event) => {
    if (dragIndex == null) return
    event.preventDefault()
    if (event.dataTransfer) event.dataTransfer.dropEffect = 'move'
    if (overIndex !== index) setOverIndex(index)
  }

  const handleDrop = (index, event) => {
    if (dragIndex == null) return
    event.preventDefault()
    if (dragIndex !== index) onMoveField(dragIndex, index)
    handleDragEnd()
  }

  const addItems = useMemo(
    () =>
      FIELD_TYPES.map((item) => ({
        key: item.type,
        label: item.label,
        icon: item.icon,
        onClick: () => addField(item.type),
      })),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [onAddField],
  )

  const overallError =
    typeof errors?.fields === 'string' ? errors.fields : errors?.fields?.message

  return (
    <div>
      {overallError && (
        <div className="alert alert-danger py-2 small" role="alert">
          <i className="bi bi-exclamation-triangle me-1" aria-hidden="true" />
          {overallError}
        </div>
      )}
      <div className="d-flex align-items-center justify-content-between gap-2 mb-3">
        <div>
          <div className="fw-semibold">Fields ({fields.filter((f) => !f['@ToDelete']).length})</div>
          <div className="small text-body-secondary">
            Drag the handle or use the arrows to reorder. Click a field to edit its options.
          </div>
        </div>
        <Dropdown
          label="New field"
          icon="bi-plus-lg"
          items={addItems}
          variant="outline-primary"
          size="sm"
        />
      </div>

      {fields.length === 0 ? (
        <EmptyState
          icon="bi-list-ul"
          title="No fields yet"
          message="Add a field using the New field button above."
        />
      ) : (
        fields.map((field, index) => (
          <FieldCard
            key={field.__key || index}
            field={field}
            index={index}
            total={fields.length}
            errors={errors}
            collection={draft}
            collections={collections}
            open={openKeys.has(field.__key)}
            onToggle={() => toggleOpen(field.__key)}
            onFieldChange={(patch) => onFieldChange(index, patch)}
            onRemove={onRemoveField}
            onRestore={onRestoreField}
            onDuplicate={duplicateField}
            onMoveUp={(from) => onMoveField(from, from - 1)}
            onMoveDown={(from) => onMoveField(from, from + 1)}
            onDragStart={handleDragStart}
            onDragEnd={handleDragEnd}
            onDragOver={handleDragOver}
            onDrop={handleDrop}
            dragging={dragIndex === index}
            dragOver={dragIndex != null && overIndex === index && dragIndex !== index}
            focus={focusKey === field.__key}
            originalField={(baseline?.fields || []).find(
              (item) => item && field.id && item.id === field.id,
            )}
          />
        ))
      )}
    </div>
  )
}
