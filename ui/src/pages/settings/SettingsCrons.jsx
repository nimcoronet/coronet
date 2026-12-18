import { useCallback, useEffect, useState } from 'react'
import { pb, handleApiError } from '../../pb.js'
import { useToast } from '../../components/Toasts.jsx'
import EmptyState from '../../components/EmptyState.jsx'
import { SettingsPage } from './settingsCommon.jsx'

export default function SettingsCrons() {
  const toast = useToast()
  const [jobs, setJobs] = useState([])
  const [loading, setLoading] = useState(true)
  const [runningIds, setRunningIds] = useState(() => new Set())

  const loadJobs = useCallback(async () => {
    setLoading(true)
    try {
      const list = await pb.crons.getFullList({ requestKey: 'settingsCrons.list' })
      setJobs(Array.isArray(list) ? list : [])
    } catch (err) {
      handleApiError(err, toast, null, 'Failed to load cron jobs.')
    } finally {
      setLoading(false)
    }
  }, [toast])

  useEffect(() => {
    loadJobs()
  }, [loadJobs])

  const handleRun = async (job) => {
    const id = job.id
    setRunningIds((prev) => new Set(prev).add(id))
    try {
      await pb.crons.run(id, { requestKey: `settingsCrons.run.${id}` })
      toast.success(`Successfully triggered "${id}".`)
    } catch (err) {
      handleApiError(err, toast, null, `Failed to trigger "${id}".`)
    } finally {
      setRunningIds((prev) => {
        const next = new Set(prev)
        next.delete(id)
        return next
      })
    }
  }

  return (
    <SettingsPage
      title="Crons"
      description="Registered app cron jobs. Jobs are registered programmatically from Nim code with app.cron.add."
    >
      <div className="d-flex align-items-center justify-content-between gap-2 mb-2">
        <h2 className="h5 mb-0">Registered app cron jobs</h2>
        <button
          type="button"
          className="btn btn-sm btn-outline-secondary"
          onClick={loadJobs}
          disabled={loading}
          title="Refresh"
          aria-label="Refresh cron jobs"
        >
          <i
            className={`bi bi-arrow-clockwise ${loading ? 'spin' : ''}`}
            aria-hidden="true"
          />
          <span className="ms-1">Refresh</span>
        </button>
      </div>

      <div className="card">
        {loading ? (
          <div className="card-body placeholder-glow">
            {[0, 1, 2, 3].map((row) => (
              <div key={row} className="d-flex align-items-center gap-3 py-2">
                <span className="placeholder col-4" />
                <span className="placeholder col-3" />
                <span className="placeholder col-1 ms-auto" />
              </div>
            ))}
          </div>
        ) : jobs.length === 0 ? (
          <EmptyState icon="bi-clock" title="No registered crons found." />
        ) : (
          <div className="table-responsive">
            <table className="table table-sm align-middle mb-0">
              <thead>
                <tr>
                  <th scope="col">Cron job</th>
                  <th scope="col" style={{ width: 220 }}>
                    Expression
                  </th>
                  <th scope="col" className="text-end" style={{ width: 110 }}>
                    Action
                  </th>
                </tr>
              </thead>
              <tbody>
                {jobs.map((job) => {
                  const running = runningIds.has(job.id)
                  return (
                    <tr key={job.id}>
                      <td>
                        <code className="d-inline-block text-truncate nb-backup-key" title={job.id}>
                          {job.id}
                        </code>
                      </td>
                      <td>
                        <code>{job.expression}</code>
                      </td>
                      <td className="text-end">
                        <button
                          type="button"
                          className="btn btn-sm btn-outline-primary"
                          onClick={() => handleRun(job)}
                          disabled={running}
                          title={`Run ${job.id}`}
                          aria-label={`Run cron job ${job.id}`}
                        >
                          {running ? (
                            <span className="spinner-border spinner-border-sm" aria-hidden="true" />
                          ) : (
                            <i className="bi bi-play-fill" aria-hidden="true" />
                          )}
                          <span className="ms-1">Run</span>
                        </button>
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </SettingsPage>
  )
}
