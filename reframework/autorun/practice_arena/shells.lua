-- Projectiles, beams and clouds ("shells").
--
-- What a monster shoots is not part of its body: the game makes a game object
-- of its own for it (component app.AppShell, with the shooter as its "shell
-- owner"), and that object carries its own hitboxes. The move reader knows
-- nothing about where those are - the cue for a beam comes wherever the
-- hunter stands (first fight against Gravios, 2026-12-23: 12 of 14 false
-- alarms were beams and gas). This module is the first step to change that:
-- it finds the shells and reads their hitboxes. For now it only LOOKS - the
-- fight recorder writes down what it sees, shells_probe.json says what was
-- found - and the timeline does not use any of it yet.
--
-- Where the names come from: other mods in the user's game look a shell up
-- with getComponent(app.AppShell) on a hit's attacking object and ask it
-- get_ShellOwner(); the type dumps have app.ColliderSwitcher
-- (get_RequestSetCollider, get_AttackResourceIndex, activateAttack) and
-- via.physics.Collidable (get_GameObject). NOT yet confirmed in the game:
--   1. that a shell switches its hitboxes on the way a monster does: by
--      calling activateAttack on a collider switcher of its own, every frame
--      (hitbox.lua hooks that call and hands the callers it does not know to
--      M.on_call);
--   2. get_ShellOwner, and that the owner is the monster's game object.
-- Should 1 be wrong, nothing is read. For that case the scene is searched for
-- shells every two seconds, and the first hits by something that is not the
-- monster's body are looked at closely: the probe file then says what to try.
--
-- What the first way found (20 hours of fights, up to 2026-12-26): nothing.
-- Assumption 1 is wrong. No shell the scans found has an app.ColliderSwitcher
-- ("switcher": false, every one of them), so activateAttack is never called
-- for a shell - not one call came in, and no recording has a single shell.
--
-- The second way. Every shell is an app.AppShell, a behaviour of its own game
-- object, and the game calls its lateUpdate once a frame while it is in use.
-- A hook on that call is told of every live shell (on_late_update). What the
-- type dumps say a shell has: get_ShellOwner (the shooter's game object),
-- get_NameHash (which of the shooter's shells it is - they all share one
-- prefab, "Em0156_00_Shell" for Rey Dau), and _ColHitComponent, an
-- app.mcShellColHit with _ReqSetCol (its request-set collider),
-- _CollisionResourceIndex (the group) and getAttackCollisionID() (the set).
-- The hitboxes of that set are read whether they say "enabled" or not, and
-- when there is nothing to read the shell is still noted with the place it
-- is at ("p"): the first thing to find out is where shells are and how they
-- move. NOT yet confirmed in the game: all of it.
--
-- A shell lives for a moment. Nothing of it is kept from one update to the
-- next but numbers and names; its hitboxes are read inside its own call,
-- while it is certain to be there.
local util = require("practice_arena.util")
local hitbox = require("practice_arena.hitbox")
local M = {}

M.enabled = true
M.disabled = nil          -- a reason once it has given up
M.stats = { calls = 0, shell_calls = 0, shells = 0, reads = 0, shapes = 0, no_set = 0, overflow = 0, scans = 0,
    scan_found = 0, hits = 0, hits_known = 0, updates = 0, places = 0, errors = {} }
-- what was found, for reading outside the game (shells_probe.json)
M.probe = { strangers = {}, shells = {}, silent = {}, hits = {}, others = {} }
M.hook = nil              -- "watching" once app.AppShell.lateUpdate is hooked, else why not
M.types = {}              -- component types seen on shells: worth a type dump

local GAP = 0.5           -- an address not heard from for this long (s) is somebody else by now
local MAX_LIVE = 40       -- shells looked at per update
local MAX_SHAPES = 24     -- hitboxes read per shell and update
local MAX_NAMES = 60
local known = {}          -- [switcher address] = what is known about who calls from there
local by_go = {}          -- [game object address] = the same, for shells
local live, live_n = {}, 0 -- the shells heard from since the last take()
local EMPTY = {}
local stamp = 0
local next_id = 1
local types = {}          -- type name -> sdk.typeof(name), false when it is not there
local type_seen = {}
local names_n = { strangers = 0, shells = 0, silent = 0, others = 0 }
local by_shell = {}       -- [app.AppShell address] = what is known about that shell
-- Shells that are not a monster's, by the name of their game object: the hunter's own, the
-- palico's, gestures. They are counted and left alone.
local NOT_MINE = { "^Pl", "^Wp", "^Slinger", "^JustDodge", "^Gesture", "^ExEmote", "^Ot" }
local MAX_TRACKS = 3      -- shells of one kind whose way is written down
local MAX_TRACK = 80      -- places of one such way
local errors = 0
local dirty = false

local function note_error(where, err)
    errors = errors + 1
    local list = M.stats.errors
    if #list < 12 then list[#list + 1] = where .. ": " .. tostring(err) end
    M.stats.error_count = errors
    dirty = true
    if errors >= 300 and not M.disabled then
        M.disabled = "too many errors"
        util.log("shell watcher: " .. M.disabled .. " - switched off (tell Claude)")
    end
end

local function typeof(name)
    local t = types[name]
    if t == nil then
        t = false
        pcall(function() t = sdk.typeof(name) or false end)
        types[name] = t
        if not t then note_error("type", name .. " not found") end
    end
    return t or nil
end

local function name_of(go)
    if go == nil then return nil end
    local ok, name = pcall(function() return go:get_Name() end)
    return ok and name ~= nil and tostring(name) or "?"
end

-- The types of the components of a game object.
local function components(go)
    local out = {}
    pcall(function()
        for _, comp in ipairs(go:call("get_Components"):get_elements()) do
            local ok, name = pcall(function() return comp:get_type_definition():get_full_name() end)
            name = ok and type(name) == "string" and name or "?"
            out[#out + 1] = name
            if #out >= 40 then break end
        end
    end)
    return out
end

local function wanted_types(list)
    for _, name in ipairs(list) do
        if name ~= "?" and not type_seen[name] and #M.types < 40 then
            type_seen[name] = true
            M.types[#M.types + 1] = name
        end
    end
end

-- What a request-set collider holds, as text lines.
local function layout(rsc)
    local out = {}
    pcall(function()
        local groups = rsc:getRequestSetGroupsCount()
        out[1] = tostring(groups) .. " group(s)"
        for g = 0, math.min(type(groups) == "number" and groups or 0, 6) - 1 do
            local n = rsc:getNumRequestSetsFromIndex(g)
            for s = 0, math.min(type(n) == "number" and n or 0, 12) - 1 do
                local data = "?"
                pcall(function() data = rsc:getRequestSetUserDataFromIndex(g, s):get_type_definition():get_full_name() end)
                out[#out + 1] = string.format("group %d, place %d, id %s: %s collidable(s), %s", g, s,
                    tostring(rsc:getRequestSetId(g, s)), tostring(rsc:getNumCollidablesFromIndex(g, s)), tostring(data))
            end
        end
    end)
    return out
end

-- An entry of the probe file under `kind`, by name; nil when there are enough names already.
local function probe_entry(kind, name, make)
    local tbl = M.probe[kind]
    local e = tbl[name]
    if not e then
        if names_n[kind] >= MAX_NAMES then return nil end
        names_n[kind] = names_n[kind] + 1
        e = make()
        tbl[name] = e
    end
    dirty = true
    return e
end

-- Who calls activateAttack from this switcher: a shell (and whose), or somebody else.
local function describe(addr, sw, now)
    local k = { addr = addr, shell = false, first = now, last = now, calls = 0, places = {}, seen = {}, stamp = -1 }
    local go, comp = nil, nil
    local ok, err = pcall(function()
        go = sw:get_GameObject()
        k.go = go:get_address()
        k.name = name_of(go)
        local t = typeof("app.AppShell")
        comp = t and go:call("getComponent(System.Type)", t) or nil
    end)
    if not ok then note_error("describe", err) end
    k.name = k.name or "?"
    if not comp then
        -- somebody else who attacks: the hunter's weapon, a small monster, a monster that is not watched
        local e = probe_entry("strangers", k.name, function() return { n = 0 } end)
        if e then e.n = e.n + 1 end
        return k
    end
    k.shell = true
    k.id = next_id
    next_id = next_id + 1
    local oks, erro = pcall(function()
        local owner = comp:get_ShellOwner()
        if owner then
            k.owner = owner:get_address()
            k.owner_name = name_of(owner)
        end
    end)
    if not oks then note_error("owner", erro) end
    pcall(function()
        local g = sw:get_AttackResourceIndex()
        if type(g) == "number" then k.group = math.tointeger(g) end
    end)
    by_go[k.go] = k
    M.stats.shells = M.stats.shells + 1
    local e = probe_entry("shells", k.name, function()
        local comps = components(go)
        wanted_types(comps)
        local lay = {}
        pcall(function() lay = layout(sw:get_RequestSetCollider()) end)
        local shell_type = "?"
        pcall(function() shell_type = tostring(comp:get_type_definition():get_full_name()) end)
        return { n = 0, calls = 0, owner = k.owner_name or "none", type = shell_type, group = k.group, components = comps,
            collider = lay, kinds = {}, max_shapes = 0, longest = 0, flag_on = 0, flag_off = 0 }
    end)
    if e then e.n = e.n + 1 end
    k.entry = e
    return k
end

-- The place of the request set `id` in its group (the switcher names a set by its id).
local function place_of(k, rsc, group, id)
    local key = group * 4294967296 + id
    local s = k.places[key]
    if s == nil then
        s = false
        local n = rsc:getNumRequestSetsFromIndex(group)
        for i = 0, (type(n) == "number" and n or 0) - 1 do
            if rsc:getRequestSetId(group, i) == id then
                s = i
                break
            end
        end
        k.places[key] = s
    end
    return s or nil
end

-- Called by hitbox.lua's hook for every activateAttack of a switcher that is not a watched
-- monster's. lay: where that overload's arguments sit (see hitbox.lua).
function M.on_call(addr, args, lay)
    if not M.enabled or M.disabled then return end
    local st = M.stats
    st.calls = st.calls + 1
    local now = util.clock()
    local k = known[addr]
    if k and now - k.last > GAP then
        if k.go and by_go[k.go] == k then by_go[k.go] = nil end
        k = nil
    end
    local sw = nil
    if not k then
        sw = sdk.to_managed_object(args[2])
        if not sw then return end
        k = describe(addr, sw, now)
        known[addr] = k
    end
    k.last, k.calls = now, k.calls + 1
    if not k.shell then return end
    st.shell_calls = st.shell_calls + 1
    local id = sdk.to_int64(args[3 + lay.id_at]) & 0xFFFFFFFF
    local group = k.group or 0
    if lay.group_at then group = sdk.to_int64(args[3 + lay.group_at]) & 0xFFFFFFFF end
    local yes = true
    if lay.flag_at then yes = (sdk.to_int64(args[3 + lay.flag_at]) & 1) == 1 end
    local pe = k.entry
    if pe then
        pe.calls = pe.calls + 1
        if lay.flag_at then
            if yes then pe.flag_on = pe.flag_on + 1 else pe.flag_off = pe.flag_off + 1 end
        end
        if now - k.first > pe.longest then pe.longest = now - k.first end
    end
    -- one look per shell, set and update
    if k.stamp ~= stamp then
        k.stamp, k.cur = stamp, nil
        for key in pairs(k.seen) do k.seen[key] = nil end
    end
    local key = group * 4294967296 + id
    if k.seen[key] then return end
    k.seen[key] = true
    local e = k.cur
    if not e then
        if live_n >= MAX_LIVE then
            st.overflow = st.overflow + 1
            return
        end
        e = { key = addr, id = k.id, owner = k.owner, name = k.name, shapes = {}, sets = "" }
        k.cur = e
        live_n = live_n + 1
        live[live_n] = e
    end
    e.sets = (e.sets == "" and "" or (e.sets .. " ")) .. id .. (yes and "y" or "n")
    sw = sw or sdk.to_managed_object(args[2])
    local rsc = sw:get_RequestSetCollider()
    local s = place_of(k, rsc, group, id)
    if s == nil then
        st.no_set = st.no_set + 1
        return
    end
    st.reads = st.reads + 1
    local n = rsc:getNumCollidablesFromIndex(group, s)
    for i = 0, (type(n) == "number" and n or 0) - 1 do
        if #e.shapes >= MAX_SHAPES then break end
        local col = rsc:getCollidableFromIndex(group, s, i)
        if col and col:get_Enabled() == true then
            local shape, kind = hitbox.read_shape(col)
            if shape then
                e.shapes[#e.shapes + 1] = shape
                st.shapes = st.shapes + 1
                if pe and st.shapes < 4000 then pe.kinds[tostring(kind)] = (pe.kinds[tostring(kind)] or 0) + 1 end
            end
        end
    end
    if pe and #e.shapes > pe.max_shapes then
        pe.max_shapes = #e.shapes
        local sh = e.shapes[1]
        if sh then
            -- how big its first hitbox is: radius, and the length of a capsule
            pe.radius = sh[4]
            pe.length = sh[5] and math.sqrt((sh[5] - sh[1]) ^ 2 + (sh[6] - sh[2]) ^ 2 + (sh[7] - sh[3]) ^ 2) or 0
        end
    end
end

-- A shell that is heard from for the first time (the second way): whose it is, which of its
-- shooter's shells, and - for the probe file - what it is made of.
local function describe_shell(addr, shell, now)
    local k = { addr = addr, shell = true, first = now, last = now, calls = 0, places = {}, stamp = -1, other = false }
    local go = nil
    local ok, err = pcall(function()
        go = shell:get_GameObject()
        k.go = go:get_address()
        k.base = name_of(go)
    end)
    if not ok then note_error("describe shell", err) end
    k.base = k.base or "?"
    for _, pattern in ipairs(NOT_MINE) do
        if k.base:find(pattern) then k.other = true end
    end
    if k.other then
        local e = probe_entry("others", k.base, function() return { n = 0 } end)
        if e then e.n = e.n + 1 end
        return k
    end
    k.id = next_id
    next_id = next_id + 1
    local oks, erro = pcall(function()
        local owner = shell:get_ShellOwner()
        if owner then
            k.owner = owner:get_address()
            k.owner_name = name_of(owner)
        end
    end)
    if not oks then note_error("owner", erro) end
    -- which of the shooter's shells: they share one prefab, and so one name
    local hash = nil
    pcall(function() hash = shell:get_NameHash() end)
    k.name = k.base .. (type(hash) == "number" and string.format("#%08X", hash & 0xFFFFFFFF) or "")
    if k.go then by_go[k.go] = k end
    M.stats.shells = M.stats.shells + 1
    local e = probe_entry("shells", k.name, function()
        local comps = go and components(go) or {}
        wanted_types(comps)
        local d = { n = 0, calls = 0, owner = k.owner_name or "none", type = "?", components = comps, collider = {},
            kinds = {}, ids = {}, max_shapes = 0, longest = 0, enabled = 0, not_enabled = 0, tracks = {} }
        pcall(function() d.type = tostring(shell:get_type_definition():get_full_name()) end)
        pcall(function() d.collider = layout(shell:get_field("_ColHitComponent"):get_field("_ReqSetCol")) end)
        pcall(function() d.life = shell:get_field("_LifeTimer"):get_field("_Limit") end)
        pcall(function() d.unique_index = shell:get_field("_ShellUniqueIndex") end)
        return d
    end)
    if e then
        e.n = e.n + 1
        if #e.tracks < MAX_TRACKS then
            k.track = {}
            e.tracks[#e.tracks + 1] = k.track
        end
    end
    k.entry = e
    return k
end

-- Called by the hook on app.AppShell.lateUpdate: once a frame for every shell that is in use.
-- args[2] is the shell.
function M.on_late_update(args)
    if not M.enabled or M.disabled then return end
    local st = M.stats
    st.updates = st.updates + 1
    local addr = sdk.to_int64(args[2])
    local now = util.clock()
    local k = by_shell[addr]
    if k and now - k.last > GAP then -- (a shell is taken from a pool and put back: this is the next one to use it)
        if k.go and by_go[k.go] == k then by_go[k.go] = nil end
        k = nil
    end
    local shell = nil
    if not k then
        shell = sdk.to_managed_object(args[2])
        if not shell then return end
        k = describe_shell(addr, shell, now)
        by_shell[addr] = k
    end
    k.last, k.calls = now, k.calls + 1
    if k.other then return end
    st.shell_calls = st.shell_calls + 1
    if k.stamp == stamp then return end -- one look per shell and update
    k.stamp = stamp
    if live_n >= MAX_LIVE then
        st.overflow = st.overflow + 1
        return
    end
    shell = shell or sdk.to_managed_object(args[2])
    if not shell then return end
    local e = { key = addr, id = k.id, owner = k.owner, name = k.name, shapes = {}, sets = "" }
    live_n = live_n + 1
    live[live_n] = e
    local pe = k.entry
    if pe then
        pe.calls = pe.calls + 1
        if now - k.first > pe.longest then pe.longest = now - k.first end
    end
    -- where it is
    local pos = shell:get_GameObject():get_Transform():get_Position()
    -- its attack hitboxes: the request set its hit component names
    local on = 0
    local hit = shell:get_field("_ColHitComponent")
    local rsc = hit and hit:get_field("_ReqSetCol") or nil
    local id = hit and hit:call("getAttackCollisionID") or nil
    local group = hit and hit:get_field("_CollisionResourceIndex") or nil
    id = type(id) == "number" and math.tointeger(id) or nil
    group = type(group) == "number" and math.tointeger(group) or 0
    if pe then pe.ids[tostring(id)] = (pe.ids[tostring(id)] or 0) + 1 end
    local s = (rsc and id and id >= 0) and place_of(k, rsc, group, id) or nil
    if s == nil then
        st.no_set = st.no_set + 1
    else
        st.reads = st.reads + 1
        local n = rsc:getNumCollidablesFromIndex(group, s)
        for i = 0, (type(n) == "number" and n or 0) - 1 do
            if #e.shapes >= MAX_SHAPES then break end
            local col = rsc:getCollidableFromIndex(group, s, i)
            if col then
                local shape, kind = hitbox.read_shape(col)
                if shape then
                    e.shapes[#e.shapes + 1] = shape
                    st.shapes = st.shapes + 1
                    if col:get_Enabled() == true then on = on + 1 end
                    if pe and st.shapes < 4000 then pe.kinds[tostring(kind)] = (pe.kinds[tostring(kind)] or 0) + 1 end
                end
            end
        end
    end
    if #e.shapes > 0 then
        e.sets = tostring(id) .. (on > 0 and "y" or "n")
    else
        -- nothing to read: the place it is at, as a hitbox without a size
        e.shapes[1] = { pos.x, pos.y, pos.z, 0 }
        e.sets = "p"
        st.places = st.places + 1
    end
    if pe then
        if on > 0 then pe.enabled = pe.enabled + 1 else pe.not_enabled = pe.not_enabled + 1 end
        if e.sets ~= "p" and #e.shapes > pe.max_shapes then
            pe.max_shapes = #e.shapes
            local sh = e.shapes[1]
            pe.radius = sh[4]
            pe.length = sh[5] and math.sqrt((sh[5] - sh[1]) ^ 2 + (sh[6] - sh[2]) ^ 2 + (sh[7] - sh[3]) ^ 2) or 0
        end
        dirty = true
    end
    local track = k.track
    if track and #track < MAX_TRACK then
        local sh = e.shapes[1]
        track[#track + 1] = string.format("%.3f,%.2f,%.2f,%.2f,%s,%.2f,%.2f,%.2f,%.2f", now - k.first, pos.x, pos.y, pos.z,
            e.sets, sh[1], sh[2], sh[3], sh[4])
    end
end

-- Hooks app.AppShell.lateUpdate, once. A hook that cannot be made is said and not tried again.
local function install()
    M.hook = "not tried"
    local ok, err = pcall(function()
        local td = sdk.find_type_definition("app.AppShell")
        local method = td and td:get_method("lateUpdate")
        if not method then error("app.AppShell.lateUpdate is not there") end
        sdk.hook(method, function(args)
            local okc, e = pcall(M.on_late_update, args)
            if not okc then note_error("lateUpdate", e) end
            return sdk.PreHookResult.CALL_ORIGINAL
        end, function(ret) return ret end)
    end)
    M.hook = ok and "watching" or ("failed: " .. tostring(err))
    util.log("shell watcher: app.AppShell.lateUpdate - " .. M.hook)
end

-- The shells heard from since the last call, each { key, id, owner, name, sets, shapes }:
--   id      a number of its own for every shell     owner   its shooter's game object address (or nil)
--   sets    which of its request sets were asked for, as text ("3y 5n"); "p": nothing was read,
--           and its one shape is the place it is at, without a size
--   shapes  its live hitboxes in world space, { x, y, z, r } or { x, y, z, r, x2, y2, z2 }
-- The list is the caller's to keep. Once per game update.
function M.take()
    stamp = stamp + 1
    if live_n == 0 then return EMPTY end
    local out = live
    live, live_n = {}, 0
    return out
end

-- An attack has touched the hunter (hit: app.HitInfo; ev: what the move reader notes of it).
-- Says which shell did it (ev.shell), and keeps a close look at the first hits that were not
-- the monster's own body.
function M.note_hit(hit, ev)
    if not M.enabled or M.disabled then return end
    local col = hit:call("get_AttackCollidable")
    local go = col and col:get_GameObject() or nil
    local k = go and by_go[go:get_address()] or nil
    if k then ev.shell = k.id end
    if ev.body == true or ev.kind ~= "touch" then return end
    local st = M.stats
    st.hits = st.hits + 1
    if k then st.hits_known = st.hits_known + 1 end
    local list = M.probe.hits
    if #list >= 40 then return end
    local from = name_of(go) or "no collidable"
    local same = 0
    for _, d in ipairs(list) do
        if d.collidable_of == from then same = same + 1 end
    end
    if same >= 3 then return end
    local d = { collidable_of = from, heard_from = k ~= nil, clock = util.clock() }
    pcall(function() d.attack_obj = name_of(hit:call("get_AttackObj")) end)
    pcall(function() d.attack_owner = name_of(hit:call("get_AttackOwner")) end)
    pcall(function() d.actual_owner = name_of(hit:call("getActualAttackOwner")) end)
    pcall(function() d.hit_owner = name_of(hit:call("get_AttackHit"):get_field("_Owner")) end)
    pcall(function()
        local t = typeof("app.AppShell")
        for label, obj in pairs({ collidable = go, attack_obj = hit:call("get_AttackObj") }) do
            local comp = t and obj and obj:call("getComponent(System.Type)", t) or nil
            if comp then
                d["shell_on_" .. label] = tostring(comp:get_type_definition():get_full_name())
                d["shell_owner_" .. label] = name_of(comp:get_ShellOwner())
            end
        end
    end)
    if col then
        pcall(function()
            local shape, kind = hitbox.read_shape(col)
            d.kind = tostring(kind)
            if shape then
                for i = 1, #shape do shape[i] = math.floor(shape[i] * 1000 + 0.5) / 1000 end
                d.shape = table.concat(shape, ", ")
            end
        end)
    end
    if go then
        d.components = components(go)
        wanted_types(d.components)
    end
    list[#list + 1] = d
    dirty = true
end

-- A look at every shell in the scene: are there some that are never heard from?
local function scan()
    local st = M.stats
    st.scans = st.scans + 1
    local ok, err = pcall(function()
        local scene = require("practice_arena.scene")
        local list = scene.find_components("app.AppShell")
        st.scan_found = st.scan_found + #list
        st.scan_last = #list
        local rsc_t, sw_t = typeof("via.physics.RequestSetCollider"), typeof("app.ColliderSwitcher")
        for i = 1, math.min(#list, 60) do
            pcall(function()
                local comp = list[i]
                local go = comp:get_GameObject()
                if by_go[go:get_address()] then return end
                local e = probe_entry("silent", name_of(go), function()
                    local comps = components(go)
                    wanted_types(comps)
                    local d = { n = 0, components = comps, owner = "?", type = "?" }
                    pcall(function() d.type = tostring(comp:get_type_definition():get_full_name()) end)
                    pcall(function() d.owner = name_of(comp:get_ShellOwner()) or "none" end)
                    pcall(function()
                        local rsc = rsc_t and go:call("getComponent(System.Type)", rsc_t) or nil
                        d.collider = rsc and layout(rsc) or "none"
                        d.switcher = (sw_t and go:call("getComponent(System.Type)", sw_t) or nil) ~= nil
                    end)
                    pcall(function()
                        local u, v = go:get_UpdateSelf(), go:get_DrawSelf()
                        if type(u) == "boolean" then d.update_self = u end
                        if type(v) == "boolean" then d.draw_self = v end
                    end)
                    return d
                end)
                if e then e.n = e.n + 1 end
            end)
        end
    end)
    if not ok then note_error("scan", err) end
end

function M.save()
    if not dirty then return end
    dirty = false
    util.save_json("shells_probe.json", { stats = M.stats, disabled = M.disabled, probe = M.probe, types = M.types }, true)
end

-- Once per game update.
--   watching: the move reader is watching a monster
function M.update(frame, watching)
    if not M.enabled or M.disabled then return end
    if not M.hook then install() end
    if watching and frame % 120 == 60 then scan() end
    if frame % 600 == 300 then
        -- (callers that are long gone: their addresses will be somebody else's)
        local now = util.clock()
        for addr, k in pairs(known) do
            if now - k.last > 5 then
                known[addr] = nil
                if k.go and by_go[k.go] == k then by_go[k.go] = nil end
            end
        end
        for addr, k in pairs(by_shell) do
            if now - k.last > 5 then
                by_shell[addr] = nil
                if k.go and by_go[k.go] == k then by_go[k.go] = nil end
            end
        end
        M.save()
    end
end

function M.status_text()
    if M.disabled then return "off: " .. M.disabled end
    if not M.enabled then return "off" end
    local st = M.stats
    return string.format("%d shell(s) seen, %d hitbox(es) read, %d time(s) only a place, %d hit(s) by something that is not the monster's body (%d of them by a shell that was being read)%s%s",
        st.shells, st.shapes, st.places, st.hits, st.hits_known,
        (M.hook and M.hook ~= "watching") and (" - hook " .. M.hook) or "",
        errors > 0 and string.format(", %d error(s)", errors) or "")
end

hitbox.on_stranger = M.on_call

return M
