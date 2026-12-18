import Field from '../../components/Field.jsx'

function toInt(value, fallback = 0) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : fallback
}

export default function PasswordOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`

  return (
    <>
      <div className="row g-3">
        <div className="col-sm-6">
          <Field
            label="Min length"
            name={name('min')}
            errors={errors}
            help="Minimum password length (0-71)."
          >
            <input
              type="number"
              name={name('min')}
              className="form-control"
              min={0}
              max={71}
              step={1}
              value={field.min ?? 0}
              onChange={(event) => onChange({ min: toInt(event.target.value) })}
              placeholder="No min limit"
              disabled={disabled}
            />
          </Field>
        </div>
        <div className="col-sm-6">
          <Field
            label="Max length"
            name={name('max')}
            errors={errors}
            help="Maximum password length (0-71)."
          >
            <input
              type="number"
              name={name('max')}
              className="form-control"
              min={0}
              max={71}
              step={1}
              value={field.max ?? 0}
              onChange={(event) => onChange({ max: toInt(event.target.value) })}
              placeholder="Up to 71 chars"
              disabled={disabled}
            />
          </Field>
        </div>
      </div>

      <div className="row g-3">
        <div className="col-sm-6">
          <Field
            label="Bcrypt cost"
            name={name('cost')}
            errors={errors}
            help="4-31 (0 = default 10)."
          >
            <input
              type="number"
              name={name('cost')}
              className="form-control"
              min={0}
              max={31}
              step={1}
              value={field.cost ?? 0}
              onChange={(event) => onChange({ cost: toInt(event.target.value) })}
              placeholder="Default to 10"
              disabled={disabled}
            />
          </Field>
        </div>
        <div className="col-sm-6">
          <Field label="Pattern" name={name('pattern')} errors={errors} help="Optional regex pattern.">
            <input
              type="text"
              name={name('pattern')}
              className="form-control font-monospace"
              value={field.pattern ?? ''}
              onChange={(event) => onChange({ pattern: event.target.value })}
              placeholder="^\w+$"
              spellCheck={false}
              disabled={disabled}
            />
          </Field>
        </div>
      </div>
    </>
  )
}
