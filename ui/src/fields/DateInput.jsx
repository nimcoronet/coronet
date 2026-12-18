import FieldShell from './common.jsx'
import FormattedDate from '../components/FormattedDate.jsx'
import { localInputToUtc, localTimezoneLabel, utcToLocalInput } from './date.js'

export default function DateInput({ field, value, onChange, errors, disabled = false }) {
  const localValue = utcToLocalInput(value)
  const min = field.min ? utcToLocalInput(field.min) : ''
  const max = field.max ? utcToLocalInput(field.max) : ''
  return (
    <FieldShell
      field={field}
      errors={errors}
      help={
        field.help ||
        `Local time (${localTimezoneLabel()}); stored as UTC.`
      }
    >
      <input
        type="datetime-local"
        step="1"
        className="form-control"
        value={localValue}
        min={min || undefined}
        max={max || undefined}
        onChange={(event) => onChange?.(localInputToUtc(event.target.value))}
        disabled={disabled}
      />
    </FieldShell>
  )
}

export function DateCell({ value, short = true }) {
  return <FormattedDate value={value} short={short} />
}
