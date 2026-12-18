import Field from '../../components/Field.jsx'
import { localInputToUtc, utcToLocalInput } from './dateUtils.js'

export default function DateOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`

  return (
    <div className="row g-3">
      <div className="col-sm-6">
        <Field
          label="Min (Local)"
          name={name('min')}
          errors={errors}
          help="Minimum allowed datetime."
        >
          <input
            type="datetime-local"
            name={name('min')}
            className="form-control"
            step={1}
            value={utcToLocalInput(field.min)}
            onChange={(event) => onChange({ min: localInputToUtc(event.target.value) })}
            disabled={disabled}
          />
        </Field>
      </div>
      <div className="col-sm-6">
        <Field
          label="Max (Local)"
          name={name('max')}
          errors={errors}
          help="Maximum allowed datetime."
        >
          <input
            type="datetime-local"
            name={name('max')}
            className="form-control"
            step={1}
            value={utcToLocalInput(field.max)}
            onChange={(event) => onChange({ max: localInputToUtc(event.target.value) })}
            disabled={disabled}
          />
        </Field>
      </div>
    </div>
  )
}
