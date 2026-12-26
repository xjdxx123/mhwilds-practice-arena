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
-- What the first round found (2026-12-26, in the game):
--   * every monster has an app.mcMotionTrackManager. It keeps "controllers"
--     (app.cMotionTrackControllerBase): _ActiveControllers, _EndControllers,
--     _PreSetupControllers, and _ControllerHolders by a 64 bit key;
--   * the tracks are classes of their own, 401 of them under
--     app.MotionTrackBase: app.motion_track.AttackCollision_Em, ShellCreate,
--     EmMotionTrack.PlChanceTime, EmMotionTrack.MotSpeedScale ...;
--   * via.motion.MotionInfo describes one animation: getTracksCount(category),
--     getTracksNameHash(category, index) and
--     getSequencePropertyKeyTblByNameHash(track, property, ClipKeyDataSet) -
--     the keys of a track's property, which is what this is all about;
--   * the first probe never got to the controllers: it read the manager's
--     _Character first and spent everything it was allowed to read there.
--
-- This round, still only looking:
--   * the controllers themselves, a few times per fight (objects that are
--     components, game objects or events are named, not read);
--   * a trail: which controllers are active, update by update, next to the
--     animation frame and the attack hitboxes that are live - a line whenever
--     that changes (tracks_trail.json). It says whether the controller of an
--     attack is there before the attack can hit, and how long before;
--   * per animation: its name, its length, and the name hashes of its tracks,
--     read from the MotionInfo the game keeps for the monster, and - late in
--     the session, after everything else has been saved - from a MotionInfo
--     of our own, filled by via.motion.Motion.getMotionInfo;
--   * the types all of this is made of, for a type dump.
-- Nothing here changes the game, and nothing in the mod uses what it finds.
local util = require("practice_arena.util")
local enemy = require("practice_arena.enemy")
local M = {}

M.enabled = false         -- set by the main script every game update
M.disabled = nil          -- a reason once it has given up
M.stats = { snapshots = 0, nodes = 0, errors = 0, first_error = nil, motions = 0, controllers = 0, rows = 0 }
M.probe = { version = 2, snapshots = {}, motions = {}, controllers = {} }   -- saved as tracks_probe.json
M.trail = { version = 1, names = {}, rows = {} }                            -- saved as tracks_trail.json
M.types = {}              -- type names met: worth a type dump
M.roots = {}              -- base types named like a track / a sequence: worth a list of their subtypes

-- Types to dump once (types/_missing_tracks1.json lists what does not exist).
M.NAMES = {
    -- how a track is described and run
    "app.cMotionTrackControllerBase", "app.mcMotionTrackManager.cControllerHolder",
    "app.motion_track.MotionTrackManagedBase", "app.motion_track.MotionTrackRangeBase",
    "app.motion_track.MotionTrackTriggerBase",
    -- the tracks an attack is made of
    "app.motion_track.AttackCollision", "app.motion_track.AttackCollision_Em", "app.motion_track.DamageCollision",
    "app.motion_track.DamageCollision_Em", "app.motion_track.PressCollisionOff_Em", "app.motion_track.ShellCreate",
    "app.motion_track.EnemyBasic", "app.motion_track.EmMotionTrack.PlChanceTime",
    "app.motion_track.EmMotionTrack.MotSpeedScale", "app.motion_track.EmMotionTrack.MotSpeedScale_MotSync",
    "app.motion_track.EmMotionTrack.RandomSpeed", "app.motion_track.EmMotionTrack.EnemyProcess",
    "app.motion_track.EmMotionTrack.MotionTrimming", "app.motion_track.EmMotionTrack.RequestSubAction",
    "app.motion_track.EmMotionTrack.RequestGrappleDamage", "app.motion_track.EmMotionTrack.EnableFriendHitCollider",
    "app.motion_track.EmMotionTrack.PlayAddMotion",
    -- the engine's side
    "via.motion.MotionNodeCtrl", "via.motion.MotionTracks", "via.motion.TransitionState", "via.motion.MotionStateFlag",
    "via.motion.SequenceUpdateMode", "via.motion.MotionType", "via.motion.AppendDataArrayInfo",
    "via.timeline.ClipKeyDataSet", "via.murmur_hash",
}
-- Types whose fields and method signatures name more types worth a dump: { type, how many steps away }.
M.EXPAND = {
    { "via.motion.MotionInfo", 2 }, { "via.timeline.ClipKeyDataSet", 2 }, { "via.motion.MotionNodeCtrl", 1 },
    { "app.cMotionTrackControllerBase", 1 }, { "app.mcMotionTrackManager.cControllerHolder", 1 },
    { "app.motion_track.AttackCollision_Em", 1 }, { "app.motion_track.ShellCreate", 1 },
}
M.SUBTYPE_ROOTS = { "app.cMotionTrackControllerBase", "app.motion_track.MotionTrackManagedBase",
    "app.motion_track.AttackCollision" }

local MAX_PER_KIND = { first = 1, move = 8, live = 12, after = 2 }
local MAX_SNAPSHOTS = 23
local MAX_ITEMS = 40      -- elements read of one list
local MAX_FIELDS = 80     -- fields read of one object
local MAX_TYPES = 160
local MAX_ROOTS = 12
local MAX_ERRORS = 20
local MAX_LIST = 150      -- types in the list for the dump
local MAX_QUEUE = 600      -- types looked into for that list
local MAX_ROWS = 5000     -- lines of the trail
local MAX_LIVE = 48       -- controllers read of one list for the trail
local MAX_CTRL = 90       -- controllers that are read by themselves
local MAX_CTRL_HOT = 8    -- ... of one kind that has to do with attacks (one per animation)
local MAX_MOTIONS = 80    -- animations described
local MAX_TRACKS = 64     -- tracks of one category of one animation
local MADE_AFTER = 6      -- looks before a MotionInfo of our own is tried ...
local MADE_AFTER_UPDATES = 2400 -- ... or this many updates with a monster
local LIST_EVERY = 30     -- game updates between two looks for the monster
local SAVE_EVERY = 120    -- game updates between two saves of tracks_probe.json
local TRAIL_EVERY = 600   -- ... of tracks_trail.json

-- Objects of these types (or deriving from them) are named, not read: they lead away from the tracks.
local SKIP_TYPES = {
    ["via.Component"] = true, ["via.GameObject"] = true, ["System.Delegate"] = true,
    ["System.MulticastDelegate"] = true,
}
local SKIP_PREFIXES = { "ace.cSafeEvent", "ace.cSafeFunc" }
local HOT = { "Attack", "Collision", "Shell", "Damage" }
local CATEGORIES = { "Game", "MotSync", "Physics", "Sound", "VFX", "Extra0", "Extra1", "Extra2", "Extra3", "Extra4" }
local INFO_GETTERS = { "get_BankID", "get_MotionID", "get_BankType", "get_MotionName", "get_MotionEndFrame",
    "get_TrimStartFrame", "get_TracksCount", "get_ChildMotionCount", "get_TagHash", "get_JointMaskID",
    "get_DynamicMotion", "get_MotionType", "get_WrapMode" }

local seen_types, seen_roots, skip_cache = {}, {}, {}
local taken = {}          -- kind -> how many snapshots
local seen_keys = {}      -- "move:<action>" / "live:<action>:<animation>" -> true
local target = nil        -- { char, enum, manager, since } of the monster that is looked at
local last_key = nil
local after = 0           -- snapshots still owed on the updates after a "live" one
local now = 0
local name_ids = {}       -- controller type name -> its number in trail.names
local last_sig = nil
local ctrl_seen, ctrl_count = {}, {}
local motion_seen = {}    -- "bank:motion" -> its record in probe.motions
local motion_again = nil  -- { rec, due }: the game's own MotionInfo is read once more a little later
local made, made_state = nil, nil   -- a MotionInfo of our own; "ok" / a reason why not
local categories = nil
local probe_dirty, trail_dirty = false, false
local probe_saved, trail_saved = -math.huge, -math.huge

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
    for _, name in ipairs({ "m_value", "mValue", "value__" }) do
        local ok, got = pcall(function() return v:get_field(name) end)
        if ok and type(got) == "number" then return got end
    end
    return nil
end

-- A value a getter returned, as something that can be written down.
local function plain(v)
    local t = type(v)
    if t == "nil" or t == "boolean" or t == "number" or t == "string" then return v end
    local n = number_of(v)
    if n then return n end
    return "<" .. t .. ">"
end

local function full_name(td)
    local ok, name = pcall(td.get_full_name, td)
    return ok and name and tostring(name) or nil
end

local function is_hot(name)
    for _, word in ipairs(HOT) do
        if name:find(word, 1, true) then return true end
    end
    return false
end

-- Is this a type whose objects are named, not read?
local function skip_of(td, name)
    local hit = skip_cache[name]
    if hit ~= nil then return hit end
    local skip = false
    for _, prefix in ipairs(SKIP_PREFIXES) do
        if name:sub(1, #prefix) == prefix then skip = true end
    end
    local cur, level = td, 0
    while cur and level < 10 and not skip do
        local cur_name = full_name(cur)
        if not cur_name or cur_name == "System.Object" or cur_name == "System.ValueType" then break end
        if SKIP_TYPES[cur_name] then skip = true end
        local ok, parent = pcall(cur.get_parent_type, cur)
        cur = ok and parent or nil
        level = level + 1
    end
    skip_cache[name] = skip
    return skip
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

local function field(obj, name)
    if obj == nil then return nil end
    local ok, v = pcall(function() return obj:get_field(name) end)
    return ok and v or nil
end

local function array_items(v)
    local ok, all = pcall(function() return v:get_elements() end)
    if not ok or type(all) ~= "table" then return {}, nil end
    local out = {}
    for i = 1, math.min(#all, MAX_ITEMS) do out[i] = all[i] end
    return out, #all
end

-- The elements of a list, an array, a dictionary or a set: the first of them, and how many
-- there are. nil when `v` is none of these.
local function elements(v, name)
    if name:sub(-2) == "[]" then return array_items(v) end
    if name:find("^System%.Collections%.Generic%.List`1<") then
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
    -- a dictionary, a set ...: how many, and what its table of entries holds (keys and values;
    -- entries past the count are left over from earlier)
    if name:find("^System%.Collections%.Generic%.%a+`%d<") then
        local ok, count = pcall(function() return v:call("get_Count") end)
        for _, entries in ipairs({ "_entries", "entries", "_slots", "m_slots" }) do
            local table_of = field(v, entries)
            if table_of ~= nil then
                local out = array_items(table_of)
                return out, ok and number_of(count) or nil
            end
        end
        return {}, ok and number_of(count) or nil
    end
    return nil
end

-- Reads a game object into a plain table: its type, its fields, the first
-- elements of its lists - `depth` levels deep, every object once ("$id", and
-- "$again" with that number where it is met again).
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
    local out = { ["$type"] = name }
    if skip_of(td, name) then
        out["$skip"] = true
        return out
    end
    note_type(td)
    local okb, by_value = pcall(td.is_value_type, td)
    if not (okb and by_value) then -- (a copy of a value has an address of its own, which may be used again)
        local oka, addr = pcall(function() return v:get_address() end)
        if oka and type(addr) == "number" and addr ~= 0 then
            if st.seen[addr] then
                out["$again"] = st.seen[addr]
                return out
            end
            st.ids = (st.ids or 0) + 1
            st.seen[addr] = st.ids
            out["$id"] = st.ids
        end
    end
    st.nodes = st.nodes + 1
    if depth <= 0 or st.nodes > st.max then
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
M.walk = function(v, depth, max) return walk(v, depth, { nodes = 0, seen = {}, max = max or 700 }) end

-- The types the fields and the method signatures of a type name.
local function member_types(td)
    local names = {}
    local cur, level = td, 0
    while cur and level < 5 do
        local cur_name = full_name(cur)
        if not cur_name or cur_name == "System.Object" or cur_name == "System.ValueType" then break end
        local okf, fields = pcall(cur.get_fields, cur)
        for _, f in ipairs(okf and fields or {}) do
            local ok, ft = pcall(f.get_type, f)
            local n = ok and ft and full_name(ft)
            if n then names[#names + 1] = n end
        end
        local okm, methods = pcall(cur.get_methods, cur)
        for _, m in ipairs(okm and methods or {}) do
            local okr, rt = pcall(m.get_return_type, m)
            local n = okr and rt and full_name(rt)
            if n then names[#names + 1] = n end
            local okp, pts = pcall(m.get_param_types, m)
            for _, pt in ipairs(okp and pts or {}) do
                local pn = full_name(pt)
                if pn then names[#names + 1] = pn end
            end
        end
        local okp, parent = pcall(cur.get_parent_type, cur)
        cur = okp and parent or nil
        level = level + 1
    end
    return names
end

-- The list for the type dump: the names above, what their signatures name, and the controllers
-- that have to do with attacks (plus a few others, to see what a controller looks like).
function M.type_list()
    local out, listed = {}, {}
    local function add(name)
        name = (name:gsub("%[%]$", ""))
        if listed[name] or #out >= MAX_LIST or #name > 140 or name:find("^System%.") or name:find("!", 1, true) then
            return name
        end
        listed[name] = true
        out[#out + 1] = name
        return name
    end
    for _, name in ipairs(M.NAMES) do add(name) end
    -- breadth first: { type, steps left }; a type is looked into again only with more steps left
    local queue, best, at = {}, {}, 1
    for _, entry in ipairs(M.EXPAND) do queue[#queue + 1] = { entry[1], entry[2] } end
    while queue[at] and at <= MAX_QUEUE do
        local name, steps = queue[at][1], queue[at][2]
        at = at + 1
        if steps > (best[name] or 0) then
            best[name] = steps
            local ok, td = pcall(sdk.find_type_definition, name)
            if ok and td then
                for _, n in ipairs(member_types(td)) do
                    n = add(n)
                    if listed[n] and steps > 1 then queue[#queue + 1] = { n, steps - 1 } end
                end
            end
        end
    end
    local ok, td = pcall(sdk.find_type_definition, "app.cMotionTrackControllerBase")
    if ok and td then
        local oks, subs = pcall(td.get_types_inheriting_from_this, td)
        local hot, rest = 0, 0
        for _, sub in ipairs(oks and subs or {}) do
            local n = full_name(sub)
            if n and not listed[n] then
                if is_hot(n) then
                    if hot < 30 then
                        add(n)
                        hot = hot + 1
                    end
                elseif rest < 12 then
                    add(n)
                    rest = rest + 1
                end
            end
        end
    end
    return out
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

local function name_id(name)
    local id = name_ids[name]
    if not id then
        id = #M.trail.names + 1
        M.trail.names[id] = name
        name_ids[name] = id
    end
    return id
end

-- The controllers in one of the manager's lists: the numbers of their type names, and the objects.
local function controllers(manager, list_name)
    local ids, objs = {}, {}
    local list = field(manager, list_name)
    if list == nil then return ids, objs end
    local ok, count = pcall(function() return list:call("get_Count") end)
    count = ok and number_of(count) or 0
    for i = 0, math.min(count, MAX_LIVE) - 1 do
        local oki, item = pcall(function() return list:call("get_Item", i) end)
        if oki and item ~= nil then
            local okt, td = pcall(function() return item:get_type_definition() end)
            local name = okt and td and full_name(td) or "?"
            ids[#ids + 1] = name_id(name)
            objs[#objs + 1] = { obj = item, name = name }
        end
    end
    return ids, objs
end

-- One line of the trail whenever the animation, the live hitboxes or the controllers change.
local function trail_step(state, manager)
    local act, objs = controllers(manager, "_ActiveControllers")
    if #M.trail.rows >= MAX_ROWS then return objs end
    local ended = controllers(manager, "_EndControllers")
    local pre = controllers(manager, "_PreSetupControllers")
    local live = (state.live_now or 0) > 0 and state.live_sets or {}
    local sig = table.concat({ tostring(state.action), tostring(state.bank), tostring(state.motion),
        table.concat(live, ","), table.concat(act, ","), table.concat(ended, ","), table.concat(pre, ",") }, "|")
    if sig ~= last_sig then
        last_sig = sig
        M.trail.rows[#M.trail.rows + 1] = { u = now, a = state.action, b = state.bank, m = state.motion,
            f = state.frame, l = live, k = act, e = ended, p = pre }
        M.stats.rows = #M.trail.rows
        trail_dirty = true
    end
    return objs
end

-- A controller is read by itself the first time its kind is active; one that has to do with
-- attacks, once per animation (a few times).
local function look_controllers(objs, state)
    for _, c in ipairs(objs) do
        if #M.probe.controllers >= MAX_CTRL then return end
        local hot = is_hot(c.name)
        local key = hot and (c.name .. ":" .. tostring(state.bank) .. ":" .. tostring(state.motion)) or c.name
        local n = ctrl_count[c.name] or 0
        if not ctrl_seen[key] and n < (hot and MAX_CTRL_HOT or 1) then
            ctrl_seen[key] = true
            ctrl_count[c.name] = n + 1
            local st = { nodes = 0, seen = {}, max = 150 }
            local ok, data = pcall(walk, c.obj, 4, st)
            M.probe.controllers[#M.probe.controllers + 1] = { name = c.name, update = now, state = state,
                data = ok and data or ("<error: " .. tostring(data) .. ">") }
            M.stats.controllers = #M.probe.controllers
            M.stats.nodes = M.stats.nodes + st.nodes
            probe_dirty = true
        end
    end
end

local function load_categories()
    if categories then return categories end
    categories = {}
    local ok, by_name = pcall(util.enum, "via.motion.SequenceCategory")
    for _, name in ipairs(CATEGORIES) do
        local value = ok and by_name and by_name[name]
        if type(value) == "number" then categories[#categories + 1] = { name = name, value = math.floor(value) } end
    end
    return categories
end

-- What a via.motion.MotionInfo says: which animation, how long, and the name hashes of its tracks.
local function read_info(info)
    if info == nil then return nil end
    local out = { tracks = {} }
    for _, getter in ipairs(INFO_GETTERS) do
        local ok, v = pcall(function() return info:call(getter) end)
        out[getter:sub(5)] = ok and plain(v) or "<error>"
    end
    for _, cat in ipairs(load_categories()) do
        local ok, n = pcall(function() return info:call("getTracksCount", cat.value) end)
        n = ok and number_of(n) or nil
        if n and n > 0 then
            local hashes = {}
            for i = 0, math.min(n, MAX_TRACKS) - 1 do
                local okh, h = pcall(function() return info:call("getTracksNameHash", cat.value, i) end)
                hashes[#hashes + 1] = okh and number_of(h) or -1
            end
            out.tracks[cat.name] = { count = n, hashes = hashes }
        elseif not ok then
            out.tracks[cat.name] = "<error>"
        end
    end
    return out
end

local function save(force)
    if probe_dirty and (force or now - probe_saved >= SAVE_EVERY) then
        probe_dirty, probe_saved = false, now
        M.probe.stats, M.probe.types, M.probe.roots, M.probe.made = M.stats, M.types, M.roots, made_state
        util.save_json("tracks_probe.json", M.probe, true)
    end
    if trail_dirty and (force or now - trail_saved >= TRAIL_EVERY) then
        trail_dirty, trail_saved = false, now
        util.save_json("tracks_trail.json", M.trail, true)
    end
end
M.save = function() save(true) end

-- A MotionInfo of our own, filled by the game for one animation. The first time this is tried,
-- everything found so far is saved and the log says what is about to happen.
local function made_info(char, bank, motion_id)
    if made_state and made_state ~= "ok" then return nil end
    if not made_state then
        save(true)
        util.log("motion tracks probe: asking the game to fill a MotionInfo of my own (via.motion.Motion.getMotionInfo)")
        util.flush_log(true)
        local ok, inst = pcall(sdk.create_instance, "via.motion.MotionInfo")
        if not ok or inst == nil then
            made_state = "no instance: " .. tostring(inst)
            util.log("motion tracks probe: " .. made_state)
            return nil
        end
        pcall(function() inst = inst:add_ref() end)
        made = inst
    end
    local ok, res = pcall(function()
        return char:get_MotionComponent():call("getMotionInfo(System.UInt32, System.UInt32, via.motion.MotionInfo)",
            bank, motion_id, made)
    end)
    if not made_state then
        made_state = ok and "ok" or ("the call failed: " .. tostring(res))
        util.log("motion tracks probe: " .. (ok and ("it answered " .. tostring(res)) or made_state))
        util.flush_log(true)
    end
    if not ok then return nil end
    local out = read_info(made) or {}
    out.found = plain(res)
    return out
end

-- Every animation once: what the game's own MotionInfo of the monster says (now, and once more
-- three updates later: it may lag), and what a MotionInfo of our own says.
local function motion_step(char, state)
    if motion_again and now >= motion_again.due then
        motion_again.rec.cached_later = read_info(field(char, "_CacheCurrentMotionInfo"))
        motion_again = nil
        probe_dirty = true
    end
    if state.bank == nil or state.motion == nil then return end
    local key = tostring(state.bank) .. ":" .. tostring(state.motion)
    if motion_seen[key] or #M.probe.motions >= MAX_MOTIONS then return end
    local rec = { bank = state.bank, motion = state.motion, action = state.action, update = now, frame = state.frame,
        end_frame = state.end_frame }
    motion_seen[key] = rec
    M.probe.motions[#M.probe.motions + 1] = rec
    M.stats.motions = #M.probe.motions
    rec.cached = read_info(field(char, "_CacheCurrentMotionInfo"))
    motion_again = { rec = rec, due = now + 3 }
    if M.stats.snapshots >= MADE_AFTER or now - (target.since or now) >= MADE_AFTER_UPDATES then
        rec.made = made_info(char, state.bank, state.motion)
    end
    probe_dirty = true
end

local function take(kind, state, layer)
    if M.stats.snapshots >= MAX_SNAPSHOTS or (taken[kind] or 0) >= (MAX_PER_KIND[kind] or 0) then return false end
    taken[kind] = (taken[kind] or 0) + 1
    local st = { nodes = 0, seen = {}, max = 0 }
    local total = 0
    local function part(v, depth, max)
        st.nodes, st.max = 0, max
        local ok, res = pcall(walk, v, depth, st)
        total = total + st.nodes
        if ok then return res end
        return "<error: " .. tostring(res) .. ">"
    end
    local snap = { kind = kind, update = now, clock = util.clock(), monster = target.enum, state = state }
    local ok, err = pcall(function()
        local char, manager = target.char, target.manager
        if manager == nil then snap.no_manager = true end
        -- the controllers first: they are what this is about
        snap.active = part(field(manager, "_ActiveControllers"), 5, 500)
        snap.ended = part(field(manager, "_EndControllers"), 4, 150)
        snap.holders = part(field(manager, "_ControllerHolders"), 5, 500)
        snap.manager = part(manager, 3, 300)
        local okh, holder = pcall(function() return char:get_MotionTrackExternalParamHolder() end)
        snap.holder = okh and part(holder, 3, 60) or ("<no get_MotionTrackExternalParamHolder: " .. tostring(holder) .. ">")
        snap.filters = part(field(char, "_MotionSequenceFilterManager"), 2, 40)
        local okn, node = pcall(function() return layer:get_HighestWeightMotionNode() end)
        snap.node = okn and part(node, 2, 40) or ("<no get_HighestWeightMotionNode: " .. tostring(node) .. ">")
        snap.info = read_info(field(char, "_CacheCurrentMotionInfo"))
    end)
    if not ok then note_error("snapshot", err) end
    snap.nodes = total
    M.stats.snapshots = M.stats.snapshots + 1
    M.stats.nodes = M.stats.nodes + total
    M.probe.snapshots[#M.probe.snapshots + 1] = snap
    probe_dirty = true
    if M.stats.snapshots == 1 then util.log("motion tracks probe: first look at " .. tostring(target.enum)) end
    return true
end

function M.status_text()
    if M.disabled then return "gave up: " .. M.disabled end
    if not M.enabled then return "off" end
    return string.format("%d looks, %d controllers, %d animations, %d trail lines%s%s", M.stats.snapshots,
        M.stats.controllers, M.stats.motions, M.stats.rows,
        made_state and (", own MotionInfo: " .. (made_state == "ok" and "ok" or "no")) or "",
        M.stats.errors > 0 and (", " .. M.stats.errors .. " errors") or "")
end

local function snapshot_step(state, layer)
    if M.stats.snapshots >= MAX_SNAPSHOTS then return end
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
end

-- Called every game update by the main script.
function M.update(frame)
    now = frame or (now + 1)
    if not M.enabled or M.disabled then return end
    if not target or now % LIST_EVERY == 0 then
        local ok, list = pcall(enemy.characters)
        local found = nil
        for _, c in ipairs(ok and list or {}) do
            if not c.dead and c.char then
                found = { char = c.char, enum = c.id_name }
                break
            end
        end
        local same = found and target and found.enum == target.enum
        if not same then last_key, last_sig = nil, nil end
        if found then
            found.since = same and target.since or now
            local okm, manager = pcall(function() return found.char:get_MotionTrackManager() end)
            found.manager = okm and manager or nil
        end
        target = found
    end
    if target then
        local ok, err = pcall(function()
            local state, layer = state_of(target.char)
            if not state.action then return end
            if target.manager ~= nil then
                look_controllers(trail_step(state, target.manager), state)
            end
            motion_step(target.char, state)
            snapshot_step(state, layer)
        end)
        if not ok then note_error("update", err) end
    end
    save(false)
end

return M
