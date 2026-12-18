import Field from '../../components/Field.jsx'

function toInt(value) {
  if (value === '') return 0
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) ? parsed : 0
}

export default function TextOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`

  return (
    <>
      <div className="row g-3">
        <div className="col-sm-6">
          <Field
            label="Min length"
            name={name('min')}
            errors={errors}
            help="Minimum number of characters (0 = no limit)."
          >
            <input
              type="number"
              name={name('min')}
              className="form-control"
              min={0}
              step={1}
              value={field.min ?? 0}
              onChange={(event) => onChange({ min: Math.max(0, toInt(event.target.value)) })}
              disabled={disabled}
            />
          </Field>
        </div>
        <div className="col-sm-6">
          <Field
            label="Max length"
            name={name('max')}
            errors={errors}
            help="Maximum number of characters (0 = default 5000)."
          >
            <input
              type="number"
              name={name('max')}
              className="form-control"
              min={0}
              step={1}
              value={field.max ?? 0}
              onChange={(event) => onChange({ max: Math.max(0, toInt(event.target.value)) })}
              disabled={disabled}
            />
          </Field>
        </div>
      </div>

      <Field
        label="Pattern"
        name={name('pattern')}
        errors={errors}
        help="Optional regular expression that the value must match."
      >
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

      <Field
        label="Autogenerate pattern"
        name={name('autogeneratePattern')}
        errors={errors}
        help="Optional regex pattern used to generate a random value when the field is left empty on create."
      >
        <input
          type="text"
          name={name('autogeneratePattern')}
          className="form-control font-monospace"
          value={field.autogeneratePattern ?? ''}
          onChange={(event) => onChange({ autogeneratePattern: event.target.value })}
          placeholder="[a-z0-9]{15}"
          spellCheck={false}
          disabled={disabled}
        />
      </Field>
    </>
  )
}
