import Field from '../../../components/Field.jsx'
import RuleInput from '../../../components/RuleInput.jsx'
import Toggle from '../../../components/Toggle.jsx'
import { resolveError } from '../../../pb.js'

function toInt(value) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) ? parsed : 0
}

export default function MfaSection({ value, errors, onChange }) {
  const mfa = { enabled: false, duration: 600, rule: '', ...(value || {}) }
  const update = (patch) => onChange({ ...mfa, ...patch })
  const ruleError = resolveError(errors, 'mfa.rule')

  return (
    <div>
      <div className="alert alert-info py-2 small">
        <i className="bi bi-info-circle me-2" aria-hidden="true" />
        Multi-factor authentication requires at least 2 different auth methods to be enabled (for
        example password + OTP or password + OAuth2).{' '}
        <a
          href="https://pocketbase.io/docs/authentication/#mfa"
          target="_blank"
          rel="noopener noreferrer"
        >
          Learn more
          <i className="bi bi-box-arrow-up-right ms-1 small" aria-hidden="true" />
        </a>
      </div>

      <Field errors={errors} name="mfa.enabled" className="mb-3">
        <Toggle
          label="Enable"
          checked={!!mfa.enabled}
          onChange={(checked) => update({ enabled: checked })}
        />
      </Field>

      <Field
        label="Max duration between 2 authentications (in seconds)"
        name="mfa.duration"
        errors={errors}
        help="How long the MFA session remains valid (min 10 seconds)."
      >
        <input
          type="number"
          name="mfa.duration"
          className="form-control"
          min={1}
          step={1}
          required
          value={mfa.duration ?? ''}
          onChange={(event) => update({ duration: toInt(event.target.value) })}
        />
      </Field>

      <div className="mb-1">
        <RuleInput
          id="mfa.rule"
          name="mfa.rule"
          label="MFA rule"
          value={mfa.rule ?? ''}
          onChange={(next) => update({ rule: next ?? '' })}
          nullable={false}
          placeholder="Leave empty to require MFA for everyone"
          help="Optional rule limiting which records must use MFA, e.g. email != ''."
        />
        {ruleError ? (
          <div
            className="invalid-feedback d-block nb-field-error"
            style={{ marginTop: '-0.75rem', marginBottom: '0.75rem' }}
          >
            {ruleError}
          </div>
        ) : null}
      </div>
    </div>
  )
}
