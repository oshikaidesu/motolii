// Rigid Body: each shape or letter collides using its real vector silhouette (or chosen collider), falling, interlocking, and piling up via Jolt Physics
// --track@mass:Mass,0,10,1,0.01
// --track@gravity:Gravity,0,10,1,0.01
// --track@bounce:Bounciness,0,1,0,0.01
// --track@friction:Friction,0,1,0.2,0.01
// --select@shape:Collider,silhouette,hull,box,sphere,capsule
// --group:Release & Motion
// --track@release:Release At,0,10,0,0.01
// --track@stagger:Stagger,0,1,0,0.01
// --track@inherit:Inherit Velocity,0,2,1,0.05
// --track@damping:Air Drag,0,2,0.05,0.01
// --track@kickX:Kick X,-20,20,0,0.1
// --track@kickY:Kick Y,-20,20,0,0.1
// --check@use3d:3D Physics,0
// --group
// With Mass 0 (or before Release At) it stays kinematic and holds up or pushes dynamic bodies.
// On release it inherits keyframed velocity scaled by Inherit Velocity plus optional Kick X/Y.
function each(i, n, t, k) {
  const idx = n > 1 ? i : (k.groupIndex || 0);
  const releaseAt = Math.max(0, Number(k.release || 0)) + idx * Math.max(0, Number(k.stagger || 0));
  const released = t + 1e-6 >= releaseAt;
  const out = {
    mass: released ? k.mass : 0,
    gravityFactor: k.gravity,
    restitution: k.bounce,
    friction: k.friction,
    shape: k.shape,
    linearDamping: k.damping,
    angularDamping: k.damping,
    inheritVelocity: k.inherit,
    physics3d: k.use3d > 0.5,
  };
  if (released && (k.kickX !== 0 || k.kickY !== 0)) {
    out.velocity = [k.kickX, k.kickY, 0];
  }
  return out;
}
