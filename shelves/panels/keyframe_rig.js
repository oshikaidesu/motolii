// --title: Keyframe Rig
// --about: Quick keyframe, duplicate & marker toolkit using unlocked Vism ops (unkey, duplicate, mark, layer.keys)
// --acts: Time
// --tone: time

function render(ctx) {
  const sel = layer();
  const ks = sel.exists ? sel.keys() : [];
  const marks = stage.marks || [];
  return ui.column([
    ui.row([
      ui.badge(sel.exists ? `${sel.name || ('Layer ' + sel.id)}` : 'No Layer'),
      ui.spacer(),
      ui.text(`t=${stage.time.toFixed(2)}s  keys:${ks.length}  marks:${marks.length}`, { muted: true }),
    ]),
    ui.row([
      ui.button('Duplicate', 'dup', { disabled: !sel.exists }),
      ui.button('Add Mark', 'add_mark'),
      ui.button('Clear Key @ Now', 'unkey_now', { disabled: !sel.exists }),
    ]),
    ui.text('16-Step Beat Grid', { muted: true }),
    ui.grid(
      Array.from({ length: 16 }, (_, i) =>
        ui.button(String(i + 1), `beat_${i}`, {
          active: Math.floor(stage.time * 4) % 16 === i,
        })
      ),
      { cols: 16 }
    ),
  ]);
}

function onAction(action, ctx) {
  const sel = layer();
  if (action.id === 'dup' && sel.exists) {
    return { ops: [{ op: 'duplicate', layer: sel.id }], notice: `Duplicated ${sel.name}` };
  }
  if (action.id === 'add_mark') {
    return { ops: [{ op: 'mark', at: stage.time, word: `M@${stage.time.toFixed(2)}` }] };
  }
  if (action.id === 'unkey_now' && sel.exists) {
    return { ops: [{ op: 'unkey', layer: sel.id, name: 'x', at: stage.time }] };
  }
  if (action.id && action.id.startsWith('beat_')) {
    const step = Number(action.id.slice(5)) || 0;
    return { ops: [{ op: 'time', at: step * 0.25 }] };
  }
  return {};
}
