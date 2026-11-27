// Physics 3D Drop: full 6-DOF Jolt 3D rigid body drop with sphere/box shapes, bounce & 3D spin
// --track@spread:Spread,0.2,6,2.2,0.05
// --track@height:Drop Height,0.5,6,2.2,0.05
// --track@bounce:Bounce,0,1,0.55,0.02
// --track@spin:Initial Torque,0,25,8.0,0.5
// --select@bodyShape:Shape,sphere,box,capsule

function each(i, n, t, k) {
  const frac = n > 1 ? i / (n - 1) - 0.5 : 0;
  const zOff = ((i % 3) - 1) * 0.45;
  const burst = t < 0.04 ? k.spin : 0;
  return {
    x: frac * k.spread,
    y: k.height + (i % 2) * 0.45,
    z: zOff,
    mass: 1.0,
    physics3d: true,
    shape: k.bodyShape || 'sphere',
    restitution: k.bounce,
    friction: 0.4,
    linearDamping: 0.05,
    angularDamping: 0.08,
    torque: [burst * ((i % 2) ? 1 : -1), burst * 0.7, burst * 0.4],
  };
}
