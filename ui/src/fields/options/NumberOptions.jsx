import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'

function toNullableNumber(raw) {
  if (raw === '') return null
  const parsed = Number(raw)
  return Number.isFinite(parsed) ? parsed : null
}

export default function NumberOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`

  return (
    <>
      <div className="row g-3">
        <div className="col-sm-6">
          <Field label="Min" name={name('min')} errors={errors} help="Minimum allowed value.">
            <input
              type="number"
              name={name('min')}
              className="form-control"
              step="any"
              value={field.min ?? ''}
              onChange={(event) => onChange({ min: toNullableNumber(event.target.value) })}
              placeholder="No min limit"
              disabled={disabled}
            />
          </Field>
        </div>
        <div className="col-sm-6">
          <Field label="Max" name={name('max')} errors={errors} help="Maximum allowed value.">
            <input
              type="number"
              name={name('max')}
              className="form-control"
              step="any"
              value={field.max ?? ''}
              onChange={(event) => onChange({ max: toNullableNumber(event.target.value) })}
              placeholder="No max limit"
              disabled={disabled}
            />
          </Field>
        </div>
      </div>

      <Field errors={errors} name={name('onlyInt')} className="mb-0">
        <Toggle
          label="No decimals (integer only)"
          checked={!!field.onlyInt}
          onChange={(checked) => onChange({ onlyInt: checked })}
          disabled={disabled}
        />
      </Field>
    </>
  )
}
