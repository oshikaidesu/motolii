// Data Ticker: drives a text layer's copy directly from the bound CSV/JSON
// row selected by `data_row` (keyframeable!) or auto-cycled over time.
// --track@secondsPerRow:Auto Cycle (s, 0=use Row),0,10,0,0.1
function sourceText(t, k, value) {
  const ds = layer().data();
  if (!ds || !ds.rows || !ds.rows.length) return value;
  const idx = k.secondsPerRow > 0
    ? Math.floor(t / k.secondsPerRow) % ds.rows.length
    : ds.index;
  const row = ds.rows[Math.max(0, Math.min(ds.rows.length - 1, idx))];
  if (!row || typeof row !== 'object') return String(row ?? value);
  const keys = Object.keys(row);
  if (row.label !== undefined && row.value !== undefined) {
    return `${row.label}  ${row.value}${row.growth ? ' (' + row.growth + ')' : ''}`;
  }
  return keys.map((key) => `${key}: ${row[key]}`).join('  ·  ');
}
