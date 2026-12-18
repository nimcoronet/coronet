import Field from '../components/Field.jsx'
import { getFieldIcon } from './icons.js'

export default function FieldShell({
  field,
  errors,
  help,
  labelExtra,
  children,
  className = '',
  id,
}) {
  const icon = getFieldIcon(field?.type)
  return (
    <Field
      label={
        <span className="d-inline-flex align-items-center gap-1">
          <i className={`bi ${icon} text-body-secondary`} aria-hidden="true" />
          <span>{field?.name}</span>
          {field?.required ? (
            <span className="text-danger" title="Required field" aria-label="Required">
              *
            </span>
          ) : null}
        </span>
      }
      name={field?.name}
      errors={errors}
      help={help !== undefined ? help : field?.help}
      labelExtra={labelExtra}
      className={className}
      id={id}
    >
      {children}
    </Field>
  )
}

export function RequiredHint({ field }) {
  if (!field?.required) return null
  return <span className="badge text-bg-secondary fw-normal">Required</span>
}
