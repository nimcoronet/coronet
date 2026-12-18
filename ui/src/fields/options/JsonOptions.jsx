import Field from '../../components/Field.jsx'

function toInt(value) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0
}

export default function JsonOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`

  return (
    <>
      <Field
        label="Max size (bytes)"
        name={name('maxSize')}
        errors={errors}
        help="Maximum allowed JSON size in bytes (0 = default ~1MB)."
      >
        <input
          type="number"
          name={name('maxSize')}
          className="form-control"
          min={0}
          step={1}
          value={field.maxSize ?? 0}
          onChange={(event) => onChange({ maxSize: toInt(event.target.value) })}
          placeholder="~1MB (default)"
          disabled={disabled}
        />
      </Field>

      <details className="small text-body-secondary">
        <summary className="nb-cursor-pointer">String value normalizations</summary>
        <div className="mt-2">
          Valid JSON strings are stored as JSON values. String inputs like <code>"true"</code>,{' '}
          <code>"123"</code>, arrays and objects are normalized automatically; wrap plain strings
          when you need to preserve them as strings (e.g. <code>{'{"data":"value"}'}</code>).
        </div>
      </details>
    </>
  )
}
