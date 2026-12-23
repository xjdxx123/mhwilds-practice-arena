-- Round 2: what is the ground made of?
-- Inspects the collider under the hunter's feet, every stage collider, the
-- hunter's / monsters' own ground settings and the navigation objects.
-- Read-only: nothing in the game is changed.
local util = require("practice_arena.util")
local player = require("practice_arena.player")
local enemy = require("practice_arena.enemy")
local scene = require("practice_arena.scene")
local scan = require("practice_arena.scan")
local M = {}

-- Every type name met while inspecting; dumped afterwards by typedump.
M.seen_types = {}

local function tname(obj)
    local ok, n = pcall(function() return obj:get_type_definition():get_full_name() end)
    if ok and type(n) == "string" then
        M.seen_types[n] = true
        return n
    end
    return nil
end

local function vec(v)
    if v == nil then return nil end
    local ok, t = pcall(function() return { x = v.x, y = v.y, z = v.z } end)
    if ok and type(t.x) == "number" then return t end
    return nil
end

-- Turns a value returned by the game into something JSON can hold.
local function simplify(v)
    local t = type(v)
    if t == "nil" or t == "number" or t == "boolean" or t == "string" then return v end
    local as_vec = vec(v)
    if as_vec then return as_vec end
    local name = tname(v)
    if name then
        local ok, path = pcall(function() return v:call("get_ResourcePath") end)
        if ok and type(path) == "string" then return name .. " <" .. path .. ">" end
        return name
    end
    return tostring(v)
end

-- Calls every parameterless instance getter of the object (own type and
-- two parents) and returns name -> simplified value.
local SKIP_TYPES = { ["System.Object"] = true, ["System.ValueType"] = true, ["via.Component"] = true }
local function read_props(obj)
    local out = {}
    pcall(function()
        local td, depth = obj:get_type_definition(), 0
        while td and depth < 3 do
            if SKIP_TYPES[td:get_full_name()] then break end
            for _, m in ipairs(td:get_methods()) do
                local name = m:get_name()
                if name:sub(1, 4) == "get_" and m:get_num_params() == 0 and not m:is_static() then
                    local ok, v = pcall(m.call, m, obj)
                    if ok then out[name:sub(5)] = simplify(v) end
                end
            end
            td = td:get_parent_type()
            depth = depth + 1
        end
    end)
    return out
end

local function aabb_of(obj)
    local ok, res = pcall(function()
        local bb = obj:call("get_BoundingAabb")
        if not bb then return nil end
        local mn, mx = bb:get_field("minpos"), bb:get_field("maxpos")
        if not mn then mn, mx = bb.minpos, bb.maxpos end
        return { min = vec(mn), max = vec(mx) }
    end)
    return ok and res or nil
end

local function filter_of(obj)
    local ok, res = pcall(function()
        local fi = obj:call("get_FilterInfo")
        if not fi then return nil end
        return {
            layer = simplify(fi:call("get_Layer")), group = simplify(fi:call("get_Group")),
            subgroup = simplify(fi:call("get_SubGroup")),
            ignore_subgroup = simplify(fi:call("get_IgnoreSubGroup")),
            mask = simplify(fi:call("get_MaskBits")),
        }
    end)
    return ok and res or nil
end

local function folder_of(go)
    local ok, path = pcall(function()
        local folder = go:call("get_Folder")
        return folder and folder:call("get_Path") or nil
    end)
    return ok and path or nil
end

-- One via.physics.Collider (a Collidable).
function M.describe_collider(col, with_shape_props)
    local d = {}
    pcall(function() d.enabled = simplify(col:call("get_Enabled")) end)
    pcall(function()
        local shape = col:call("get_Shape")
        if shape then
            d.shape = tname(shape)
            if with_shape_props then d.shape_props = read_props(shape) end
        end
    end)
    d.filter = filter_of(col)
    pcall(function()
        local ud = col:call("get_UserData")
        d.userdata = ud and tname(ud) or nil
    end)
    d.aabb = aabb_of(col)
    pcall(function() d.filter_res = simplify(col:call("get_CollisionFilterResource")) end)
    pcall(function() d.material_res = simplify(col:call("get_CollisionMaterialResource")) end)
    return d
end

local function describe_object(go)
    local d = {}
    pcall(function() d.name = simplify(go:call("get_Name")) end)
    d.folder = folder_of(go)
    pcall(function() d.pos = vec(go:call("get_Transform"):call("get_Position")) end)
    pcall(function()
        local names = {}
        for _, comp in ipairs(go:call("get_Components"):get_elements()) do
            names[#names + 1] = tname(comp) or "?"
        end
        d.comps = names
    end)
    return d
end

-- What exactly is under the hunter's feet.
function M.ground_probe()
    local p = player.position()
    if not p then error("no player position") end
    if not scan.terrain_ready() then error("terrain ray cast unavailable") end
    local out = { player_pos = vec(p), contacts = {} }
    local res = scan.cast_terrain_result(
        Vector3f.new(p.x, p.y + 1.5, p.z), Vector3f.new(p.x, p.y - 30.0, p.z))
    local n = res and res:call("get_NumContactPoints") or 0
    if type(n) ~= "number" then n = 0 end
    out.num_contacts = n
    for i = 0, math.min(n, 6) - 1 do
        local c = {}
        pcall(function()
            local cp = res:call("getContactPoint(System.UInt32)", i)
            c.pos = vec(cp:get_field("Position"))
            c.normal = vec(cp:get_field("Normal"))
            c.distance = simplify(cp:get_field("Distance"))
        end)
        pcall(function()
            local col = res:call("getContactCollidable(System.UInt32)", i)
            if col then
                c.collidable_type = tname(col)
                c.collider = M.describe_collider(col, true)
                local go = col:call("get_GameObject")
                if go then c.object = describe_object(go) end
            end
        end)
        out.contacts[#out.contacts + 1] = c
    end
    return out
end

local GROUND_GETTERS = {
    "get_Landed", "get_GroundHeight", "get_GroundSlopeLimit", "get_GroundDetectDist",
    "get_AttachToGroundDist", "get_GroundDetectEnabled", "get_CastRayGroundCheckYOffsetDefault",
}

-- Ground settings of a character (hunter or monster) and of its controller.
local function describe_character(char)
    local d = { type = tname(char), ground = {} }
    for _, g in ipairs(GROUND_GETTERS) do
        pcall(function() d.ground[g:sub(5)] = simplify(char:call(g)) end)
    end
    pcall(function()
        local go = char:call("get_GameObject")
        local cc = go:call("getComponent(System.Type)", sdk.typeof("via.physics.CharacterController"))
        if cc then
            d.controller = {
                filter = filter_of(cc),
                ground = simplify(cc:call("get_Ground")),
                wall = simplify(cc:call("get_Wall")),
                ground_contacts = simplify(cc:call("get_NumGroundContactPoints")),
                filter_res = simplify(cc:call("get_FilterResource")),
            }
        end
    end)
    return d
end

local SPECIAL = {
    "via.landscape.Ground", "via.physics.CollisionHeightFieldEditor",
    "via.navigation.AIMap", "via.navigation.AIMapSection", "via.navigation.AIMapEffector",
    "via.physics.ColliderSet",
}

-- Job: writes collision_<tag>.json.
function M.make_job(tag)
    local state = { phase = 1, i = 1 }
    local out = { tag = tag, stage_colliders = {}, special = {}, errors = 0 }
    local PER_FRAME = 12

    return function()
        if state.phase == 1 then
            out.context = scan.context()
            local ok, res = pcall(M.ground_probe)
            out.ground_probe = ok and res or { error = tostring(res) }
            pcall(function() out.hunter = describe_character(player.character()) end)
            out.monsters = {}
            for _, b in ipairs(enemy.bosses()) do
                pcall(function()
                    local d = describe_character(b.browser._Character)
                    d.id_name = b.id_name
                    out.monsters[#out.monsters + 1] = d
                end)
            end
            pcall(function()
                out.num_layers = simplify(util.static("via.physics.System", "get_NumLayers"))
            end)
            state.phase = 2
            return 0.05
        elseif state.phase == 2 then
            for _, type_name in ipairs(SPECIAL) do
                local ok, list = pcall(scene.find_components, type_name)
                local entry = { type = type_name, objects = {} }
                if ok then
                    for idx, comp in ipairs(list) do
                        if idx > 12 then break end
                        pcall(function()
                            local d = describe_object(comp:call("get_GameObject"))
                            d.props = read_props(comp)
                            entry.objects[#entry.objects + 1] = d
                        end)
                    end
                    entry.count = #list
                else
                    entry.error = tostring(list)
                end
                out.special[#out.special + 1] = entry
            end
            state.list = scene.find_components("via.physics.Colliders")
            util.log("collision: " .. #state.list .. " Colliders components in scene")
            state.phase = 3
            return 0.1
        end
        local list = state.list
        local last = math.min(state.i + PER_FRAME - 1, #list)
        for idx = state.i, last do
            local ok = pcall(function()
                local cols = list[idx]
                local go = cols:call("get_GameObject")
                if not go then return end
                local folder = folder_of(go) or ""
                if not folder:find("FieldScenes", 1, true) then return end -- stage only
                local d = describe_object(go)
                d.static = simplify(cols:call("get_Static"))
                d.enabled = simplify(cols:call("get_Enabled"))
                d.aabb = aabb_of(cols)
                local n = cols:call("getCollidersCount")
                if type(n) ~= "number" then n = 0 end
                d.count = n
                d.colliders = {}
                for c = 0, math.min(n, 4) - 1 do
                    local col = cols:call("getColliders(System.UInt32)", c)
                    if col then d.colliders[#d.colliders + 1] = M.describe_collider(col, c == 0) end
                end
                out.stage_colliders[#out.stage_colliders + 1] = d
            end)
            if not ok then out.errors = out.errors + 1 end
        end
        state.i = last + 1
        if state.i > #list then
            local names = {}
            for name in pairs(M.seen_types) do names[#names + 1] = name end
            table.sort(names)
            out.seen_types = names
            util.log(string.format("collision: %d stage collider objects, %d errors",
                #out.stage_colliders, out.errors))
            util.save_json("collision_" .. tag .. ".json", out)
            return nil
        end
        return 0.1 + 0.9 * state.i / #list
    end
end

return M
