import { useMemo, useState } from 'react'
import RuleInput from '../../../components/RuleInput.jsx'
import { resolveError } from '../../../pb.js'

function RuleField({ name, label, value, errors, onChange, disabled, help, nullable = true, placeholder }) {
  const error = resolveError(errors, name)
  return (
    <div className="mb-1">
      <RuleInput
        id={name}
        name={name}
        label={label}
        value={value === undefined ? (name === 'authRule' ? '' : null) : value}
        onChange={(next) => onChange({ [name]: next })}
        nullable={nullable}
        disabled={disabled}
        help={help}
        placeholder={placeholder}
      />
      {error ? (
        <div className="invalid-feedback d-block nb-field-error" style={{ marginTop: '-0.75rem', marginBottom: '0.75rem' }}>
          {error}
        </div>
      ) : null}
    </div>
  )
}

export default function ApiRulesTab({ draft, errors, onChange }) {
  const [showFields, setShowFields] = useState(false)
  const isView = draft?.type === 'view'
  const isAuth = draft?.type === 'auth'
  const disabled = !!draft?.system
  const [showAuthRules, setShowAuthRules] = useState(
    () => isAuth && (draft?.manageRule !== null || draft?.authRule !== ''),
  )

  const availableFields = useMemo(() => {
    const fields = (draft?.fields || []).filter(
      (field) => field && !field['@ToDelete'] && field.type !== 'password',
    )
    return fields.map((field) => field.name).filter(Boolean)
  }, [draft?.fields])

  const dateField = useMemo(
    () =>
      (draft?.fields || []).find(
        (field) =>
          field &&
          !field['@ToDelete'] &&
          (field.type === 'date' || field.type === 'autodate') &&
          field.name,
      )?.name,
    [draft?.fields],
  )

  const exampleRule = dateField
    ? `@request.auth.id != "" && ${dateField} > "2022-01-01 00:00:00.000Z"`
    : `@request.auth.id != ""`

  return (
    <div>
      <div className="d-flex align-items-start justify-content-between gap-2 mb-3 flex-wrap">
        <p className="small text-body-secondary mb-0">
          All rules follow the PocketBase filter syntax and operators.{' '}
          <a
            href="https://pocketbase.io/docs/api-rules-and-filters/"
            target="_blank"
            rel="noopener noreferrer"
          >
            Learn more
            <i className="bi bi-box-arrow-up-right ms-1 small" aria-hidden="true" />
          </a>
        </p>
        <button
          type="button"
          className="btn btn-sm btn-outline-secondary"
          onClick={() => setShowFields((value) => !value)}
          aria-expanded={showFields}
        >
          <i className={`bi ${showFields ? 'bi-eye-slash' : 'bi-eye'} me-1`} aria-hidden="true" />
          {showFields ? 'Hide available fields' : 'Show available fields'}
        </button>
      </div>

      {disabled && (
        <div className="alert alert-info py-2 small">
          <i className="bi bi-info-circle me-2" aria-hidden="true" />
          System collection rules cannot be changed.
        </div>
      )}

      {showFields && (
        <div className="alert alert-secondary small">
          <div className="fw-semibold mb-1">Record fields</div>
          <div className="d-flex flex-wrap gap-1 mb-2">
            {availableFields.length ? (
              availableFields.map((fieldName) => (
                <code key={fieldName} className="badge text-bg-light border">
                  {fieldName}
                </code>
              ))
            ) : (
              <span className="text-body-secondary">No fields</span>
            )}
          </div>
          <div className="fw-semibold mb-1">Request and collection identifiers</div>
          <div className="d-flex flex-wrap gap-1 mb-2">
            {[
              '@request.method',
              '@request.context',
              '@request.headers.*',
              '@request.query.*',
              '@request.body.*',
              '@request.auth.*',
              '@collection.ANY_COLLECTION_NAME.*',
            ].map((key) => (
              <code key={key} className="badge text-bg-light border">
                {key}
              </code>
            ))}
          </div>
          <div>
            Example: <code>{exampleRule}</code>
          </div>
        </div>
      )}

      <RuleField
        name="listRule"
        label="List/Search rule"
        value={draft?.listRule}
        errors={errors}
        onChange={onChange}
        disabled={disabled}
        placeholder="Leave empty to grant everyone access..."
      />
      <RuleField
        name="viewRule"
        label="View rule"
        value={draft?.viewRule}
        errors={errors}
        onChange={onChange}
        disabled={disabled}
      />
      {!isView && (
        <>
          <RuleField
            name="createRule"
            label="Create rule"
            value={draft?.createRule}
            errors={errors}
            onChange={onChange}
            disabled={disabled}
            help="The main record fields hold the values that are going to be inserted in the database."
          />
          <RuleField
            name="updateRule"
            label="Update rule"
            value={draft?.updateRule}
            errors={errors}
            onChange={onChange}
            disabled={disabled}
            help="The main record fields hold the old values; use @request.body.* for the newly submitted values."
          />
          <RuleField
            name="deleteRule"
            label="Delete rule"
            value={draft?.deleteRule}
            errors={errors}
            onChange={onChange}
            disabled={disabled}
          />
        </>
      )}

      {isAuth && (
        <div className="border-top pt-3 mt-3">
          <button
            type="button"
            className="btn btn-sm btn-outline-secondary mb-3"
            onClick={() => setShowAuthRules((value) => !value)}
            aria-expanded={showAuthRules}
          >
            <i
              className={`bi ${showAuthRules ? 'bi-chevron-down' : 'bi-chevron-right'} me-1`}
              aria-hidden="true"
            />
            Additional auth collection rules
          </button>
          {showAuthRules && (
            <>
              <RuleField
                name="authRule"
                label="Authentication rule"
                value={draft?.authRule}
                errors={errors}
                onChange={onChange}
                disabled={disabled}
                nullable
                placeholder="e.g. verified = true"
                help="Optional rule applied before authentication. Leave empty to allow any account; set to Superusers only to disable authentication entirely."
              />
              <RuleField
                name="manageRule"
                label="Manage rule"
                value={draft?.manageRule}
                errors={errors}
                onChange={onChange}
                disabled={disabled}
                nullable
                placeholder="Leave empty to disable superuser-like management..."
                help="Additional rule granting superuser-like management actions, such as changing the password without the old one or editing verified/email."
              />
            </>
          )}
        </div>
      )}
    </div>
  )
}
