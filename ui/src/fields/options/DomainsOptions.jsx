import Field from '../../components/Field.jsx'
import TagsInput from '../../components/TagsInput.jsx'

export default function DomainsOptions({
  field,
  fieldIndex,
  errors,
  onChange,
  disabled = false,
  kind = 'email',
}) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`
  const onlyDomains = Array.isArray(field.onlyDomains) ? field.onlyDomains : []
  const exceptDomains = Array.isArray(field.exceptDomains) ? field.exceptDomains : []
  const onlyDisabled = disabled || exceptDomains.length > 0
  const exceptDisabled = disabled || onlyDomains.length > 0
  const label = kind === 'url' ? 'URL' : 'Email'

  return (
    <>
      <Field
        label="Only domains"
        name={name('onlyDomains')}
        errors={errors}
        help={`Allow only ${label.toLowerCase()}s from these domains (comma or Enter separated).`}
      >
        <TagsInput
          id={`fields_${fieldIndex}_onlyDomains`}
          name={name('onlyDomains')}
          value={onlyDomains}
          onChange={(values) => onChange({ onlyDomains: values })}
          placeholder="e.g. example.com"
          disabled={onlyDisabled}
        />
      </Field>

      <Field
        label="Except domains"
        name={name('exceptDomains')}
        errors={errors}
        help={`Reject ${label.toLowerCase()}s from these domains (comma or Enter separated).`}
      >
        <TagsInput
          id={`fields_${fieldIndex}_exceptDomains`}
          name={name('exceptDomains')}
          value={exceptDomains}
          onChange={(values) => onChange({ exceptDomains: values })}
          placeholder="e.g. example.com"
          disabled={exceptDisabled}
        />
      </Field>

      {(onlyDomains.length > 0 || exceptDomains.length > 0) && (
        <div className="form-text">
          Only domains and Except domains cannot be used together. Clear the active list to switch.
        </div>
      )}
    </>
  )
}
