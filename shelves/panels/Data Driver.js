// --title: Data Driver
// --about: Bind sample CSV rows to a layer, keyframe rows, and attach ticker or bar chart rigs.
// --acts: Layer
// --tone: layout

function render(ctx) {
  const picked = ctx.selected || [];
  const active = (ctx.layers || []).find((l) => l.id === picked[0]);
  const dataFile = active ? (active.data_file || "") : "";
  const row = active ? Math.round(Number(active.data_row || 0)) : 0;
  const isText = active && active.kind === "text";

  return ui.column([
    ui.row([
      ui.badge(active ? active.name : "No layer", { tone: active ? "layout" : "muted" }),
      ui.spacer(4),
      ui.badge("Row " + row, { tone: "muted" }),
    ]),
    ui.text("Sample CSV Data Binding", { tone: "muted" }),
    ui.text(dataFile || "(no file bound)", { tone: dataFile ? "default" : "muted" }),
    ui.row([
      ui.button("Bind Sample CSV", "bind_sample", { accent: true, disabled: !active }),
      ui.button("Clear", "clear_data", { disabled: !active || !dataFile }),
    ]),
    ui.row([
      ui.button("← Prev", "prev_row", { disabled: !active || row <= 0 }),
      ui.button("Key Row", "key_row", { disabled: !active }),
      ui.button("Next →", "next_row", { disabled: !active }),
    ]),
    ui.row([
      ui.button("Ticker Script", "apply_ticker", { disabled: !isText }),
      ui.button("Bar Chart", "apply_bars", { disabled: !active }),
    ]),
  ]);
}

function onAction(action, ctx) {
  const picked = ctx.selected || [];
  if (picked.length === 0) return {};
  const id = picked[0];
  const active = (ctx.layers || []).find((l) => l.id === id);
  const row = active ? Math.round(Number(active.data_row || 0)) : 0;

  if (action.id === "bind_sample") {
    return {
      notice: "Bound shelves/samples/chart_data.csv",
      ops: [
        { op: "say", layer: id, name: "data_file", word: "samples/chart_data.csv" },
        { op: "set", layer: id, name: "data_row", value: 0 },
      ],
    };
  }
  if (action.id === "clear_data") {
    return {
      notice: "Cleared data binding",
      ops: [{ op: "say", layer: id, name: "data_file", word: "" }],
    };
  }
  if (action.id === "prev_row") {
    return {
      ops: [{ op: "set", layer: id, name: "data_row", value: Math.max(0, row - 1) }],
    };
  }
  if (action.id === "next_row") {
    return {
      ops: [{ op: "set", layer: id, name: "data_row", value: row + 1 }],
    };
  }
  if (action.id === "key_row") {
    return {
      notice: "Keyframed data row " + row,
      ops: [{ op: "key", layer: id, name: "data_row", at: ctx.time || 0, value: row }],
    };
  }
  if (action.id === "apply_ticker") {
    if (!active || active.kind !== "text") {
      return { notice: "Select a text layer for Ticker Script" };
    }
    return {
      notice: "Applied data_ticker.js",
      ops: [
        { op: "say", layer: id, name: "data_file", word: active && active.data_file ? active.data_file : "samples/chart_data.csv" },
        { op: "say", layer: id, name: "script", word: "expressions/data_ticker.js" },
      ],
    };
  }
  if (action.id === "apply_bars") {
    return {
      notice: "Applied data_bar_chart.vism (5 copies)",
      ops: [
        { op: "say", layer: id, name: "data_file", word: active && active.data_file ? active.data_file : "samples/chart_data.csv" },
        { op: "set", layer: id, name: "copies", value: 5 },
        { op: "say", layer: id, name: "script", word: "expressions/data_bar_chart.vism/main.js" },
      ],
    };
  }
  return {};
}
