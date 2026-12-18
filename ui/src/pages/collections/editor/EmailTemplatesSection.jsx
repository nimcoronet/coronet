import CollapsibleCard from './CollapsibleCard.jsx'
import CopyButton from '../../../components/CopyButton.jsx'
import Field from '../../../components/Field.jsx'
import { getByPath } from '../../../pb.js'
import { DEFAULT_AUTH_TEMPLATES } from './authDefaults.js'

const TEMPLATE_DEFS = [
  {
    key: 'verificationTemplate',
    title: 'Default Verification email template',
    placeholders: ['{APP_NAME}', '{APP_URL}', '{RECORD:*}', '{TOKEN}'],
  },
  {
    key: 'resetPasswordTemplate',
    title: 'Default Password reset email template',
    placeholders: ['{APP_NAME}', '{APP_URL}', '{RECORD:*}', '{TOKEN}'],
  },
  {
    key: 'confirmEmailChangeTemplate',
    title: 'Default Confirm email change email template',
    placeholders: ['{APP_NAME}', '{APP_URL}', '{RECORD:*}', '{TOKEN}'],
  },
  {
    key: 'otp.emailTemplate',
    title: 'Default OTP email template',
    placeholders: ['{APP_NAME}', '{APP_URL}', '{RECORD:*}', '{TOKEN}', '{OTP}', '{OTP_ID}'],
  },
  {
    key: 'authAlert.emailTemplate',
    title: 'Default Login alert email template',
    placeholders: ['{APP_NAME}', '{APP_URL}', '{RECORD:*}', '{ALERT_INFO}'],
  },
]

const DEFAULT_BY_KEY = {
  verificationTemplate: DEFAULT_AUTH_TEMPLATES.verificationTemplate,
  resetPasswordTemplate: DEFAULT_AUTH_TEMPLATES.resetPasswordTemplate,
  confirmEmailChangeTemplate: DEFAULT_AUTH_TEMPLATES.confirmEmailChangeTemplate,
  'otp.emailTemplate': DEFAULT_AUTH_TEMPLATES.otp,
  'authAlert.emailTemplate': DEFAULT_AUTH_TEMPLATES.authAlert,
}

export default function EmailTemplatesSection({ collection, errors, onTemplateChange }) {
  const getTemplate = (key) => {
    let value
    if (key === 'otp.emailTemplate') value = collection?.otp?.emailTemplate
    else if (key === 'authAlert.emailTemplate') value = collection?.authAlert?.emailTemplate
    else value = collection?.[key]
    const resolved = value ?? DEFAULT_BY_KEY[key]
    return {
      subject: resolved?.subject ?? '',
      body: resolved?.body ?? '',
    }
  }

  return (
    <div className="mb-3">
      <h6 className="fw-semibold d-flex align-items-center gap-2">
        <i className="bi bi-envelope" aria-hidden="true" />
        Mail templates
      </h6>
      {TEMPLATE_DEFS.map((def) => {
        const template = getTemplate(def.key)
        const templateHasError = !!getByPath(errors, def.key)
        const update = (patch) => onTemplateChange(def.key, { ...template, ...patch })
        return (
          <CollapsibleCard
            key={def.key}
            title={def.title}
            icon="bi-envelope-at"
            error={templateHasError}
          >
            <div className="small text-body-secondary mb-2 d-flex flex-wrap align-items-center gap-2">
              <span>Placeholders:</span>
              {def.placeholders.map((placeholder) => (
                <span
                  key={placeholder}
                  className="d-inline-flex align-items-center gap-1"
                >
                  <code>{placeholder}</code>
                  <CopyButton
                    text={placeholder}
                    title={`Copy ${placeholder}`}
                    className="btn btn-sm btn-outline-secondary py-0 px-1"
                  />
                </span>
              ))}
            </div>

            <Field label="Subject" name={`${def.key}.subject`} errors={errors}>
              <input
                type="text"
                name={`${def.key}.subject`}
                className="form-control"
                required
                value={template.subject}
                onChange={(event) => update({ subject: event.target.value })}
              />
            </Field>

            <Field label="Body (HTML)" name={`${def.key}.body`} errors={errors} className="mb-0">
              <textarea
                name={`${def.key}.body`}
                className="form-control font-monospace"
                rows={8}
                required
                value={template.body}
                onChange={(event) => update({ body: event.target.value })}
                spellCheck={false}
              />
            </Field>
          </CollapsibleCard>
        )
      })}
    </div>
  )
}
