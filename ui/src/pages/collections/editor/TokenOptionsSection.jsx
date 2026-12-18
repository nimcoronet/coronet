import Field from '../../../components/Field.jsx'
import { DEFAULT_TOKEN_DURATIONS } from './authDefaults.js'
import { randomSecret } from './utils.js'

const DEFAULT_DURATIONS = DEFAULT_TOKEN_DURATIONS

const TOKEN_LABELS = {
  authToken: 'Auth',
  verificationToken: 'Email verification',
  passwordResetToken: 'Password reset',
  emailChangeToken: 'Email change',
  fileToken: 'Protected file',
}

function toInt(value) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) ? parsed : 0
}

export default function TokenOptionsSection({ collection, errors, onTokenChange }) {
  const isSuperusers = collection?.name === '_superusers'
  const tokenKeys = isSuperusers
    ? ['authToken', 'passwordResetToken', 'fileToken']
    : ['authToken', 'verificationToken', 'passwordResetToken', 'emailChangeToken', 'fileToken']

  return (
    <div>
      {tokenKeys.map((key) => {
        const current = collection?.[key] || {}
        const config = {
          ...current,
          duration: current.duration ?? DEFAULT_DURATIONS[key],
        }
        const hasSecret = typeof config.secret === 'string' && config.secret.length > 0
        const toggleSecret = () => {
          if (hasSecret) {
            const { secret: _secret, ...rest } = config
            onTokenChange(key, rest)
          } else {
            onTokenChange(key, { ...config, secret: randomSecret(50) })
          }
        }
        return (
          <div key={key} className="mb-3">
            <Field
              label={`${TOKEN_LABELS[key]} duration (in seconds)`}
              name={`${key}.duration`}
              errors={errors}
              help="Duration in seconds (min 10 seconds)."
            >
              <input
                type="number"
                name={`${key}.duration`}
                className="form-control"
                min={1}
                step={1}
                required
                value={config.duration ?? ''}
                onChange={(event) =>
                  onTokenChange(key, { ...config, duration: toInt(event.target.value) })
                }
              />
            </Field>
            <button
              type="button"
              className={`btn btn-sm btn-link p-0 ${
                hasSecret ? 'text-success' : 'text-decoration-none'
              }`}
              onClick={toggleSecret}
            >
              <i
                className={`bi ${hasSecret ? 'bi-check-circle-fill' : 'bi-arrow-repeat'} me-1`}
                aria-hidden="true"
              />
              {hasSecret
                ? 'All previously issued tokens will be invalidated on save (click to undo)'
                : 'Invalidate all previously issued tokens'}
            </button>
          </div>
        )
      })}
    </div>
  )
}
