import { useEffect, useState } from 'react'
import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'
import FieldShell from '../../fields/common.jsx'
import EmailInput from '../../fields/EmailInput.jsx'
import { copyTextToClipboard, randomString } from '../../fields/utils.js'
import { resolveError } from '../../pb.js'
import { useConfirm } from '../../components/Confirm.jsx'
import { useToast } from '../../components/Toasts.jsx'

function AuthFlag({ id, label, help, checked, onChange, disabled, error }) {
  return (
    <div className="mb-3">
      <Toggle id={id} label={label} checked={checked} onChange={onChange} disabled={disabled} />
      {help ? <div className="form-text">{help}</div> : null}
      {error ? <div className="invalid-feedback d-block nb-field-error">{error}</div> : null}
    </div>
  )
}

export default function RecordEditorAuthFields({
  collection,
  form,
  errors,
  isNew,
  disabled = false,
  onChange,
}) {
  const confirm = useConfirm()
  const toast = useToast()
  const [changePassword, setChangePassword] = useState(!!isNew)
  const [, forceTick] = useState(0)

  useEffect(() => {
    setChangePassword(!!isNew)
  }, [isNew, collection?.id])

  const emailField =
    (collection?.fields || []).find((field) => field.name === 'email' && field.type === 'email') || {
      id: 'email',
      name: 'email',
      type: 'email',
      required: true,
      hidden: false,
      help: '',
    }
  const passwordField =
    (collection?.fields || []).find((field) => field.type === 'password' || field.name === 'password') || {
      id: 'password',
      name: 'password',
      type: 'password',
      min: 8,
      max: 71,
      help: '',
    }
  const isSuperusers = collection?.name === '_superusers'
  const showVerified = !isSuperusers
  const minLen = Number(passwordField.min) > 0 ? Number(passwordField.min) : undefined
  const maxLen = Number(passwordField.max) > 0 ? Number(passwordField.max) : undefined
  const passwordRequired = !!isNew || !!passwordField.required

  const handleVerifiedChange = async (next) => {
    if (isNew) {
      onChange('verified', next)
      return
    }
    const prev = !!form.verified
    if (next === prev) return
    const ok = await confirm(
      `Do you really want to manually change the verified account state from "${prev}" to "${next}"?`,
      {
        title: 'Change verified state',
        yesText: next ? 'Yes, verify' : 'Yes, unverify',
      },
    )
    if (ok) onChange('verified', next)
    else forceTick((value) => value + 1)
  }

  const toggleChangePassword = (checked) => {
    setChangePassword(checked)
    if (!checked) {
      onChange('password', '')
      onChange('passwordConfirm', '')
    }
  }

  const generatePassword = async () => {
    const password = randomString(20)
    onChange('password', password)
    onChange('passwordConfirm', password)
    try {
      await copyTextToClipboard(password)
      toast.info('Generated and copied random password to clipboard.')
    } catch {
      toast.info('Generated a random password.')
    }
  }

  return (
    <div className="nb-auth-fields">
      <EmailInput
        field={emailField}
        value={form.email}
        onChange={(value) => onChange('email', value)}
        errors={errors}
        disabled={disabled}
      />

      <div className="row g-0 g-md-3">
        <div className="col-md-6">
          <AuthFlag
            id="auth-email-visibility"
            label="Email visibility (public)"
            help="Allow everyone to view the record email."
            checked={!!form.emailVisibility}
            onChange={(checked) => onChange('emailVisibility', checked)}
            disabled={disabled}
            error={resolveError(errors, 'emailVisibility')}
          />
        </div>
        {showVerified && (
          <div className="col-md-6">
            <AuthFlag
              id="auth-verified"
              label="Verified"
              help="Mark the account email as verified."
              checked={!!form.verified}
              onChange={handleVerifiedChange}
              disabled={disabled}
              error={resolveError(errors, 'verified')}
            />
          </div>
        )}
      </div>

      {!isNew && (
        <div className="mb-2">
          <Toggle
            id="auth-change-password"
            label="Change password"
            checked={changePassword}
            onChange={toggleChangePassword}
            disabled={disabled}
          />
        </div>
      )}

      {changePassword && (
        <div className="border rounded p-3 bg-body-tertiary mb-3">
          <FieldShell
            field={{
              ...passwordField,
              type: 'password',
              name: 'password',
              required: passwordRequired,
            }}
            errors={errors}
            help={passwordField.help}
            labelExtra={
              <button
                type="button"
                className="btn btn-sm btn-outline-secondary"
                onClick={generatePassword}
                disabled={disabled}
              >
                <i className="bi bi-shuffle me-1" aria-hidden="true" />
                Generate random
              </button>
            }
          >
            <input
              type="password"
              className="form-control"
              value={form.password || ''}
              onChange={(event) => onChange('password', event.target.value)}
              autoComplete="new-password"
              disabled={disabled}
              minLength={minLen}
              maxLength={maxLen}
              required={passwordRequired}
            />
          </FieldShell>
          <Field
            label="Confirm password"
            name="passwordConfirm"
            errors={errors}
          >
            <input
              type="password"
              className="form-control"
              value={form.passwordConfirm || ''}
              onChange={(event) => onChange('passwordConfirm', event.target.value)}
              autoComplete="new-password"
              disabled={disabled}
              required={passwordRequired}
            />
          </Field>
        </div>
      )}
    </div>
  )
}
