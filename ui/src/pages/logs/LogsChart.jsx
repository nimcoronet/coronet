import { useEffect, useMemo, useRef, useState } from 'react'
import { formatAxisLabel, formatBucketLabel, parseLogDate } from './logUtils.js'

const CHART_HEIGHT = 190
const PADDING = { top: 14, right: 14, bottom: 28, left: 46 }

function buildSeries(stats) {
  const points = []
  for (const item of stats || []) {
    const date = parseLogDate(item?.date)
    if (!date) continue
    const total = Number(item?.total)
    points.push({
      time: Math.floor(date.getTime() / 1000),
      date,
      total: Number.isFinite(total) ? total : 0,
    })
  }
  points.sort((a, b) => a.time - b.time)

  // Insert a single zero point after a gap > 1h and a trailing zero bucket
  // so the chart edges don't look cut off (mirrors the original dashboard).
  const series = []
  for (const point of points) {
    if (series.length > 0) {
      const prev = series[series.length - 1]
      if (point.time - prev.time > 3600) {
        series.push({
          time: prev.time + 3600,
          date: new Date((prev.time + 3600) * 1000),
          total: 0,
        })
      }
    }
    series.push(point)
  }
  if (series.length > 0) {
    const last = series[series.length - 1]
    series.push({
      time: last.time + 3600,
      date: new Date((last.time + 3600) * 1000),
      total: 0,
    })
  }
  return series
}

function useElementWidth(ref, fallback = 640) {
  const [width, setWidth] = useState(fallback)
  useEffect(() => {
    const el = ref.current
    if (!el) return undefined
    const update = () => {
      const next = Math.round(el.getBoundingClientRect().width || 0)
      if (next > 0) setWidth(Math.max(260, next))
    }
    update()
    let observer
    if (typeof ResizeObserver !== 'undefined') {
      observer = new ResizeObserver(update)
      observer.observe(el)
    }
    window.addEventListener('resize', update)
    return () => {
      if (observer) observer.disconnect()
      window.removeEventListener('resize', update)
    }
  }, [ref])
  return width
}

export default function LogsChart({ stats = [], loading = false }) {
  const wrapRef = useRef(null)
  const width = useElementWidth(wrapRef)
  const [hoverIndex, setHoverIndex] = useState(-1)

  const series = useMemo(() => buildSeries(stats), [stats])

  useEffect(() => {
    setHoverIndex(-1)
  }, [series])

  const maxTotal = useMemo(
    () => series.reduce((max, point) => Math.max(max, point.total), 0),
    [series],
  )

  const step = Math.max(1, Math.ceil(maxTotal / 4))
  const niceMax = step * 4
  const ticks = [0, step, step * 2, step * 3, niceMax]

  const innerW = Math.max(10, width - PADDING.left - PADDING.right)
  const innerH = CHART_HEIGHT - PADDING.top - PADDING.bottom
  const baselineY = PADDING.top + innerH

  const barLayout = useMemo(() => {
    const n = series.length
    if (n === 0) return []
    const slot = innerW / n
    const barWidth = Math.max(2, Math.min(42, slot * 0.72))
    return series.map((point, index) => {
      const slotX = PADDING.left + index * slot
      const height = point.total > 0 ? Math.max(1, (point.total / niceMax) * innerH) : 0
      return {
        index,
        slot,
        slotX,
        x: slotX + (slot - barWidth) / 2,
        barWidth,
        y: baselineY - height,
        height,
        centerX: slotX + slot / 2,
      }
    })
  }, [series, innerW, innerH, niceMax, baselineY])

  // Pick evenly spaced x-axis labels that fit the chart width.
  const xLabels = useMemo(() => {
    const n = series.length
    if (n === 0) return []
    const maxLabels = Math.max(2, Math.floor(innerW / 96))
    const count = Math.min(n, maxLabels)
    const indices = []
    if (count === 1) {
      indices.push(0)
    } else {
      for (let i = 0; i < count; i += 1) {
        indices.push(Math.round((i * (n - 1)) / (count - 1)))
      }
    }
    return [...new Set(indices)].map((index) => ({
      index,
      x: PADDING.left + index * (innerW / n) + innerW / n / 2,
      label: formatAxisLabel(series[index].date),
    }))
  }, [series, innerW])

  const hovered = hoverIndex >= 0 && hoverIndex < series.length ? series[hoverIndex] : null
  const hoveredLayout = hoverIndex >= 0 && hoverIndex < barLayout.length ? barLayout[hoverIndex] : null
  const tooltipLeft = hoveredLayout
    ? Math.min(Math.max(hoveredLayout.centerX, 76), width - 76)
    : 0

  return (
    <div ref={wrapRef} className="position-relative w-100" style={{ minHeight: CHART_HEIGHT }}>
      {series.length === 0 && !loading && (
        <div
          className="d-flex align-items-center justify-content-center text-body-secondary small position-absolute w-100 h-100"
          style={{ zIndex: 1 }}
        >
          <span>
            <i className="bi bi-bar-chart me-1" aria-hidden="true" />
            No log statistics found.
          </span>
        </div>
      )}

      <svg
        width={width}
        height={CHART_HEIGHT}
        viewBox={`0 0 ${width} ${CHART_HEIGHT}`}
        role="img"
        aria-label="Log counts over time"
        style={{ display: 'block', opacity: loading && series.length === 0 ? 0.4 : 1 }}
      >
        {/* horizontal grid lines + y labels */}
        {ticks.map((tick) => {
          const y = baselineY - (tick / niceMax) * innerH
          return (
            <g key={tick}>
              <line
                x1={PADDING.left}
                x2={width - PADDING.right}
                y1={y}
                y2={y}
                stroke="var(--bs-border-color)"
                strokeWidth="1"
                strokeDasharray={tick === 0 ? undefined : '3 3'}
              />
              <text
                x={PADDING.left - 6}
                y={y + 3}
                textAnchor="end"
                fontSize="10"
                fill="var(--bs-secondary-color)"
              >
                {tick}
              </text>
            </g>
          )
        })}

        {/* bars */}
        {barLayout.map((bar) => {
          const point = series[bar.index]
          const active = bar.index === hoverIndex
          return (
            <rect
              key={point.time}
              x={bar.x}
              y={bar.y}
              width={bar.barWidth}
              height={bar.height}
              rx={bar.barWidth > 4 ? 2 : 0}
              fill={active ? 'var(--bs-primary-text-emphasis)' : 'var(--bs-primary)'}
              opacity={active ? 1 : 0.72}
              style={{ transition: 'opacity 80ms linear' }}
            />
          )
        })}

        {/* x-axis labels */}
        {xLabels.map((item) => (
          <text
            key={`${item.index}-${item.label}`}
            x={item.x}
            y={CHART_HEIGHT - 8}
            textAnchor="middle"
            fontSize="10"
            fill="var(--bs-secondary-color)"
          >
            {item.label}
          </text>
        ))}

        {/* invisible hover targets covering the full slot height */}
        {barLayout.map((bar) => (
          <rect
            key={`hover-${bar.index}`}
            x={bar.slotX}
            y={PADDING.top}
            width={bar.slot}
            height={innerH}
            fill="transparent"
            onMouseEnter={() => setHoverIndex(bar.index)}
            onMouseLeave={() => setHoverIndex((current) => (current === bar.index ? -1 : current))}
          />
        ))}
      </svg>

      {loading && series.length > 0 && (
        <span
          className="spinner-border spinner-border-sm text-primary position-absolute"
          style={{ top: 4, right: 4 }}
          role="status"
          aria-label="Loading chart"
        />
      )}

      {hovered && hoveredLayout && (
        <div
          className="position-absolute bg-body border rounded shadow-sm px-2 py-1 small"
          role="tooltip"
          aria-hidden="true"
          style={{
            left: tooltipLeft,
            top: Math.max(48, Math.min(hoveredLayout.y - 8, CHART_HEIGHT - 48)),
            transform: 'translate(-50%, -100%)',
            pointerEvents: 'none',
            whiteSpace: 'nowrap',
            zIndex: 5,
          }}
        >
          <div className="fw-semibold">
            {hovered.total} {hovered.total === 1 ? 'request' : 'requests'}
          </div>
          <div className="text-body-secondary">{formatBucketLabel(hovered.date)}</div>
        </div>
      )}
    </div>
  )
}
