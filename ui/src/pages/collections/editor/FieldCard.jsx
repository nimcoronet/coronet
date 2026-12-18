import { useEffect, useRef } from 'react'
import Field from '../../../components/Field.jsx'
import Toggle from '../../../components/Toggle.jsx'
import { useToast } from '../../../components/Toasts.jsx'
import { fieldOptions, fieldTypeMeta } from '../../../fields/options/index.js'
import { slugifyName } from './utils.js'

export default function FieldCard({
  field,
  index,
  total,
  errors,
  collection,
  collections,
  open,
  onToggle,
  onFieldChange,
  onRemove,
  onRestore,
  onDuplicate,
  onMoveUp,
  onMoveDown,
  onDragStart,
  onDragEnd,
  onDragOver,
  onDrop,
  dragging,
  dragOver,
  focus,
  originalField,
}) {
  const toast = useToast()
  const nameInputRef = useRef(null)
  const deleted = !!field['@ToDelete']
  const type = field.type || 'text'
  const meta = fieldTypeMeta[type] || { label: type, icon: 'bi-question-circle' }
  const isAutodate = type === 'autodate'
  const isPassword = type === 'password'
  const isAuth = collection?.type === 'auth'
  const isSystem = !!field.system

  const requiredLocked = field.name === 'id' || (isAuth && isSystem && (field.name === 'password' || field.name === 'tokenKey'))
  const hiddenLocked =
    field.name === 'id' ||
    isPassword ||
    (isAuth && isSystem && (field.name === 'password' || field.name === 'tokenKey' || field.name === 'email'))
  const presentableDisabled = !!field.hidden || isPassword
  const canDelete = !isSystem
  const canDuplicate = !isSystem && !isPassword

  const fieldErrors = errors?.fields?.[index] ?? errors?.fields?.[String(index)]
  const hasFieldError = !!fieldErrors

  useEffect(() => {
    if (focus && !deleted && !isSystem && nameInputRef.current) {
      nameInputRef.current.focus()
      nameInputRef.current.select?.()
    }
  }, [focus, deleted, isSystem])

  const handleHiddenChange = (checked) => {
    if (checked && field.presentable) {
      toast.info('The field cannot be presentable if hidden.')
      onFieldChange({ hidden: true, presentable: false })
    } else {
      onFieldChange({ hidden: checked })
    }
  }

  const OptionsComponent = fieldOptions[type]

  return (
    <div
      className={`card mb-2 nb-field-card ${deleted ? 'border-danger' : ''} ${
        dragging ? 'opacity-50' : ''
      } ${dragOver ? 'border-primary shadow-sm' : ''}`}
      onDragOver={(event) => onDragOver?.(index, event)}
      onDrop={(event) => onDrop?.(index, event)}
    >
      <div
        className={`card-header d-flex align-items-center gap-2 py-2 ${
          deleted ? 'bg-danger-subtle' : ''
        }`}
      >
        <span
          className="text-body-secondary nb-cursor-pointer flex-shrink-0"
          draggable
          onDragStart={(event) => onDragStart?.(index, event)}
          onDragEnd={onDragEnd}
          title="Drag to reorder"
          aria-label={`Drag to reorder field ${field.name || index + 1}`}
          role="img"
        >
          <i className="bi bi-grip-vertical" aria-hidden="true" />
        </span>

        <button
          type="button"
          className="btn btn-sm btn-link text-body p-0 flex-shrink-0"
          onClick={onToggle}
          aria-expanded={open}
          aria-label={open ? `Collapse ${field.name || type} options` : `Expand ${field.name || type} options`}
          title={open ? 'Collapse' : 'Expand'}
        >
          <i className={`bi ${open ? 'bi-chevron-down' : 'bi-chevron-right'}`} aria-hidden="true" />
        </button>

        <span
          className="d-inline-flex align-items-center text-body-secondary flex-shrink-0"
          title={`${meta.label} (${type})${isSystem ? ' - system field' : ''}`}
        >
          <i className={`bi ${meta.icon}`} aria-hidden="true" />
          <span className="visually-hidden">{meta.label}</span>
        </span>

        <Field
          name={`fields.${index}.name`}
          errors={errors}
          className="mb-0 flex-grow-1 min-w-0"
        >
          <input
            ref={nameInputRef}
            type="text"
            name={`fields.${index}.name`}
            className="form-control form-control-sm font-monospace"
            value={field.name ?? ''}
            onChange={(event) => onFieldChange({ name: slugifyName(event.target.value) })}
            disabled={deleted || isSystem}
            placeholder="fieldName"
            aria-label={`Field name: ${field.name || meta.label}`}
            spellCheck={false}
          />
        </Field>

        <div className="d-flex align-items-center gap-1 flex-shrink-0">
          {deleted && <span className="badge text-bg-danger">Deleted</span>}
          {hasFieldError && (
            <i
              className="bi bi-exclamation-circle-fill text-danger"
              title="This field has validation errors"
              aria-label="Field has validation errors"
            />
          )}
          {!deleted && (
            <>
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary py-0 px-1"
                onClick={() => onMoveUp?.(index)}
                disabled={index === 0}
                title="Move field up"
                aria-label={`Move field ${field.name || index + 1} up`}
              >
                <i className="bi bi-arrow-up" aria-hidden="true" />
              </button>
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary py-0 px-1"
                onClick={() => onMoveDown?.(index)}
                disabled={index === total - 1}
                title="Move field down"
                aria-label={`Move field ${field.name || index + 1} down`}
              >
                <i className="bi bi-arrow-down" aria-hidden="true" />
              </button>
              {canDuplicate && (
                <button
                  type="button"
                  className="btn btn-sm btn-outline-secondary py-0 px-1"
                  onClick={() => onDuplicate?.(index)}
                  title="Duplicate field"
                  aria-label={`Duplicate field ${field.name || index + 1}`}
                >
                  <i className="bi bi-copy" aria-hidden="true" />
                </button>
              )}
            </>
          )}
          {deleted ? (
            <button
              type="button"
              className="btn btn-sm btn-outline-success"
              onClick={() => onRestore?.(index)}
              title="Restore field"
            >
              <i className="bi bi-arrow-counterclockwise me-1" aria-hidden="true" />
              Restore
            </button>
          ) : (
            canDelete && (
              <button
                type="button"
                className="btn btn-sm btn-outline-danger py-0 px-1"
                onClick={() => onRemove?.(index)}
                title={field.id ? 'Mark field for deletion' : 'Remove field'}
                aria-label={`Remove field ${field.name || index + 1}`}
              >
                <i className="bi bi-trash" aria-hidden="true" />
              </button>
            )
          )}
        </div>
      </div>

      {open && !deleted && (
        <div className="card-body pt-3">
          <div className="row g-3 mb-3">
            {!isAutodate && (
              <div className="col-sm-4">
                <Field errors={errors} name={`fields.${index}.required`} className="mb-0">
                  <Toggle
                    label="Required"
                    checked={!!field.required}
                    onChange={(checked) => onFieldChange({ required: checked })}
                    disabled={requiredLocked}
                  />
                </Field>
              </div>
            )}
            <div className="col-sm-4">
              <Field errors={errors} name={`fields.${index}.hidden`} className="mb-0">
                <Toggle
                  label="Hidden"
                  checked={!!field.hidden}
                  onChange={handleHiddenChange}
                  disabled={hiddenLocked}
                />
              </Field>
            </div>
            <div className="col-sm-4">
              <Field errors={errors} name={`fields.${index}.presentable`} className="mb-0">
                <Toggle
                  label="Presentable"
                  checked={!!field.presentable}
                  onChange={(checked) => onFieldChange({ presentable: checked })}
                  disabled={presentableDisabled}
                />
              </Field>
            </div>
          </div>
          <div className="form-text mb-3">
            Hidden fields are excluded from the JSON API response and filters. Presentable fields are
            preferred in the Superuser UI relation listings.
          </div>

          {!isAutodate && (
            <Field
              label="Help text"
              name={`fields.${index}.help`}
              errors={errors}
              help="Optional help text shown below the field in the record form."
            >
              <textarea
                name={`fields.${index}.help`}
                className="form-control"
                rows={2}
                value={field.help ?? ''}
                onChange={(event) => onFieldChange({ help: event.target.value })}
                placeholder="Optional help text..."
              />
            </Field>
          )}

          <div className="border-top pt-3">
            <div className="small fw-semibold text-body-secondary mb-2">{meta.label} options</div>
            {OptionsComponent ? (
              <OptionsComponent
                field={field}
                fieldIndex={index}
                errors={errors}
                onChange={(patch) => onFieldChange(patch)}
                collection={collection}
                collections={collections}
                disabled={false}
              />
            ) : (
              <div className="text-body-secondary small">No additional options.</div>
            )}
          </div>

          {originalField && originalField.name !== field.name && (
            <div className="form-text mt-2">
              Original field name: <code>{originalField.name}</code>
            </div>
          )}
        </div>
      )}
    </div>
  )
}
