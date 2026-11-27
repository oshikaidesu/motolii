// Live OSC + Live CoreMIDI expression: moves and scales a layer from incoming
// UDP OSC messages (default port 9000) or live MIDI hardware input.
// --track@moveRange:OSC Move Range,0,600,240,1
// --track@scaleBoost:MIDI Scale Boost,0,2,0.6,0.01
function each(i, n, t, k) {
  const ox = osc.get('/xy/x', 0);
  const oy = osc.get('/xy/y', 0);
  const m = midi.live();
  return {
    x: ox * k.moveRange * k.px,
    y: oy * k.moveRange * k.px,
    size: 1 + m.vel * k.scaleBoost,
    rotate: m.bend * 45,
  };
}
