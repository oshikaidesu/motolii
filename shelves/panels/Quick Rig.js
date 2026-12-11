// --title: Quick Rig
// --about: 9-point anchor snap, brand swatches, and 1-click Audio Bounce macro rig.
// --acts: Layer
// --tone: place

const PALETTE = [
  "#59C3E8", "#FF5A79", "#FFB84D", "#C8E64C", "#A78BFA", "#F4F4F5"
];

function _normHex(s) {
  return String(s || "").trim().replace(/^#/, "").toUpperCase();
}

function _mergeSignals(existing, replaceTargets, nextLines) {
  const kept = String(existing || "")
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter((l) => l.length > 0 && !replaceTargets.includes(l.split(/\s+/)[0]));
  return kept.concat(nextLines).join("\n");
}

function render(ctx) {
  const picked = ctx.selected || [];
  const active = (ctx.layers || []).find((l) => l.id === picked[0]);
  const ax = active ? (active.anchor_x ?? 0) : 0;
  const ay = active ? (active.anchor_y ?? 0) : 0;
  const activeFill = active ? _normHex(active.fill) : "";

  return ui.column([
    ui.row([
      ui.badge(active ? active.name : "No layer", { tone: active ? "place" : "muted" }),
      ui.spacer(4),
      ui.button("Reset", "reset", { disabled: !active }),
    ]),
    ui.xy("Anchor", ax, ay, { id: "anchor", min: -1, max: 1, snap9: true }),
    ui.section("Palette", [
      ui.grid(
        PALETTE.map((hex) => ui.swatch(hex, { id: "fill:" + hex, active: active && activeFill === _normHex(hex) })),
        { cols: 6 }
      ),
    ], { open: true }),
    ui.row([
      ui.button("Audio Bounce", "audio_bounce", { accent: true, disabled: !active }),
      ui.button("Wave Spin", "wave_spin", { disabled: !active }),
    ]),
  ]);
}

function onAction(action, ctx) {
  const picked = ctx.selected || [];
  if (picked.length === 0) return {};
  const id = picked[0];
  const active = (ctx.layers || []).find((l) => l.id === id);

  if (action.id === "anchor" && action.value) {
    return {
      ops: [
        { op: "set", layer: id, name: "anchor_x", value: Number(action.value.x || 0) },
        { op: "set", layer: id, name: "anchor_y", value: Number(action.value.y || 0) },
      ],
    };
  }

  if (action.id === "reset") {
    return {
      notice: "Reset transform & anchor",
      ops: [
        { op: "set", layer: id, name: "x", value: 0 },
        { op: "set", layer: id, name: "y", value: 0 },
        { op: "set", layer: id, name: "rotate", value: 0 },
        { op: "set", layer: id, name: "scale_x", value: 1 },
        { op: "set", layer: id, name: "scale_y", value: 1 },
        { op: "set", layer: id, name: "anchor_x", value: 0 },
        { op: "set", layer: id, name: "anchor_y", value: 0 },
      ],
    };
  }

  if (action.id && action.id.startsWith("fill:")) {
    const hex = action.id.slice(5);
    return {
      ops: [{ op: "say", layer: id, name: "fill", word: hex }],
    };
  }

  if (action.id === "audio_bounce") {
    const word = _mergeSignals(
      active ? active.signals : "",
      ["scale_x", "scale_y"],
      ["scale_x + 0 0.25 audio 0 1.8 0.05", "scale_y + 0 0.25 audio 0 1.8 0.05"]
    );
    return {
      notice: "Rigged Audio Bounce on Scale",
      ops: [{ op: "say", layer: id, name: "signals", word }],
    };
  }

  if (action.id === "wave_spin") {
    const word = _mergeSignals(
      active ? active.signals : "",
      ["rotate"],
      ["rotate + -25 25 wave sine 0.5 0"]
    );
    return {
      notice: "Rigged Wave Spin on Rotation",
      ops: [{ op: "say", layer: id, name: "signals", word }],
    };
  }

  return {};
}
