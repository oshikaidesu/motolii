-- easing_aviutl.lua: standard Robert Penner easing curves compatible with
-- AviUtl1 easing scripts (t, b, c, d signature).
local pi = math.pi
local sin, cos, pow, sqrt = math.sin, math.cos, math.pow, math.sqrt

local E = {}
function E.linear(t, b, c, d) return c * t / d + b end
function E.inQuad(t, b, c, d) t = t / d; return c * t * t + b end
function E.outQuad(t, b, c, d) t = t / d; return -c * t * (t - 2) + b end
function E.inOutQuad(t, b, c, d)
  t = t / d * 2
  if t < 1 then return c / 2 * t * t + b end
  return -c / 2 * ((t - 1) * (t - 3) - 1) + b
end
function E.inCubic(t, b, c, d) t = t / d; return c * t * t * t + b end
function E.outCubic(t, b, c, d) t = t / d - 1; return c * (t * t * t + 1) + b end
function E.inOutCubic(t, b, c, d)
  t = t / d * 2
  if t < 1 then return c / 2 * t * t * t + b end
  t = t - 2
  return c / 2 * (t * t * t + 2) + b
end
function E.inQuart(t, b, c, d) t = t / d; return c * pow(t, 4) + b end
function E.outQuart(t, b, c, d) t = t / d - 1; return -c * (pow(t, 4) - 1) + b end
function E.inOutQuart(t, b, c, d)
  t = t / d * 2
  if t < 1 then return c / 2 * pow(t, 4) + b end
  return -c / 2 * (pow(t - 2, 4) - 2) + b
end
function E.inQuint(t, b, c, d) t = t / d; return c * pow(t, 5) + b end
function E.outQuint(t, b, c, d) t = t / d - 1; return c * (pow(t, 5) + 1) + b end
function E.inOutQuint(t, b, c, d)
  t = t / d * 2
  if t < 1 then return c / 2 * pow(t, 5) + b end
  return c / 2 * (pow(t - 2, 5) + 2) + b
end
function E.inSine(t, b, c, d) return -c * cos(t / d * (pi / 2)) + c + b end
function E.outSine(t, b, c, d) return c * sin(t / d * (pi / 2)) + b end
function E.inOutSine(t, b, c, d) return -c / 2 * (cos(pi * t / d) - 1) + b end
function E.inExpo(t, b, c, d)
  if t == 0 then return b end
  return c * pow(2, 10 * (t / d - 1)) + b
end
function E.outExpo(t, b, c, d)
  if t == d then return b + c end
  return c * (-pow(2, -10 * t / d) + 1) + b
end
function E.inOutExpo(t, b, c, d)
  if t == 0 then return b end
  if t == d then return b + c end
  t = t / d * 2
  if t < 1 then return c / 2 * pow(2, 10 * (t - 1)) + b end
  return c / 2 * (-pow(2, -10 * (t - 1)) + 2) + b
end
function E.inCirc(t, b, c, d) t = t / d; return -c * (sqrt(math.max(0, 1 - t * t)) - 1) + b end
function E.outCirc(t, b, c, d) t = t / d - 1; return c * sqrt(math.max(0, 1 - t * t)) + b end
function E.inOutCirc(t, b, c, d)
  t = t / d * 2
  if t < 1 then return -c / 2 * (sqrt(math.max(0, 1 - t * t)) - 1) + b end
  t = t - 2
  return c / 2 * (sqrt(math.max(0, 1 - t * t)) + 1) + b
end
function E.inBack(t, b, c, d, s) s = s or 1.70158; t = t / d; return c * t * t * ((s + 1) * t - s) + b end
function E.outBack(t, b, c, d, s) s = s or 1.70158; t = t / d - 1; return c * (t * t * ((s + 1) * t + s) + 1) + b end
function E.inOutBack(t, b, c, d, s)
  s = (s or 1.70158) * 1.525
  t = t / d * 2
  if t < 1 then return c / 2 * (t * t * ((s + 1) * t - s)) + b end
  t = t - 2
  return c / 2 * (t * t * ((s + 1) * t + s) + 2) + b
end
function E.outBounce(t, b, c, d)
  t = t / d
  if t < 1 / 2.75 then return c * (7.5625 * t * t) + b
  elseif t < 2 / 2.75 then t = t - 1.5 / 2.75; return c * (7.5625 * t * t + 0.75) + b
  elseif t < 2.5 / 2.75 then t = t - 2.25 / 2.75; return c * (7.5625 * t * t + 0.9375) + b
  else t = t - 2.625 / 2.75; return c * (7.5625 * t * t + 0.984375) + b end
end
function E.inBounce(t, b, c, d) return c - E.outBounce(d - t, 0, c, d) + b end
function E.inOutBounce(t, b, c, d)
  if t < d / 2 then return E.inBounce(t * 2, 0, c, d) * 0.5 + b end
  return E.outBounce(t * 2 - d, 0, c, d) * 0.5 + c * 0.5 + b
end
function E.inElastic(t, b, c, d)
  if t == 0 then return b end
  t = t / d
  if t == 1 then return b + c end
  local p = d * 0.3
  t = t - 1
  return -(c * pow(2, 10 * t) * sin((t * d - p / 4) * (2 * pi) / p)) + b
end
function E.outElastic(t, b, c, d)
  if t == 0 then return b end
  t = t / d
  if t == 1 then return b + c end
  local p = d * 0.3
  return c * pow(2, -10 * t) * sin((t * d - p / 4) * (2 * pi) / p) + c + b
end
function E.inOutElastic(t, b, c, d)
  if t == 0 then return b end
  t = t / d * 2
  if t == 2 then return b + c end
  local p = d * (0.3 * 1.5)
  t = t - 1
  if t < 0 then return -0.5 * (c * pow(2, 10 * t) * sin((t * d - p / 4) * (2 * pi) / p)) + b end
  return c * pow(2, -10 * t) * sin((t * d - p / 4) * (2 * pi) / p) * 0.5 + c + b
end

local LIST = {
  E.linear,
  E.inQuad, E.outQuad, E.inOutQuad,
  E.inCubic, E.outCubic, E.inOutCubic,
  E.inQuart, E.outQuart, E.inOutQuart,
  E.inQuint, E.outQuint, E.inOutQuint,
  E.inSine, E.outSine, E.inOutSine,
  E.inExpo, E.outExpo, E.inOutExpo,
  E.inCirc, E.outCirc, E.inOutCirc,
  E.inElastic, E.outElastic, E.inOutElastic,
  E.inBack, E.outBack, E.inOutBack,
  E.inBounce, E.outBounce, E.inOutBounce,
}
function E.is_easing_type(n)
  return type(n) == "number" and n >= 1 and n <= #LIST
end
function E.easing(n, t, s, e, d)
  if not d or d == 0 then return e or s or 0 end
  local fn = LIST[math.floor(tonumber(n) or 1)] or E.linear
  return fn(t, s, e - s, d)
end

return E
