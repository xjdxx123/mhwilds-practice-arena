-- What the practice arena looks like: hide the map's scenery, show a floor.
--
-- Hide: every GameObject of the stage and every gimmick gets DrawSelf=false
-- (lights and sky are kept, otherwise everything would go black).
-- Floor: no custom assets yet - an existing flat-ish mesh of the map is
-- reused, stretched into a huge thin slab whose top is the plane. Which mesh
-- looks best is not knowable from data, so the UI can step through the
-- candidates. A screen-space grid can be drawn on top as a distance cue.
local util = require("practice_arena.util")
local scene = require("practice_arena.scene")
local M = {}

M.hidden = {}        -- GameObjects we switched DrawSelf off for
M.candidates = {}    -- flat-ish meshes, flattest first
M.index = 1          -- which candidate the floor uses
M.floor = nil        -- { go = GameObject, top_y, center, half, custom }
M.grid = false       -- draw the grid overlay

-- The floor built with Blender (tools/blender/make_floor.py): a 300 m square
-- whose grid lines are part of the mesh. It ships in
-- <game>/pak_mods/practice_arena_floor.pak, which REFramework loads at
-- start-up (the game must have been started after the pak was put there).
M.CUSTOM_MESH = "Art/PracticeArena/pa_floor.mesh"
M.CUSTOM_MDF = "Art/PracticeArena/pa_floor.mdf2"
M.use_custom = true  -- prefer the custom floor when it can be loaded
M.custom = nil       -- { mesh_res, material } once loaded
M.custom_status = "not tried yet"

local function v3(x, y, z) return Vector3f.new(x, y, z) end

local function vec(v)
    if v == nil then return nil end
    local ok, t = pcall(function() return { x = v.x, y = v.y, z = v.z } end)
    if ok and type(t.x) == "number" then return t end
    return nil
end

------------------------------------------------------------------------
-- Hide / show scenery
------------------------------------------------------------------------

local function keep_visible(path)
    -- lighting and sky objects must stay, or the scene turns black
    return path:find("Light", 1, true) ~= nil or path:find("Sky", 1, true) ~= nil
end

-- Only these stage folders hold scenery that is drawn. Everything else under
-- the stage (enemy layout and stroll points, nav safe positions, zones,
-- cameras, sound...) has a position that means something to the game: moving
-- those made new monsters appear 300 m below the floor and walk off.
local SCENERY_FOLDERS = { "/DrawGrid", "/Global/Common" }

-- The ground of the big map itself (hills, the cliffs all around) is one
-- landscape object in a folder like ".../st100/a03/Ground_03". Switching its
-- drawing off does nothing, so in "hidden" mode it is moved out of sight.
local TERRAIN_FOLDER = "/Ground_"
local TERRAIN_FAR = 5000

local function is_scenery(path)
    for _, part in ipairs(SCENERY_FOLDERS) do
        if path:find(part, 1, true) then return true end
    end
    return false
end

-- Objects carrying these are never moved: their position means something
-- to the game (collision plane, zones, navigation).
local ANCHORED = { "via.physics.Colliders", "via.physics.ColliderSet", "via.navigation.AIMap",
    "via.navigation.AIMapSection", "via.navigation.AIMapEffector", "via.navigation.NavigationSurface" }

M.dropped = {}       -- { tr, x, y, z } transforms we pushed down
M.unstatic = {}      -- meshes whose StaticMesh flag we cleared
M.drop_probe = nil   -- before/after reading of the biggest moved mesh

local function mesh_bottom(mesh)
    local ok, y = pcall(function() return mesh:call("get_WorldAABB"):get_field("minpos").y end)
    return ok and type(y) == "number" and y or nil
end

-- Job: deals with the map's scenery.
--   drop == 0 : hide everything (stage objects and gimmicks; lights/sky stay)
--   drop  > 0 : "sky platform" look. The fight stays at the height where the
--               game's zones and navigation data are, and the scenery is moved
--               `drop` metres DOWN instead. Root stage objects that are not
--               anchored are moved; gimmicks and anchored objects are hidden.
function M.make_scenery_job(drop)
    drop = drop or 0
    local state = { i = 1, phase = "start" }
    local set_draw, set_pos, anchored_types
    local PER_FRAME = 300
    local kept, failed, logic, terrain_n = 0, 0, 0, 0
    local terrain_type = nil
    local probe_mesh, probe_size = nil, 0

    return function()
        if state.phase == "start" then
            set_draw = util.method("via.GameObject", "set_DrawSelf")
            set_pos = util.method("via.Transform", "set_Position(via.vec3)")
            anchored_types = {}
            for _, name in ipairs(ANCHORED) do
                local ok, t = pcall(sdk.typeof, name)
                if ok and t then anchored_types[#anchored_types + 1] = t end
            end
            local okt, tt = pcall(sdk.typeof, "via.landscape.Ground")
            terrain_type = okt and tt or nil
            if drop > 0 then
                -- a mesh flagged static may ignore its transform: clear the flag first
                for _, mesh in ipairs(scene.find_components("via.render.Mesh")) do
                    pcall(function()
                        local go = mesh:call("get_GameObject")
                        if scene.owner_class(go) ~= "stage" then return end
                        if mesh:call("get_StaticMesh") == true then
                            mesh:call("set_StaticMesh", false)
                            M.unstatic[#M.unstatic + 1] = mesh
                        end
                        local bb = mesh:call("get_WorldAABB")
                        local mn, mx = bb:get_field("minpos"), bb:get_field("maxpos")
                        local size = (mx.x - mn.x) * (mx.z - mn.z)
                        if size > probe_size then probe_size, probe_mesh = size, mesh end
                    end)
                end
                if probe_mesh then M.drop_probe = { before = mesh_bottom(probe_mesh) } end
            end
            state.list = scene.find_components("via.Transform")
            state.phase = "work"
            return 0
        end
        local list = state.list
        local last = math.min(state.i + PER_FRAME - 1, #list)
        for idx = state.i, last do
            local ok = pcall(function()
                local tr = list[idx]
                local go = tr:call("get_GameObject")
                if not go then return end
                local class, path = scene.owner_class(go)
                if not class then return end
                if keep_visible(path) then
                    kept = kept + 1
                    return
                end
                local terrain = false
                if class == "stage" and not tr:call("get_Parent") then
                    terrain = path:find(TERRAIN_FOLDER, 1, true) ~= nil
                    if not terrain and terrain_type then
                        local okc, comp = pcall(function() return go:call("getComponent(System.Type)", terrain_type) end)
                        terrain = okc and comp ~= nil
                    end
                end
                if terrain and drop <= 0 then
                    -- "hidden": the landscape cannot be switched off, so it goes far down
                    local pos = tr:call("get_Position")
                    M.dropped[#M.dropped + 1] = { tr = tr, x = pos.x, y = pos.y, z = pos.z }
                    set_pos:call(tr, v3(pos.x, pos.y - TERRAIN_FAR, pos.z))
                    terrain_n = terrain_n + 1
                    return
                end
                if drop > 0 and class == "stage" then
                    if tr:call("get_Parent") then return end -- follows (or hides with) its parent
                    local anchored = not (terrain or is_scenery(path))
                    if anchored then logic = logic + 1 end
                    if terrain then terrain_n = terrain_n + 1 end
                    for _, t in ipairs(anchored_types) do
                        if go:call("getComponent(System.Type)", t) then anchored = true break end
                    end
                    if not anchored then
                        local pos = tr:call("get_Position")
                        M.dropped[#M.dropped + 1] = { tr = tr, x = pos.x, y = pos.y, z = pos.z }
                        set_pos:call(tr, v3(pos.x, pos.y - drop, pos.z))
                        return
                    end
                end
                if go:call("get_DrawSelf") == true then
                    set_draw:call(go, false)
                    M.hidden[#M.hidden + 1] = go
                end
            end)
            if not ok then failed = failed + 1 end
        end
        state.i = last + 1
        if state.i > #list then
            if M.drop_probe and probe_mesh then
                M.drop_probe.after = mesh_bottom(probe_mesh)
                M.drop_probe.drop = drop
            end
            util.log(string.format(
                "scenery: %d moved down %d m (terrain: %d%s), %d hidden, %d light/sky kept, "
                    .. "%d game-logic objects left in place, %d errors",
                #M.dropped, drop, terrain_n, drop <= 0 and terrain_n > 0 and (", by " .. TERRAIN_FAR .. " m") or "",
                #M.hidden, kept, logic, failed))
            return nil
        end
        return state.i / #list
    end
end

function M.make_hide_job() return M.make_scenery_job(0) end

function M.show_scenery()
    local n = 0
    local ok_p, set_pos = pcall(util.method, "via.Transform", "set_Position(via.vec3)")
    if ok_p then
        for _, d in ipairs(M.dropped) do
            if pcall(set_pos.call, set_pos, d.tr, v3(d.x, d.y, d.z)) then n = n + 1 end
        end
    end
    for _, mesh in ipairs(M.unstatic) do pcall(mesh.call, mesh, "set_StaticMesh", true) end
    local ok_m, set_draw = pcall(util.method, "via.GameObject", "set_DrawSelf")
    if ok_m then
        for _, go in ipairs(M.hidden) do
            if pcall(set_draw.call, set_draw, go, true) then n = n + 1 end
        end
    end
    M.hidden, M.dropped, M.unstatic = {}, {}, {}
    util.log("scenery restored: " .. n .. " objects")
    return n
end

------------------------------------------------------------------------
-- Floor
------------------------------------------------------------------------

-- Looks at every stage / gimmick mesh and keeps the flattest ones
-- (thin in Y compared with their footprint).
function M.collect_candidates()
    local seen, list = {}, {}
    for _, mesh in ipairs(scene.find_components("via.render.Mesh")) do
        pcall(function()
            local go = mesh:call("get_GameObject")
            if not go or not scene.owner_class(go) then return end
            local holder = mesh:call("getMesh")
            local material = mesh:call("get_Material")
            if not holder or not material then return end
            local path = holder:call("get_ResourcePath")
            if type(path) ~= "string" or seen[path] then return end
            local bb = mesh:call("get_ModelLocalAABB")
            local mn, mx = vec(bb:get_field("minpos")), vec(bb:get_field("maxpos"))
            if not mn or not mx then return end
            local sx, sy, sz = mx.x - mn.x, mx.y - mn.y, mx.z - mn.z
            if sx < 0.3 or sz < 0.3 or sy < 0.002 then return end
            seen[path] = true
            local name = go:call("get_Name")
            list[#list + 1] = {
                path = path, name = type(name) == "string" and name or "?",
                min = mn, max = mx, size = { x = sx, y = sy, z = sz },
                flatness = sy / math.min(sx, sz),
                mesh_res = holder:add_ref(), material = material:add_ref(),
            }
        end)
    end
    table.sort(list, function(a, b) return a.flatness < b.flatness end)
    while #list > 20 do table.remove(list) end
    M.candidates = list
    if M.index > #list then M.index = 1 end
    util.log("floor candidates: " .. #list)
    return #list
end

local function load_holder(type_name, path)
    local res = sdk.create_resource(type_name, path)
    if not res then return nil end
    res = res:add_ref()
    local holder = res:create_holder(type_name .. "Holder")
    return holder and holder:add_ref() or nil
end

-- Loads the custom floor resources once. Returns true when they are usable.
function M.load_custom()
    if M.custom then return true end
    local ok, err = pcall(function()
        local mesh = load_holder("via.render.MeshResource", M.CUSTOM_MESH)
        local mdf = load_holder("via.render.MeshMaterialResource", M.CUSTOM_MDF)
        if not mesh or not mdf then error("the game could not open the floor files (pak not loaded?)") end
        M.custom = { mesh_res = mesh, material = mdf }
    end)
    M.custom_status = ok and "loaded" or tostring(err)
    return ok
end

function M.candidate_label()
    if M.floor and M.floor.custom then return "custom grid floor" end
    if M.use_custom and not M.floor then return "custom grid floor (" .. M.custom_status .. ")" end
    local c = M.candidates[M.index]
    if not c then return "none" end
    return string.format("%d/%d  %s  (%.1f x %.2f x %.1f m)", M.index, #M.candidates,
        c.path:match("([^/]+)$") or c.path, c.size.x, c.size.y, c.size.z)
end

function M.remove_floor()
    local f = M.floor
    M.floor = nil
    if not f then return end
    pcall(function() f.go:call("destroy(via.GameObject)", f.go) end)
end

-- Spawns (or replaces) the floor slab: top face at top_y, centred on
-- center (x, z), covering 2*half metres each way.
function M.spawn_floor(top_y, center, half)
    M.remove_floor()
    local custom = M.use_custom and M.load_custom()
    local c = custom and M.custom or M.candidates[M.index]
    if not c then error("no floor available (custom: " .. M.custom_status .. ", candidates: 0)") end
    local go = util.method("via.GameObject", "create(System.String)"):call(nil, "PracticeArenaFloor")
    if not go then error("via.GameObject.create returned nil") end
    go = go:add_ref()
    local mesh = go:call("createComponent(System.Type)", sdk.typeof("via.render.Mesh"))
    if not mesh then error("could not add a Mesh component to the floor") end
    mesh = mesh:add_ref()
    util.method("via.render.Mesh", "setMesh(via.render.MeshResourceHolder)"):call(mesh, c.mesh_res)
    util.method("via.render.Mesh", "set_Material(via.render.MeshMaterialResourceHolder)"):call(mesh, c.material)

    local tr = go:call("get_Transform")
    if custom then
        -- built at real size with its top face at height 0: just place it
        util.method("via.Transform", "set_Position(via.vec3)"):call(tr, v3(center.x, top_y, center.z))
    else
        local thickness = 0.3
        local sx, sy, sz = (2 * half) / c.size.x, thickness / c.size.y, (2 * half) / c.size.z
        util.method("via.Transform", "set_LocalScale(via.vec3)"):call(tr, v3(sx, sy, sz))
        util.method("via.Transform", "set_Position(via.vec3)"):call(tr, v3(
            center.x - (c.min.x + c.max.x) / 2 * sx,
            top_y - c.max.y * sy,
            center.z - (c.min.z + c.max.z) / 2 * sz))
    end
    M.floor = { go = go, mesh = mesh, top_y = top_y, center = { x = center.x, z = center.z },
        half = half, custom = custom and true or false, age = 0 }
    util.log("floor: " .. M.candidate_label())
    return true
end

------------------------------------------------------------------------
-- Edge line: where the arena's real floor ends
------------------------------------------------------------------------

M.BAR_MESH = "Art/PracticeArena/pa_bar.mesh"
M.BAR_MDF = "Art/PracticeArena/pa_bar.mdf2"
M.bars = {}           -- game objects of the line
M.bar_status = "not loaded"
M.bar_turn = nil      -- how the bars were turned ("lookAt", "euler+", "euler-")

function M.remove_bounds()
    local list = M.bars
    M.bars = {}
    for _, go in ipairs(list) do
        pcall(function()
            if go:call("get_Valid") ~= false then go:call("destroy(via.GameObject)", go) end
        end)
    end
    return #list
end

-- How well the object's forward axis follows (dx, dz), 0..1; nil if unknown.
local function alignment(tr, dx, dz)
    local ok, v = pcall(function()
        local f = tr:call("get_AxisZ")
        return math.abs(f.x * dx + f.z * dz)
    end)
    return ok and type(v) == "number" and v or nil
end

-- Turns the bar so that its length runs from a to b. A flat bar looks the
-- same turned by 180 degrees, so only the line it lies on matters.
local function turn_bar(tr, a, b, y, dx, dz)
    local order = M.bar_turn and { M.bar_turn } or { "lookAt", "euler+", "euler-" }
    local yaw = math.atan(dx, dz)
    for _, how in ipairs(order) do
        local ok = pcall(function()
            if how == "lookAt" then
                util.method("via.Transform", "lookAt(via.vec3, via.vec3)"):call(tr, v3(b.x, y, b.z), v3(0, 1, 0))
            else
                util.method("via.Transform", "set_EulerAngle(via.vec3)"):call(tr, v3(0, how == "euler+" and yaw or -yaw, 0))
            end
        end)
        local fit = ok and alignment(tr, dx, dz)
        if ok and (fit == nil or fit > 0.99) then
            M.bar_turn = how
            return how
        end
    end
    return nil
end

-- Draws the closed outline `points` ({x, z} each) as a line of flat bars at
-- height y. Returns the number of bars.
function M.spawn_bounds(points, y, width)
    M.remove_bounds()
    width = width or 0.6
    if not M.bar then
        local mesh = load_holder("via.render.MeshResource", M.BAR_MESH)
        local mdf = load_holder("via.render.MeshMaterialResource", M.BAR_MDF)
        if not mesh or not mdf then
            M.bar_status = "the game could not open the edge-line files (restart the game once after an update)"
            error(M.bar_status)
        end
        M.bar = { mesh_res = mesh, material = mdf }
    end
    local create = util.method("via.GameObject", "create(System.String)")
    local set_pos = util.method("via.Transform", "set_Position(via.vec3)")
    local set_scale = util.method("via.Transform", "set_LocalScale(via.vec3)")
    local unturned = 0
    for i = 1, #points do
        local a, b = points[i], points[i % #points + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local len = math.sqrt(dx * dx + dz * dz)
        if len > 0.05 then
            local go = create:call(nil, "PracticeArenaEdge")
            if not go then error("via.GameObject.create returned nil") end
            go = go:add_ref()
            M.bars[#M.bars + 1] = go
            local mesh = go:call("createComponent(System.Type)", sdk.typeof("via.render.Mesh"))
            if not mesh then error("could not add a Mesh component to the edge line") end
            util.method("via.render.Mesh", "setMesh(via.render.MeshResourceHolder)"):call(mesh, M.bar.mesh_res)
            util.method("via.render.Mesh", "set_Material(via.render.MeshMaterialResourceHolder)"):call(mesh, M.bar.material)
            local tr = go:call("get_Transform")
            set_pos:call(tr, v3((a.x + b.x) / 2, y, (a.z + b.z) / 2))
            if not turn_bar(tr, a, b, y, dx / len, dz / len) then unturned = unturned + 1 end
            -- a little longer than the piece, so the corners close
            set_scale:call(tr, v3(width, 1, len + width))
        end
    end
    M.bar_status = string.format("%d pieces, turned by %s%s", #M.bars, tostring(M.bar_turn),
        unturned > 0 and (", " .. unturned .. " could not be turned") or "")
    util.log("edge line: " .. M.bar_status)
    return #M.bars
end

-- Called about twice a second: a custom floor whose mesh never becomes
-- ready (file version rejected, loader off...) is replaced by a stand-in.
function M.check_floor()
    local f = M.floor
    if not f or not f.custom or f.checked then return end
    f.age = f.age + 1
    local ok, ready = pcall(function() return f.mesh:call("get_MeshReady") == true end)
    if ok and ready then
        f.checked = true
        M.custom_status = "ready"
        util.log("custom floor is ready")
    elseif f.age >= 40 then
        -- 40 checks = about 20 s: the first load of the mesh can take a while
        util.log("custom floor did not load - using a stand-in floor instead")
        M.custom_status = "mesh never became ready"
        M.use_custom = false
        util.try("floor fallback", M.spawn_floor, f.top_y, f.center, f.half)
    end
end

-- The map was reloaded: every scenery object we remembered is gone. Drops
-- the references without touching them; only our own floor object (which we
-- hold a reference to) is removed if it survived.
function M.forget()
    M.hidden, M.dropped, M.unstatic = {}, {}, {}
    M.drop_probe = nil
    M.remove_bounds()
    local f = M.floor
    M.floor = nil
    if not f then return end
    pcall(function()
        if f.go:call("get_Valid") == true then f.go:call("destroy(via.GameObject)", f.go) end
    end)
end

-- Steps to the next / previous stand-in candidate and respawns the floor.
function M.cycle(delta)
    if #M.candidates == 0 then return end
    M.use_custom = false
    M.index = ((M.index - 1 + delta) % #M.candidates) + 1
    local f = M.floor
    if f then util.try("floor respawn", M.spawn_floor, f.top_y, f.center, f.half) end
end

-- Names of the material parameters of the current floor (for later tuning).
function M.describe_floor()
    local out = { candidates = {}, current = M.index, custom_status = M.custom_status,
        drop_probe = M.drop_probe, moved = #M.dropped, hidden = #M.hidden,
        floor_is_custom = M.floor and M.floor.custom or false }
    for i, c in ipairs(M.candidates) do
        out.candidates[i] = { path = c.path, name = c.name, size = c.size, flatness = c.flatness }
    end
    local f = M.floor
    if f then
        pcall(function()
            out.mesh_ready = f.mesh:call("get_MeshReady") == true
            out.material_ready = f.mesh:call("get_MaterialReady") == true
            out.materials = {}
            local n = f.mesh:call("get_MaterialNum")
            for m = 0, (type(n) == "number" and n or 0) - 1 do
                local entry = { name = f.mesh:call("getMaterialName(System.UInt32)", m), variables = {} }
                local vn = f.mesh:call("getMaterialVariableNum(System.UInt32)", m)
                for k = 0, math.min(type(vn) == "number" and vn or 0, 80) - 1 do
                    local vname = f.mesh:call("getMaterialVariableName(System.UInt32, System.UInt32)", m, k)
                    entry.variables[#entry.variables + 1] = type(vname) == "string" and vname or "?"
                end
                if type(entry.name) ~= "string" then entry.name = "?" end
                out.materials[#out.materials + 1] = entry
            end
        end)
    end
    return out
end

------------------------------------------------------------------------
-- Grid overlay (drawn every frame from re.on_frame)
------------------------------------------------------------------------

local GRID_STEP, GRID_LINES = 5, 12 -- a line every 5 m, 60 m each way
local GRID_COLOR = 0x50FFFFFF

local function segment(ax, az, bx, bz, y)
    local a = draw.world_to_screen(v3(ax, y, az))
    local b = draw.world_to_screen(v3(bx, y, bz))
    if a and b then draw.line(a.x, a.y, b.x, b.y, GRID_COLOR) end
end

-- around: position to centre the visible part of the grid on (the hunter).
function M.draw_grid(around, top_y)
    if not M.grid or not around or not top_y then return end
    local cx = math.floor(around.x / GRID_STEP + 0.5) * GRID_STEP
    local cz = math.floor(around.z / GRID_STEP + 0.5) * GRID_STEP
    for i = -GRID_LINES, GRID_LINES do
        local o = i * GRID_STEP
        for j = -GRID_LINES, GRID_LINES - 1 do
            local s0, s1 = j * GRID_STEP, (j + 1) * GRID_STEP
            segment(cx + o, cz + s0, cx + o, cz + s1, top_y)
            segment(cx + s0, cz + o, cx + s1, cz + o, top_y)
        end
    end
end

return M
