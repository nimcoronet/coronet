import Field from '../../components/Field.jsx'
import { hasErrorsAt, joinList, splitList } from './settingsCommon.jsx'
import ApplicationSection from './ApplicationSection.jsx'

export default function SuperuserIPsSection({ value, onChange, errors, healthInfo, disabled }) {
  const currentIP = healthInfo?.realIP || ''
  const list = splitList(value)
  const enabled = list.length > 0

  const addCurrentIP = () => {
    if (!currentIP) return
    if (list.includes(currentIP)) return
    onChange(joinList([...list, currentIP]))
  }

  return (
    <ApplicationSection
      title="Superuser IPs"
      icon="bi-person-lock"
      summary={enabled ? 'Enabled' : 'Disabled'}
      error={hasErrorsAt(errors, 'superuserIPs')}
    >
      <p className="small text-body-secondary">
        Restrict superuser dashboard access to a comma-separated list of IP addresses or CIDR
        ranges. Leave empty to allow superusers to authenticate from any IP address.
      </p>

      <Field
        label="Allowed superuser IPs"
        name="superuserIPs"
        errors={errors}
        help={
          <>
            Comma-separated IP addresses or CIDR ranges. Leave empty for no restriction.
            {currentIP ? (
              <>
                {' '}
                Your current IP:{' '}
                <button
                  type="button"
                  className="btn btn-sm btn-link p-0 align-baseline"
                  onClick={addCurrentIP}
                  disabled={disabled || list.includes(currentIP)}
                >
                  {currentIP} (you)
                </button>
              </>
            ) : null}
          </>
        }
      >
        <div className="input-group">
          <input
            type="text"
            className="form-control"
            name="superuserIPs"
            value={value}
            onChange={(event) => onChange(event.target.value)}
            placeholder="Leave empty for no restriction"
            autoComplete="off"
            disabled={disabled}
          />
          <button
            type="button"
            className="btn btn-outline-secondary"
            onClick={() => onChange('')}
            disabled={!value || disabled}
          >
            Clear
          </button>
        </div>
      </Field>
    </ApplicationSection>
  )
}
