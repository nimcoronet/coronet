import { getFieldType } from '../../fields/index.js'
import RecordEditorAuthFields from './RecordEditorAuthFields.jsx'

export default function RecordFormFields({
  collection,
  form,
  sourceRecord,
  errors,
  isNew,
  disabled = false,
  onChange,
  onJsonValidity,
}) {
  const fields = collection?.fields || []
  const pkField = fields.find((field) => field.primaryKey) || fields.find((field) => field.name === 'id')
  const isAuth = collection?.type === 'auth'
  const authExcluded = new Set([
    'id',
    'email',
    'emailVisibility',
    'verified',
    'password',
    'passwordConfirm',
    'tokenKey',
  ])
  const regularFields = fields.filter((field) => {
    if (!field) return false
    if (field.name === 'tokenKey') return false
    if (pkField && (field.id === pkField.id || field.name === pkField.name)) return false
    if (isAuth && authExcluded.has(field.name)) return false
    if (isAuth && field.type === 'password') return false
    return true
  })
  const inputRecord = sourceRecord?.expand
    ? { ...form, expand: sourceRecord.expand }
    : form
  const originalRecord = sourceRecord?.id ? sourceRecord : form

  const renderField = (field) => {
    const { Input } = getFieldType(field.type)
    return (
      <Input
        key={field.id || field.name}
        field={field}
        value={form?.[field.name]}
        onChange={(value) => onChange(field.name, value)}
        onValidityChange={onJsonValidity}
        errors={errors}
        disabled={disabled}
        isNew={isNew}
        record={inputRecord}
        originalRecord={originalRecord}
        collection={collection}
      />
    )
  }

  return (
    <div className="nb-record-form-fields">
      {pkField && renderField(pkField)}

      {isAuth && (
        <RecordEditorAuthFields
          collection={collection}
          form={form}
          errors={errors}
          isNew={isNew}
          disabled={disabled}
          onChange={onChange}
        />
      )}

      {isAuth && regularFields.length > 0 && <hr className="my-3" />}

      {regularFields.map(renderField)}
    </div>
  )
}
