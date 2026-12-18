import Field from '../../../components/Field.jsx'
import Toggle from '../../../components/Toggle.jsx'
import CollapsibleCard from './CollapsibleCard.jsx'
import PasswordAuthSection from './PasswordAuthSection.jsx'
import OAuth2Section from './OAuth2Section.jsx'
import OtpSection from './OtpSection.jsx'
import MfaSection from './MfaSection.jsx'
import EmailTemplatesSection from './EmailTemplatesSection.jsx'
import TokenOptionsSection from './TokenOptionsSection.jsx'
import { DEFAULT_AUTH_TEMPLATES, defaultAuthOptions } from './authDefaults.js'

export default function AuthOptionsTab({ collection, errors, onChange, oauth2Providers = [] }) {
  const defaults = defaultAuthOptions()
  const isSuperusers = collection?.name === '_superusers'
  const passwordAuth = {
    ...defaults.passwordAuth,
    ...(collection?.passwordAuth || {}),
  }
  const authAlert = {
    ...defaults.authAlert,
    ...(collection?.authAlert || {}),
    emailTemplate: {
      ...DEFAULT_AUTH_TEMPLATES.authAlert,
      ...(collection?.authAlert?.emailTemplate || {}),
    },
  }
  const oauth2 = {
    ...defaults.oauth2,
    ...(collection?.oauth2 || {}),
    mappedFields: {
      ...defaults.oauth2.mappedFields,
      ...(collection?.oauth2?.mappedFields || {}),
    },
  }
  const otp = {
    ...defaults.otp,
    ...(collection?.otp || {}),
    emailTemplate: {
      ...DEFAULT_AUTH_TEMPLATES.otp,
      ...(collection?.otp?.emailTemplate || {}),
    },
  }
  const mfa = { ...defaults.mfa, ...(collection?.mfa || {}) }

  const handleOtpChange = (nextOtp) => {
    const patch = { otp: nextOtp }
    if (isSuperusers) patch.mfa = { ...mfa, enabled: nextOtp.enabled }
    onChange(patch)
  }

  const handleMfaChange = (nextMfa) => {
    const patch = { mfa: nextMfa }
    if (isSuperusers) patch.otp = { ...otp, enabled: nextMfa.enabled }
    onChange(patch)
  }

  const handleTemplateChange = (keyPath, template) => {
    if (keyPath === 'otp.emailTemplate') {
      onChange({ otp: { ...otp, emailTemplate: template } })
    } else if (keyPath === 'authAlert.emailTemplate') {
      onChange({ authAlert: { ...authAlert, emailTemplate: template } })
    } else {
      onChange({ [keyPath]: template })
    }
  }

  return (
    <div>
      <Field errors={errors} name="authAlert.enabled" className="mb-3">
        <Toggle
          label="Send email alert for new logins"
          checked={!!authAlert.enabled}
          onChange={(checked) => onChange({ authAlert: { ...authAlert, enabled: checked } })}
        />
      </Field>

      <CollapsibleCard
        title="Identity / Password"
        icon="bi-lock"
        status={passwordAuth.enabled ? 'Enabled' : 'Disabled'}
        error={!!errors?.passwordAuth}
        defaultOpen
      >
        <PasswordAuthSection
          collection={collection}
          value={passwordAuth}
          errors={errors}
          onChange={(next) => onChange({ passwordAuth: next })}
        />
      </CollapsibleCard>

      {!isSuperusers && (
        <CollapsibleCard
          title="OAuth2"
          icon="bi-person-badge"
          status={oauth2.enabled ? 'Enabled' : 'Disabled'}
          error={!!errors?.oauth2}
        >
          <OAuth2Section
            collection={collection}
            value={oauth2}
            errors={errors}
            onChange={(next) => onChange({ oauth2: next })}
            oauth2Providers={oauth2Providers}
          />
        </CollapsibleCard>
      )}

      <CollapsibleCard
        title="One-time password (OTP)"
        icon="bi-clock"
        status={otp.enabled ? 'Enabled' : 'Disabled'}
        error={!!errors?.otp}
      >
        <OtpSection
          value={otp}
          errors={errors}
          onChange={handleOtpChange}
          isSuperusers={isSuperusers}
        />
      </CollapsibleCard>

      <CollapsibleCard
        title="Multi-factor authentication (MFA)"
        icon="bi-shield-check"
        status={mfa.enabled ? 'Enabled' : 'Disabled'}
        error={!!errors?.mfa}
      >
        <MfaSection value={mfa} errors={errors} onChange={handleMfaChange} />
      </CollapsibleCard>

      <EmailTemplatesSection
        collection={collection}
        errors={errors}
        onTemplateChange={handleTemplateChange}
      />

      <div>
        <h6 className="fw-semibold d-flex align-items-center gap-2">
          <i className="bi bi-gear" aria-hidden="true" />
          Other
        </h6>
        <CollapsibleCard
          title="Token options"
          icon="bi-key"
          error={['authToken', 'passwordResetToken', 'emailChangeToken', 'verificationToken', 'fileToken'].some(
            (key) => !!errors?.[key],
          )}
        >
          <TokenOptionsSection
            collection={collection}
            errors={errors}
            onTokenChange={(key, config) => onChange({ [key]: config })}
          />
        </CollapsibleCard>
      </div>
    </div>
  )
}
