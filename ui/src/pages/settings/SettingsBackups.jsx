import { useCallback, useEffect, useRef, useState } from 'react'
import {
  pb,
  handleApiError,
  isAbort,
  isUnauthorized,
  clearAuthAndRedirect,
} from '../../pb.js'
import { useConfirm } from '../../components/Confirm.jsx'
import { useToast } from '../../components/Toasts.jsx'
import FormattedDate from '../../components/FormattedDate.jsx'
import EmptyState from '../../components/EmptyState.jsx'
import BackupsForm from './BackupsForm.jsx'
import BackupCreateModal from './BackupCreateModal.jsx'
import BackupRestoreModal from './BackupRestoreModal.jsx'
import { SettingsPage, formatFileSize } from './settingsCommon.jsx'

function modifiedTime(value) {
  if (!value) return 0
  const date = new Date(String(value).includes('T') ? value : String(value).replace(' ', 'T'))
  const time = date.getTime()
  return Number.isNaN(time) ? 0 : time
}

export default function SettingsBackups() {
  const toast = useToast()
  const confirm = useConfirm()

  const [backups, setBackups] = useState([])
  const [loading, setLoading] = useState(true)
  const [canBackup, setCanBackup] = useState(true)
  const [uploading, setUploading] = useState(false)
  const [downloadingKey, setDownloadingKey] = useState(null)
  const [showCreate, setShowCreate] = useState(false)
  const [showRestore, setShowRestore] = useState(false)
  const [restoreKey, setRestoreKey] = useState('')
  const fileInputRef = useRef(null)
  const prevCanBackupRef = useRef(null)

  const reloadBackups = useCallback(async () => {
    setLoading(true)
    try {
      const list = await pb.backups.getFullList({ requestKey: 'backups.list' })
      const sorted = [...(list || [])].sort(
        (a, b) => modifiedTime(b.modified) - modifiedTime(a.modified),
      )
      setBackups(sorted)
      return sorted
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to load backups.')
      return null
    } finally {
      setLoading(false)
    }
  }, [toast])

  useEffect(() => {
    reloadBackups()
  }, [reloadBackups])

  useEffect(() => {
    let active = true
    const check = async () => {
      try {
        const response = await pb.health.check({ requestKey: null })
        if (!active) return
        const nextValue = response?.data?.canBackup !== false
        const previous = prevCanBackupRef.current
        prevCanBackupRef.current = nextValue
        setCanBackup(nextValue)
        if (previous === false && nextValue === true) {
          reloadBackups()
        }
      } catch (err) {
        if (!active || isAbort(err)) return
        if (isUnauthorized(err)) clearAuthAndRedirect()
      }
    }
    check()
    const intervalId = setInterval(check, 3500)
    return () => {
      active = false
      clearInterval(intervalId)
    }
  }, [reloadBackups])

  const handleUploadClick = () => {
    if (uploading) return
    fileInputRef.current?.click()
  }

  const handleFileChange = async (event) => {
    const file = event.target.files?.[0]
    event.target.value = ''
    if (!file) return
    const confirmed = await confirm(
      `Note that we don't perform validations for the uploaded backup files. Proceed with extreme caution and only if you trust the source.\n\nDo you really want to upload "${file.name}"?`,
      { title: 'Upload backup', yesText: 'Upload', noText: 'Cancel', danger: true },
    )
    if (!confirmed) return

    setUploading(true)
    try {
      const formData = new FormData()
      formData.append('file', file)
      await pb.backups.upload(formData, { requestKey: 'backup_upload' })
      toast.success('Successfully uploaded a new backup.')
      await reloadBackups()
    } catch (err) {
      if (isAbort(err)) return
      if (isUnauthorized(err)) {
        clearAuthAndRedirect()
        return
      }
      const fileMessage =
        err?.response?.data?.file?.message || err?.response?.formData?.file?.message
      if (fileMessage) {
        toast.error(fileMessage)
      } else {
        handleApiError(err, toast, null, 'Failed to upload backup.')
      }
    } finally {
      setUploading(false)
    }
  }

  const handleDownload = async (backup) => {
    setDownloadingKey(backup.key)
    try {
      const token = await pb.files.getToken({ requestKey: null })
      const url = pb.backups.getDownloadURL(token, backup.key)
      const anchor = document.createElement('a')
      anchor.href = url
      anchor.download = backup.key
      document.body.appendChild(anchor)
      anchor.click()
      anchor.remove()
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to download backup.')
    } finally {
      setDownloadingKey(null)
    }
  }

  const handleDelete = async (backup) => {
    const ok = await confirm(`Do you really want to delete ${backup.key}?`, {
      title: 'Delete backup',
      yesText: 'Delete',
      noText: 'Cancel',
      danger: true,
    })
    if (!ok) return
    try {
      await pb.backups.delete(backup.key, { requestKey: 'backup_delete' })
      toast.success(`Successfully deleted ${backup.key}.`)
      await reloadBackups()
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to delete backup.')
    }
  }

  const openRestore = (backup) => {
    setRestoreKey(backup.key)
    setShowRestore(true)
  }

  return (
    <SettingsPage
      title="Backups"
      description="Backup and restore your NimBase data."
      actions={
        <>
          <button
            type="button"
            className="btn btn-sm btn-outline-secondary"
            onClick={reloadBackups}
            disabled={loading}
            title="Refresh backups"
            aria-label="Refresh backups"
          >
            <i
              className={`bi bi-arrow-clockwise ${loading ? 'spin' : ''}`}
              aria-hidden="true"
            />
            <span className="ms-1">Refresh</span>
          </button>
          <button
            type="button"
            className="btn btn-sm btn-outline-primary"
            onClick={handleUploadClick}
            disabled={uploading}
            title="Upload backup"
          >
            {uploading ? (
              <span className="spinner-border spinner-border-sm me-1" aria-hidden="true" />
            ) : (
              <i className="bi bi-cloud-upload me-1" aria-hidden="true" />
            )}
            Upload backup
          </button>
          <input
            ref={fileInputRef}
            type="file"
            accept="application/zip,.zip"
            className="d-none"
            onChange={handleFileChange}
            aria-label="Upload backup file"
          />
        </>
      }
    >
      <div className="card mb-3">
        {loading ? (
          <div className="card-body">
            <div className="placeholder-glow">
              {[0, 1, 2, 3].map((row) => (
                <div key={row} className="d-flex gap-3 py-2">
                  <span className="placeholder col-5" />
                  <span className="placeholder col-2" />
                  <span className="placeholder col-3" />
                  <span className="placeholder col-2" />
                </div>
              ))}
            </div>
          </div>
        ) : backups.length === 0 ? (
          <EmptyState icon="bi-file-earmark-zip" title="No backups found." />
        ) : (
          <div className="table-responsive">
            <table className="table table-sm align-middle mb-0">
              <thead>
                <tr>
                  <th scope="col">Backup</th>
                  <th scope="col" style={{ width: 120 }}>
                    Size
                  </th>
                  <th scope="col" style={{ width: 190 }}>
                    Modified
                  </th>
                  <th scope="col" className="text-end" style={{ width: 160 }}>
                    Actions
                  </th>
                </tr>
              </thead>
              <tbody>
                {backups.map((backup) => (
                  <tr key={backup.key}>
                    <td>
                      <i
                        className="bi bi-file-earmark-zip me-2 text-body-secondary"
                        aria-hidden="true"
                      />
                      <code className="nb-backup-key" title={backup.key}>
                        {backup.key}
                      </code>
                    </td>
                    <td className="text-nowrap">{formatFileSize(backup.size)}</td>
                    <td className="text-nowrap">
                      <FormattedDate value={backup.modified} short />
                    </td>
                    <td className="text-end text-nowrap">
                      <div className="btn-group btn-group-sm" role="group" aria-label="Backup actions">
                        <button
                          type="button"
                          className="btn btn-outline-secondary"
                          onClick={() => handleDownload(backup)}
                          disabled={downloadingKey === backup.key || uploading}
                          title="Download"
                          aria-label={`Download ${backup.key}`}
                        >
                          {downloadingKey === backup.key ? (
                            <span className="spinner-border spinner-border-sm" aria-hidden="true" />
                          ) : (
                            <i className="bi bi-download" aria-hidden="true" />
                          )}
                        </button>
                        <button
                          type="button"
                          className="btn btn-outline-secondary"
                          onClick={() => openRestore(backup)}
                          disabled={!canBackup || uploading}
                          title="Restore"
                          aria-label={`Restore ${backup.key}`}
                        >
                          <i className="bi bi-arrow-counterclockwise" aria-hidden="true" />
                        </button>
                        <button
                          type="button"
                          className="btn btn-outline-danger"
                          onClick={() => handleDelete(backup)}
                          disabled={uploading}
                          title="Delete"
                          aria-label={`Delete ${backup.key}`}
                        >
                          <i className="bi bi-trash" aria-hidden="true" />
                        </button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="d-flex justify-content-center mb-4">
        {canBackup ? (
          <button
            type="button"
            className="btn btn-primary"
            onClick={() => setShowCreate(true)}
            disabled={loading}
          >
            <i className="bi bi-play-circle me-1" aria-hidden="true" />
            Initialize new backup
          </button>
        ) : (
          <button type="button" className="btn btn-secondary" disabled>
            <span className="spinner-border spinner-border-sm me-2" aria-hidden="true" />
            Backup/restore operation is in process
          </button>
        )}
      </div>

      <BackupsForm onSaved={reloadBackups} />

      <BackupCreateModal
        show={showCreate}
        onHide={() => setShowCreate(false)}
        onCreated={reloadBackups}
      />
      <BackupRestoreModal
        show={showRestore}
        backupKey={restoreKey}
        onHide={() => setShowRestore(false)}
      />
    </SettingsPage>
  )
}
