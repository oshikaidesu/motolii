// --title: {{TITLE}}
// --about: Custom Vism panel starter — edit & save for instant hot reload!
// --acts: Selection
// --tone: accent

// Full API & IntelliSense: see motolii-ui.d.ts (or docs/VISM_QUICKSTART.ja.md).
function render(ctx) {
  const s = ctx.state || {};
  const mx = Number(s.mx ?? 0.5);
  const my = Number(s.my ?? 0.5);
  const amount = Number(s.amount ?? 0.65);
  const pulse = Number(s.pulse ?? 0.45);
  const selected = (ctx.selected || []).length;

  return ui.box([
    ui.row([
      ui.badge("VISM STARTER", {
        style: {
          bg: "#FF3B7F",
          fg: "#FFFFFF",
          border: "#141414",
          borderWidth: 2,
          radius: 99,
          shadow: { x: 2, y: 2, blur: 0, color: "#141414" },
        },
      }),
      ui.spacer(),
      ui.text(selected + " selected", {
        bold: true,
        style: { fg: "#141414", fontSize: 9.5 },
      }),
    ]),
    ui.shader(118, "metaball", {
      id: "canvas",
      time: ctx.time || 0,
      paramA: amount,
      paramB: pulse,
      mouseX: mx,
      mouseY: my,
      color: "#00D4FF",
      color2: "#B8FF2C",
      bg: "#FFFFFF",
      style: {
        border: "#141414",
        borderWidth: 2.2,
        radius: 10,
        shadow: { x: 3, y: 3, blur: 0, color: "#141414" },
      },
    }),
    ui.row([
      ui.knob("AMOUNT", amount, {
        id: "amount",
        min: 0,
        max: 1,
        def: 0.65,
        look: "pop",
        size: 44,
        color: "#FF3B7F",
        capColor: "#FFFFFF",
        borderColor: "#141414",
      }),
      ui.knob("PULSE", pulse, {
        id: "pulse",
        min: 0,
        max: 1,
        def: 0.45,
        look: "pop",
        size: 44,
        color: "#00D4FF",
        capColor: "#FFFFFF",
        borderColor: "#141414",
      }),
    ]),
    ui.button("Apply Scale to Selection", "apply", {
      accent: true,
      style: {
        bg: "#FFE600",
        fg: "#141414",
        border: "#141414",
        borderWidth: 2,
        radius: 8,
        height: 26,
        shadow: { x: 2, y: 2, blur: 0, color: "#141414" },
      },
    }),
  ], {
    bg: "#FFF4C4",
    fg: "#141414",
    muted: "#473F22",
    accent: "#FF3B7F",
    border: "#141414",
    borderWidth: 2.4,
    radius: 14,
    pad: 12,
    gap: 8,
    shadow: { x: 4, y: 4, blur: 0, color: "#141414" },
  });
}

function onAction(action, ctx) {
  if (action.id === "canvas" && action.value) {
    return { state: { mx: Number(action.value.x), my: Number(action.value.y) } };
  }
  if (action.id === "amount" || action.id === "pulse") {
    return { state: { [action.id]: Number(action.value) } };
  }
  if (action.id === "apply") {
    const scale = 0.5 + Number((ctx.state && ctx.state.amount) ?? 0.65);
    const ops = [];
    for (const id of ctx.selected || []) {
      ops.push({ op: "set", layer: id, name: "scale_x", value: scale });
      ops.push({ op: "set", layer: id, name: "scale_y", value: scale });
    }
    return {
      ops: ops,
      notice: ops.length ? "Applied scale " + scale.toFixed(2) : "Select a layer first",
    };
  }
  return {};
}
