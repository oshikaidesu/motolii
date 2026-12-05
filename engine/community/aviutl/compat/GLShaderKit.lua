-- GLShaderKit.lua: lightweight AviUtl1 GLShaderKit compatibility bridge backed
-- by Motolii's native Dawn WebGPU + glslang/Tint GLSL 460 pipeline.
local M = {}

local _shader = nil
local _forceReload = false
local _uniforms = {}
local _textures = {}

function M.isInitialized() return true end
function M.version() return "0.4.0-motolii" end
function M.glVendor() return "Motolii Dawn WebGPU" end
function M.glRenderer() return "Dawn (glslang+Tint)" end
function M.glVersion() return "4.60" end
function M.glslVersion() return "460 core" end

function M.activate()
  _uniforms = {}
  _textures = {}
end

function M.deactivate()
  _uniforms = {}
  _textures = {}
end

function M.setPlaneVertex(_) end
function M.setPointVertex(_) end

function M.setShader(path, forceReload)
  _shader = tostring(path or "")
  _forceReload = forceReload and true or false
end

local function _setUniform(name, kind, ...)
  if type(name) ~= "string" then return end
  local vals = { ... }
  if #vals == 1 and type(vals[1]) == "table" then vals = vals[1] end
  _uniforms[name] = { kind = kind, vals = vals, transpose = false }
end

function M.setFloat(name, ...) _setUniform(name, "float", ...) end
function M.setInt(name, ...) _setUniform(name, "int", ...) end
function M.setUInt(name, ...) _setUniform(name, "uint", ...) end

function M.setMatrix(name, _matType, transpose, tbl)
  if type(name) ~= "string" then return end
  local vals = type(tbl) == "table" and tbl or {}
  _uniforms[name] = {
    kind = "float",
    vals = vals,
    transpose = transpose and true or false,
  }
end

function M.setTexture2D(unit, data, w, h)
  local u = math.floor(tonumber(unit) or 0)
  _textures[u] = { data = data, w = tonumber(w) or 0, h = tonumber(h) or 0 }
end

function M.draw(_mode, data, w, h)
  if not _shader or _shader == "" then return end
  local dw = tonumber(w) or obj.w or 1
  local dh = tonumber(h) or obj.h or 1
  obj.__glshaderkit_draw(_shader, _forceReload, dw, dh, _textures, _uniforms, data)
end

return M
