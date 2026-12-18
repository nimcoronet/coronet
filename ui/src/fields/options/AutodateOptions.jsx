import Field from '../../components/Field.jsx'

export default function AutodateOptions({ field, fieldIndex, errors, onChange, disabled = false }) {
  const name = (prop) => `fields.${fieldIndex}.${prop}`
  const onCreate = !!field.onCreate
  const onUpdate = !!field.onUpdate
  const current = onCreate && onUpdate ? 'both' : onCreate ? 'create' : onUpdate ? 'update' : ''
  const locked = disabled || (!!field.system && !!field.id)

  const handleChange = (value) => {
    onChange({
      onCreate: value === 'create' || value === 'both',
      onUpdate: value === 'update' || value === 'both',
    })
  }

  return (
    <Field
      label="Auto set on"
      name={name('onCreate')}
      errors={errors}
      help={
        locked
          ? 'System autodate settings cannot be changed.'
          : 'Whether the field value should be automatically set on record create and/or update.'
      }
    >
      <select
        name={name('onCreate')}
        className="form-select"
        value={current}
        onChange={(event) => handleChange(event.target.value)}
        disabled={locked}
      >
        <option value="create">Create</option>
        <option value="update">Update</option>
        <option value="both">Create/Update</option>
      </select>
    </Field>
  )
}
