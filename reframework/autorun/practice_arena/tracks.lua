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
-- What the second round found (2026-12-26, later that day):
--   * a controller is active from the first update of an animation that has
--     its track - the one of the attack hitboxes
--     (app.mcAttackCollisionController`1.cAttackCollision<...AttackCollision_Em>)
--     in 43 of 43 animations - and it holds, from then on, _TrackInfos: per
--     track a cTrackInfoRange with _RangeCount, _StartFrames, _EndFrames,
--     _RangeWidths. So the game has worked out, when the animation starts,
--     when its hitboxes go live. The numbers were not read: this module read
--     arrays with get_elements() and took only a Lua table for an answer;
--   * the names of tracks are hashed as murmur3 (32 bit, seed 0xFFFFFFFF) of
--     the class name in UTF-16: 38 of the 39 hashes seen are names we know;
--   * a MotionInfo of our own, filled by via.motion.Motion.getMotionInfo,
--     says the same as the one the game keeps for the monster;
--   * via.motion.MotionNodeCtrl hands out the ranges of a track
--     (getSequenceBoxKeyTblByNo -> ClipBoxKeyDataSet: getFrame, getWidth) and
--     the keys of its properties (getSequencePropertyKeyTblByNo ->
--     ClipKeyDataSet: getFrame, getUIntValue ...); an attack animation has
--     one AttackCollision_Em track (fields _On, _RequestSetID).
--
-- The third round reads the numbers and writes down what is needed to check
-- them: per animation the ranges its controllers hold (probe.ranges); the
-- tracks themselves at the moment a hitbox is live (probe.lives: which
-- request set); the trail now with the hitboxes that were live; then - late,
-- after a save and a line in the log - the key tables of those tracks, asked
-- of the animation's node by number and of its MotionInfo by name
-- (probe.keys); and, if the game answers by name, every animation of the
-- monster asked the same way (tracks_table_<monster>.json).
--
-- The second round, still only looking:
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
M.stats.ranges, M.stats.lives, M.stats.keys, M.stats.listed, M.stats.asked = 0, 0, 0, 0, 0
M.probe = { version = 3, snapshots = {}, motions = {}, controllers = {}, ranges = {}, lives = {}, keys = {} } -- tracks_probe.json
M.trail = { version = 2, names = {}, rows = {} }                            -- saved as tracks_trail.json
M.table = { version = 1, monster = nil, motions = {} }                      -- saved as tracks_table_<monster>.json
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
local MAX_RANGES = 300    -- animations whose ranges are written down (per kind of controller)
local MAX_LIVES = 150     -- times the tracks are read while a hitbox is live
local MAX_KEY_LOOKS = 40  -- animations whose key tables are asked for
local MAX_KEYS = 24       -- keys read of one table
local MAX_PROPS = 2       -- properties of one track asked for by number (only when no name is answered)
local KEYS_AFTER = 3      -- ranges written down before a key table is asked for
local LIST_AFTER = 3      -- key tables read before every animation is listed ...
local LIST_AFTER_UPDATES = 4800 -- ... or this many updates with a monster
local LIST_BANKS = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 50 } -- (the animation banks of a monster seen so far: 0 to 4, 50)
local LIST_IDS = 700      -- animation numbers asked for per bank: 0 to 699
local LIST_PER_UPDATE = 8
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
-- The tracks that say when a monster can hurt: how their controller is recognised, the class of
-- the track, and the fields of that class - the names of the track's properties.
local HOT_TRACKS = {
    { find = "cAttackCollision<", track = "app.motion_track.AttackCollision_Em",
        props = { "_On", "_RequestSetID", "_HitIDGroup", "_IsHoldGroup" } },
    { find = "cShellCreate", track = "app.motion_track.ShellCreate", props = { "_On", "_RequestSetID", "_HitIDGroup" } },
    { find = "cPressCollisionOff<", track = "app.motion_track.PressCollisionOff_Em", props = { "_On", "_RequestSetID" } },
    { find = "DamageCollision<", track = "app.motion_track.DamageCollision_Em", props = { "_On", "_RequestSetID" } },
}
local BOX_SIG = "getSequenceBoxKeyTblByNo(via.motion.SequenceCategory, System.UInt32, via.timeline.ClipBoxKeyDataSet)"
local KEY_SIG = "getSequencePropertyKeyTblByNo(via.motion.SequenceCategory, System.UInt32, System.UInt32, "
    .. "via.timeline.ClipKeyDataSet)"
local INFO_SIG = "getMotionInfo(System.UInt32, System.UInt32, via.motion.MotionInfo)"
-- How the value of a key is read, by the type of the property (via.timeline.PropertyType).
local VALUE_GETTER = { Bool = "getBoolValue", Enum = "getEnumValue", F32 = "getFloatValue", U8 = "getUIntValue",
    U16 = "getUIntValue", U32 = "getUIntValue", S8 = "getUIntValue", S16 = "getUIntValue", S32 = "getUIntValue" }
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
local probe_dirty, trail_dirty, table_dirty = false, false, false
local probe_saved, trail_saved = -math.huge, -math.huge
local range_seen, live_seen, key_seen = {}, {}, {}
local key_sets, key_state = nil, nil   -- { key = a ClipKeyDataSet, box = a ClipBoxKeyDataSet }; "ok" / a reason why not
local good_props = {}     -- track class -> { property name -> true }: the names the game answered to
local listing = nil       -- { bank, id, done }: where the list of every animation has got to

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

-- The first elements of an array, and its length. By length and element: get_elements() does
-- not answer with a Lua table in the game. An empty place is written as "<null>".
local function array_items(v)
    local n = nil
    for _, how in ipairs({ function() return v:call("get_Length") end, function() return v:get_size() end }) do
        local ok, len = pcall(how)
        n = ok and number_of(len) or nil
        if n then break end
    end
    local out = {}
    if not n then return out, nil end
    for i = 0, math.min(n, MAX_ITEMS) - 1 do
        local ok, item = pcall(function() return v:get_element(i) end)
        if not ok then break end
        out[#out + 1] = item == nil and "<null>" or item
    end
    return out, n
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
    if name:find("^System%.") then -- a number or a flag in its box
        local okp, pv = pcall(function() return v:get_field("m_value") end)
        if okp and (type(pv) == "number" or type(pv) == "boolean") then return pv end
    end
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
    local live = ((state.live_now or 0) > 0 or (state.live_prev or 0) > 0) and state.live_sets or {}
    local sig = table.concat({ tostring(state.action), tostring(state.bank), tostring(state.motion),
        table.concat(live, ","), table.concat(act, ","), table.concat(ended, ","), table.concat(pre, ",") }, "|")
    if sig ~= last_sig then
        last_sig = sig
        M.trail.rows[#M.trail.rows + 1] = { u = now, c = util.clock(), a = state.action, b = state.bank,
            m = state.motion, f = state.frame, l = live, k = act, e = ended, p = pre }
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

local save -- (defined further down)

local function hot_track(name)
    for _, hot in ipairs(HOT_TRACKS) do
        if name:find(hot.find, 1, true) then return hot end
    end
    return nil
end

-- What the controllers of the tracks that can hurt hold, written down once per animation: the
-- ranges of their tracks (first and last frame). And, the first time a set of hitboxes is live in
-- an animation, the tracks of the attack controller themselves: which request set they switch on.
-- Fields only: nothing is asked of the game.
local function ranges_step(objs, state)
    local live = (state.live_now or 0) > 0 or (state.live_prev or 0) > 0
    for _, c in ipairs(objs) do
        local hot = hot_track(c.name)
        if hot then
            local key = c.name .. ":" .. tostring(state.bank) .. ":" .. tostring(state.motion)
            if not range_seen[key] and #M.probe.ranges < MAX_RANGES then
                range_seen[key] = true
                local st = { nodes = 0, seen = {}, max = 80 }
                local ok, infos = pcall(walk, field(c.obj, "_TrackInfos"), 3, st)
                M.probe.ranges[#M.probe.ranges + 1] = { name = name_id(c.name), bank = state.bank, motion = state.motion,
                    action = state.action, frame = state.frame, end_frame = state.end_frame, update = now,
                    count = number_of(field(c.obj, "_TrackCount")),
                    infos = ok and infos or ("<error: " .. tostring(infos) .. ">") }
                M.stats.ranges = #M.probe.ranges
                probe_dirty = true
            end
            local live_key = key .. ":" .. table.concat(state.live_sets or {}, ",")
            if live and hot == HOT_TRACKS[1] and not live_seen[live_key] and #M.probe.lives < MAX_LIVES then
                live_seen[live_key] = true
                local st = { nodes = 0, seen = {}, max = 60 }
                local ok, tracks = pcall(walk, field(c.obj, "_Tracks"), 2, st)
                M.probe.lives[#M.probe.lives + 1] = { bank = state.bank, motion = state.motion, frame = state.frame,
                    update = now, sets = state.live_sets, now = state.live_now,
                    tracks = ok and tracks or ("<error: " .. tostring(tracks) .. ">") }
                M.stats.lives = #M.probe.lives
                probe_dirty = true
            end
        end
    end
end

-- How the engine hashes the name of a track or of a property: murmur3 (32 bit, seed 0xFFFFFFFF)
-- of the name in UTF-16 (plain letters: every byte followed by a zero).
local function hash_name(name)
    local function mix(k)
        k = (k * 0xcc9e2d51) & 0xFFFFFFFF
        k = ((k << 15) | (k >> 17)) & 0xFFFFFFFF
        return (k * 0x1b873593) & 0xFFFFFFFF
    end
    local h, n = 0xFFFFFFFF, #name * 2
    for i = 1, #name - 1, 2 do -- two letters are four bytes
        h = h ~ mix(name:byte(i) | (name:byte(i + 1) << 16))
        h = ((h << 13) | (h >> 19)) & 0xFFFFFFFF
        h = (h * 5 + 0xe6546b64) & 0xFFFFFFFF
    end
    if #name % 2 == 1 then h = h ~ mix(name:byte(#name)) end
    h = h ~ n
    h = h ~ (h >> 16)
    h = (h * 0x85ebca6b) & 0xFFFFFFFF
    h = h ~ (h >> 13)
    h = (h * 0xc2b2ae35) & 0xFFFFFFFF
    return h ~ (h >> 16)
end
M.hash_name = hash_name

-- An object of a game type, to be filled by the game: a value type is made as a value.
local function new_object(name)
    local ok, td = pcall(sdk.find_type_definition, name)
    if not ok or not td then return nil, "no type " .. name end
    local okv, by_value = pcall(td.is_value_type, td)
    if okv and by_value then
        local value_type = rawget(_G, "ValueType")
        if not value_type then return nil, name .. " is a value, and there is no ValueType" end
        local okn, v = pcall(value_type.new, td)
        if okn and v ~= nil then return v end
        return nil, "no value of " .. name .. ": " .. tostring(v)
    end
    local okc, inst = pcall(sdk.create_instance, name)
    if not okc or inst == nil then return nil, "no instance of " .. name .. ": " .. tostring(inst) end
    pcall(function() inst = inst:add_ref() end)
    return inst
end

local function ask(obj, method, ...)
    local args = { ... }
    local ok, v = pcall(function() return obj:call(method, table.unpack(args)) end)
    if not ok then return "<error>" end
    return plain(v)
end

-- The ranges of a track, as the game filled them in: first frame and width.
local function read_boxes(set)
    local out = { valid = ask(set, "get_Valid"), count = ask(set, "get_BoxKeyCount"), boxes = {} }
    if out.valid ~= true or type(out.count) ~= "number" then return out end
    for i = 0, math.min(out.count, MAX_KEYS) - 1 do
        out.boxes[#out.boxes + 1] = { f = ask(set, "getFrame", i), w = ask(set, "getWidth", i) }
    end
    return out
end

-- The keys of one property of a track, as the game filled them in: frame, width and - for the
-- types of property we know how to read - the value.
local function read_keys(set)
    local out = { valid = ask(set, "get_IsValid") }
    if out.valid ~= true then return out end
    local ptype = ask(set, "get_PropertyType")
    local ok, _, by_value = pcall(util.enum, "via.timeline.PropertyType")
    out.type = ok and by_value and by_value[ptype] or ptype
    out.count = ask(set, "get_KeyCount")
    out.keys = {}
    if type(out.count) ~= "number" then return out end
    local getter = VALUE_GETTER[out.type]
    for i = 0, math.min(out.count, MAX_KEYS) - 1 do
        out.keys[#out.keys + 1] = { f = ask(set, "getFrame", i), w = ask(set, "getWidth", i),
            v = getter and ask(set, getter, i) or nil }
    end
    return out
end

-- The keys of the properties of a track of an animation, asked of its MotionInfo by name: the
-- names are the fields of the track's class, with and without the underscore.
local function keys_by_name(info, hot, only_good)
    local out, track_hash = {}, hash_name(hot.track)
    for _, prop in ipairs(hot.props) do
        for _, variant in ipairs({ prop, (prop:gsub("^_", "")) }) do
            if not only_good or (good_props[hot.track] or {})[variant] then
                local ok, res = pcall(function()
                    return info:call("getSequencePropertyKeyTblByNameHash", track_hash, hash_name(variant), key_sets.key)
                end)
                M.stats.asked = M.stats.asked + 1
                if not ok then
                    out[variant] = "<error: " .. tostring(res) .. ">"
                elseif res == true then
                    out[variant] = read_keys(key_sets.key)
                    if out[variant].valid == true then
                        good_props[hot.track] = good_props[hot.track] or {}
                        good_props[hot.track][variant] = true
                    end
                else
                    out[variant] = false
                end
            end
        end
    end
    return out
end

-- The key tables of the tracks that can hurt, once per animation: the ranges of the track, asked
-- of the animation's node by the number of the track (as the game does); the keys of its
-- properties, asked of its MotionInfo by name (a name that is not there is simply not found) -
-- and only where no name is answered, the first two properties by number. The first time,
-- everything found so far is saved and the log says what is about to happen.
local function keys_step(objs, state, char, layer)
    if key_state and key_state ~= "ok" then return end
    if #M.probe.ranges < KEYS_AFTER or #M.probe.keys >= MAX_KEY_LOOKS or made_state ~= "ok" then return end
    for _, c in ipairs(objs) do
        local hot = hot_track(c.name)
        local key = c.name .. ":" .. tostring(state.bank) .. ":" .. tostring(state.motion)
        if hot and not key_seen[key] and #M.probe.keys < MAX_KEY_LOOKS then
            key_seen[key] = true
            if not key_state then
                save(true)
                util.log("motion tracks probe: asking the game for the key tables of a track "
                    .. "(via.motion.MotionNodeCtrl.getSequenceBoxKeyTblByNo and the like)")
                util.flush_log(true)
                local key_set, why_key = new_object("via.timeline.ClipKeyDataSet")
                local box_set, why_box = new_object("via.timeline.ClipBoxKeyDataSet")
                if not key_set or not box_set then
                    key_state = why_key or why_box
                    util.log("motion tracks probe: " .. tostring(key_state))
                    return
                end
                key_sets = { key = key_set, box = box_set }
            end
            local rec = { name = name_id(c.name), bank = state.bank, motion = state.motion, frame = state.frame,
                update = now, cat = number_of(field(c.obj, "<SequenceCategory>k__BackingField")) or 0, tracks = {} }
            -- the node the controller itself keeps, or the heaviest of the layer
            local node = field(c.obj, "_CurrentNode")
            if node == nil then
                local okn, heaviest = pcall(function() return layer:get_HighestWeightMotionNode() end)
                node = okn and heaviest or nil
                rec.node_from = "layer"
            end
            if node ~= nil then
                rec.node = { bank = ask(node, "get_MotionBankID"), motion = ask(node, "get_MotionID"),
                    name = ask(node, "get_MotionName"), frame = ask(node, "get_Frame"),
                    tracks = ask(node, "getSequenceTracksCount", rec.cat) }
            end
            -- by name: of our own MotionInfo, filled for this animation (the way the list below asks)
            local named = false
            local okm, filled = pcall(function()
                return char:get_MotionComponent():call(INFO_SIG, state.bank, state.motion, made)
            end)
            if okm and filled == true then
                rec.by_name = keys_by_name(made, hot, false)
                for _, got in pairs(rec.by_name) do
                    if type(got) == "table" and got.valid == true then named = true end
                end
            end
            -- by number only when that node plays the animation we think it does
            if node ~= nil and rec.node.bank == state.bank and rec.node.motion == state.motion then
                local infos = field(c.obj, "_TrackInfos")
                local okc, count = pcall(function() return infos:call("get_Count") end)
                count = okc and number_of(count) or 0
                for i = 0, math.min(count, 6) - 1 do
                    local okt, no = pcall(function() return number_of(field(infos:call("get_Item", i), "_TrackNo")) end)
                    if okt and no then
                        local t = { no = no }
                        local okb, found = pcall(function() return node:call(BOX_SIG, rec.cat, no, key_sets.box) end)
                        if not okb then
                            t.box = "<error: " .. tostring(found) .. ">"
                        elseif found == true then
                            t.box = read_boxes(key_sets.box)
                        else
                            t.box = false
                        end
                        if not named then
                            t.props = {}
                            for prop = 0, MAX_PROPS - 1 do
                                local okp, got = pcall(function()
                                    return node:call(KEY_SIG, rec.cat, no, prop, key_sets.key)
                                end)
                                if not okp then
                                    t.props[prop + 1] = "<error>"
                                elseif got == true then
                                    t.props[prop + 1] = read_keys(key_sets.key)
                                else
                                    t.props[prop + 1] = false
                                end
                            end
                        end
                        rec.tracks[#rec.tracks + 1] = t
                    end
                end
            end
            if not key_state then
                key_state = "ok"
                util.log("motion tracks probe: it answered")
                util.flush_log(true)
            end
            M.probe.keys[#M.probe.keys + 1] = rec
            M.stats.keys = #M.probe.keys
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

save = function(force)
    if probe_dirty and (force or now - probe_saved >= SAVE_EVERY) then
        probe_dirty, probe_saved = false, now
        M.probe.stats, M.probe.types, M.probe.roots, M.probe.made = M.stats, M.types, M.roots, made_state
        M.probe.key_state, M.probe.good_props = key_state, good_props
        util.save_json("tracks_probe.json", M.probe, true)
    end
    if trail_dirty and (force or now - trail_saved >= TRAIL_EVERY) then
        trail_dirty, trail_saved = false, now
        util.save_json("tracks_trail.json", M.trail, true)
    end
    if table_dirty and (force or (listing and listing.done)) and M.table.monster then
        table_dirty = false
        M.table.good_props, M.table.done = good_props, listing and listing.done or false
        util.save_json("tracks_table_" .. tostring(M.table.monster) .. ".json", M.table, true)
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
        return char:get_MotionComponent():call(INFO_SIG, bank, motion_id, made)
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

-- Every animation of the monster, a few per update: the game is asked for the MotionInfo of
-- every number in every bank; what exists is written down with its name, its length and the
-- tracks of its "Game" category - and, for the tracks that can hurt, the key tables by name.
local function list_step(char)
    if made_state ~= "ok" or key_state ~= "ok" then return end
    if not listing then
        if #M.probe.keys < LIST_AFTER and now - (target.since or now) < LIST_AFTER_UPDATES then return end
        listing = { bank = 1, id = 0, done = false }
        M.table.monster = target.enum
        save(true)
        util.log("motion tracks probe: listing every animation of " .. tostring(target.enum))
        util.flush_log(true)
    end
    if listing.done or M.table.monster ~= target.enum then return end
    local motion = char:get_MotionComponent()
    local game = nil
    for _, cat in ipairs(load_categories()) do
        if cat.name == "Game" then game = cat.value end
    end
    for _ = 1, LIST_PER_UPDATE do
        local bank = LIST_BANKS[listing.bank]
        if bank == nil then
            listing.done = true
            table_dirty = true
            util.log(string.format("motion tracks probe: %d animations listed, %d with a track of attack hitboxes",
                #M.table.motions, M.stats.listed))
            return
        end
        local id = listing.id
        listing.id = id + 1
        if listing.id >= LIST_IDS then listing.bank, listing.id = listing.bank + 1, 0 end
        local ok, found = pcall(function() return motion:call(INFO_SIG, bank, id, made) end)
        if not ok then -- the game does not want to be asked this: the list ends here
            listing.done, listing.failed = true, "getMotionInfo(" .. bank .. ", " .. id .. "): " .. tostring(found)
            M.table.failed, table_dirty = listing.failed, true
            util.log("motion tracks probe: the list of animations ends early - " .. listing.failed)
            return
        end
        if found == true then
            local rec = { b = bank, m = id, name = ask(made, "get_MotionName"), ["end"] = ask(made, "get_MotionEndFrame"),
                tracks = ask(made, "get_TracksCount"), game = {} }
            local n = game and ask(made, "getTracksCount", game) or 0
            for i = 0, math.min(type(n) == "number" and n or 0, MAX_TRACKS) - 1 do
                rec.game[#rec.game + 1] = ask(made, "getTracksNameHash", game, i)
            end
            for _, hot in ipairs(HOT_TRACKS) do
                local hash = hash_name(hot.track)
                for _, h in ipairs(rec.game) do
                    if h == hash then
                        rec.keys = rec.keys or {}
                        rec.keys[hot.track] = keys_by_name(made, hot, next(good_props[hot.track] or {}) ~= nil)
                        if hot == HOT_TRACKS[1] then M.stats.listed = M.stats.listed + 1 end
                        break
                    end
                end
            end
            M.table.motions[#M.table.motions + 1] = rec
            table_dirty = true
        end
    end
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
    local table_text = ""
    if listing then
        table_text = listing.done and string.format(", all %d animations listed", #M.table.motions)
            or string.format(", listing animations (bank %d of %d)", listing.bank, #LIST_BANKS)
    end
    return string.format("%d looks, %d controllers, %d animations, %d trail lines%s, %d ranges, %d key tables%s%s%s",
        M.stats.snapshots, M.stats.controllers, M.stats.motions, M.stats.rows,
        made_state and (", own MotionInfo: " .. (made_state == "ok" and "ok" or "no")) or "",
        M.stats.ranges, M.stats.keys,
        key_state and key_state ~= "ok" and ", key tables: no" or "", table_text,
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
            local objs = target.manager ~= nil and trail_step(state, target.manager) or {}
            look_controllers(objs, state)
            ranges_step(objs, state)
            motion_step(target.char, state)
            snapshot_step(state, layer)
            keys_step(objs, state, target.char, layer)
            list_step(target.char)
        end)
        if not ok then note_error("update", err) end
    end
    save(false)
end

return M
