-- Reads a monster's attack hitboxes straight from the game.
--
-- Every character carries a via.physics.RequestSetCollider: groups of
-- "request sets", each a handful of collidables (spheres, capsules...). The
-- ones whose user data is an app.col_user_data.AttackParam... are attack
-- hitboxes; the game switches them on for the frames in which the attack
-- can hit. Reading "which attack hitboxes are on right now, and where" gives
-- the timing of a move without anybody having to be hit, and its shape.
--
-- From the type dumps: getRequestSetGroupsCount, getNumRequestSetsFromIndex,
-- getNumCollidablesFromIndex, getCollidableFromIndex on the collider;
-- get_Enabled, get_UserData, get_TransformedShape, get_BoundingAabb on a
-- collidable; get_Center / get_Radius (sphere), get_PosA / get_PosB /
-- get_Radius (capsule) on shapes. NOT yet confirmed in the real game: M.stats
-- (saved with moves_log.json) says what was really found. If the hitboxes
-- turn out to be switched on all the time the reader switches itself off.
--
-- First run in the game (2026-12-21, Rey Dau, 472 collidables): a
-- collidable's OWN user data is only a shape parameter
-- (app.col_user_data.ShapeParamEm0156 ...) or the plain
-- via.physics.RequestSetColliderUserData, never an AttackParam. What a
-- collidable is for is said one level up, by its request set. So a set
-- counts as an attack when its user data (getRequestSetUserDataFromIndex) is
-- an AttackParam..., when the hit controller's runtime data for it
-- (getRequestSetRuntimeDataFromIndex) is an attack one, or when its
-- collision layer is named like an attack layer. Which of the three really
-- works is recorded in M.stats.
--
-- Second run (same day, 861 collidables, 125 attack sets found through the
-- set user data app.col_user_data.AttackParamEm, runtime data
-- app.cRequestSetAttackParamRuntimeData): get_Enabled() is true for every
-- attack collidable in every frame, so it does not say "the attack is live".
-- Recordings made in that run are worthless and are dropped when they are read.
--
-- Third run (same day, 20000 frames, 14 killing hits): the request sets were
-- never "registered" either when asked at the start of a game update
-- (isRegisteredRequestSetFromIndex was false every time): the engine uses a
-- registration up within the frame. The type dumps show who asks for it:
-- app.ColliderSwitcher (char:get_ColSwitcherComponent()). While an attack
-- can hit, the monster's moves call its activateAttack(...) EVERY frame with
-- the id of the request set (there is no "deactivateAttack": no call, no
-- attack). So activateAttack is hooked now, and a set is live in a frame when
-- it was asked for since the last look. The switcher's own list
-- (_AttackActivateRequest_Num / _SetID, and the ...Prev pair) is read as a
-- second source when the hooks see nothing.
--
-- Checking itself: every time an attack really touches the hunter the game
-- names the collidable (HitInfo.get_AttackCollidable). M.note_touch looks up
-- which set it belongs to and whether that set was "live" by the rule above;
-- M.stats.truth says how often the rule was right.
local util = require("practice_arena.util")
local M = {}

M.disabled = nil -- a reason text once the reader has given up
M.hooked = nil    -- how many activateAttack overloads are hooked (nil: not tried yet)
M.hook_state = nil
-- The overload the monsters use starts with a flag. In the game (2026-12-21,
-- Rey Dau, 1815 calls: 65 with the flag on, 1750 with it off) attacks hit
-- while only flag-off calls were made for them, so a call means "live"
-- whatever the flag says. What the flag is for is not known yet (it is kept
-- with every sample of a recording, as "y" / "n" behind the set's id).
M.false_is_live = true
-- Set by shells.lua: is told every activateAttack of a switcher that is not a watched monster's
-- (function(switcher address, the hook's arguments, where that overload's arguments sit)).
M.on_stranger = nil
M.stats = {
    collects = 0, collidables = 0, attack = 0, attack_sets = 0, frames = 0, active_frames = 0,
    live_now = 0, live_max = 0, hook_calls = 0, unknown_requests = 0, false_only_requests = 0,
    poll_num_max = 0, poll_prev_max = 0, poll_used = 0,
    activate = {}, -- per activateAttack overload: calls, and how its leading flag was set
    truth = { touches = 0, no_collidable = 0, unknown = 0, live = 0, false_only = 0, silent = 0 },
    user_data = {}, set_user_data = {}, runtime_data = {}, layers = {}, found_by = {},
    shapes = {}, errors = {},
}

local YES, NO = 1, 2
local watched = {}   -- [switcher address] = the newest list of that monster (see M.collect)
local requests = {}  -- [switcher address] = { [key] = bits } asked for since the last look
local last_take = {} -- [switcher address] = when the requests were last looked at

local layer_names = {}

local function layer_name(layer)
    local name = layer_names[layer]
    if name == nil then
        name = false
        pcall(function()
            local got = util.static("via.physics.System", "getLayerName(System.UInt32)", layer)
            if type(got) == "string" and got ~= "" then name = got end
        end)
        layer_names[layer] = name
    end
    return name or ("layer " .. tostring(layer))
end

local function type_name(obj)
    local name = "none"
    pcall(function() name = obj:get_type_definition():get_full_name() end)
    return tostring(name)
end

local function is_attack_name(name)
    return type(name) == "string" and name:find("Attack", 1, true) ~= nil
end

local function note_error(where, err)
    if #M.stats.errors < 8 then M.stats.errors[#M.stats.errors + 1] = where .. ": " .. tostring(err) end
end

local function count(tbl, key)
    tbl[key] = (tbl[key] or 0) + 1
end

-- The attack collidables of a character. Returns { cols = { collidable, ... }, at = clock }.
function M.collect(char)
    local out = { cols = {}, sets = {}, rsc = nil, at = util.clock(), by_key = {}, by_id = {}, col_set = {} }
    M.stats.collects = M.stats.collects + 1
    local ok, err = pcall(function()
        local rsc = char:get_RequestSetCollider()
        if not rsc then error("the character has no RequestSetCollider") end
        out.rsc = rsc
        local groups = rsc:getRequestSetGroupsCount()
        if type(groups) ~= "number" then error("getRequestSetGroupsCount gave " .. type(groups)) end
        local hit = nil
        pcall(function() hit = char:get_HitComponent() end)
        local total, user_data, set_user_data, runtime_data, layers, found_by = 0, {}, {}, {}, {}, {}
        for g = 0, groups - 1 do
            local sets = rsc:getNumRequestSetsFromIndex(g)
            for s = 0, (type(sets) == "number" and sets or 0) - 1 do
                -- what the whole set is for
                local set_name, runtime_name = "none", "none"
                pcall(function() set_name = type_name(rsc:getRequestSetUserDataFromIndex(g, s)) end)
                if hit then
                    pcall(function() runtime_name = type_name(hit:getRequestSetRuntimeDataFromIndex(g, s)) end)
                end
                count(set_user_data, set_name)
                count(runtime_data, runtime_name)
                local set = { g = g, s = s, id = s, cols = {} }
                -- the switcher names a set by its id, not by its place in the group
                pcall(function()
                    local id = rsc:getRequestSetId(g, s)
                    if type(id) == "number" then set.id = math.tointeger(id) or s end
                end)
                -- one sample of what such a set carries, for finding better signals later
                if is_attack_name(set_name) and M.stats.sample_set == nil then
                    M.stats.sample_set = false
                    pcall(function() M.stats.sample_set = util.describe(rsc:getRequestSetUserDataFromIndex(g, s), 1) end)
                    if hit then
                        pcall(function()
                            M.stats.sample_runtime = util.describe(hit:getRequestSetRuntimeDataFromIndex(g, s), 1)
                        end)
                    end
                end
                local n = rsc:getNumCollidablesFromIndex(g, s)
                for i = 0, (type(n) == "number" and n or 0) - 1 do
                    local col = rsc:getCollidableFromIndex(g, s, i)
                    if col then
                        total = total + 1
                        local own = "none"
                        pcall(function() own = type_name(col:get_UserData()) end)
                        count(user_data, own)
                        local layer = "?"
                        pcall(function() layer = layer_name(col:get_FilterInfo():get_Layer()) end)
                        count(layers, layer)
                        local why = nil
                        if is_attack_name(set_name) then
                            why = "set user data"
                        elseif is_attack_name(own) then
                            why = "own user data"
                        elseif is_attack_name(runtime_name) then
                            why = "runtime data"
                        elseif is_attack_name(layer) or layer:lower():find("attack", 1, true) then
                            why = "layer"
                        end
                        if why then
                            out.cols[#out.cols + 1] = col
                            set.cols[#set.cols + 1] = col
                            count(found_by, why)
                            pcall(function() out.col_set[col:get_address()] = set end)
                        end
                    end
                end
                if #set.cols > 0 then
                    out.sets[#out.sets + 1] = set
                    set.key = (g << 32) | set.id
                    out.by_key[set.key] = out.by_key[set.key] or {}
                    table.insert(out.by_key[set.key], set)
                    out.by_id[set.id] = out.by_id[set.id] or {}
                    table.insert(out.by_id[set.id], set)
                end
            end
        end
        -- who switches this monster's attacks on
        pcall(function()
            local sw = char:get_ColSwitcherComponent()
            if not sw then return end
            out.switcher, out.sw_addr = sw, sw:get_address()
            pcall(function()
                local grp = sw:get_AttackResourceIndex()
                if type(grp) == "number" then out.attack_group = math.tointeger(grp) end
            end)
        end)
        local st = M.stats
        if out.sw_addr and #out.sets > 0 then
            for addr, old in pairs(watched) do
                if out.at - old.at > 90 then watched[addr], requests[addr], last_take[addr] = nil, nil, nil end
            end
            watched[out.sw_addr] = out
        end
        st.switcher = out.switcher and "found" or "none"
        st.attack_group = out.attack_group
        st.ids_sample = {}
        for k = 1, math.min(#out.sets, 6) do
            local set = out.sets[k]
            st.ids_sample[k] = string.format("group %d, place %d, id %d", set.g, set.s, set.id)
        end
        st.collidables, st.attack, st.attack_sets = total, #out.cols, #out.sets
        st.user_data, st.set_user_data, st.runtime_data, st.layers, st.found_by =
            user_data, set_user_data, runtime_data, layers, found_by
    end)
    if not ok then
        out.error = tostring(err)
        note_error("collect", err)
    end
    return out
end

local function vec3_of(v)
    if v == nil or type(v.x) ~= "number" or type(v.y) ~= "number" or type(v.z) ~= "number" then return nil end
    return v
end

-- One collidable as { x, y, z, r } (sphere) or { x, y, z, r, x2, y2, z2 } (capsule), world space.
local function read_shape(col)
    local shape = col:get_TransformedShape()
    if not shape then return nil end
    local kind = "?"
    pcall(function() kind = shape:get_type_definition():get_name() end)
    kind = tostring(kind)
    if kind:find("Capsule", 1, true) then
        local ok, out = pcall(function()
            local a, b, r = vec3_of(shape:get_PosA()), vec3_of(shape:get_PosB()), shape:get_Radius()
            if a and b and type(r) == "number" then return { a.x, a.y, a.z, r, b.x, b.y, b.z } end
        end)
        if ok and out then return out, kind end
    elseif kind:find("Sphere", 1, true) then
        local ok, out = pcall(function()
            local c, r = vec3_of(shape:get_Center()), shape:get_Radius()
            if c and type(r) == "number" then return { c.x, c.y, c.z, r } end
        end)
        if ok and out then return out, kind end
    end
    -- anything else (a box, a mesh...): the ball around its bounding box
    local bb = col:get_BoundingAabb()
    local mn, mx = vec3_of(bb:get_field("minpos")), vec3_of(bb:get_field("maxpos"))
    if not mn or not mx then return nil end
    local dx, dy, dz = (mx.x - mn.x) / 2, (mx.y - mn.y) / 2, (mx.z - mn.z) / 2
    return { (mn.x + mx.x) / 2, (mn.y + mx.y) / 2, (mn.z + mx.z) / 2, math.max(dx, dy, dz) }, kind .. " (as a ball)"
end

M.read_shape = read_shape

------------------------------------------------------------------------
-- Which sets are live: app.ColliderSwitcher.activateAttack, hooked
------------------------------------------------------------------------

-- Where the arguments of one activateAttack overload sit. All overloads end
-- with (..., Nullable<bool>, HIT_ID_GROUP, Nullable<float>, Nullable<float>);
-- in front of that: [flag,] [group,] id.
local function layout_of(method)
    local uints, flag_at = {}, nil
    for i, t in ipairs(method:get_param_types()) do
        local name = t:get_full_name()
        if name == "System.UInt32" then
            uints[#uints + 1] = i - 1
        elseif name == "System.Boolean" and i == 1 then
            flag_at = 0
        end
    end
    if #uints == 0 then return nil end
    local lay = { flag_at = flag_at }
    if #uints >= 2 then lay.group_at, lay.id_at = uints[1], uints[2] else lay.id_at = uints[1] end
    lay.label = (flag_at and "flag, " or "") .. (lay.group_at and "group, id" or "id")
    return lay
end

local function on_activate(lay)
    return function(args)
        local addr = sdk.to_int64(args[2])
        local list = watched[addr]
        if not list and M.on_stranger then
            -- not one of the watched monsters: a projectile, perhaps
            local ok, err = pcall(M.on_stranger, addr, args, lay)
            if not ok then note_error("stranger", err) end
        end
        if list then
            local ok, err = pcall(function()
                local id = sdk.to_int64(args[3 + lay.id_at]) & 0xFFFFFFFF
                local group = list.attack_group
                if lay.group_at then group = sdk.to_int64(args[3 + lay.group_at]) & 0xFFFFFFFF end
                local yes = true
                local c = M.stats.activate[lay.label]
                c.calls = c.calls + 1
                if lay.flag_at then
                    yes = (sdk.to_int64(args[3 + lay.flag_at]) & 1) == 1
                    if yes then c.yes = c.yes + 1 else c.no = c.no + 1 end
                end
                M.stats.hook_calls = M.stats.hook_calls + 1
                local req = requests[list.sw_addr]
                if not req then
                    req = {}
                    requests[list.sw_addr] = req
                end
                -- no group known: the id alone, kept apart from the real keys by its sign
                local key = group and ((group << 32) | id) or (-1 - id)
                req[key] = (req[key] or 0) | (yes and YES or NO)
            end)
            if not ok then note_error("activate", err) end
        end
        return sdk.PreHookResult.CALL_ORIGINAL
    end
end

-- Hooks every activateAttack overload of the collider switcher. Returns "watching" or the reason why not.
function M.install_hooks()
    if M.hook_state then return M.hook_state end
    local n = 0
    local ok, err = pcall(function()
        local td = sdk.find_type_definition("app.ColliderSwitcher")
        if not td then error("type app.ColliderSwitcher not found") end
        for _, m in ipairs(td:get_methods()) do
            if m:get_name() == "activateAttack" then
                local lay = layout_of(m)
                if lay then
                    M.stats.activate[lay.label] = M.stats.activate[lay.label] or { calls = 0, yes = 0, no = 0 }
                    sdk.hook(m, on_activate(lay), function(ret) return ret end)
                    n = n + 1
                end
            end
        end
        if n == 0 then error("no activateAttack method found") end
    end)
    M.hooked = n
    M.stats.hooked = n
    M.hook_state = n > 0 and "watching" or ("FAILED: " .. tostring(err))
    return M.hook_state
end

local function sets_for(list, key)
    if key >= 0 then return list.by_key[key] end
    return list.by_id[-1 - key]
end

-- The sets asked for since the last look: live[set] = how they were asked for (bits), and how many.
local function take_requests(list, now)
    local st = M.stats
    local live, n, quiet = {}, 0, {}
    local addr = list.sw_addr
    local req = addr and requests[addr]
    if addr then
        requests[addr] = nil
        -- nobody looked for a while: what piled up is from an unknown stretch of time
        if req and last_take[addr] and now - last_take[addr] > 0.25 then req = nil end
        last_take[addr] = now
    end
    if req then
        for key, bits in pairs(req) do
            local sets = sets_for(list, key)
            if not sets then
                st.unknown_requests = st.unknown_requests + 1
                st.unknown_sample = st.unknown_sample or {}
                if #st.unknown_sample < 8 then
                    st.unknown_sample[#st.unknown_sample + 1] = key >= 0 and ((key >> 32) .. "/" .. (key & 0xFFFFFFFF))
                        or ("?/" .. (-1 - key))
                end
            elseif bits & YES ~= 0 or M.false_is_live then
                for _, set in ipairs(sets) do
                    if not live[set] then n = n + 1 end
                    live[set] = (live[set] or 0) | bits
                end
            else
                st.false_only_requests = st.false_only_requests + 1
                for _, set in ipairs(sets) do quiet[set] = true end
            end
        end
    end
    list.quiet = quiet
    return live, n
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

local poll_errors = 0

-- Second source: the list the switcher keeps itself. Always looked at for its
-- size (M.stats says whether it ever holds anything at this point of the
-- frame); used as "live" only while the hooks see nothing.
local function poll(list, live, n)
    local sw, st = list.switcher, M.stats
    if not sw or poll_errors >= 20 then return n end
    local ok, err = pcall(function()
        local num = number_of(sw:get_field("_AttackActivateRequest_Num")) or 0
        local prev = number_of(sw:get_field("_AttackActivateRequest_NumPrev")) or 0
        if num > st.poll_num_max then st.poll_num_max = num end
        if prev > st.poll_prev_max then st.poll_prev_max = prev end
        local hooks_blind = M.hooked == 0 or (st.frames > 1800 and st.hook_calls == 0)
        if not hooks_blind or (num <= 0 and prev <= 0) then return end
        local arr = sw:get_field(num > 0 and "_AttackActivateRequest_SetID" or "_AttackActivateRequest_SetIDPrev")
        for i = 0, math.min(num > 0 and num or prev, 64) - 1 do
            local id = number_of(arr:get_element(i))
            id = id and math.tointeger(id)
            local sets = id and ((list.attack_group and list.by_key[(list.attack_group << 32) | id]) or list.by_id[id])
            for _, set in ipairs(sets or {}) do
                if not live[set] then
                    live[set] = 0
                    n = n + 1
                end
            end
        end
        st.poll_used = st.poll_used + 1
    end)
    if not ok then
        poll_errors = poll_errors + 1
        note_error("poll", err)
    end
    return n
end

-- The attack hitboxes that are live right now, in world space: the
-- collidables of the attack sets the monster asked for in the last frame.
-- Second result: which sets those are, as text ("12n 15y": id and flag).
function M.active(list)
    local out, names = {}, {}
    if M.disabled or not list or not list.rsc or #list.sets == 0 then return out, "" end
    local st = M.stats
    local live, n = take_requests(list, util.clock())
    n = poll(list, live, n)
    list.live = live
    if n > 0 then
        for _, set in ipairs(list.sets) do
            local bits = live[set]
            if bits then
                names[#names + 1] = set.id .. (bits & YES ~= 0 and "y" or bits & NO ~= 0 and "n" or "p")
                for _, col in ipairs(set.cols) do
                    local oks, shape, kind = pcall(function()
                        if col:get_Enabled() ~= true then return nil end
                        return read_shape(col)
                    end)
                    if oks and shape then
                        out[#out + 1] = shape
                        if st.frames < 3000 then count(st.shapes, tostring(kind)) end
                    elseif not oks then
                        note_error("active", shape)
                    end
                end
            end
        end
    end
    st.frames = st.frames + 1
    st.live_now = n
    if n > st.live_max then st.live_max = n end
    if #out > 0 then st.active_frames = st.active_frames + 1 end
    -- attacks are short; hitboxes that are live nearly all the time are not telling us anything
    if st.frames == 1800 and st.active_frames > 0.85 * st.frames then
        M.disabled = "the attack hitboxes look live all the time"
        util.log("hitbox reader: " .. M.disabled .. " - not using them")
    end
    return out, table.concat(names, " ")
end

-- An attack has really touched the hunter (hit: app.HitInfo). Returns true
-- when the collidable that did it is one of a watched monster's own attack
-- hitboxes, false when it is something else (a projectile), nil when the game
-- does not name it. With count: was its set "live" by our rule? (M.stats.truth)
function M.note_touch(hit, count)
    local col = hit:call("get_AttackCollidable")
    local tr = M.stats.truth
    if not count then
        if not col then return nil end
        local addr = col:get_address()
        for _, list in pairs(watched) do
            if list.col_set[addr] then return true end
        end
        return false
    end
    tr.touches = tr.touches + 1
    if not col then
        tr.no_collidable = tr.no_collidable + 1
        return nil
    end
    local addr = col:get_address()
    for sw_addr, list in pairs(watched) do
        local set = list.col_set[addr]
        if set then
            local req = requests[sw_addr]
            local bits = req and (req[set.key] or req[-1 - set.id]) or 0
            if bits & YES ~= 0 or (list.live and list.live[set]) then
                tr.live = tr.live + 1
            elseif bits & NO ~= 0 or (list.quiet and list.quiet[set]) then
                tr.false_only = tr.false_only + 1
                if not M.false_is_live then
                    M.false_is_live = true
                    M.stats.false_is_live = true
                    util.log("hitbox reader: an attack hit while its flag was off - counting such calls as live from now on")
                end
            else
                tr.silent = tr.silent + 1
                tr.silent_sample = tr.silent_sample or {}
                if #tr.silent_sample < 8 then
                    tr.silent_sample[#tr.silent_sample + 1] = string.format("group %d, place %d, id %d", set.g, set.s, set.id)
                end
            end
            return true
        end
    end
    tr.unknown = tr.unknown + 1 -- not one of the monster's own hitboxes (a projectile, for example)
    return false
end

-- Distance from point (px, py, pz) to a shape's surface (negative inside).
function M.distance(shape, px, py, pz)
    local ax, ay, az, r = shape[1], shape[2], shape[3], shape[4]
    if shape[5] then -- capsule: nearest point of its axis
        local bx, by, bz = shape[5], shape[6], shape[7]
        local dx, dy, dz = bx - ax, by - ay, bz - az
        local len2 = dx * dx + dy * dy + dz * dz
        local t = len2 > 0 and ((px - ax) * dx + (py - ay) * dy + (pz - az) * dz) / len2 or 0
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        ax, ay, az = ax + t * dx, ay + t * dy, az + t * dz
    end
    local qx, qy, qz = px - ax, py - ay, pz - az
    return math.sqrt(qx * qx + qy * qy + qz * qz) - r
end

return M
