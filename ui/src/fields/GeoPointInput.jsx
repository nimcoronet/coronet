import { useEffect, useRef, useState } from 'react'
import FieldShell from './common.jsx'

function coordText(value) {
  return value === null || value === undefined ? '' : String(value)
}

export default function GeoPointInput({ field, value, onChange, errors, disabled = false }) {
  const [lonText, setLonText] = useState(() => coordText(value?.lon))
  const [latText, setLatText] = useState(() => coordText(value?.lat))
  const lastEmitted = useRef(value)

  useEffect(() => {
    if (value !== lastEmitted.current) {
      lastEmitted.current = value
      setLonText(coordText(value?.lon))
      setLatText(coordText(value?.lat))
    }
  }, [value])

  const emit = (lonRaw, latRaw) => {
    if ((lonRaw !== '' && Number.isNaN(Number(lonRaw))) || (latRaw !== '' && Number.isNaN(Number(latRaw)))) {
      return
    }
    const next = {
      lon: lonRaw === '' ? 0 : Number(lonRaw),
      lat: latRaw === '' ? 0 : Number(latRaw),
    }
    lastEmitted.current = next
    onChange?.(next)
  }

  return (
    <FieldShell field={field} errors={errors}>
      <div className="row g-2">
        <div className="col-6">
          <label className="form-label small text-body-secondary mb-1" htmlFor={`geo-${field.name}-lon`}>
            Longitude
          </label>
          <input
            id={`geo-${field.name}-lon`}
            type="number"
            step="any"
            min="-180"
            max="180"
            className="form-control"
            value={lonText}
            placeholder="0"
            disabled={disabled}
            onChange={(event) => {
              const raw = event.target.value
              setLonText(raw)
              emit(raw, latText)
            }}
          />
        </div>
        <div className="col-6">
          <label className="form-label small text-body-secondary mb-1" htmlFor={`geo-${field.name}-lat`}>
            Latitude
          </label>
          <input
            id={`geo-${field.name}-lat`}
            type="number"
            step="any"
            min="-90"
            max="90"
            className="form-control"
            value={latText}
            placeholder="0"
            disabled={disabled}
            onChange={(event) => {
              const raw = event.target.value
              setLatText(raw)
              emit(lonText, raw)
            }}
          />
        </div>
      </div>
    </FieldShell>
  )
}

export function GeoPointCell({ value }) {
  if (!value || typeof value !== 'object') {
    return <span className="text-body-secondary">-</span>
  }
  const lon = value.lon ?? 0
  const lat = value.lat ?? 0
  return (
    <span className="font-monospace small" title={`Longitude: ${lon}, Latitude: ${lat}`}>
      <i className="bi bi-geo-alt me-1 text-body-secondary" aria-hidden="true" />
      {lon}, {lat}
    </span>
  )
}
