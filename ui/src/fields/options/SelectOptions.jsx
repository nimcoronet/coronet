import Field from '../../components/Field.jsx'
import TagsInput from '../../components/TagsInput.jsx'

function toPositiveInt(value, fallback = 2) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed >= 1 ? parsed : fallback
}

export default function SelectOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`
  const values = Array.isArray(field.values) ? field.values : []
  const maxSelect = field.maxSelect ?? 1
  const multiple = maxSelect > 1

  const handleValues = (nextValues) => {
    const patch = { values: nextValues }
    if (multiple && nextValues.length > 0 && maxSelect > nextValues.length) {
      patch.maxSelect = Math.max(1, nextValues.length)
    }
    onChange(patch)
  }

  const handleMode = (mode) => {
    if (mode === 'single') {
      onChange({ maxSelect: 1 })
    } else {
      const count = Math.max(values.length, 2)
      onChange({ maxSelect: count })
    }
  }

  const handleMaxSelect = (raw) => {
    let next = toPositiveInt(raw, 2)
    if (next < 2) next = 2
    if (values.length > 0 && next > values.length) next = Math.max(1, values.length)
    onChange({ maxSelect: next })
  }

  return (
    <>
      <div className="row g-3 mb-3">
        <div className="col-sm-6">
          <label className="form-label mb-1" htmlFor={`fields_${fieldIndex}_select_mode`}>
            Selection
          </label>
          <select
            id={`fields_${fieldIndex}_select_mode`}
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
            <Field
              label="Max select"
              name={name('maxSelect')}
              errors={errors}
              className="mb-0"
              help={values.length ? `Between 2 and ${Math.max(values.length, 1)}.` : undefined}
            >
              <input
                type="number"
                name={name('maxSelect')}
                className="form-control"
                min={2}
                max={values.length || undefined}
                step={1}
                value={maxSelect}
                onChange={(event) => handleMaxSelect(event.target.value)}
                disabled={disabled}
              />
            </Field>
          </div>
        )}
      </div>

      <Field
        label="Values"
        name={name('values')}
        errors={errors}
        help="Available choices (comma or Enter separated)."
      >
        <TagsInput
          id={`fields_${fieldIndex}_values`}
          name={name('values')}
          value={values}
          onChange={handleValues}
          placeholder="Add choices..."
          disabled={disabled}
        />
      </Field>
    </>
  )
}
