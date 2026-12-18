import Field from '../../../components/Field.jsx'
import Toggle from '../../../components/Toggle.jsx'
import { parseIndex } from './utils.js'

function hasSingleUniqueIndex(indexes, fieldName) {
  return (indexes || []).some((sql) => {
    const parsed = parseIndex(sql)
    if (!parsed || !parsed.unique || parsed.columns.length !== 1) return false
    return parsed.columns[0].name === fieldName
  })
}

export default function PasswordAuthSection({ collection, value, errors, onChange }) {
  const passwordAuth = {
    enabled: value?.enabled !== false,
    identityFields: Array.isArray(value?.identityFields) ? value.identityFields : ['email'],
    ...(value || {}),
  }
  const identityFields = Array.isArray(passwordAuth.identityFields)
    ? passwordAuth.identityFields
    : []
  const fields = (collection?.fields || []).filter(
    (field) =>
      field &&
      !field['@ToDelete'] &&
      !field.hidden &&
      field.name &&
      field.name !== 'email' &&
      hasSingleUniqueIndex(collection?.indexes, field.name),
  )
  const options = Array.from(
    new Set(['email', ...fields.map((field) => field.name), ...identityFields]),
  )

  const update = (patch) => onChange({ ...passwordAuth, ...patch })

  const toggleIdentity = (name, checked) => {
    const next = checked
      ? Array.from(new Set([...identityFields, name]))
      : identityFields.filter((item) => item !== name)
    update({ identityFields: next })
  }

  return (
    <div>
      <Field errors={errors} name="passwordAuth.enabled" className="mb-3">
        <Toggle
          label="Enable"
          checked={!!passwordAuth.enabled}
          onChange={(checked) =>
            update({
              enabled: checked,
              identityFields:
                checked && identityFields.length === 0 ? ['email'] : identityFields,
            })
          }
        />
      </Field>

      <Field
        label="Identity fields"
        name="passwordAuth.identityFields"
        errors={errors}
        help="Only non-hidden fields with a UNIQUE index constraint can be selected. At least one identity field is required when password auth is enabled."
      >
        <div className="border rounded p-2">
          {options.map((name) => (
            <div className="form-check" key={name}>
              <input
                className="form-check-input"
                type="checkbox"
                id={`identity_field_${name}`}
                name="passwordAuth.identityFields"
                value={name}
                checked={identityFields.includes(name)}
                onChange={(event) => toggleIdentity(name, event.target.checked)}
              />
              <label className="form-check-label font-monospace" htmlFor={`identity_field_${name}`}>
                {name}
              </label>
            </div>
          ))}
        </div>
      </Field>
    </div>
  )
}
