// Charts share one palette (CSS variables --viz-*), thin bars, recessive grid, hover tooltips.
import { Bar, BarChart, CartesianGrid, ResponsiveContainer, Tooltip, XAxis, YAxis } from "recharts";
import { Link } from "react-router-dom";
import { compactMoney, money } from "../lib/format.js";

function Tip({ active, payload, label, format }) {
  if (!active || !payload?.length) return null;
  return (
    <div className="chart-tip">
      <strong>{label}</strong>
      {payload.map((p) => (
        <span key={p.dataKey}><i style={{ background: p.color }} />{p.name}: <b>{format(p.value)}</b></span>
      ))}
    </div>
  );
}

export function Legend({ series }) {
  return <div className="legend">{series.map((s) => <span key={s.key}><i style={{ background: s.color }} />{s.name}</span>)}</div>;
}

/** series: [{key, name, color}] */
export function Bars({ data, x, series, height = 250, isMoney = true, tickEvery }) {
  return (
    <>
      {series.length > 1 && <Legend series={series} />}
      <ResponsiveContainer width="100%" height={height}>
        <BarChart data={data} barGap={2} margin={{ top: 8, right: 4, bottom: 0, left: 0 }}>
          <CartesianGrid vertical={false} stroke="var(--grid)" />
          <XAxis dataKey={x} tickLine={false} axisLine={{ stroke: "var(--border)" }} tick={{ fill: "var(--muted)", fontSize: 12 }} interval={tickEvery ?? "preserveStartEnd"} />
          <YAxis width={isMoney ? 58 : 32} allowDecimals={false} tickLine={false} axisLine={false} tick={{ fill: "var(--muted)", fontSize: 12 }} tickFormatter={isMoney ? compactMoney : undefined} />
          <Tooltip cursor={{ fill: "var(--hover)" }} content={<Tip format={isMoney ? money : (v) => v} />} />
          {series.map((s) => <Bar key={s.key} dataKey={s.key} name={s.name} fill={s.color} radius={[4, 4, 0, 0]} maxBarSize={26} isAnimationActive={false} />)}
        </BarChart>
      </ResponsiveContainer>
    </>
  );
}

/** Part-to-whole ring for a few status segments, with a text legend underneath. */
export function Donut({ segments, centre, caption }) {
  const total = segments.reduce((sum, s) => sum + s.value, 0);
  const radius = 52;
  const length = 2 * Math.PI * radius;
  let offset = 0;
  return (
    <div className="donut">
      <svg viewBox="0 0 130 130" role="img" aria-label={segments.map((s) => `${s.name} ${s.value}`).join(", ")}>
        <circle cx="65" cy="65" r={radius} fill="none" stroke="var(--grid)" strokeWidth="18" />
        {total > 0 && segments.filter((s) => s.value > 0).map((s) => {
          const part = (s.value / total) * length;
          const circle = (
            <circle key={s.name} cx="65" cy="65" r={radius} fill="none" stroke={s.color} strokeWidth="18"
              strokeDasharray={`${Math.max(part - 1.5, 0.5)} ${length}`} strokeDashoffset={-offset} transform="rotate(-90 65 65)">
              <title>{`${s.name}: ${s.value}`}</title>
            </circle>
          );
          offset += part;
          return circle;
        })}
        <text x="65" y="64" textAnchor="middle" className="donut-value">{centre}</text>
        <text x="65" y="80" textAnchor="middle" className="donut-caption">{caption}</text>
      </svg>
      <div className="donut-legend">
        {segments.map((s) => (
          <div key={s.name}>
            <strong>{s.value}</strong>
            <span><i style={{ background: s.color }} />{s.name}</span>
          </div>
        ))}
      </div>
    </div>
  );
}

/** Labelled progress meters, e.g. collection by wing. */
export function Meters({ rows, to }) {
  return (
    <div className="meters">
      {rows.map((r) => {
        const percent = r.total ? Math.round((r.value / r.total) * 100) : 0;
        return (
          <div key={r.name}>
            <div className="meter-head">
              {to ? <Link to={to(r)}>{r.name}</Link> : <strong>{r.name}</strong>}
              <span className="muted">{r.text} · {percent}%</span>
            </div>
            <div className="meter" role="progressbar" aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100} aria-label={r.name}>
              <div style={{ width: `${Math.min(percent, 100)}%` }} />
            </div>
          </div>
        );
      })}
    </div>
  );
}
