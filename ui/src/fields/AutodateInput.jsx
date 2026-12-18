import FieldShell from './common.jsx'
import FormattedDate from '../components/FormattedDate.jsx'

export default function AutodateInput({ field, value }) {
  const mode =
    field.onCreate && field.onUpdate
      ? 'on create and update'
      : field.onUpdate
        ? 'on update'
        : 'on create'
  return (
    <FieldShell field={field} help={`Automatically set ${mode}. Read-only.`}>
      <div className="form-control-plaintext py-1">
        {value ? (
          <FormattedDate value={value} />
        ) : (
          <span className="text-body-secondary">Auto set {mode}</span>
        )}
      </div>
    </FieldShell>
  )
}

export function AutodateCell({ value, short = true }) {
  return <FormattedDate value={value} short={short} />
}
