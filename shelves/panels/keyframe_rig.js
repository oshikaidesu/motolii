// --title: Keyframe Rig
// --about: Duplicate layers, drop timeline marks, clear keyframes at playhead, and jump by beat.
// --acts: Time
// --tone: time

function _stepSeconds(ctx) {
  const bpm = Number(ctx.bpm || 0);
  return bpm > 0 ? 60 / bpm / 4 : 0.25;
}

function render(ctx) {
  const picked = ctx.selected || [];
  const sel = picked.length > 0 ? (ctx.layers || []).find((l) => l.id === picked[0]) : null;
  const ks = sel ? (sel.keys || []) : [];
  const marks = ctx.marks || [];
  const stepSec = _stepSeconds(ctx);
  const currentStep = Math.floor((ctx.time || 0) / stepSec + 1e-6) % 16;
  return {
    live: true,
    ui: ui.column([
      ui.row([
        ui.badge(sel ? (sel.name || ('Layer ' + sel.id)) : 'No Layer', { tone: sel ? 'time' : 'muted' }),
        ui.spacer(),
        ui.text(`t=${(ctx.time || 0).toFixed(2)}s  keys:${ks.length}  marks:${marks.length}`, { muted: true }),
      ]),
      ui.row([
        ui.button('Duplicate', 'dup', { disabled: !sel }),
        ui.button('Add Mark', 'add_mark'),
        ui.button('Clear Keys @ Now', 'unkey_now', { disabled: !sel || ks.length === 0 }),
      ]),
      ui.text(ctx.bpm > 0 ? `16-Step Beat Grid (${Math.round(ctx.bpm)} BPM)` : '16-Step Beat Grid (0.25s)', { muted: true }),
      ui.grid(
        Array.from({ length: 16 }, (_, i) =>
          ui.button(String(i + 1), `beat_${i}`, {
            active: currentStep === i,
          })
        ),
        { cols: 8 }
      ),
    ]),
  };
}

function onAction(action, ctx) {
  const picked = ctx.selected || [];
  const sel = picked.length > 0 ? (ctx.layers || []).find((l) => l.id === picked[0]) : null;
  if (action.id === 'dup' && sel) {
    return { ops: [{ op: 'duplicate', layer: sel.id }], notice: `Duplicated ${sel.name}` };
  }
  if (action.id === 'add_mark') {
    return { ops: [{ op: 'mark', at: ctx.time || 0, word: `M@${(ctx.time || 0).toFixed(2)}` }] };
  }
  if (action.id === 'unkey_now' && sel) {
    const props = (sel.animated && sel.animated.length > 0) ? sel.animated : ['x', 'y', 'scale_x', 'scale_y', 'rotate', 'opacity'];
    return {
      ops: props.map((name) => ({ op: 'unkey', layer: sel.id, name, at: ctx.time || 0 })),
      notice: `Cleared keyframes on ${sel.name}`,
    };
  }
  if (action.id && action.id.startsWith('beat_')) {
    const step = Number(action.id.slice(5)) || 0;
    return { ops: [{ op: 'time', at: step * _stepSeconds(ctx) }] };
  }
  return {};
}
