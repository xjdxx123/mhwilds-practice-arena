-- Scene inspection: what is in the current scene, and a blunt "hide the
-- scenery" experiment. The dump is written to JSON so it can be analysed
-- outside the game.
local util = require("practice_arena.util")
local player = require("practice_arena.player")
local M = {}

function M.current_scene()
    local sm = sdk.get_native_singleton("via.SceneManager")
    local td = sdk.find_type_definition("via.SceneManager")
    return sdk.call_native_func(sm, td, "get_CurrentScene()")
end

-- Returns a Lua array of components of the given type in the current scene.
function M.find_components(type_name)
    local scene = M.current_scene()
    if not scene then error("no current scene") end
    local t = sdk.typeof(type_name)
    if not t then error("type not found: " .. type_name) end
    local arr = scene:call("findComponents(System.Type)", t)
    if not arr then return {} end
    return arr:get_elements()
end

local function folder_path(go)
    local ok, path = pcall(function()
        local folder = go:call("get_Folder")
        if not folder then return "(no folder)" end
        local p = folder:call("get_Path")
        if type(p) == "string" and p ~= "" then return p end
        return tostring(folder:call("get_Name"))
    end)
    if ok and path then return path end
    return "(folder error)"
end

-- Returns "stage" (map scenery), "gimmick", or nil (characters, shells,
-- pets, UI... which the mod never touches), plus the folder path.
function M.owner_class(go)
    local path = folder_path(go)
    if path:find("FieldScenes", 1, true) then return "stage", path end
    if path:find("/Gimmick", 1, true) then return "gimmick", path end
    return nil, path
end

local function comp_type_name(comp)
    local ok, name = pcall(function() return comp:get_type_definition():get_full_name() end)
    return ok and name or "?"
end

local function mesh_resource(mesh)
    local ok, path = pcall(function()
        local res = mesh:call("getMesh")
        if not res then return nil end
        local p = res:call("get_ResourcePath")
        if type(p) == "string" then return p end
        return tostring(res:call("ToString()"))
    end)
    return ok and path or nil
end

-- Component types worth listing individually when they are near the player.
local function is_interesting(type_name)
    return type_name:find("via.render", 1, true) == 1
        or type_name:find("via.physics", 1, true) == 1
        or type_name:find("via.navigation", 1, true) == 1
        or type_name:find("via.landscape", 1, true) == 1
        or type_name:find("via.motion.Motion", 1, true) == 1
end

-- Builds a job (see util jobs in practice_arena.lua) that walks every
-- GameObject in the scene and writes scene_<tag>.json:
--   component_histogram : component type -> count (whole scene)
--   folders             : folder path -> { objects, meshes, colliders }
--   near                : objects within `radius` metres of the player that
--                         carry render / physics / navigation components
function M.make_dump_job(tag, radius)
    local state = { i = 1 }
    local out = {
        tag = tag,
        radius = radius,
        component_histogram = {},
        folders = {},
        near = {},
        near_truncated = false,
        errors = 0,
    }
    local origin
    local PER_FRAME = 400
    local NEAR_LIMIT = 6000

    return function()
        if not state.transforms then
            state.transforms = M.find_components("via.Transform")
            origin = player.position()
            out.player_pos = util.v3(origin)
            out.total_objects = #state.transforms
            util.log("scene dump: " .. #state.transforms .. " objects")
            return 0
        end
        local list = state.transforms
        local last = math.min(state.i + PER_FRAME - 1, #list)
        for idx = state.i, last do
            local ok = pcall(function()
                local tr = list[idx]
                local go = tr:call("get_GameObject")
                if not go then return end
                local comps = go:call("get_Components")
                local elems = comps and comps:get_elements() or {}
                local fpath = folder_path(go)
                local fstat = out.folders[fpath]
                if not fstat then
                    fstat = { objects = 0, meshes = 0, colliders = 0 }
                    out.folders[fpath] = fstat
                end
                fstat.objects = fstat.objects + 1

                local names, interesting, mesh_comp = {}, false, nil
                for _, comp in ipairs(elems) do
                    local tn = comp_type_name(comp)
                    names[#names + 1] = tn
                    out.component_histogram[tn] = (out.component_histogram[tn] or 0) + 1
                    if tn == "via.render.Mesh" then
                        fstat.meshes = fstat.meshes + 1
                        mesh_comp = comp
                    elseif tn == "via.physics.Colliders" then
                        fstat.colliders = fstat.colliders + 1
                    end
                    if is_interesting(tn) then interesting = true end
                end

                if interesting and origin then
                    local pos = tr:call("get_Position")
                    local dx, dz = pos.x - origin.x, pos.z - origin.z
                    if dx * dx + dz * dz <= radius * radius then
                        if #out.near < NEAR_LIMIT then
                            out.near[#out.near + 1] = {
                                name = go:call("get_Name"),
                                folder = fpath,
                                pos = util.v3(pos),
                                comps = names,
                                mesh = mesh_comp and mesh_resource(mesh_comp) or nil,
                            }
                        else
                            out.near_truncated = true
                        end
                    end
                end
            end)
            if not ok then out.errors = out.errors + 1 end
        end
        state.i = last + 1
        if state.i > #list then
            util.save_json("scene_" .. tag .. ".json", out)
            M.last_dump = out
            return nil -- done
        end
        return state.i / #list
    end
end

------------------------------------------------------------------------
-- Hide experiment
------------------------------------------------------------------------

M.hidden = {} -- list of mesh components we switched off

local function is_under(tr, root_addr)
    local cur, depth = tr, 0
    while cur and depth < 24 do
        if cur:get_address() == root_addr then return true end
        cur = cur:call("get_Parent")
        depth = depth + 1
    end
    return false
end

-- Job: switches off every via.render.Mesh that has no via.motion.Motion on
-- its GameObject (static scenery) and is not part of the player. Characters,
-- monsters and other animated things stay visible.
-- Uses Component.set_Enabled, the call MDF-XL uses on meshes in Wilds.
function M.make_hide_static_job()
    local state = { i = 1 }
    local motion_type
    local player_addr
    local get_enabled, set_enabled
    local PER_FRAME = 600
    local skipped_motion, skipped_player, failed = 0, 0, 0

    return function()
        if not state.meshes then
            get_enabled = util.method("via.render.Mesh", "get_Enabled")
            set_enabled = util.method("via.render.Mesh", "set_Enabled")
            state.meshes = M.find_components("via.render.Mesh")
            motion_type = sdk.typeof("via.motion.Motion")
            local ptr = player.transform()
            player_addr = ptr and ptr:get_address() or nil
            util.log("hide static: " .. #state.meshes .. " mesh components in scene")
            return 0
        end
        local list = state.meshes
        local last = math.min(state.i + PER_FRAME - 1, #list)
        for idx = state.i, last do
            local ok = pcall(function()
                local mesh = list[idx]
                local go = mesh:call("get_GameObject")
                if not go then return end
                if motion_type and go:call("getComponent(System.Type)", motion_type) then
                    skipped_motion = skipped_motion + 1
                    return
                end
                if player_addr and is_under(go:call("get_Transform"), player_addr) then
                    skipped_player = skipped_player + 1
                    return
                end
                if get_enabled:call(mesh) then
                    set_enabled:call(mesh, false)
                    M.hidden[#M.hidden + 1] = mesh
                end
            end)
            if not ok then failed = failed + 1 end
        end
        state.i = last + 1
        if state.i > #list then
            util.log(string.format("hide static: hidden %d, kept %d animated, kept %d player parts, %d errors",
                #M.hidden, skipped_motion, skipped_player, failed))
            return nil
        end
        return state.i / #list
    end
end

function M.restore_hidden()
    local n = 0
    local ok_m, set_enabled = pcall(util.method, "via.render.Mesh", "set_Enabled")
    if ok_m then
        for _, mesh in ipairs(M.hidden) do
            if pcall(set_enabled.call, set_enabled, mesh, true) then n = n + 1 end
        end
    end
    M.hidden = {}
    util.log("restored " .. n .. " meshes")
    return n
end

return M
