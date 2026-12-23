-- Shared helpers for the Practice Arena scripts.
-- Everything that touches the game goes through util.try so that one wrong
-- type or method name shows up in the log instead of killing the script.
local M = {}

-- json.dump_file paths are relative to <game>/reframework/data/
M.DATA_DIR = "PracticeArena/"

M.log_lines = {}
local log_dirty = false
local last_flush = 0

local function stamp()
    local ok, s = pcall(function() return os.date("%H:%M:%S") end)
    if ok and s then return s end
    return "--:--:--"
end

function M.clock()
    local ok, t = pcall(function() return os.clock() end)
    return ok and t or 0
end

function M.log(msg)
    msg = tostring(msg)
    pcall(function() log.info("[PracticeArena] " .. msg) end)
    M.log_lines[#M.log_lines + 1] = stamp() .. "  " .. msg
    if #M.log_lines > 400 then table.remove(M.log_lines, 1) end
    log_dirty = true
end

-- Runs fn(...). On error: logs it under `label` and returns nil.
function M.try(label, fn, ...)
    local res = table.pack(pcall(fn, ...))
    if not res[1] then
        M.log("ERROR " .. label .. ": " .. tostring(res[2]))
        return nil
    end
    return table.unpack(res, 2, res.n)
end

-- quiet: do not write a "saved ..." line to the log (errors are still logged).
function M.save_json(name, tbl, quiet)
    local path = M.DATA_DIR .. name
    local ok, res = pcall(json.dump_file, path, tbl)
    if ok and res ~= false then
        if not quiet then M.log("saved reframework/data/" .. path) end
        return true
    end
    M.log("FAILED to save " .. path .. ": " .. tostring(res))
    return false
end

function M.load_json(name)
    local ok, res = pcall(json.load_file, M.DATA_DIR .. name)
    if ok then return res end
    return nil
end

-- Called every frame: writes the log to disk about once a second, so the
-- log file is always current when it is read from outside the game.
function M.flush_log(force)
    last_flush = last_flush + 1
    if not log_dirty then return end
    if not force and last_flush < 60 then return end
    last_flush = 0
    log_dirty = false
    pcall(json.dump_file, M.DATA_DIR .. "log.json", M.log_lines)
end

-- Resolves a method once and caches it. Raises if the type or method does
-- not exist: obj:call("wrongName") would return nil silently, this does not.
local method_cache = {}
function M.method(type_name, sig)
    local key = type_name .. "::" .. sig
    local m = method_cache[key]
    if m then return m end
    local td = sdk.find_type_definition(type_name)
    if not td then error("type not found: " .. type_name) end
    m = td:get_method(sig)
    if not m then error("method not found: " .. type_name .. "." .. sig) end
    method_cache[key] = m
    return m
end

function M.v3(v)
    if v == nil then return nil end
    return { x = v.x, y = v.y, z = v.z }
end

function M.fmt_v3(v)
    if v == nil then return "nil" end
    return string.format("%.2f, %.2f, %.2f", v.x, v.y, v.z)
end

-- Calls a static method by full signature, e.g.
--   util.static("app.EnemyDef", "EnemyName(app.EnemyDef.ID)", id)
function M.static(type_name, method_sig, ...)
    return M.method(type_name, method_sig):call(nil, ...)
end

-- Reads an enum type into two tables: name -> value and value -> name.
local enum_cache = {}
function M.enum(type_name)
    local hit = enum_cache[type_name]
    if hit then return hit.by_name, hit.by_value end
    local td = sdk.find_type_definition(type_name)
    if not td then return nil, nil end
    local by_name, by_value = {}, {}
    for _, f in ipairs(td:get_fields()) do
        if f:is_static() then
            local ok, v = pcall(f.get_data, f, nil)
            if ok and type(v) == "number" then
                by_name[f:get_name()] = v
                by_value[v] = f:get_name()
            end
        end
    end
    enum_cache[type_name] = { by_name = by_name, by_value = by_value }
    return by_name, by_value
end

-- Reads a game object into a plain table, field by field, `depth` levels
-- deep (for the JSON reports). Unreadable fields become "<unreadable>".
function M.describe(v, depth)
    local t = type(v)
    if t == "nil" or t == "boolean" or t == "number" or t == "string" then return v end
    local okv, vec = pcall(function()
        if type(v.x) == "number" and type(v.y) == "number" and type(v.z) == "number" then
            return { x = v.x, y = v.y, z = v.z, w = type(v.w) == "number" and v.w or nil }
        end
        return nil
    end)
    if okv and vec then return vec end
    local okt, td = pcall(function() return v:get_type_definition() end)
    if not okt or not td then return tostring(v) end
    local out = { ["$type"] = tostring(td:get_full_name()) }
    if depth <= 0 then return out end
    local cur, guard = td, 0
    while cur and guard < 8 do
        local name = cur:get_full_name()
        if name == "System.Object" or name == "System.ValueType" then break end
        local okf, fields = pcall(cur.get_fields, cur)
        for _, f in ipairs(okf and fields or {}) do
            local oks, static = pcall(f.is_static, f)
            if not (oks and static) then
                local fname = f:get_name()
                local okr, fv = pcall(function() return v:get_field(fname) end)
                if okr then
                    local okd, d = pcall(M.describe, fv, depth - 1)
                    out[fname] = okd and d or "<error>"
                else
                    out[fname] = "<unreadable>"
                end
            end
        end
        local okp, parent = pcall(cur.get_parent_type, cur)
        cur = okp and parent or nil
        guard = guard + 1
    end
    return out
end

-- Edge-triggered keyboard hotkeys (Windows virtual-key codes).
local key_was_down = {}
function M.key_pressed(vk)
    if not vk or vk <= 0 then return false end
    local ok, down = pcall(function() return reframework:is_key_down(vk) end)
    down = ok and down or false
    local pressed = down and not key_was_down[vk]
    key_was_down[vk] = down
    return pressed
end

return M
