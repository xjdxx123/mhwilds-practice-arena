-- Research: what does the game itself know about a monster's move before the
-- move has run?
--
-- The move reader learns when a move hits by watching it: hitboxes that are
-- switched on, hits that land. A move it has never seen has no cue. But the
-- game must hold the same knowledge as data: in this engine an animation
-- carries "sequence tracks", and something reads them frame by frame and
-- calls app.ColliderSwitcher.activateAttack while an attack can hit. If the
-- track of an attack says "request set 12, frames 40 to 55", the reader could
-- have the hits of a move on its timeline the moment the animation starts -
-- for every monster, without a fight to learn from.
--
-- Leads, from the type dumps (none confirmed in the game):
--   app.EnemyCharacter.get_MotionTrackManager()            -> app.mcMotionTrackManager
--   app.EnemyCharacter.get_MotionTrackExternalParamHolder() -> ...cMotionTrackExternalParamHolder
--   app.EnemyCharacter.updateMotionSequence(), app.CharacterBase._MotionSequenceFilterManager
--
-- This module only looks. A few times per fight - when a monster is first
-- seen, when a move begins, while an attack hitbox is live - it reads those
-- objects field by field, some levels deep, into tracks_probe.json, together
-- with the action, the animation and its frame, and the request sets that are
-- live. The types it meets are listed for a type dump; base types named like
-- a track are listed for a list of their subtypes. Nothing here changes the
-- game, and nothing in the mod uses what it finds yet.
local util = require("practice_arena.util")
local enemy = require("practice_arena.enemy")
local M = {}

M.enabled = false         -- set by the main script every game update
M.disabled = nil          -- a reason once it has given up
M.stats = { snapshots = 0, nodes = 0, errors = 0, first_error = nil }
M.probe = { version = 1, snapshots = {} }   -- saved as tracks_probe.json
M.types = {}              -- type names met: worth a type dump
M.roots = {}              -- base types named like a track / a sequence: worth a list of their subtypes

-- Names the type dumps mention, and guesses. What does not exist is listed in types/_missing_tracks0.json.
M.GUESSES = {
    "app.mcMotionTrackManager", "app.EnemyCharacter.cMotionTrackExternalParamHolder",
    "app.cMotionSequenceFilterManager", "app.TimelineEventDefine", "app.MOTION_SEQUENCE_FILTER_ID",
    "via.motion.TreeLayer", "via.motion.MotionInfo", "via.motion.SequenceCategory", "via.motion.MotionBank",
    "via.motion.DynamicMotionBank", "via.motion.MotionNode", "via.motion.Tracks", "via.motion.SequenceTracks",
    "via.motion.MotionSequence", "via.motion.Sequence", "via.timeline.Track", "ace.MotionTrackBase",
    "ace.cMotionTrackBase", "app.MotionTrackBase", "app.cMotionTrackBase",
}

local MAX_PER_KIND = { first = 1, move = 10, live = 12, after = 2 }
local MAX_SNAPSHOTS = 25
local MAX_NODES = 700     -- objects read per snapshot
local MAX_ITEMS = 10      -- elements read of one list
local MAX_FIELDS = 80     -- fields read of one object
local MAX_TYPES = 160
local MAX_ROOTS = 12
local MAX_ERRORS = 20
local LIST_EVERY = 30     -- game updates between two looks for the monster

local seen_types, seen_roots = {}, {}
local taken = {}          -- kind -> how many snapshots
local seen_keys = {}      -- "move:<action>" / "live:<action>:<animation>" -> true
local target = nil        -- { char, enum } of the monster that is looked at
local last_key = nil
local after = 0           -- snapshots still owed on the updates after a "live" one
local now = 0

local function note_error(where, err)
    M.stats.errors = M.stats.errors + 1
    if not M.stats.first_error then M.stats.first_error = where .. ": " .. tostring(err) end
    if M.stats.errors >= MAX_ERRORS and not M.disabled then
        M.disabled = "too many errors (" .. tostring(M.stats.first_error) .. ")"
        util.log("motion tracks probe: gave up - " .. M.disabled)
    end
end

local function number_of(v)
    if type(v) == "number" then return v end
    if v == nil then return nil end
    for _, name in ipairs({ "m_value", "mValue" }) do
        local ok, got = pcall(function() return v:get_field(name) end)
        if ok and type(got) == "number" then return got end
    end
    return nil
end

local function full_name(td)
    local ok, name = pcall(td.get_full_name, td)
    return ok and name and tostring(name) or nil
end

-- Remembers a type and its base types.
local function note_type(td)
    local cur, level = td, 0
    while cur and level < 8 do
        local name = full_name(cur)
        if not name or name == "System.Object" or name == "System.ValueType" then break end
        if not name:find("^System%.") then
            if not seen_types[name] and #M.types < MAX_TYPES then
                seen_types[name] = true
                M.types[#M.types + 1] = name
            end
            if level > 0 and (name:find("Track", 1, true) or name:find("Sequence", 1, true))
                and not seen_roots[name] and #M.roots < MAX_ROOTS then
                seen_roots[name] = true
                M.roots[#M.roots + 1] = name
            end
        end
        local ok, parent = pcall(cur.get_parent_type, cur)
        cur = ok and parent or nil
        level = level + 1
    end
end

-- The elements of a list or an array: the first few of them, and how many there are.
-- nil when `v` is neither.
local function elements(v, name)
    if name:sub(-2) == "[]" then
        local ok, all = pcall(function() return v:get_elements() end)
        if not ok or type(all) ~= "table" then return {}, nil end
        local out = {}
        for i = 1, math.min(#all, MAX_ITEMS) do out[i] = all[i] end
        return out, #all
    end
    if name:find("^System%.Collections%.Generic%.List`1") then
        local ok, count = pcall(function() return v:call("get_Count") end)
        count = ok and number_of(count) or nil
        local out = {}
        if count then
            for i = 0, math.min(count, MAX_ITEMS) - 1 do
                local ok_i, item = pcall(function() return v:call("get_Item", i) end)
                if not ok_i then break end
                out[#out + 1] = item
            end
        end
        return out, count
    end
    if name:find("^System%.Collections%.Generic%.") then -- a dictionary, a set ...: its size is enough
        local ok, count = pcall(function() return v:call("get_Count") end)
        return {}, ok and number_of(count) or nil
    end
    return nil
end

-- Reads a game object into a plain table: its type, its fields, the first
-- elements of its lists - `depth` levels deep, every object once.
local function walk(v, depth, st)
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
    if not okt or not td then return "<" .. t .. ">" end
    local name = full_name(td) or "?"
    note_type(td)
    local out = { ["$type"] = name }
    local oka, addr = pcall(function() return v:get_address() end)
    if oka and type(addr) == "number" and addr ~= 0 then
        if st.seen[addr] then
            out["$again"] = true
            return out
        end
        st.seen[addr] = true
    end
    st.nodes = st.nodes + 1
    if depth <= 0 or st.nodes > MAX_NODES then
        out["$cut"] = true
        return out
    end
    local items, count = elements(v, name)
    if items then
        out["$count"] = count
        local list = {}
        for i, item in ipairs(items) do list[i] = walk(item, depth - 1, st) end
        out["$items"] = list
        return out
    end
    local cur, level, n = td, 0, 0
    while cur and level < 8 do
        local cur_name = full_name(cur)
        if not cur_name or cur_name == "System.Object" or cur_name == "System.ValueType" then break end
        local okf, fields = pcall(cur.get_fields, cur)
        for _, f in ipairs(okf and fields or {}) do
            local oks, static = pcall(f.is_static, f)
            if not (oks and static) and n < MAX_FIELDS then
                n = n + 1
                local fname = f:get_name()
                local okr, fv = pcall(function() return v:get_field(fname) end)
                if okr then
                    out[fname] = walk(fv, depth - 1, st) -- (nil for an empty field: it is left out)
                else
                    out[fname] = "<unreadable>"
                end
            end
        end
        local okp, parent = pcall(cur.get_parent_type, cur)
        cur = okp and parent or nil
        level = level + 1
    end
    return out
end
M.walk = function(v, depth) return walk(v, depth, { nodes = 0, seen = {} }) end

local function field(obj, name)
    if obj == nil then return nil end
    local ok, v = pcall(function() return obj:get_field(name) end)
    return ok and v or nil
end

-- The monster's action as "category/index", its animation, and the request sets that are live.
local function state_of(char)
    local out = {}
    pcall(function()
        local cur = field(char:get_BaseActionController(), "_CurrentActionID")
        local cat, idx = number_of(field(cur, "_Category")), number_of(field(cur, "_Index"))
        if cat and idx then out.action = math.floor(cat) .. "/" .. math.floor(idx) end
    end)
    local layer
    pcall(function()
        local motion = char:get_MotionComponent()
        layer = motion and motion:getLayer(0)
        if layer then
            out.bank, out.motion, out.frame = layer:get_MotionBankID(), layer:get_MotionID(), layer:get_Frame()
            local ok, last = pcall(function() return layer:get_EndFrame() end)
            out.end_frame = ok and number_of(last) or nil
        end
    end)
    local sw
    pcall(function()
        sw = char:get_ColSwitcherComponent()
        out.live_now = number_of(field(sw, "_AttackActivateRequest_Num")) or 0
        out.live_prev = number_of(field(sw, "_AttackActivateRequest_NumPrev")) or 0
        local n = out.live_now > 0 and out.live_now or out.live_prev
        local arr = field(sw, out.live_now > 0 and "_AttackActivateRequest_SetID" or "_AttackActivateRequest_SetIDPrev")
        local ids = {}
        for i = 0, math.min(n, 16) - 1 do
            local ok, id = pcall(function() return number_of(arr:get_element(i)) end)
            if ok and id then ids[#ids + 1] = id end
        end
        out.live_sets = ids
    end)
    return out, layer
end

local function take(kind, state, layer)
    if M.stats.snapshots >= MAX_SNAPSHOTS or (taken[kind] or 0) >= (MAX_PER_KIND[kind] or 0) then return false end
    taken[kind] = (taken[kind] or 0) + 1
    local st = { nodes = 0, seen = {} }
    local snap = { kind = kind, update = now, clock = util.clock(), monster = target.enum, state = state }
    local ok, err = pcall(function()
        local char = target.char
        local okm, manager = pcall(function() return char:get_MotionTrackManager() end)
        snap.manager = okm and walk(manager, 5, st) or ("<no get_MotionTrackManager: " .. tostring(manager) .. ">")
        local okh, holder = pcall(function() return char:get_MotionTrackExternalParamHolder() end)
        snap.holder = okh and walk(holder, 3, st) or ("<no get_MotionTrackExternalParamHolder: " .. tostring(holder) .. ">")
        snap.filters = walk(field(char, "_MotionSequenceFilterManager"), 3, st)
        snap.layer = walk(layer, 2, st)
    end)
    if not ok then note_error("snapshot", err) end
    snap.nodes = st.nodes
    M.stats.snapshots = M.stats.snapshots + 1
    M.stats.nodes = M.stats.nodes + st.nodes
    M.probe.snapshots[#M.probe.snapshots + 1] = snap
    M.probe.stats, M.probe.types, M.probe.roots = M.stats, M.types, M.roots
    util.save_json("tracks_probe.json", M.probe, true)
    if M.stats.snapshots == 1 then util.log("motion tracks probe: first look at " .. tostring(target.enum)) end
    return true
end

function M.status_text()
    if M.disabled then return "gave up: " .. M.disabled end
    if not M.enabled then return "off" end
    return string.format("%d looks, %d objects read, %d types met%s", M.stats.snapshots, M.stats.nodes, #M.types,
        M.stats.errors > 0 and (", " .. M.stats.errors .. " errors") or "")
end

-- Called every game update by the main script.
function M.update(frame)
    now = frame or (now + 1)
    if not M.enabled or M.disabled or M.stats.snapshots >= MAX_SNAPSHOTS then return end
    if not target or now % LIST_EVERY == 0 then
        local ok, list = pcall(enemy.characters)
        local found = nil
        for _, c in ipairs(ok and list or {}) do
            if not c.dead and c.char then
                found = { char = c.char, enum = c.id_name }
                break
            end
        end
        if not found or not target or found.enum ~= target.enum then last_key = nil end
        target = found
    end
    if not target then return end
    local ok, err = pcall(function()
        local state, layer = state_of(target.char)
        if not state.action then return end
        if after > 0 then
            after = after - 1
            take("after", state, layer)
            return
        end
        if (taken.first or 0) == 0 then
            take("first", state, layer)
            last_key = state.action
            return
        end
        local live = (state.live_now or 0) > 0 or (state.live_prev or 0) > 0
        if live then
            local key = "live:" .. state.action .. ":" .. tostring(state.bank) .. ":" .. tostring(state.motion)
            if not seen_keys[key] then
                seen_keys[key] = true
                if take("live", state, layer) and taken.live == 1 then after = MAX_PER_KIND.after end
                last_key = state.action
                return
            end
        end
        if state.action ~= last_key then
            last_key = state.action
            local key = "move:" .. state.action
            if not seen_keys[key] then
                seen_keys[key] = true
                take("move", state, layer)
            end
        end
    end)
    if not ok then note_error("update", err) end
end

return M
