import S3ConfigFields from './S3ConfigFields.jsx'
import {
  SettingsPage,
  SettingsLoader,
  SaveFooter,
  useSettingsForm,
  normalizeS3Config,
} from './settingsCommon.jsx'

const STORAGE_SECTIONS = ['s3']

function normalizeStorageSettings(server) {
  const s = server || {}
  return {
    s3: normalizeS3Config(s.s3),
  }
}

function toServerStorage(form, chosen) {
  const out = {}
  if (chosen.includes('s3')) out.s3 = form.s3
  return out
}

export default function SettingsStorage() {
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
  } = useSettingsForm(normalizeStorageSettings, toServerStorage, STORAGE_SECTIONS)

  if (loading || !form) {
    if (!loading && !form) {
      return (
        <SettingsPage title="File storage">
          <div className="alert alert-danger d-flex align-items-center justify-content-between gap-2">
            <span>Failed to load storage settings.</span>
            <button type="button" className="btn btn-sm btn-outline-danger" onClick={reload}>
              Retry
            </button>
          </div>
        </SettingsPage>
      )
    }
    return <SettingsLoader title="File storage" />
  }

  const enabledChanged = !!form.s3.enabled !== !!baseline?.s3?.enabled

  const handleSave = async () => {
    await save({ successMessage: 'Successfully saved storage settings.' })
  }

  return (
    <SettingsPage
      title="File storage"
      description="Configure where uploaded files are stored."
    >
      <div className="alert alert-info small">
        <p className="mb-1">
          By default files are stored on the local filesystem in <code>data/storage</code>{' '}
          (relative to the data directory, configurable with <code>--dir</code>). This is
          recommended for most setups and is simpler to back up and serve.
        </p>
        <p className="mb-0">
          You can optionally use an S3-compatible object storage service. S3 storage requires a
          reliable network connection and additional configuration.
        </p>
      </div>

      {enabledChanged ? (
        <div className="alert alert-warning small">
          <i className="bi bi-exclamation-triangle-fill me-1" aria-hidden="true" />
          Switching between local filesystem and S3 storage does not move existing files
          automatically. You must migrate existing files manually (for example with{' '}
          <a href="https://rclone.org/" target="_blank" rel="noopener noreferrer">
            rclone
          </a>{' '}
          or{' '}
          <a
            href="https://github.com/peak/s5cmd"
            target="_blank"
            rel="noopener noreferrer"
          >
            s5cmd
          </a>
          ).
        </div>
      ) : null}

      <div className="card mb-3">
        <div className="card-body">
          <S3ConfigFields
            config={form.s3}
            baselineConfig={baseline?.s3}
            onChange={(next) => setField('s3', next)}
            pathPrefix="s3"
            errors={errors}
            toggleLabel="Use S3 storage"
            testFilesystem="storage"
            disabled={saving}
          />
        </div>
      </div>

      <SaveFooter dirty={dirty} saving={saving} onCancel={reset} onSave={handleSave} />
    </SettingsPage>
  )
}
