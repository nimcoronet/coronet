import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'

function toInt(value) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0
}

export default function EditorOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`

  return (
    <>
      <Field
        label="Max size (bytes)"
        name={name('maxSize')}
        errors={errors}
        help="Maximum allowed content size in bytes (0 = default ~5MB)."
      >
        <input
          type="number"
          name={name('maxSize')}
          className="form-control"
          min={0}
          step={1}
          value={field.maxSize ?? 0}
          onChange={(event) => onChange({ maxSize: toInt(event.target.value) })}
          placeholder="~5MB (default)"
          disabled={disabled}
        />
      </Field>

      <Field errors={errors} name={name('convertURLs')} className="mb-0">
        <Toggle
          label="Strip URLs domain"
          checked={!!field.convertURLs}
          onChange={(checked) => onChange({ convertURLs: checked })}
          disabled={disabled}
        />
      </Field>
    </>
  )
}
