// Minimal stand-in for the three module imports a shader module uses. Just
// enough of Vector2/3/4, Color and Matrix3/4 for a shader module to build its
// uniform values. Vectors keep their components and Color turns a hex number
// into r, g, b in 0-1.
export class Vector2 {
    constructor(x = 0, y = 0) { this.x = x; this.y = y; }
    set(x, y) { this.x = x; this.y = y; return this; }
    clone() { return new Vector2(this.x, this.y); }
    copy(v) { return this.set(v.x, v.y); }
}
export class Vector3 {
    constructor(x = 0, y = 0, z = 0) { this.x = x; this.y = y; this.z = z; }
    set(x, y, z) { this.x = x; this.y = y; this.z = z; return this; }
    clone() { return new Vector3(this.x, this.y, this.z); }
    copy(v) { return this.set(v.x, v.y, v.z); }
}
export class Vector4 {
    constructor(x = 0, y = 0, z = 0, w = 1) { this.x = x; this.y = y; this.z = z; this.w = w; }
    set(x, y, z, w) { this.x = x; this.y = y; this.z = z; this.w = w; return this; }
    clone() { return new Vector4(this.x, this.y, this.z, this.w); }
    copy(v) { return this.set(v.x, v.y, v.z, v.w); }
}
export class Color {
    constructor(r = 1, g, b) { this.r = 1; this.g = 1; this.b = 1; this.set(r, g, b); }
    set(r, g, b) {
        if (g !== undefined) { this.r = r; this.g = g; this.b = b; return this; }
        if (r && typeof r === 'object' && typeof r.r === 'number') { this.r = r.r; this.g = r.g; this.b = r.b; return this; }
        let h = 0xffffff;
        if (typeof r === 'number') {
            h = r;
        } else if (typeof r === 'string') {
            const s = r.trim().replace(/^#|^0x/i, '');
            if (/^[0-9a-f]{3}$/i.test(s)) h = parseInt(s[0]+s[0]+s[1]+s[1]+s[2]+s[2], 16);
            else if (/^[0-9a-f]{6}$/i.test(s)) h = parseInt(s, 16);
        }
        this.r = ((h >> 16) & 255) / 255; this.g = ((h >> 8) & 255) / 255; this.b = (h & 255) / 255;
        return this;
    }
    clone() { return new Color(this.r, this.g, this.b); }
}
export class Matrix3 { constructor() { this.elements = [1,0,0, 0,1,0, 0,0,1]; } }
export class Matrix4 { constructor() { this.elements = [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]; } }
