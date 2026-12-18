import Field from '../../components/Field.jsx'

function toInt(value, fallback = 0) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : fallback
}

export default function RelationOptions({
  field,
  fieldIndex,
  errors,
  onChange,
  collection,
  collections = [],
  disabled = false,
}) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`
  const maxSelect = field.maxSelect ?? 1
  const multiple = maxSelect > 1
  const minSelect = field.minSelect ?? 0
  const collectionId = field.collectionId || ''

  const targetCollections = [...collections]
    .filter((item) => item && !item['@toDelete'])
    .filter((item) => item.type !== 'view' || collection?.type === 'view')
    .filter((item) => item.id || item.name)
    .sort((a, b) => String(a.name || '').localeCompare(String(b.name || '')))

  const handleMode = (mode) => {
    if (mode === 'single') {
      onChange({ maxSelect: 1, minSelect: 0 })
    } else {
      onChange({ maxSelect: maxSelect > 1 ? maxSelect : 10, minSelect })
    }
  }

  const handleMinSelect = (raw) => {
    const nextMin = toInt(raw, 0)
    const patch = { minSelect: nextMin }
    if (multiple && nextMin > maxSelect) patch.maxSelect = nextMin
    onChange(patch)
  }

  const handleMaxSelect = (raw) => {
    let nextMax = toInt(raw, 2)
    if (nextMax < 2) nextMax = 2
    const patch = { maxSelect: nextMax }
    if (minSelect > nextMax) patch.minSelect = nextMax
    onChange(patch)
  }

  return (
    <>
      <Field
        label="Collection"
        name={name('collectionId')}
        errors={errors}
        help={
          field.id
            ? 'The related collection cannot be changed for an existing relation field.'
            : 'Select the collection to relate to.'
        }
      >
        <select
          name={name('collectionId')}
          className="form-select"
          value={collectionId}
          onChange={(event) => onChange({ collectionId: event.target.value })}
          disabled={disabled || !!field.id}
        >
          <option value="">Select collection*</option>
          {targetCollections.map((item) => (
            <option key={item.id || item.name} value={item.id || item.name}>
              {item.name}
            </option>
          ))}
        </select>
      </Field>

      <div className="row g-3 mb-3">
        <div className="col-sm-6">
          <label className="form-label mb-1" htmlFor={`fields_${fieldIndex}_relation_mode`}>
            Selection
          </label>
          <select
            id={`fields_${fieldIndex}_relation_mode`}
            className="form-select"
            value={multiple ? 'multiple' : 'single'}
            onChange={(event) => handleMode(event.target.value)}
            disabled={disabled}
          >
            <option value="single">Single</option>
            <option value="multiple">Multiple</option>
          </select>
        </div>
        {multiple && (
          <div className="col-sm-6">
            <Field label="Max select" name={name('maxSelect')} errors={errors} className="mb-0">
              <input
                type="number"
                name={name('maxSelect')}
                className="form-control"
                min={2}
                step={1}
                value={maxSelect}
                onChange={(event) => handleMaxSelect(event.target.value)}
                disabled={disabled}
              />
            </Field>
          </div>
        )}
      </div>

      {multiple && (
        <Field
          label="Min select"
          name={name('minSelect')}
          errors={errors}
          help="Minimum number of related records that must be selected (0 = no minimum)."
        >
          <input
            type="number"
            name={name('minSelect')}
            className="form-control"
            min={0}
            max={maxSelect}
            step={1}
            value={minSelect}
            onChange={(event) => handleMinSelect(event.target.value)}
            disabled={disabled}
          />
        </Field>
      )}

      <Field label="Cascade delete" name={name('cascadeDelete')} errors={errors} className="mb-0">
        <select
          name={name('cascadeDelete')}
          className="form-select"
          value={field.cascadeDelete ? 'true' : 'false'}
          onChange={(event) => onChange({ cascadeDelete: event.target.value === 'true' })}
          disabled={disabled}
        >
          <option value="false">False</option>
          <option value="true">True</option>
        </select>
      </Field>
    </>
  )
}
