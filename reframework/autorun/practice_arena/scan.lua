-- Measures the place the hunter is standing in:
--   * context    : stage id, quest state, position
--   * trail      : where the hunter has actually walked (true reachable area)
--   * grid scan  : height map around the hunter (flatness + obstacles)
--   * ray probe  : which raw physics layers a downward ray hits (extra info)
local util = require("practice_arena.util")
local player = require("practice_arena.player")
local M = {}

local NO_HIT = -9999

local function round2(x) return math.floor(x * 100 + 0.5) / 100 end

function M.context()
    local ctx = { player_pos = util.v3(player.position()) }
    pcall(function()
        local mfm = sdk.get_managed_singleton("app.MasterFieldManager")
        local stage = mfm:get_CurrentStage()
        ctx.stage = stage
        local _, names = util.enum("app.FieldDef.STAGE")
        ctx.stage_name = names and names[stage] or nil
    end)
    pcall(function()
        local mm = sdk.get_managed_singleton("app.MissionManager")
        ctx.quest_active = mm:get_IsActiveQuest()
        ctx.quest_playing = mm:get_IsPlayingQuest()
    end)
    return ctx
end

------------------------------------------------------------------------
-- Trail
------------------------------------------------------------------------

M.trail = { recording = false, points = {}, min = nil, max = nil }

function M.trail_reset()
    M.trail.points = {}
    M.trail.min = nil
    M.trail.max = nil
end

function M.trail_update()
    local t = M.trail
    if not t.recording then return end
    local p = player.position()
    if not p then return end
    local last = t.points[#t.points]
    if last then
        local dx, dy, dz = p.x - last[1], p.y - last[2], p.z - last[3]
        if dx * dx + dy * dy + dz * dz < 0.25 then return end
    end
    if #t.points < 30000 then
        t.points[#t.points + 1] = { round2(p.x), round2(p.y), round2(p.z) }
    end
    if not t.min then
        t.min = { x = p.x, y = p.y, z = p.z }
        t.max = { x = p.x, y = p.y, z = p.z }
    else
        for _, k in ipairs({ "x", "y", "z" }) do
            if p[k] < t.min[k] then t.min[k] = p[k] end
            if p[k] > t.max[k] then t.max[k] = p[k] end
        end
    end
end

function M.trail_summary()
    local t = M.trail
    if not t.min then return "no points yet" end
    return string.format("%d pts | X span %.1f m | Z span %.1f m | height span %.2f m",
        #t.points, t.max.x - t.min.x, t.max.z - t.min.z, t.max.y - t.min.y)
end

function M.trail_save(tag)
    local t = M.trail
    return util.save_json("trail_" .. tag .. ".json", {
        context = M.context(),
        min = t.min, max = t.max,
        count = #t.points,
        points = t.points,
    })
end

------------------------------------------------------------------------
-- Terrain ray cast through the game's own manager (what Wilds mods use):
-- app.AppRaycastManager.castRayImmediate with RAY_CAST_TYPE.SHELL_TO_TERRAIN
------------------------------------------------------------------------

local terrain = {}

-- Returns true when the terrain ray cast can be used right now.
function M.terrain_ready()
    if terrain.ready then return true end
    local ok, err = pcall(function()
        local mgr = sdk.get_managed_singleton("app.AppRaycastManager")
        if not mgr then error("singleton app.AppRaycastManager is nil") end
        local by_name = util.enum("app.RAY_CAST_TYPE")
        local kind = by_name and by_name.SHELL_TO_TERRAIN
        if kind == nil then error("enum app.RAY_CAST_TYPE.SHELL_TO_TERRAIN not found") end
        terrain.method = util.method("app.AppRaycastManager",
            "castRayImmediate(app.RAY_CAST_TYPE, via.vec3, via.vec3, System.Action`1<via.physics.CastRayResult>)")
        terrain.mgr, terrain.kind = mgr, kind
    end)
    if not ok then
        terrain.error = tostring(err)
        return false
    end
    terrain.ready = true
    return true
end

-- Returns the raw via.physics.CastRayResult of a terrain ray.
function M.cast_terrain_result(from, to)
    return terrain.method:call(terrain.mgr, terrain.kind, from, to, nil)
end

-- Casts with any app.RAY_CAST_TYPE value (terrain_ready() must be true).
function M.cast_type(kind, from, to)
    return terrain.method:call(terrain.mgr, kind, from, to, nil)
end

-- Returns the y of the contact nearest to `from`, or nil when nothing is hit.
function M.cast_terrain(from, to)
    local res = terrain.method:call(terrain.mgr, terrain.kind, from, to, nil)
    if not res then return nil end
    local n = res:call("get_NumContactPoints")
    if not n or n <= 0 then return nil end
    local best_y, best_d = nil, 1e18
    for i = 0, n - 1 do
        local cp = res:call("getContactPoint(System.UInt32)", i)
        local pos = cp and cp:get_field("Position")
        if pos then
            local dx, dy, dz = pos.x - from.x, pos.y - from.y, pos.z - from.z
            local d = dx * dx + dy * dy + dz * dz
            if d < best_d then best_d, best_y = d, pos.y end
        end
    end
    return best_y
end

------------------------------------------------------------------------
-- Research: where does this map end?
--
-- The orange outline was made from terrain heights (flat floor, then floor and
-- slopes) and is wrong both ways (the user, 2026-12-23): it runs far outside
-- the map, and it leaves out the map's high ground. What the old scans show:
--   * the ground a hunter and a monster stand on is what the TERRAIN_PLAYER /
--     TERRAIN_EM_BOSS rays hit (objects "Col_Compound" and "st401_a01_00_t").
--     The heights the outline was made from came from SHELL_TO_TERRAIN rays,
--     which do not see Col_Compound - the high ground is part of that;
--   * around the map that ground simply goes on, flat. What stops a hunter
--     there must be a wall that rays from above do not find.
-- So this job looks sideways: from each origin, rays all around at two
-- heights with EVERY kind of ray the game has, noting how far each gets and
-- the name of what it hits; and it measures the ground anew with the two
-- kinds of ray that matter. Nothing is decided here - edge_<tag>.json is for
-- reading outside the game. It must run on the map as the game made it (not
-- in practice mode, where the walls are switched off).
------------------------------------------------------------------------

-- origins: { { x, y, z }, ... } (y: the ground there)
function M.make_edge_probe_job(tag, origins)
    local DIRS, HEIGHTS, MAX, PER_UPDATE = 72, { 1.0, 4.0 }, 160, 400
    local FLOOR_KINDS, FLOOR_RADIUS, FLOOR_STEP = { "TERRAIN_PLAYER", "TERRAIN_EM_BOSS" }, 110, 2
    local out = { tag = tag, context = M.context(), dirs = DIRS, heights = HEIGHTS, max = MAX, origins = origins,
        types = {}, objects = {}, floors = {}, errors = {} }
    local object_index, kinds = {}, nil
    local at = { kind = 1, origin = 1, height = 1, floor = 1, cell = 0 }
    local floor_n = math.floor(2 * FLOOR_RADIUS / FLOOR_STEP) + 1

    local function object_of(res, i)
        local name = "?"
        pcall(function()
            local go = res:call("getContactCollidable(System.UInt32)", i):call("get_GameObject")
            local s = go and go:call("get_Name")
            if type(s) == "string" then name = s end
        end)
        local k = object_index[name]
        if not k then
            k = #out.objects + 1
            out.objects[k] = name
            object_index[name] = k
        end
        return k
    end

    -- The contact of a ray that is nearest to where it starts: distance, its number, its position.
    local function nearest(kind, from, to)
        local res = M.cast_type(kind, from, to)
        local n = res and res:call("get_NumContactPoints") or 0
        local best, best_i, best_pos = nil, nil, nil
        for i = 0, (type(n) == "number" and n or 0) - 1 do
            local cp = res:call("getContactPoint(System.UInt32)", i)
            local pos = cp and cp:get_field("Position")
            if pos then
                local d = math.sqrt((pos.x - from.x) ^ 2 + (pos.y - from.y) ^ 2 + (pos.z - from.z) ^ 2)
                if not best or d < best then best, best_i, best_pos = d, i, pos end
            end
        end
        return best, best_i, best_pos, res
    end

    -- All around one origin at one height: how far each ray gets, and what stops it.
    local function ring(kind, o, h)
        local dist, objs = {}, {}
        for k = 0, DIRS - 1 do
            local a = k * 2 * math.pi / DIRS
            local from = Vector3f.new(o.x, o.y + h, o.z)
            local to = Vector3f.new(o.x + math.sin(a) * MAX, o.y + h, o.z + math.cos(a) * MAX)
            local d, i, _, res = nearest(kind, from, to)
            dist[k + 1] = d and string.format("%.1f", d) or "-"
            objs[k + 1] = d and object_of(res, i) or 0
        end
        return table.concat(dist, ","), table.concat(objs, ",")
    end

    local function done()
        util.save_json("edge_" .. tostring(tag) .. ".json", out)
        return nil
    end

    return function()
        if not kinds then
            if not M.terrain_ready() or #origins == 0 then
                out.errors[1] = "the game's ray casts are not there" .. (terrain.error and (": " .. terrain.error) or "")
                return done()
            end
            kinds = {}
            for name, value in pairs(util.enum("app.RAY_CAST_TYPE") or {}) do kinds[#kinds + 1] = { name = name, value = value } end
            table.sort(kinds, function(a, b) return a.value < b.value end)
            for i, k in ipairs(kinds) do out.types[i] = { name = k.name, value = k.value, rings = {}, hit = {}, down = {} } end
        end
        local budget = PER_UPDATE
        -- sideways, with every kind of ray
        while budget > 0 and at.kind <= #kinds do
            local k, t = kinds[at.kind], out.types[at.kind]
            local o, h = origins[at.origin], HEIGHTS[at.height]
            local ok, dist, objs = pcall(ring, k.value, o, h)
            budget = budget - DIRS
            if ok then
                t.rings[#t.rings + 1], t.hit[#t.hit + 1] = dist, objs
            else
                t.error = tostring(dist)
                at.origin, at.height = #origins, #HEIGHTS -- this kind of ray cannot be cast: on to the next
            end
            if at.height == 1 and ok then
                -- (and straight down: does this kind of ray see the ground at all?)
                pcall(function()
                    local d = nearest(k.value, Vector3f.new(o.x, o.y + 2, o.z), Vector3f.new(o.x, o.y - 40, o.z))
                    t.down[#t.down + 1] = d and math.floor(d * 10 + 0.5) / 10 or -1
                end)
            end
            at.height = at.height + 1
            if at.height > #HEIGHTS then at.height, at.origin = 1, at.origin + 1 end
            if at.origin > #origins then at.origin, at.kind = 1, at.kind + 1 end
        end
        if at.kind <= #kinds then return 0.5 * (at.kind - 1) / #kinds end
        -- the ground, from above, with the rays a hunter and a monster stand by
        local by_name = util.enum("app.RAY_CAST_TYPE") or {}
        local o = origins[1]
        while budget > 0 and at.floor <= #FLOOR_KINDS do
            local name = FLOOR_KINDS[at.floor]
            local kind = by_name[name]
            local f = out.floors[at.floor]
            if not f then
                f = { name = name, radius = FLOOR_RADIUS, step = FLOOR_STEP, size = floor_n, no_hit = -9999,
                    origin = { x = o.x, y = o.y, z = o.z }, rows = {}, row = {} }
                out.floors[at.floor] = f
            end
            if kind == nil then
                f.error = "no such kind of ray"
                at.floor, at.cell = at.floor + 1, 0
            else
                local i, j = at.cell % floor_n, at.cell // floor_n
                local x, z = o.x - FLOOR_RADIUS + i * FLOOR_STEP, o.z - FLOOR_RADIUS + j * FLOOR_STEP
                local ok, _, _, pos = pcall(nearest, kind, Vector3f.new(x, o.y + 60, z), Vector3f.new(x, o.y - 60, z))
                budget = budget - 1
                f.row[i + 1] = (ok and pos) and string.format("%.1f", pos.y) or "-"
                at.cell = at.cell + 1
                if i == floor_n - 1 then
                    f.rows[j + 1] = table.concat(f.row, ",")
                    f.row = {}
                end
                if at.cell >= floor_n * floor_n then
                    f.row = nil
                    at.floor, at.cell = at.floor + 1, 0
                end
            end
        end
        if at.floor <= #FLOOR_KINDS then
            return 0.5 + 0.5 * ((at.floor - 1) + at.cell / (floor_n * floor_n)) / #FLOOR_KINDS
        end
        return done()
    end
end

------------------------------------------------------------------------
-- Raw engine ray cast (via.physics.System) - layer numbers for Wilds are
-- unknown, so this is only used to probe which layers see the ground.
------------------------------------------------------------------------

local raw = {}

local function raw_init()
    if raw.ready then return end
    raw.system = sdk.get_native_singleton("via.physics.System")
    if not raw.system then error("native singleton via.physics.System is nil") end
    raw.cast = util.method("via.physics.System",
        "castRay(via.Scene, via.physics.CastRayQuery, via.physics.CastRayResult)")
    local sm = sdk.get_native_singleton("via.SceneManager")
    raw.scene = sdk.call_native_func(sm, sdk.find_type_definition("via.SceneManager"), "get_CurrentScene()")
    raw.query = sdk.create_instance("via.physics.CastRayQuery"):add_ref()
    raw.result = sdk.create_instance("via.physics.CastRayResult"):add_ref()
    raw.ready = true
end

-- Returns hits sorted near to far: { { x, y, z, obj = "GameObject name" }, ... }
function M.cast_raw(from, to, layer, mask)
    raw_init()
    local q, r = raw.query, raw.result
    q:call("setRay(via.vec3, via.vec3)", from, to)
    q:call("clearOptions")
    q:call("enableAllHits")
    q:call("enableNearSort")
    local fi = q:call("get_FilterInfo")
    if not fi then error("CastRayQuery.get_FilterInfo returned nil") end
    fi:call("set_Group", 0)
    fi:call("set_MaskBits", mask)
    fi:call("set_Layer", layer)
    q:call("set_FilterInfo", fi)
    raw.cast:call(nil, raw.scene, q, r) -- static in Wilds
    local n = r:call("get_NumContactPoints")
    if n == nil then error("CastRayResult.get_NumContactPoints returned nil") end
    local hits = {}
    for i = 0, n - 1 do
        local cp = r:call("getContactPoint(System.UInt32)", i)
        local pos = cp and cp:get_field("Position")
        if pos then
            local hit = { x = pos.x, y = pos.y, z = pos.z }
            pcall(function()
                local col = r:call("getContactCollidable(System.UInt32)", i)
                local go = col and col:call("get_GameObject")
                hit.obj = go and go:call("get_Name") or nil
            end)
            hits[#hits + 1] = hit
        end
    end
    return hits
end

local ALL_MASK = 0xFFFFFFFF

-- One ray straight down through the hunter on each raw layer.
function M.probe_layers()
    local p = player.position()
    if not p then error("no player position") end
    local from = Vector3f.new(p.x, p.y + 1.5, p.z)
    local to = Vector3f.new(p.x, p.y - 30.0, p.z)
    local out = { player_pos = util.v3(p), layers = {}, errors = {} }
    for layer = 0, 31 do
        local ok, hits = pcall(M.cast_raw, from, to, layer, ALL_MASK)
        if not ok then
            out.errors[#out.errors + 1] = "layer " .. layer .. ": " .. tostring(hits)
            if #out.errors >= 3 then break end -- same failure every time: stop early
        elseif #hits > 0 then
            out.layers[#out.layers + 1] = {
                layer = layer,
                hits = #hits,
                first_y = round2(hits[1].y),
                first_obj = hits[1].obj,
                below_feet = round2(p.y - hits[1].y),
            }
        end
    end
    return out
end

------------------------------------------------------------------------
-- Grid scan
------------------------------------------------------------------------

-- Job: height map on a square grid centred on the hunter, two rays per cell.
--   top[]    : first surface met by a ray coming down from 40 m above
--              (the floor, or whatever stands on it: rocks, walls, roofs)
--   ground[] : first surface met by a ray starting at chest height
--              (the floor the hunter would stand on)
-- Both are row-major, `size` x `size`, NO_HIT where nothing was hit.
function M.make_grid_job(tag, radius, step)
    local state = { i = 0 }
    local out
    local PER_FRAME = 200

    return function()
        if not out then
            local p = player.position()
            if not p then error("no player position") end
            if not M.terrain_ready() then
                error("terrain ray cast unavailable: " .. tostring(terrain.error))
            end
            local size = math.floor(2 * radius / step) + 1
            out = {
                tag = tag, context = M.context(),
                method = "app.AppRaycastManager SHELL_TO_TERRAIN",
                origin = util.v3(p), radius = radius, step = step, size = size,
                no_hit = NO_HIT, top = {}, ground = {}, errors = 0,
            }
            local ok, probe = pcall(M.probe_layers)
            out.raw_probe = ok and probe or { error = tostring(probe) }
            state.origin = p
            state.total = size * size
            util.log(string.format("grid scan: %dx%d cells, %d m radius", size, size, radius))
            return 0
        end
        local p, size = state.origin, out.size
        local last = math.min(state.i + PER_FRAME - 1, state.total - 1)
        for idx = state.i, last do
            local gx, gz = idx % size, math.floor(idx / size)
            local x = p.x - radius + gx * step
            local z = p.z - radius + gz * step
            local top, ground = NO_HIT, NO_HIT
            local ok, err = pcall(function()
                local y = M.cast_terrain(Vector3f.new(x, p.y + 40.0, z), Vector3f.new(x, p.y - 60.0, z))
                if y then top = round2(y) end
                y = M.cast_terrain(Vector3f.new(x, p.y + 1.5, z), Vector3f.new(x, p.y - 60.0, z))
                if y then ground = round2(y) end
            end)
            if not ok then
                out.errors = out.errors + 1
                if out.errors == 1 then util.log("grid ray error: " .. tostring(err)) end
            end
            out.top[idx + 1] = top
            out.ground[idx + 1] = ground
        end
        state.i = last + 1
        if state.i >= state.total then
            local floor_n, flat_n, clear_n = 0, 0, 0
            local lo, hi = 1e9, -1e9
            for i, y in ipairs(out.ground) do
                if y ~= NO_HIT and math.abs(y - p.y) < 3.0 then
                    floor_n = floor_n + 1
                    if math.abs(y - p.y) < 0.15 then flat_n = flat_n + 1 end
                    if y < lo then lo = y end
                    if y > hi then hi = y end
                    local t = out.top[i]
                    if t ~= NO_HIT and math.abs(t - y) < 0.3 then clear_n = clear_n + 1 end
                end
            end
            out.summary = {
                cells = state.total,
                floor_cells = floor_n,     -- floor within 3 m of the hunter's height
                flat_cells = flat_n,       -- floor within 15 cm of the hunter's height
                open_cells = clear_n,      -- floor with nothing standing on it
                floor_min = floor_n > 0 and lo or nil,
                floor_max = floor_n > 0 and hi or nil,
                cell_area_m2 = step * step,
            }
            util.log(string.format("grid scan: floor %d cells, flat %d, open %d (of %d); %d ray errors",
                floor_n, flat_n, clear_n, state.total, out.errors))
            util.save_json("grid_" .. tag .. ".json", out)
            return nil
        end
        return state.i / state.total
    end
end

return M
