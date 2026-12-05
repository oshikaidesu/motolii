-- rikky_module.lua: lightweight pure-Lua AviUtl1 rikky_module compatibility
-- layer modeled on sevenc-nanashi/rikky_modoki.aux2 (MIT) over Motolii obj.*.
local M = {}

local _images = {}

local function _imgKey(id)
  if type(id) == "number" then
    if id == 0 then id = 0 end
    return "n_" .. string.format("%.17g", id)
  end
  return "s_" .. tostring(id)
end

-- rikky_module.image(mode, id, ...)
-- Supports w/w+ (save), r/r+ (restore), c (clear), i (info), g (get ids),
-- m (move), f (copy), h (has). Uses Motolii GPU cache buffers zero-copy.
function M.image(mode, id, a, b)
  mode = tostring(mode or "")
  if mode == "w" or mode == "w+" then
    local k = _imgKey(id)
    local buf = "cache:rikky_" .. k
    obj.copybuffer(buf, "object")
    _images[k] = {
      id = id,
      buf = buf,
      w = obj.w,
      h = obj.h,
      ox = obj.ox,
      oy = obj.oy,
      oz = obj.oz,
      rx = obj.rx,
      ry = obj.ry,
      rz = obj.rz,
      cx = obj.cx,
      cy = obj.cy,
      cz = obj.cz,
      zoom = obj.zoom,
      alpha = obj.alpha,
      aspect = obj.aspect,
    }
    return true
  elseif mode == "r" or mode == "r+" then
    local k = _imgKey(id)
    local rec = _images[k]
    if not rec then return false end
    obj.copybuffer("object", rec.buf)
    if mode == "r+" then
      obj.ox, obj.oy, obj.oz = rec.ox, rec.oy, rec.oz
      obj.rx, obj.ry, obj.rz = rec.rx, rec.ry, rec.rz
      obj.cx, obj.cy, obj.cz = rec.cx, rec.cy, rec.cz
      obj.zoom, obj.alpha, obj.aspect = rec.zoom, rec.alpha, rec.aspect
    end
    return true
  elseif mode == "c" or mode == "c+" then
    if id == nil or mode == "c+" then
      _images = {}
    else
      _images[_imgKey(id)] = nil
    end
    return true
  elseif mode == "i" or mode == "h" then
    local rec = _images[_imgKey(id)]
    if not rec then return false end
    return true, rec.w, rec.h
  elseif mode == "g" or mode == "g+" then
    local out = {}
    for _, rec in pairs(_images) do
      out[#out + 1] = rec.id
    end
    return out
  elseif mode == "f" or mode == "m" then
    local src = _images[_imgKey(id)]
    if not src then return false end
    local dk = _imgKey(a)
    local dbuf = "cache:rikky_" .. dk
    obj.copybuffer(dbuf, src.buf)
    local copy = {}
    for k2, v2 in pairs(src) do copy[k2] = v2 end
    copy.id = a
    copy.buf = dbuf
    _images[dk] = copy
    if mode == "m" then _images[_imgKey(id)] = nil end
    return true
  end
  return false
end

-- Dialog/UI helpers (no-op in headless/Motolii Inspector mode; preserve script execution).
function M.parameter(...) return ... end
function M.checkbox(...) end
function M.colordialog(...) end
function M.colordialogCS(...) end
function M.list(...) end
function M.listCS(...) end
function M.setdialogparamCS(...) end
function M.file(...) return "" end
function M.fold(...) end
function M.font(...) end
function M.dll(...) return nil end

function M.type(v)
  local t = type(v)
  if t == "number" then return "number" end
  if t == "string" then return "string" end
  if t == "boolean" then return "boolean" end
  if t == "table" then return "table" end
  if t == "function" then return "function" end
  return t
end

function M.getinfo(kind)
  if kind == "version" then return 1.0 end
  if kind == "frame" then return obj.frame, obj.totalframe end
  if kind == "path" then return obj.getinfo("script_path"), "", "" end
  if kind == "buffer" then return obj.getoption("drawtarget") end
  if kind == "dialog" then return false end
  return nil
end

-- Basic 3D polygon draw fallbacks for Aodaruma/3Dobject & RikkyReflection.
function M.materialdraw_init(...) end
function M.glassdraw_init(...) end
function M.glassdraw_inti(...) end

local function _drawFaceList(faces)
  if type(faces) ~= "table" then return end
  for i = 1, #faces do
    local f = faces[i]
    if type(f) == "table" and #f >= 12 then
      obj.drawpoly(
        f[1], f[2], f[3],
        f[4], f[5], f[6],
        f[7], f[8], f[9],
        f[10], f[11], f[12],
        f[13] or 0, f[14] or 0,
        f[15] or obj.w, f[16] or 0,
        f[17] or obj.w, f[18] or obj.h,
        f[19] or 0, f[20] or obj.h
      )
    end
  end
end

function M.materialdraw(faces, ...) _drawFaceList(faces) end
function M.materialdrawEx(faces, ...) _drawFaceList(faces) end
function M.glassdraw(faces, ...) _drawFaceList(faces) end

-- AviUtl1 scripts commonly access `rikky_module` as a global after `require("rikky_module")`.
_G.rikky_module = M
return M
