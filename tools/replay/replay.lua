-- Plays a recorded fight (see reframework/autorun/practice_arena/trace.lua)
-- back through the real move reader, outside the game.
--
-- The reader (moves.lua) and its geometry (hitbox.lua) are the files of the
-- mod, unchanged. Everything they would ask the game is answered from the
-- recording: stand-ins for the monster, the hunter and the helper modules
-- give back what was written down for the update that is being played.
--
-- Loaded by replay.py:  local R = load(source)(AUTORUN, host)
--   host.load_json(name) -> what the reader's file `name` held when it was read (or nil)
--   host.saved(name, table)  (optional) is told what the reader saves
local AUTORUN, host = ...
package.path = AUTORUN .. "/?.lua;" .. package.path

local R = { logs = {}, errors = {}, desync = { roster = 0, loads = 0 }, frames = 0, saved = {} }

-- the world as of the update that is being played
local W = {
    now = 0, frame = 0, serial = 0,
    h = { has_char = false, has_obj = false, wt = nil, cat = nil, idx = nil },
    pos = nil, last_pos = nil,
    mons = {},            -- id -> monster
    roster = {}, roster_serial = -1,
    names = {},           -- enum -> { [key] = name }
    acts = {},            -- "weapon:key" -> { name, class }
    labels = {},          -- em id -> label
    enums = {},
    shells = {},          -- shell number -> { name, owner }
    live = nil,           -- the shells of this update, until the reader takes them
}

local function note_error(msg)
    if #R.errors < 40 then R.errors[#R.errors + 1] = string.format("update %s: %s", tostring(W.frame), tostring(msg)) end
end

------------------------------------------------------------------------
-- Stand-ins for what the scripts expect around them
------------------------------------------------------------------------

json = { dump_file = function() return true end, load_file = function() return nil end }
log = { info = function() end, error = function() end }
sdk = {
    PreHookResult = { CALL_ORIGINAL = 0, SKIP_ORIGINAL = 1 },
    find_type_definition = function(name)
        return { get_method = function(_, sig) return { name = name, sig = sig } end, get_methods = function() return {} end,
            get_fields = function() return {} end, get_full_name = function() return name end }
    end,
    hook = function() end,
    to_int64 = function(v) return v end,
    to_managed_object = function(v) return v end,
    to_float = function(v) return v end,
    get_managed_singleton = function() return nil end,
}

local util = { DATA_DIR = "PracticeArena/", log_lines = {} }
function util.clock() return W.now end
function util.log(msg) R.logs[#R.logs + 1] = tostring(msg) end
function util.try(label, fn, ...)
    local res = table.pack(pcall(fn, ...))
    if not res[1] then
        util.log("ERROR " .. label .. ": " .. tostring(res[2]))
        return nil
    end
    return table.unpack(res, 2, res.n)
end
function util.save_json(name, tbl)
    R.saved[name] = tbl
    if host.saved then host.saved(name, tbl) end
    return true
end
function util.load_json(name)
    return host.load_json(name)
end
function util.enum(type_name)
    local e = W.enums[type_name]
    if not e then return nil, nil end
    return e.by_name, e.by_value
end
function util.describe() return {} end
function util.static() error("the game is not there in a playback") end
function util.method() error("the game is not there in a playback") end
function util.key_pressed() return false end
function util.flush_log() end
function util.v3(v) return v and { x = v.x, y = v.y, z = v.z } or nil end
function util.fmt_v3(v) return v and string.format("%.2f, %.2f, %.2f", v.x, v.y, v.z) or "nil" end
package.loaded["practice_arena.util"] = util

-- the hunter
local stamina_obj = { get_address = function() return 4 end }
local status_obj = { get_address = function() return 3 end, get_field = function() return stamina_obj end }
local hunter_obj = { get_address = function() return 2 end }
local hunter_ids = { _Category = 0, _Index = 0 }
local hunter_ctrl = { _CurrentActionID = hunter_ids }
function hunter_ctrl:get_CurrentAction()
    local a = W.acts[tostring(R.weapon_name()) .. ":" .. tostring(W.h.cat) .. "/" .. tostring(W.h.idx)]
    return { get_type_definition = function()
        return { get_name = function() return a and a.name or nil end, get_full_name = function() return a and a.class or nil end }
    end }
end
local hunter = {}
function hunter:get_address() return 1 end
function hunter:get_WeaponType()
    if W.h.wt == nil then error("the weapon type could not be read") end
    return W.h.wt
end
function hunter:get_HunterStatus() return status_obj end
function hunter:get_BaseActionController()
    if not W.h.cat then return nil end
    hunter_ids._Category, hunter_ids._Index = W.h.cat, W.h.idx
    return hunter_ctrl
end

-- the weapon's name as the reader makes it (for looking up what an action was called)
function R.weapon_name()
    local wt = W.h.wt
    if wt == nil then return R.weapon end
    local e = W.enums["app.WeaponDef.TYPE"]
    R.weapon = (e and e.by_value[wt]) or ("WP" .. wt)
    return R.weapon
end

local player = {}
function player.position() return W.pos end
function player.character() return W.h.has_char and hunter or nil end
function player.game_object() return W.h.has_obj and hunter_obj or nil end
package.loaded["practice_arena.player"] = player

-- a monster
local function new_monster(id)
    local m = { id = id, seen = -1, x = 0, y = 0, z = 0, ax = 0, az = 1, bank = 0, mot = 0, frame = 0 }
    local ids = { _Category = 0, _Index = 0 }
    local ctrl = { _CurrentActionID = ids }
    local layer = {
        get_MotionBankID = function() return m.bank end,
        get_MotionID = function() return m.mot end,
        get_Frame = function() return m.frame end,
    }
    local motion = { getLayer = function() return layer end }
    local dict = {
        getActionCategory = function() return m.cat end,
        _ActionID = { _ActionIDArray = { get_DataArray = function()
            return { get_Item = function(_, idx)
                local names = W.names[m.enum]
                return { _Class = names and names[tostring(m.cat) .. "/" .. tostring(idx)] or nil }
            end }
        end } },
    }
    local holder = { get_ActionDictionary = function() return { _ActionIDHolder = dict } end }
    local char = { __mon = m }
    function char:get_address() return 1000 + id end
    function char:get_Valid()
        if m.seen ~= W.serial then error("the recording has nothing about this monster in this update") end
        return not m.gone
    end
    function char:get_BaseActionController()
        if m.blind or not m.cat then return nil end
        ids._Category, ids._Index = m.cat, m.idx
        return ctrl
    end
    function char:get_MotionComponent()
        if not m.motion_ok then return nil end
        return motion
    end
    function char:get_Pos()
        if not m.pos_ok then error("its position could not be read") end
        return { x = m.x, y = m.y, z = m.z }
    end
    function char:get_AxisZ() return { x = m.ax, y = 0, z = m.az } end
    function char:get_CharaParamHolder() return holder end
    m.char = char
    m.obj = { get_address = function() return 2000 + id end }
    m.info = { get_Pos = function()
        if not m.rx then error("its place in the list could not be read") end
        return { x = m.rx, y = m.ry, z = m.rz }
    end }
    return m
end

local function monster(id)
    local m = W.mons[id]
    if not m then
        m = new_monster(id)
        W.mons[id] = m
    end
    return m
end

local enemy = {}
function enemy.characters()
    -- the reader lists the monsters every few updates; the recording has the list of those updates
    if W.roster_serial ~= W.serial then R.desync.roster = R.desync.roster + 1 end
    return W.roster
end
package.loaded["practice_arena.enemy"] = enemy

-- shells.lua: the projectiles of this update, as the recording has them
local shells = { enabled = true, stats = {}, probe = {}, types = {} }
local NO_SHELLS = {}
function shells.take()
    local out = W.live or NO_SHELLS
    W.live = nil
    return out
end
function shells.note_hit() end
function shells.on_call() end
function shells.update() end
function shells.save() end
function shells.status_text() return "played back" end
package.loaded["practice_arena.shells"] = shells

-- hitbox.lua itself (its geometry is part of the timing), with its reading of the game replaced
local hitbox = require("practice_arena.hitbox")
function hitbox.install_hooks() return "watching" end
function hitbox.collect(char)
    local m = char.__mon
    return { sets = (m and m.nosets) and {} or { 1 }, at = W.now, mon = m }
end
local NO_SHAPES = {}
function hitbox.active(list)
    local m = list.mon
    if hitbox.disabled or not m or m.seen ~= W.serial or not m.shapes then return NO_SHAPES, "" end
    return m.shapes, m.ids
end
function hitbox.note_touch() return nil end

local moves = require("practice_arena.moves")
moves.label_of = function(em) return W.labels[em] end
R.moves, R.hitbox = moves, hitbox

------------------------------------------------------------------------
-- Reading the recording
------------------------------------------------------------------------

local function f32(v)
    return (string.unpack("<f", string.pack("<f", v)))
end

-- "a,b,c" (32-bit floats, nine digits) or "da,b,c" (17 digits) into out[1..n]; returns n.
local function numbers(s, out, from)
    local exact = s:byte(from or 1) == 100 -- "d"
    local i = 0
    for tok in s:gmatch("[^,]+", (from or 1) + (exact and 1 or 0)) do
        local v = tonumber(tok)
        if not v then error("not a number: '" .. tok .. "' in '" .. s .. "'") end
        v = v + 0.0
        if not exact then v = f32(v) end
        if v == 0 and tok:byte(1) == 45 then v = -0.0 end
        i = i + 1
        out[i] = v
    end
    return i
end

local function value(tok)
    if tok == nil or tok == "-" or tok == "" then return nil end
    if not tok:find("[%.eEn]") then return math.tointeger(tonumber(tok)) end
    return tonumber(tok)
end

local function flag(tok)
    if tok == "1" then return true end
    if tok == "0" then return false end
    return nil
end

local buf = {}
R._text = { numbers = numbers, value = value } -- (for the tests)

local function read_track(text)
    local id, rest = text:match("^T(%d+);?(.*)$")
    local m = monster(math.tointeger(tonumber(id)))
    m.seen = W.serial
    m.gone, m.blind, m.motion_ok, m.pos_ok, m.shapes, m.ids, m.nosets, m.flagged = false, false, false, false, nil, nil, false, false
    for part in rest:gmatch("[^;]+") do
        local c = part:sub(1, 1)
        if c == "x" then
            m.gone = true
        elseif c == "?" then
            m.blind = true
        elseif c == "a" then
            local cat, idx = part:match("^a(%-?%d+)/(%-?%d+)$")
            m.cat, m.idx = math.tointeger(tonumber(cat)), math.tointeger(tonumber(idx))
        elseif c == "e" then
            m.flagged = true
        elseif c == "m" then
            local bank, mot, fr = part:match("^m(%-?%d+):(%-?%d+),(.*)$")
            if bank then
                m.bank, m.mot = math.tointeger(tonumber(bank)), math.tointeger(tonumber(mot))
            else
                fr = part:sub(2)
            end
            assert(numbers(fr, buf) == 1, "one frame number expected")
            m.frame, m.motion_ok = buf[1], true
        elseif c == "p" then
            if #part > 1 then
                assert(numbers(part, buf, 2) == 5, "five numbers expected for a monster's place")
                m.x, m.y, m.z, m.ax, m.az = buf[1], buf[2], buf[3], buf[4], buf[5]
            end
            m.pos_ok = true
        elseif c == "s" then
            if part == "s!" then
                m.nosets = true
            else
                local ids, list = part:match("^s([^:]*):(.*)$")
                local shapes = {}
                for one in list:gmatch("[^/]+") do
                    local sh = {}
                    local n = numbers(one, sh)
                    assert(n == 4 or n == 7, "a hitbox has 4 or 7 numbers")
                    shapes[#shapes + 1] = sh
                end
                m.shapes, m.ids = shapes, ids
            end
        else
            error("unknown part of a monster's record: " .. part)
        end
    end
    return m
end

-- "S<n>;<sets>:<shape>/<shape>...": a live projectile.
local function read_shell(text)
    local n, sets, list = text:match("^S(%d+);([^:]*):(.*)$")
    n = math.tointeger(tonumber(n))
    local info = W.shells[n] or {}
    local shapes = {}
    for one in list:gmatch("[^/]+") do
        local sh = {}
        local count = numbers(one, sh)
        assert(count == 4 or count == 7, "a hitbox has 4 or 7 numbers")
        shapes[#shapes + 1] = sh
    end
    local owner = nil
    if info.owner and info.owner:sub(1, 1) == "m" then
        owner = 2000 + math.tointeger(tonumber(info.owner:sub(2)))
    elseif info.owner == "u" then
        owner = 9998
    end
    W.live = W.live or {}
    W.live[#W.live + 1] = { key = 3000 + n, id = n, owner = owner, name = info.name, sets = sets, shapes = shapes }
end

local function read_roster(text)
    local list = {}
    for entry in text:sub(2):gmatch("[^;]+") do
        local id, dead, angry, has_obj, pos = entry:match("^(%d+),(%d),(%d),(%d),?(.*)$")
        local m = monster(math.tointeger(tonumber(id)))
        if pos ~= "" then
            assert(numbers(pos, buf) == 3, "three numbers expected for a monster's place in the list")
            m.rx, m.ry, m.rz = buf[1], buf[2], buf[3]
        else
            m.rx = nil
        end
        list[#list + 1] = { info = m.info, char = m.char, obj = has_obj == "1" and m.obj or nil, em_id = m.em,
            id_name = m.enum, dead = dead == "1", angry = angry == "1" }
    end
    W.roster, W.roster_serial = list, W.serial
end

local function split(text)
    local out = {}
    for tok in (text .. ","):gmatch("([^,]*),") do out[#out + 1] = tok end
    return out
end

local function read_event(text)
    local f = split(text)
    if f[1] == "Eh" then
        local owner = nil
        local who = f[4]
        if who:sub(1, 1) == "m" then
            owner = 2000 + math.tointeger(tonumber(who:sub(2)))
        elseif who == "h" then
            owner = 2
        elseif who == "u" then
            owner = 9999
        end
        moves.feed.hit({ kind = f[2] == "d" and "damage" or "touch", t = tonumber(f[3]) + 0.0, owner = owner,
            attack = f[5] ~= "-" and f[5] or nil, body = flag(f[6]), result = value(f[7]), shell = value(f[8]) })
    elseif f[1] == "En" then
        moves.feed.note({ kind = f[2], t = tonumber(f[3]) + 0.0, value = value(f[4]), value2 = value(f[5]),
            flag = flag(f[6]), key = f[7] ~= "-" and f[7] or nil })
    else
        error("unknown event: " .. text)
    end
end

-- Something that belongs before the next update: a name, a setting, a file that was loaded.
function R.apply(t)
    local k = t.k
    if k == "mon" then
        local m = monster(math.tointeger(t.id))
        m.enum, m.em = t.enum, t.em
        if t.em ~= nil then W.labels[t.em] = t.label end
        W.names[t.enum] = W.names[t.enum] or {}
    elseif k == "mv" then
        W.names[t.enum] = W.names[t.enum] or {}
        W.names[t.enum][t.key] = t.name
    elseif k == "act" then
        W.acts[tostring(t.weapon) .. ":" .. tostring(t.key)] = { name = t.name, class = t.class }
    elseif k == "cfg" then
        R.settings(t)
    elseif k == "ctl" then
        if t.what == "forget" then
            moves.forget()
        elseif t.what == "forget_answers" then
            moves.forget_answers()
        elseif tostring(t.what):sub(1, 6) == "table " then
            moves.table_ready(t.what:sub(7))
        else
            error("unknown action in the recording: " .. tostring(t.what))
        end
    elseif k == "shell" then
        W.shells[math.tointeger(t.id)] = { name = t.name, owner = t.owner }
    elseif k == "book" then
        -- (the file itself is handed out by host.load_json when the reader asks for it)
    else
        error("unknown entry in the recording: " .. tostring(k))
    end
end

function R.settings(c)
    moves.enabled = true
    moves.lead, moves.cue = c.lead, c.cue
    moves.show_single, moves.auto, moves.use_hitbox, moves.show_check = c.show_single, c.auto, c.use_hitbox, c.show_check
    hitbox.disabled = c.hitbox_off or nil
    moves.use_table = c.use_table == true
    moves.use_shells = c.use_shells ~= false
    -- (settings to try a recording with, whatever it was made with: see replay.py --table)
    for name, value in pairs(R.force or {}) do moves[name] = value end
end

-- The beginning of a recording (the "start" of its first file).
function R.begin(start)
    for name, by_name in pairs(start.enums or {}) do
        if type(by_name) == "table" then
            local by_value = {}
            for n, v in pairs(by_name) do by_value[v] = n end
            W.enums[name] = { by_name = by_name, by_value = by_value }
        end
    end
    R.settings(start.cfg)
end

-- One game update.
function R.frame(line)
    W.serial = W.serial + 1
    W.live = nil
    local had_pos = false
    local enter = nil
    for rec in line:gmatch("[^|]+") do
        local c = rec:sub(1, 1)
        if c == "F" then
            local frame, clock = rec:match("^F([^,]+),(.+)$")
            W.frame, W.now = tonumber(frame), tonumber(clock) + 0.0
        elseif c == "T" then
            local m = read_track(rec)
            if m.flagged then
                enter = enter or {}
                enter[#enter + 1] = 1000 + m.id
            end
        elseif c == "P" then
            if #rec > 1 then
                assert(numbers(rec, buf, 2) == 3, "three numbers expected for the hunter's position")
                W.last_pos = { x = buf[1], y = buf[2], z = buf[3] }
            end
            had_pos = true
        elseif c == "K" then
            local cat, idx = rec:match("^K(%-?%d+)/(%-?%d+)$")
            W.h.cat, W.h.idx = math.tointeger(tonumber(cat)), math.tointeger(tonumber(idx))
        elseif c == "H" then
            -- (x: it could not be read. A recording of version 1 has -1 there, which the game also
            -- gives in earnest - INVALID -, and that is how it is taken.)
            local a, b, wt = rec:match("^H(%d),(%d),(.+)$")
            W.h.has_char, W.h.has_obj, W.h.wt = a == "1", b == "1", wt ~= "x" and math.tointeger(tonumber(wt)) or nil
        elseif c == "R" then
            read_roster(rec)
        elseif c == "S" then
            read_shell(rec)
        elseif c == "E" then
            read_event(rec)
        else
            error("unknown record: " .. rec)
        end
    end
    W.pos = had_pos and W.last_pos or nil
    if enter then
        for _, addr in ipairs(enter) do moves.feed.enter(addr) end
    end
    local ok, err = pcall(moves.update, W.frame)
    if not ok then note_error(err) end
    R.frames = R.frames + 1
end

-- A whole file of a recording. Returns how many updates it played.
function R.chunk(frames)
    local n = 0
    for _, entry in ipairs(frames) do
        if type(entry) == "table" then
            local ok, err = pcall(R.apply, entry)
            if not ok then note_error(err) end
        else
            local ok, err = pcall(R.frame, entry)
            if not ok then note_error(err) end
            n = n + 1
        end
    end
    return n
end

local function counts_of(tbl)
    local out = {}
    for k, v in pairs(tbl) do
        if type(v) == "number" then out[k] = v end
    end
    return out
end

-- The reader's counts right now (the same ones trace.lua writes into every file as "check").
function R.counters()
    local s = moves.stats
    local out = counts_of(s)
    out.geo, out.cue = counts_of(s.geo), counts_of(s.cue)
    return out
end

function R.describe()
    return moves.describe()
end

-- Everything the reader has learned, file by file (trace.lua keeps the same with a recording).
function R.snapshot()
    return moves.snapshot()
end

-- Has the reader save what it learned (it comes to host.saved / R.saved).
function R.finish()
    moves.save_all()
    return R.saved
end

return R
