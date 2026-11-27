// Auto Lip-Sync expression: drives mouth scale_y / scale_x from vocal formants.
// --track@gain:Gain,0.1,5,1.6,0.05
// --track@closedScale:Closed Height,0.05,1,0.15,0.01
// --track@wideBoost:Wide Boost (/i/,/e/),0,0.6,0.2,0.01
function each(i, n, t, k) {
  const lip = audio.lipSync(t);
  const open = Math.min(1, lip.open * k.gain);
  const wide = Math.min(1, (lip.i + lip.e) * k.gain);
  const round = Math.min(1, (lip.u + lip.o) * k.gain);
  return {
    scale_x: 1 + wide * k.wideBoost - round * k.wideBoost * 0.7,
    scale_y: k.closedScale + open * (1 - k.closedScale),
  };
}
