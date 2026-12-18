import { useState } from 'react'
import Field from '../../components/Field.jsx'
import Toggle from '../../components/Toggle.jsx'
import Dropdown from '../../components/Dropdown.jsx'
import S3ConfigFields from './S3ConfigFields.jsx'
import {
  useSettingsForm,
  normalizeS3Config,
  SaveFooter,
} from './settingsCommon.jsx'

const BACKUP_SECTIONS = ['backups']

const CRON_PRESETS = [
  { label: 'Every day at 00:00h', value: '0 0 * * *' },
  { label: 'Every sunday at 00:00h', value: '0 0 * * 0' },
  { label: 'Every Mon and Wed at 00:00h', value: '0 0 * * 1,3' },
  { label: 'Every first day of the month at 00:00h', value: '0 0 1 * *' },
]

function normalizeBackupsSettings(server) {
  const s = server || {}
  return {
    backups: {
      cron: '',
      cronMaxKeep: 3,
      ...(s.backups || {}),
      s3: normalizeS3Config(s.backups?.s3),
    },
  }
}

function toServerBackups(form, chosen) {
  const out = {}
  if (chosen.includes('backups')) out.backups = form.backups
  return out
}

export default function BackupsForm({ onSaved }) {
  const {
    loading,
    saving,
    form,
    baseline,
    errors,
    setField,
    dirty,
    save,
    reset,
    reload,
  } = useSettingsForm(normalizeBackupsSettings, toServerBackups, BACKUP_SECTIONS)
  const [open, setOpen] = useState(false)

  const backups = form?.backups
  const autoEnabled = !!backups?.cron

  const handleToggleAuto = (checked) => {
    if (checked) {
      setField('backups.cron', backups?.cron || '0 0 * * *')
    } else {
      setField('backups.cron', '')
    }
  }

  const handleSave = async () => {
    await save({
      successMessage: 'Successfully saved backups settings.',
      afterSave: onSaved,
    })
  }

  return (
    <div className="card mb-3">
      <button
        type="button"
        className="nb-settings-section-header"
        onClick={() => setOpen((prev) => !prev)}
        aria-expanded={open}
        disabled={loading}
      >
        <i className="bi bi-sliders text-body-secondary" aria-hidden="true" />
        <span className="fw-semibold flex-grow-1">Backup options</span>
        {loading ? (
          <span className="spinner-border spinner-border-sm text-primary" aria-label="Loading" />
        ) : null}
        {dirty ? <span className="badge text-bg-warning">Unsaved changes</span> : null}
        <i
          className={`bi ${open ? 'bi-chevron-up' : 'bi-chevron-down'} text-body-secondary`}
          aria-hidden="true"
        />
      </button>

      {open ? (
        <div className="nb-settings-section-body p-3">
          {!form ? (
            <div className="alert alert-danger d-flex align-items-center justify-content-between gap-2 mb-0">
              <span>Failed to load backup options.</span>
              <button type="button" className="btn btn-sm btn-outline-danger" onClick={reload}>
                Retry
              </button>
            </div>
          ) : (
            <>
              <Field name="backups.cron" errors={errors} className="mb-3">
                <Toggle
                  id="backups-auto-enabled"
                  label="Enable auto backups"
                  checked={autoEnabled}
                  onChange={handleToggleAuto}
                  disabled={saving}
                />
              </Field>

              <div className="row g-3">
                <div className="col-md-8">
                  <Field
                    label="Cron expression"
                    name="backups.cron"
                    errors={errors}
                    className="mb-0"
                    labelExtra={
                      <Dropdown
                        label="Presets"
                        variant="outline-secondary"
                        size="sm"
                        toggleClassName="btn btn-outline-secondary btn-sm dropdown-toggle"
                        items={CRON_PRESETS.map((preset) => ({
                          label: preset.label,
                          onClick: () => setField('backups.cron', preset.value),
                          disabled: !autoEnabled || saving,
                        }))}
                        disabled={!autoEnabled || saving}
                      />
                    }
                    help="Supports numeric lists, steps and ranges, or macros @yearly @annually @monthly @weekly @daily @midnight @hourly. Default timezone is UTC."
                  >
                    <input
                      type="text"
                      className="form-control font-monospace"
                      name="backups.cron"
                      value={backups.cron || ''}
                      onChange={(event) => setField('backups.cron', event.target.value)}
                      placeholder="e.g. 0 0 * * *"
                      autoComplete="off"
                      required={autoEnabled}
                      disabled={!autoEnabled || saving}
                    />
                  </Field>
                </div>
                <div className="col-md-4">
                  <Field
                    label="Max @auto backups to keep"
                    name="backups.cronMaxKeep"
                    errors={errors}
                    className="mb-0"
                  >
                    <input
                      type="number"
                      className="form-control"
                      name="backups.cronMaxKeep"
                      min={1}
                      step={1}
                      value={backups.cronMaxKeep ?? ''}
                      onChange={(event) =>
                        setField(
                          'backups.cronMaxKeep',
                          event.target.value === '' ? '' : Number(event.target.value),
                        )
                      }
                      required={autoEnabled}
                      disabled={!autoEnabled || saving}
                    />
                  </Field>
                </div>
              </div>

              <div className="border-top pt-3 mt-3">
                <S3ConfigFields
                  config={backups.s3}
                  baselineConfig={baseline?.backups?.s3}
                  onChange={(next) => setField('backups.s3', next)}
                  pathPrefix="backups.s3"
                  errors={errors}
                  toggleLabel="Store backups in S3 storage"
                  testFilesystem="backups"
                  disabled={saving}
                />
              </div>

              <SaveFooter
                dirty={dirty}
                saving={saving}
                onCancel={reset}
                onSave={handleSave}
              />
            </>
          )}
        </div>
      ) : null}
    </div>
  )
}
