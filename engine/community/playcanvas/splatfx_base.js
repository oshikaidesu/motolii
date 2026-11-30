// Stand-in for playcanvas-engine's gsplat-shader-effect.mjs: the base class
// an effect extends. Keeps the uniforms it is told and asks the effect
// subclass whether it has finished.
import { Script } from 'playcanvas';
export class GSplatShaderEffect extends Script {
    constructor() { super(); this.effectTime = 0; this.__uniforms = {}; }
    setUniform(name, v) {
        if (typeof v === 'number') { this.__uniforms[name] = [v]; return; }
        if (typeof v === 'boolean') { this.__uniforms[name] = [v ? 1 : 0]; return; }
        if (v && typeof v === 'object') {
            if (typeof v.r === 'number' && typeof v.g === 'number' && typeof v.b === 'number') {
                this.__uniforms[name] = typeof v.a === 'number' ? [v.r, v.g, v.b, v.a] : [v.r, v.g, v.b];
                return;
            }
            if (typeof v.x === 'number' && typeof v.y === 'number') {
                if (typeof v.w === 'number') { this.__uniforms[name] = [v.x, v.y, v.z ?? 0, v.w]; return; }
                if (typeof v.z === 'number') { this.__uniforms[name] = [v.x, v.y, v.z]; return; }
                this.__uniforms[name] = [v.x, v.y];
                return;
            }
            if (v.data && typeof v.data.length === 'number') { this.__uniforms[name] = Array.from(v.data); return; }
        }
        this.__uniforms[name] = Array.from(v);
    }
    isEffectComplete() { const t = this.getCompletionTime ? this.getCompletionTime() : Infinity; return this.effectTime >= t; }
}
