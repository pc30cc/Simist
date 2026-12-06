'use client'

import { useId } from 'react'
import { useI18n } from './providers'

export interface Point {
  day: string // YYYY-MM-DD
  value: number
}

/**
 * A small bar chart in SVG (no library, no inline styles: colours come from CSS classes). In RTL the time axis runs
 * right to left, as Persian readers expect. A visually hidden table carries the same data for screen readers.
 */
export function BarChart({ title, points, format }: { title: string; points: Point[]; format: (v: number) => string }) {
  const { locale, date } = useI18n()
  const id = useId()
  const w = 600
  const h = 180
  const pad = { top: 12, bottom: 26, side: 8 }
  const max = Math.max(1, ...points.map((p) => p.value))
  const ordered = locale === 'fa' ? [...points].reverse() : points
  const slot = (w - pad.side * 2) / Math.max(1, ordered.length)
  const barW = Math.max(2, slot * 0.66)
  const total = points.reduce((a, p) => a + p.value, 0)
  // A label every 7 days, plus the last day unless it would sit on top of the previous label.
  const last = ordered.length - 1
  const ticks = ordered.filter((_, i) => i % 7 === 0 || (i === last && last % 7 >= 4))
  return (
    <figure className="chart">
      <figcaption className="chart-head">
        <span>{title}</span>
        <strong>{format(total)}</strong>
      </figcaption>
      <svg viewBox={`0 0 ${w} ${h}`} role="img" aria-labelledby={`${id}-t`} className="chart-svg" preserveAspectRatio="none">
        <title id={`${id}-t`}>{title}</title>
        <line x1={pad.side} x2={w - pad.side} y1={h - pad.bottom} y2={h - pad.bottom} className="chart-axis" />
        {ordered.map((p, i) => {
          const bh = ((h - pad.top - pad.bottom) * p.value) / max
          const x = pad.side + i * slot + (slot - barW) / 2
          return (
            <rect key={p.day} x={x} y={h - pad.bottom - bh} width={barW} height={Math.max(bh, p.value > 0 ? 1.5 : 0)} rx={2} className="chart-bar">
              <title>{`${date(p.day + 'T12:00:00Z', false)}: ${format(p.value)}`}</title>
            </rect>
          )
        })}
        {ticks.map((p) => {
          const i = ordered.indexOf(p)
          return (
            <text key={p.day} x={pad.side + i * slot + slot / 2} y={h - 8} className="chart-tick" textAnchor="middle">
              {date(p.day + 'T12:00:00Z', false).replace(/\s*\d{4}|\s*[۰-۹]{4}/, '')}
            </text>
          )
        })}
      </svg>
      <table className="sr-only">
        <caption>{title}</caption>
        <tbody>
          {points.map((p) => (
            <tr key={p.day}>
              <th scope="row">{date(p.day + 'T12:00:00Z', false)}</th>
              <td>{format(p.value)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </figure>
  )
}
