import Field from '../../../components/Field.jsx'
import Toggle from '../../../components/Toggle.jsx'

function toInt(value) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) ? parsed : 0
}

export default function OtpSection({ value, errors, onChange, isSuperusers = false }) {
  const otp = { enabled: false, duration: 180, length: 8, ...(value || {}) }
  const update = (patch) => onChange({ ...otp, ...patch })

  return (
    <div>
      <Field errors={errors} name="otp.enabled" className="mb-3">
        <Toggle
          label="Enable"
          checked={!!otp.enabled}
          onChange={(checked) => update({ enabled: checked })}
        />
      </Field>
      {isSuperusers && (
        <div className="form-text mb-3" style={{ marginTop: '-0.75rem' }}>
          Superusers can have OTP only as part of Two-factor authentication.
        </div>
      )}

      <div className="row g-3">
        <div className="col-sm-6">
          <Field
            label="Duration (in seconds)"
            name="otp.duration"
            errors={errors}
            help="How long an OTP code remains valid (min 10 seconds)."
          >
            <input
              type="number"
              name="otp.duration"
              className="form-control"
              min={1}
              step={1}
              required
              value={otp.duration ?? ''}
              onChange={(event) => update({ duration: toInt(event.target.value) })}
            />
          </Field>
        </div>
        <div className="col-sm-6">
          <Field
            label="Generated password length"
            name="otp.length"
            errors={errors}
            help="Number of characters in the generated OTP code."
          >
            <input
              type="number"
              name="otp.length"
              className="form-control"
              min={1}
              step={1}
              required
              value={otp.length ?? ''}
              onChange={(event) => update({ length: toInt(event.target.value) })}
            />
          </Field>
        </div>
      </div>
    </div>
  )
}
