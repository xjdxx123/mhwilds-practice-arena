-- EXPERIMENT v2: make every terrain collider of the stage one flat plane.
--
-- What the arena map (st401) is made of, as far as collision goes:
--   Col_Compound        layer 3  TerrainGroundEnemyBoss_Default  monsters' ground
--   Col_Compound        layer 2  TerrainGround_Default           hunter's ground
--   st401_a01_00_t      layer 1  TerrainDefault                  rocks, walls, ledges
--   st401_Ground_ECol   layer 13 EffectTerrain_Default (x13)     shells / effects
--   st401_a01_*_e       layer 13 EffectTerrain_Default           shells / effects
--   gimmicks (Fence, Gm45x) carry terrain colliders of their own
--
-- v1 only swapped Col_Compound and put the plane at the hunter's feet. The
-- hunter then sank wherever the old ground was higher, and still climbed on
-- the layer-1 mesh. v2:
--   * finds EVERY collider whose filter is a "...Terrain..." filter,
--   * turns the first one of each filter kind into the flat box and switches
--     the others of that kind off (gimmick terrain colliders are only
--     switched off),
--   * puts the plane just above the highest floor nearby and lifts the
--     hunter and monsters onto it,
--   * measures, before and after, what the game's own terrain rays hit.
local util = require("practice_arena.util")
local player = require("practice_arena.player")
local enemy = require("practice_arena.enemy")
local scene = require("practice_arena.scene")
local scan = require("practice_arena.scan")
local M = {}

M.active = false
M.top_y = nil
M.center = nil -- { x, z } the plane is centred on
M.half_xz = nil
local saved = {} -- { col, cols, shape, enabled, update_shape, boxed }

local function v3(x, y, z) return Vector3f.new(x, y, z) end

local function vec(v)
    if v == nil then return nil end
    local ok, t = pcall(function() return { x = v.x, y = v.y, z = v.z } end)
    if ok and type(t.x) == "number" then return t end
    return nil
end

local function round2(x) return math.floor(x * 100 + 0.5) / 100 end

-- Switches a collider on or off through a resolved method (a misspelt
-- obj:call would fail silently) and returns the state read back.
local function set_enabled(col, flag)
    util.method("via.physics.Collidable", "set_Enabled"):call(col, flag)
    return col:call("get_Enabled") == true
end

------------------------------------------------------------------------
-- Box shape
------------------------------------------------------------------------

-- Builds a world-axis-aligned BoxShape and checks it by reading it back.
local function make_box(center, half)
    local box = sdk.create_instance("via.physics.BoxShape")
    if not box then error("could not create via.physics.BoxShape") end
    box = box:add_ref()
    local aabb = ValueType.new(sdk.find_type_definition("via.AABB"))
    aabb:set_field("minpos", v3(center.x - half.x, center.y - half.y, center.z - half.z))
    aabb:set_field("maxpos", v3(center.x + half.x, center.y + half.y, center.z + half.z))
    local obb = aabb:call("convertOBB")
    if not obb then error("via.AABB.convertOBB returned nil") end
    util.method("via.physics.BoxShape", "set_Box"):call(box, obb)

    local e = vec(box:call("get_Extent"))
    local p = vec(box:call("get_Box"):call("get_Position"))
    if not e or not p then error("box could not be read back") end
    local ok = math.abs(e.x - half.x) < 0.05 and math.abs(e.y - half.y) < 0.05
        and math.abs(e.z - half.z) < 0.05 and math.abs(p.x - center.x) < 0.05
        and math.abs(p.y - center.y) < 0.05 and math.abs(p.z - center.z) < 0.05
    if not ok then error("box has the wrong size or place after set_Box") end
    return box
end

------------------------------------------------------------------------
-- Finding terrain colliders
------------------------------------------------------------------------

-- Returns the filter file name (e.g. "TerrainGround_Default") when the
-- collider uses a terrain filter, otherwise nil.
local function terrain_kind(col)
    local ok, name = pcall(function()
        local res = col:call("get_CollisionFilterResource")
        local path = res and res:call("get_ResourcePath")
        if type(path) ~= "string" then return nil end
        local file = path:match("([^/\\]+)%.cfil$") or path
        if file:find("Terrain", 1, true) then return file end
        return nil
    end)
    return ok and name or nil
end

-- "stage" for map scenery, "gimmick" for gimmick objects, nil for
-- everything else (characters, shells, pets...), which is never touched.
local function owner_class(go)
    local ok, path = pcall(function()
        local folder = go:call("get_Folder")
        return folder and folder:call("get_Path") or ""
    end)
    path = ok and path or ""
    if path:find("FieldScenes", 1, true) then return "stage" end
    if path:find("/Gimmick", 1, true) then return "gimmick" end
    return nil
end

-- Returns a list of { col, cols, kind, class, name, origin }.
local function find_terrain_colliders()
    local out = {}
    for _, cols in ipairs(scene.find_components("via.physics.Colliders")) do
        pcall(function()
            local go = cols:call("get_GameObject")
            if not go then return end
            local class = owner_class(go)
            if not class then return end
            local name = go:call("get_Name")
            local origin = { x = 0, y = 0, z = 0 }
            pcall(function()
                local pos = go:call("get_Transform"):call("get_Position")
                origin = { x = pos.x, y = pos.y, z = pos.z }
            end)
            local n = cols:call("getCollidersCount")
            if type(n) ~= "number" then return end
            for i = 0, n - 1 do
                local col = cols:call("getColliders(System.UInt32)", i)
                local kind = col and terrain_kind(col)
                if kind then
                    out[#out + 1] = { col = col, cols = cols, kind = kind, class = class,
                        name = type(name) == "string" and name or "?", origin = origin }
                end
            end
        end)
    end
    return out
end

------------------------------------------------------------------------
-- Census: what do the game's own terrain rays hit?
------------------------------------------------------------------------

local RAY_TYPES = { "TERRAIN_PLAYER", "TERRAIN_PLAYER_MOVE", "TERRAIN_CHARACTER",
    "TERRAIN_EM_BOSS", "TERRAIN_CAMERA", "SHELL_TO_TERRAIN" }
local KEEP_GRID = { TERRAIN_PLAYER = true, TERRAIN_EM_BOSS = true }
local NO_HIT = -9999

-- Returns y, object name of the contact nearest to `from` (or nil).
local function nearest_hit(kind_value, from, to)
    local res = scan.cast_type(kind_value, from, to)
    if not res then return nil end
    local n = res:call("get_NumContactPoints")
    if type(n) ~= "number" or n <= 0 then return nil end
    local best_i, best_y, best_d = nil, nil, 1e18
    for i = 0, n - 1 do
        local cp = res:call("getContactPoint(System.UInt32)", i)
        local pos = cp and cp:get_field("Position")
        if pos then
            local dy = pos.y - from.y
            if dy * dy < best_d then best_d, best_y, best_i = dy * dy, pos.y, i end
        end
    end
    if not best_i then return nil end
    local name = "?"
    pcall(function()
        local go = res:call("getContactCollidable(System.UInt32)", best_i):call("get_GameObject")
        local s = go and go:call("get_Name")
        if type(s) == "string" then name = s end
    end)
    return best_y, name
end

-- Builds a step function that fills `out` with a census around `origin`.
-- Rays go straight down from 40 m above to 40 m below the origin height.
local function make_census(origin, radius, step, out)
    local by_name = util.enum("app.RAY_CAST_TYPE") or {}
    local size = math.floor(2 * radius / step) + 1
    local total = size * size
    local i = 0
    out.radius, out.step, out.size, out.no_hit = radius, step, size, NO_HIT
    out.origin = { x = origin.x, y = origin.y, z = origin.z }
    out.types = {}
    for _, t in ipairs(RAY_TYPES) do
        out.types[t] = { hits = 0, misses = 0, errors = 0, objects = {}, y_min = nil, y_max = nil,
            grid = KEEP_GRID[t] and {} or nil, available = by_name[t] ~= nil }
    end
    return function()
        local last = math.min(i + 59, total - 1)
        for idx = i, last do
            local gx, gz = idx % size, math.floor(idx / size)
            local x = origin.x - radius + gx * step
            local z = origin.z - radius + gz * step
            local from, to = v3(x, origin.y + 40.0, z), v3(x, origin.y - 40.0, z)
            for _, t in ipairs(RAY_TYPES) do
                local rec = out.types[t]
                local y = nil
                if rec.available then
                    local ok, hit_y, name = pcall(nearest_hit, by_name[t], from, to)
                    if not ok then
                        rec.errors = rec.errors + 1
                        if rec.errors == 1 then rec.first_error = tostring(hit_y) end
                    elseif hit_y then
                        y = hit_y
                        rec.hits = rec.hits + 1
                        rec.objects[name] = (rec.objects[name] or 0) + 1
                        if not rec.y_min or y < rec.y_min then rec.y_min = y end
                        if not rec.y_max or y > rec.y_max then rec.y_max = y end
                    else
                        rec.misses = rec.misses + 1
                    end
                end
                if rec.grid then rec.grid[idx + 1] = y and round2(y) or NO_HIT end
            end
        end
        i = last + 1
        if i >= total then return nil end
        return i / total
    end
end

-- Highest hunter-ground point within `reach` metres that is still floor
-- (within 4 m of the hunter's own height; taller things are walls / rocks).
local function highest_floor(census, origin, reach)
    local rec = census.types.TERRAIN_PLAYER
    if not rec or not rec.grid then return nil end
    local size, step, radius = census.size, census.step, census.radius
    local best = nil
    for idx, y in ipairs(rec.grid) do
        if y ~= NO_HIT and math.abs(y - origin.y) < 4.0 then
            local gx, gz = (idx - 1) % size, math.floor((idx - 1) / size)
            local dx, dz = gx * step - radius, gz * step - radius
            if dx * dx + dz * dz <= reach * reach then
                if not best or y > best then best = y end
            end
        end
    end
    return best
end

------------------------------------------------------------------------
-- Characters
------------------------------------------------------------------------

local function character_reading()
    local r = {}
    pcall(function() r.player_pos = vec(player.position()) end)
    pcall(function() r.player_landed = player.character():call("get_Landed") == true end)
    r.monsters = {}
    for _, b in ipairs(enemy.bosses()) do
        local m = { id = b.id_name, pos = vec(b.pos) }
        pcall(function() m.landed = b.browser._Character:call("get_Landed") == true end)
        r.monsters[#r.monsters + 1] = m
    end
    return r
end

-- Puts everything that walks (hunter, pets, monsters, small monsters, NPCs:
-- whatever has a via.physics.CharacterController) onto the plane when it is
-- below it. Things that left the plane's footprint are brought back to its
-- centre, otherwise they would fall again at once.
local function lift_everyone(top_y)
    local lifted = { count = 0, errors = 0 }
    local set_pos = util.method("via.Transform", "set_Position(via.vec3)")
    local c, half = M.center, M.half_xz
    for _, cc in ipairs(scene.find_components("via.physics.CharacterController")) do
        local ok = pcall(function()
            local go = cc:call("get_GameObject")
            if not go then return end
            local tr = go:call("get_Transform")
            local pos = tr:call("get_Position")
            if pos.y >= top_y - 0.02 then return end
            local x, z = pos.x, pos.z
            if c and half and (math.abs(x - c.x) > half - 2 or math.abs(z - c.z) > half - 2) then
                x, z = c.x, c.z
            end
            set_pos:call(tr, v3(x, top_y + 0.05, z))
            cc:call("warp")
            lifted.count = lifted.count + 1
        end)
        if not ok then lifted.errors = lifted.errors + 1 end
    end
    return lifted
end

-- Highest point of the hunter-ground box right now, or nil. Used to make
-- sure moving scenery around did not drag the collision plane with it.
function M.plane_height()
    local best = nil
    for _, s in ipairs(saved) do
        if s.plane then
            pcall(function()
                local y = s.col:call("get_BoundingAabb"):get_field("maxpos").y
                if type(y) == "number" and (not best or y > best) then best = y end
            end)
        end
    end
    return best
end

-- Called a couple of times per second while flat: newly spawned monsters
-- appear at the old ground level, far below the plane.
function M.sweep()
    if not M.active or not M.top_y then return 0 end
    local res = lift_everyone(M.top_y)
    M.swept = (M.swept or 0) + res.count
    return res.count
end

-- The map's zones (area, quest, life area...) are 3D volumes. Above them the
-- game treats characters as outside the area: at +100 m the monster neither
-- noticed the hunter nor took damage. This records how high each zone goes.
local function zone_report()
    local out = {}
    local ok, list = pcall(scene.find_components, "via.physics.ColliderSet")
    if not ok then return out end
    for _, set in ipairs(list) do
        pcall(function()
            local go = set:call("get_GameObject")
            local name = go and go:call("get_Name")
            local bb = set:call("get_BoundingAabb")
            local mn, mx = vec(bb:get_field("minpos")), vec(bb:get_field("maxpos"))
            if type(name) == "string" and mn and mx then
                out[#out + 1] = { name = name, min = mn, max = mx }
            end
        end)
    end
    return out
end

------------------------------------------------------------------------
-- Apply / restore
------------------------------------------------------------------------

-- top_y: world height of the flat surface. half_xz: half the side of the
-- square plane (centred on the hunter). Returns a report table.
function M.apply(top_y, half_xz)
    local report = { top_y = top_y, half_xz = half_xz, boxed = {}, disabled = {}, errors = {} }
    if M.active then
        report.refused = "already flattened - restore first"
        return report
    end
    local p = player.position()
    if not p then
        report.refused = "no player position"
        return report
    end
    local list = find_terrain_colliders()
    report.terrain_colliders = #list
    if #list == 0 then
        report.refused = "no terrain colliders found on this map"
        return report
    end

    local depth = 30.0
    local boxed_kind = {}
    local touched = {}
    -- stage colliders first, so a stage collider (not a gimmick) becomes the box
    table.sort(list, function(a, b)
        if a.class ~= b.class then return a.class == "stage" end
        return false
    end)
    for _, item in ipairs(list) do
        local label = item.name .. " [" .. item.kind .. "]"
        local ok, err = pcall(function()
            local col = item.col
            local keep = { col = col, cols = item.cols }
            keep.shape = col:call("get_Shape")
            if not keep.shape then error("collider has no shape") end
            keep.shape = keep.shape:add_ref()
            keep.enabled = col:call("get_Enabled") == true
            pcall(function() keep.update_shape = col:call("get_UpdateShape") == true end)

            if item.class == "stage" and not boxed_kind[item.kind] then
                -- shape coordinates are local to the object, which sits at item.origin
                local center = {
                    x = p.x - item.origin.x, y = top_y - depth - item.origin.y, z = p.z - item.origin.z,
                }
                local box = make_box(center, { x = half_xz, y = depth, z = half_xz })
                saved[#saved + 1] = keep
                keep.boxed = true
                keep.plane = true
                util.method("via.physics.Collidable", "set_Shape"):call(col, box)
                pcall(function() col:call("set_UpdateShape", true) end)
                -- off and on again, so the physics world re-registers the collider
                set_enabled(col, false)
                set_enabled(col, true)
                boxed_kind[item.kind] = true
                report.boxed[#report.boxed + 1] = label
            else
                -- Switching a collider off is not enough when its Colliders
                -- component is static (v2 data: st401_a01_00_area02_e was
                -- still hit). So it also gets a tiny box 5 km below the map.
                local dummy = make_box({ x = 0, y = -5000 - item.origin.y, z = 0 },
                    { x = 0.1, y = 0.1, z = 0.1 })
                saved[#saved + 1] = keep
                keep.boxed = true
                util.method("via.physics.Collidable", "set_Shape"):call(col, dummy)
                if set_enabled(col, false) then
                    report.still_enabled = (report.still_enabled or 0) + 1
                end
                report.disabled[#report.disabled + 1] = label
            end
            touched[item.cols] = true
        end)
        if not ok then report.errors[#report.errors + 1] = label .. ": " .. tostring(err) end
    end
    for cols in pairs(touched) do pcall(function() cols:call("updatePose") end) end

    if #saved > 0 then
        M.active = true
        M.top_y = top_y
        M.center = { x = p.x, z = p.z }
        M.half_xz = half_xz
        M.swept = 0
        report.lifted = lift_everyone(top_y)
    end
    return report
end

function M.restore()
    local n = 0
    local touched = {}
    for _, s in ipairs(saved) do
        local ok = pcall(function()
            if s.boxed then
                util.method("via.physics.Collidable", "set_Shape"):call(s.col, s.shape)
                set_enabled(s.col, false)
            end
            set_enabled(s.col, s.enabled)
            pcall(function() s.col:call("set_UpdateShape", s.update_shape == true) end)
        end)
        if ok then n = n + 1 end
        touched[s.cols] = true
    end
    for cols in pairs(touched) do pcall(function() cols:call("updatePose") end) end
    saved = {}
    M.active = false
    M.top_y = nil
    M.center = nil
    M.half_xz = nil
    util.log("ground restored: " .. n .. " collider(s)")
    return n
end

-- True while at least one collider we changed is still part of the scene.
-- After a map reload (quest retry, back to camp) they are all gone, and the
-- remembered objects must not be touched any more. Only addresses are
-- compared here; the remembered colliders themselves are not used.
function M.still_there()
    if not M.active then return true end
    local ok, list = pcall(find_terrain_colliders)
    if not ok then return true end -- cannot tell right now
    local present = {}
    for _, item in ipairs(list) do
        local ok_a, a = pcall(function() return item.col:get_address() end)
        if ok_a and a then present[a] = true end
    end
    for _, s in ipairs(saved) do
        local ok_a, a = pcall(function() return s.col:get_address() end)
        if ok_a and a and present[a] then return true end
    end
    return false
end

-- Drops everything that was remembered, without restoring anything.
function M.forget()
    saved = {}
    M.active = false
    M.top_y = nil
    M.center = nil
    M.half_xz = nil
end

------------------------------------------------------------------------
-- Flattening as one job
------------------------------------------------------------------------

-- opts: { auto_height = bool, sky_height = number, half_xz = number, diagnose = bool }
--   auto_height false: the plane goes exactly where the hunter stands (no lift).
--   auto_height true : the plane goes just above the highest ground within 50 m.
--   diagnose         : also measure what the terrain rays hit before and after
--                      (takes a few seconds; only needed when something is wrong).
-- Writes flatten_<tag>.json.
function M.make_job(tag, opts)
    local phase = "start"
    local out = { tag = tag, opts = opts, version = 3 }
    local origin, census_step, frame, samples = nil, nil, 0, {}
    local CENSUS_RADIUS, CENSUS_STEP = 60, 3

    return function()
        if phase == "start" then
            if M.active then
                util.log("flatten: already flat - press RESTORE GROUND first")
                return nil
            end
            local p = player.position()
            if not p then error("no player position") end
            if not scan.terrain_ready() then error("terrain ray cast unavailable") end
            origin = { x = p.x, y = p.y, z = p.z }
            out.start = character_reading()
            if opts.diagnose then out.zones = zone_report() end
            if opts.auto_height or opts.diagnose then
                out.census_before = {}
                census_step = make_census(origin, CENSUS_RADIUS, CENSUS_STEP, out.census_before)
                phase = "census_before"
                return 0.01
            end
            phase = "apply"
            return 0.3
        elseif phase == "census_before" then
            local prog = census_step()
            if prog then return 0.01 + 0.4 * prog end
            phase = "apply"
            return 0.41
        elseif phase == "apply" then
            -- at the hunter's feet: nobody is lifted when the mode starts
            local top = origin.y + 0.01
            if opts.auto_height then
                local high = highest_floor(out.census_before, origin, 50)
                out.highest_floor = high
                if high then top = high + 0.05 end
            end
            top = top + (opts.sky_height or 0)
            out.report = M.apply(top, opts.half_xz or 300)
            if out.report.refused then
                util.log("flatten refused: " .. out.report.refused)
                util.save_json("flatten_" .. tag .. ".json", out)
                return nil
            end
            util.log(string.format("flatten: plane at y = %.2f (hunter was at %.2f); %d collider(s) flattened, %d switched off, %d error(s)",
                top, origin.y, #out.report.boxed, #out.report.disabled, #out.report.errors))
            frame = 0
            phase = "settle"
            return 0.42
        elseif phase == "settle" then
            frame = frame + 1
            if frame == 2 or frame == 10 then pcall(M.sweep) end
            if not opts.diagnose then
                if frame < 12 then return 0.42 + 0.04 * frame end
                util.save_json("flatten_" .. tag .. ".json", out, true)
                return nil
            end
            if frame < 30 then return 0.42 + 0.05 * frame / 30 end
            out.census_after = {}
            -- measured from the plane height, around the same spot
            census_step = make_census({ x = origin.x, y = M.top_y, z = origin.z },
                CENSUS_RADIUS, CENSUS_STEP, out.census_after)
            phase = "census_after"
            return 0.47
        elseif phase == "census_after" then
            local prog = census_step()
            if prog then return 0.47 + 0.4 * prog end
            frame = 0
            phase = "watch"
            return 0.88
        end
        -- watch the characters for two seconds
        frame = frame + 1
        if frame == 1 or frame == 30 or frame == 60 or frame == 120 then
            local r = character_reading()
            r.frame = frame
            samples[#samples + 1] = r
        end
        if frame < 120 then return 0.88 + 0.12 * frame / 120 end
        out.samples = samples
        local rec = out.census_after.types and out.census_after.types.TERRAIN_PLAYER
        if rec and rec.y_min and rec.y_max then
            util.log(string.format("flatten: hunter-ground rays now span y %.2f .. %.2f (plane %.2f)",
                rec.y_min, rec.y_max, M.top_y or 0))
        end
        util.save_json("flatten_" .. tag .. ".json", out)
        return nil
    end
end

return M
