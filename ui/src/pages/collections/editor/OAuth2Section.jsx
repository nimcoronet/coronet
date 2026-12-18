import { useState } from 'react'
import Field from '../../../components/Field.jsx'
import Toggle from '../../../components/Toggle.jsx'
import { useConfirm } from '../../../components/Confirm.jsx'
import { resolveError } from '../../../pb.js'
import ProviderLogo from './ProviderLogo.jsx'
import ProviderPickerModal from './ProviderPickerModal.jsx'
import ProviderSettingsModal from './ProviderSettingsModal.jsx'
import { createDefaultProviderConfig } from './providerConfig.js'
import { deepClone } from './utils.js'

const MAP_FIELD_NAMES = ['id', 'email', 'emailVisibility', 'verified', 'tokenKey', 'password']

export default function OAuth2Section({ collection, value, errors, onChange, oauth2Providers = [] }) {
  const confirm = useConfirm()
  const [pickerOpen, setPickerOpen] = useState(false)
  const [editing, setEditing] = useState(null)

  const oauth2 = {
    enabled: !!value?.enabled,
    providers: Array.isArray(value?.providers) ? value.providers : [],
    mappedFields: {
      id: '',
      name: '',
      username: '',
      avatarURL: '',
      ...(value?.mappedFields || {}),
    },
  }

  const update = (patch) => onChange({ ...oauth2, ...patch })

  const getInfo = (name) => {
    const found = (oauth2Providers || []).find((item) => item.name === name)
    return found || { name, displayName: name, logo: '' }
  }

  const openEdit = (index) => {
    const provider = oauth2.providers[index]
    if (!provider) return
    setEditing({
      index,
      providerInfo: getInfo(provider.name),
      config: deepClone(provider),
      isNew: false,
    })
  }

  const handlePick = (providerInfo) => {
    setPickerOpen(false)
    setEditing({
      index: null,
      providerInfo,
      config: createDefaultProviderConfig(providerInfo),
      isNew: true,
    })
  }

  const handleProviderSave = (nextConfig) => {
    if (!editing) return
    if (editing.index == null) {
      const nextProviders = [
        ...oauth2.providers,
        { ...deepClone(nextConfig), name: editing.providerInfo.name },
      ]
      update({
        providers: nextProviders,
        enabled: oauth2.providers.length === 0 ? true : oauth2.enabled,
      })
    } else {
      const nextProviders = oauth2.providers.slice()
      nextProviders[editing.index] = deepClone(nextConfig)
      update({ providers: nextProviders })
    }
    setEditing(null)
  }

  const removeProvider = async (index) => {
    const provider = oauth2.providers[index]
    if (!provider) return
    const ok = await confirm(`Do you really want to remove provider "${provider.name}"?`, {
      yesText: 'Remove',
      danger: true,
    })
    if (!ok) return
    const nextProviders = oauth2.providers.filter((_, i) => i !== index)
    update({
      providers: nextProviders,
      enabled: nextProviders.length === 0 ? false : oauth2.enabled,
    })
  }

  const moveProvider = (index, delta) => {
    const target = index + delta
    if (target < 0 || target >= oauth2.providers.length) return
    const nextProviders = oauth2.providers.slice()
    const [item] = nextProviders.splice(index, 1)
    nextProviders.splice(target, 0, item)
    update({ providers: nextProviders })
  }

  const baseFields = (collection?.fields || []).filter(
    (field) =>
      field &&
      !field['@ToDelete'] &&
      field.name &&
      !MAP_FIELD_NAMES.includes(field.name) &&
      ['text', 'editor', 'url', 'email', 'json'].includes(field.type),
  )
  const avatarFields = [
    ...baseFields,
    ...(collection?.fields || []).filter(
      (field) =>
        field &&
        !field['@ToDelete'] &&
        field.name &&
        !MAP_FIELD_NAMES.includes(field.name) &&
        field.type === 'file',
    ),
  ]

  const renderMappingSelect = (key, label, fieldList) => {
    const selected = oauth2.mappedFields[key] || ''
    const names = Array.from(new Set(fieldList.map((field) => field.name)))
    if (selected && !names.includes(selected)) names.push(selected)
    return (
      <div className="col-sm-6">
        <Field label={label} name={`oauth2.mappedFields.${key}`} errors={errors} className="mb-0">
          <select
            name={`oauth2.mappedFields.${key}`}
            className="form-select"
            value={selected}
            onChange={(event) =>
              update({
                mappedFields: { ...oauth2.mappedFields, [key]: event.target.value },
              })
            }
          >
            <option value="">Auto</option>
            {names.map((name) => (
              <option key={name} value={name}>
                {name}
              </option>
            ))}
          </select>
        </Field>
      </div>
    )
  }

  return (
    <div>
      <Field errors={errors} name="oauth2.enabled" className="mb-3">
        <Toggle
          label="Enable"
          checked={oauth2.enabled}
          onChange={(checked) => update({ enabled: checked })}
        />
      </Field>

      <div className="d-flex align-items-center justify-content-between gap-2 mb-2">
        <div className="fw-semibold">Providers ({oauth2.providers.length})</div>
        <button
          type="button"
          className="btn btn-sm btn-outline-primary"
          onClick={() => setPickerOpen(true)}
        >
          <i className="bi bi-plus-lg me-1" aria-hidden="true" />
          Add provider
        </button>
      </div>

      {oauth2.providers.length === 0 ? (
        <div className="text-body-secondary small mb-3">No OAuth2 providers configured.</div>
      ) : (
        oauth2.providers.map((provider, index) => {
          const info = getInfo(provider.name)
          const cardError = resolveError(errors, `oauth2.providers.${index}`)
          return (
            <div
              key={`${provider.name}-${index}`}
              className={`card mb-2 ${cardError ? 'border-danger' : ''}`}
            >
              <div className="card-body py-2 d-flex align-items-center gap-2">
                <ProviderLogo logo={info.logo} alt="" size={26} />
                <div className="flex-grow-1 min-w-0">
                  <div className="fw-semibold text-truncate">
                    {info.displayName || provider.displayName || provider.name}
                  </div>
                  <div className="small text-body-secondary text-truncate">
                    <span className="font-monospace">{provider.name}</span>
                    {provider.clientId ? ` • ${provider.clientId}` : ''}
                  </div>
                  {cardError && <div className="small text-danger nb-field-error">{cardError}</div>}
                </div>
                <div className="d-flex align-items-center gap-1 flex-shrink-0">
                  {oauth2.providers.length > 1 && (
                    <>
                      <button
                        type="button"
                        className="btn btn-sm btn-outline-secondary py-0 px-1"
                        onClick={() => moveProvider(index, -1)}
                        disabled={index === 0}
                        title="Move provider up"
                        aria-label={`Move provider ${provider.name} up`}
                      >
                        <i className="bi bi-arrow-up" aria-hidden="true" />
                      </button>
                      <button
                        type="button"
                        className="btn btn-sm btn-outline-secondary py-0 px-1"
                        onClick={() => moveProvider(index, 1)}
                        disabled={index === oauth2.providers.length - 1}
                        title="Move provider down"
                        aria-label={`Move provider ${provider.name} down`}
                      >
                        <i className="bi bi-arrow-down" aria-hidden="true" />
                      </button>
                    </>
                  )}
                  <button
                    type="button"
                    className="btn btn-sm btn-outline-secondary py-0 px-1"
                    onClick={() => openEdit(index)}
                    title="Provider settings"
                    aria-label={`Edit provider ${provider.name}`}
                  >
                    <i className="bi bi-gear" aria-hidden="true" />
                  </button>
                  <button
                    type="button"
                    className="btn btn-sm btn-outline-danger py-0 px-1"
                    onClick={() => removeProvider(index)}
                    title="Remove provider"
                    aria-label={`Remove provider ${provider.name}`}
                  >
                    <i className="bi bi-trash" aria-hidden="true" />
                  </button>
                </div>
              </div>
            </div>
          )
        })
      )}

      <details className="mt-3">
        <summary className="nb-cursor-pointer small text-body-secondary">
          Optional users create fields mapping
        </summary>
        <div className="mt-2">
          <div className="form-text mb-2">
            Map OAuth2 user data to existing collection fields when creating a new auth record.
          </div>
          <div className="row g-3">
            {renderMappingSelect('name', 'OAuth2 full name', baseFields)}
            {renderMappingSelect('avatarURL', 'OAuth2 avatar', avatarFields)}
            {renderMappingSelect('id', 'OAuth2 id', baseFields)}
            {renderMappingSelect('username', 'OAuth2 username', baseFields)}
          </div>
        </div>
      </details>

      <ProviderPickerModal
        show={pickerOpen}
        providers={oauth2Providers}
        exclude={oauth2.providers.map((provider) => provider.name)}
        onPick={handlePick}
        onHide={() => setPickerOpen(false)}
      />

      <ProviderSettingsModal
        show={!!editing}
        providerInfo={editing?.providerInfo}
        config={editing?.config}
        isNew={!!editing?.isNew}
        namePrefix={`oauth2.providers.${editing?.index ?? oauth2.providers.length}`}
        errors={errors}
        onSave={handleProviderSave}
        onHide={() => setEditing(null)}
      />
    </div>
  )
}
