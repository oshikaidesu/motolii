// Data Bar Chart: lays out copies of a shape as an animated bar chart driven
// directly by the layer's CSV/JSON `data_file` (or shelves/samples/chart_data.csv).
// --track@spacing:Bar Spacing,40,300,130,1
// --track@maxHeight:Max Height Scale,0.5,8,3.2,0.05
// --track@growDuration:Grow Duration (s),0.1,4,0.8,0.05
function each(i, n, t, k) {
  const ds = layer().data() || stage.data('chart_data.csv');
  const rows = ds.rows && ds.rows.length ? ds.rows : [];
  if (!rows.length) return {};
  const row = rows[i % rows.length] || {};
  const val = Number(row.value || 0);
  const maxVal = Math.max(1, ...rows.map((r) => Number(r.value || 0)));
  const p = Math.min(1, Math.max(0, (t - i * 0.08) / Math.max(0.05, k.growDuration)));
  const ease = 1 - Math.pow(1 - p, 3);
  const h = Math.max(0.05, (val / maxVal) * k.maxHeight * ease);
  const count = Math.min(n, rows.length);
  const colHex = typeof row.color === 'string' ? parseInt(row.color.replace('#', ''), 16) : -1;
  return {
    x: (i - (count - 1) * 0.5) * k.spacing * k.px,
    y: (h - 1) * 0.5 * 100 * k.px,
    scale_y: h,
    opacity: i < rows.length ? 1 : 0,
    colour: Number.isFinite(colHex) && colHex >= 0 ? colHex : -1,
  };
}
