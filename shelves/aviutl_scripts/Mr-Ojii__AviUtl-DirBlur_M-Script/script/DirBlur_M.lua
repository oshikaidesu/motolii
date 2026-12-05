local DirBlur_M = {}

-- define local function
local function script_path()
    return debug.getinfo(1).source:match("@?(.*[/\\])")
end
----

local GLShaderKit = require "GLShaderKit"

local shader_path = script_path().."DirBlur_M.frag"

if GLShaderKit.isInitialized() then
    DirBlur_M.DirBlur_M = function(amount, angle, keep_size, quality, ignore_out, reload)

        angle = -angle

        local data, w, h
        w, h = obj.getpixel()
        local dx, dy = math.sin(angle), math.cos(angle)
        local m = math.max(w, h)
        if not keep_size then
            local addX, addY = math.abs(dx) * amount, math.abs(dy) * amount
            obj.effect("領域拡張", "上", addY, "下", addY, "右", addX, "左", addX)
        end

        if amount == 0 or quality == 0 then
            return
        end

        data, w, h = obj.getpixeldata()

        GLShaderKit.activate()
        GLShaderKit.setPlaneVertex(1)
        GLShaderKit.setShader(shader_path, reload)
        GLShaderKit.setFloat("resolution", w, h)
        GLShaderKit.setInt("quality", quality * amount)
        GLShaderKit.setFloat("dx", dx / quality)
        GLShaderKit.setFloat("dy", dy / quality)
        GLShaderKit.setInt("ignore_out", ignore_out and 1 or 0)
        GLShaderKit.setTexture2D(0, data, w, h)
        GLShaderKit.draw("TRIANGLES", data, w, h)

        GLShaderKit.deactivate()

        obj.putpixeldata(data)
    end
else
    DirBlur_M.DirBlur_M = function(amount, angle, keep_size, quality, ignore_out, reload)
        obj.setfont("MS UI Gothic", amount + 30)
        obj.load("text", "DirBlur_M is not available on this device.\nDirBlur_Mはこのデバイスでは使用できません。")
        obj.draw()
    end
end

return DirBlur_M