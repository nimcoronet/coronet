import FieldShell from './common.jsx'

export default function PasswordInput({ field, value, onChange, errors, disabled = false }) {
  return (
    <FieldShell field={field} errors={errors}>
      <input
        type="password"
        className="form-control"
        value={value ?? ''}
        onChange={(event) => onChange?.(event.target.value)}
        autoComplete="new-password"
        disabled={disabled}
      />
    </FieldShell>
  )
}

export function PasswordCell() {
  return <span className="text-body-secondary">••••••••</span>
}
