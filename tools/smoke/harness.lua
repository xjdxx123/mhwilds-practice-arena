-- Fake REFramework environment: enough to execute every code path of the
-- Practice Arena scripts and catch syntax / nil / type errors in OUR code.
-- It does not prove any game method name is right.
local AUTORUN = ...
package.path = AUTORUN .. "/?.lua;" .. package.path

local saved, logs = {}, {}
local saved_tables = {} -- path -> what was written there last
local ENUM_NAMES = { "SHELL_TO_TERRAIN", "ST401", "KIJIN_DRINK_G", "KOUKA_G", "KAIRIKI", "NINTAI",
    "KIJIN_POWDER", "KOUKA_POWDER", "DASH_JUICE", "IMMUNIZER", "HOT_DRINK", "COOLER_DRINK", "EM0001_00_0",
    "TERRAIN_PLAYER", "JUST_GUARD", "NONE", "NORMAL", "KING" }   -- the last three: 16, 17, 18

local function vec(x, y, z) return { x = x, y = y, z = z } end
Vector3f = { new = vec }
Vector4f = { new = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end }
Matrix4x4f = { identity = function() return {} end }
Quaternion = { new = function(w, x, y, z) return { w = w, x = x, y = y, z = z } end }
-- via.AABB stand-in: two corners, convertOBB() gives centre + half size
ValueType = { new = function(td)
    return {
        set_field = function(self, k, v) self[k] = v end,
        call = function(self, name)
            if name ~= "convertOBB" then return nil end
            local a, b = self.minpos, self.maxpos
            return {
                __center = vec((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2),
                __half = vec((b.x - a.x) / 2, (b.y - a.y) / 2, (b.z - a.z) / 2),
            }
        end,
    }
end }

local mock
local addr = 1000
local EMID = setmetatable({}, { __mode = "k" })       -- monster id written into a create arg
local ELEMS = {}                                      -- scene contents stay the same objects
local COLS = setmetatable({}, { __mode = "k" })       -- colliders of a Colliders component
local LEGEND = setmetatable({}, { __mode = "k" })     -- variant written into a create arg
-- The monsters "on the map": their variant (18 = "KING" in this harness), and whether the
-- game makes a new monster the variant its request asks for.
-- The monsters "on the map": their variant (18 = "KING" in this harness), the row of the
-- difficulty table they have, and whether the game makes a new monster what its request asks for.
local world = { tier = 18, obey = true, requests = 0, row = 5 }
-- The game's difficulty table here: 10 rows. Row r: rank 9 (rows 0-3) or 10, grade r % 4 + 1,
-- health rate 1 + r / 2, attack rate 2 + r - but row 8 has the numbers of row 5 (a quest's own
-- copy of it) and row 9 is the weakest of rank 10 (health 0.5, attack 9, grade 1).
local TABLE_ROWS = 10
local function row_values(row)
    if row == 9 then return { health = 0.5, attack = 9, grade = 1 } end
    local like = row == 8 and 5 or row
    return { health = 1 + like / 2, attack = 2 + like, grade = like % 4 + 1 }
end
local RANKID = setmetatable({}, { __mode = "k" })     -- row Guid written into a create arg
local FLOATR = setmetatable({}, { __mode = "k" })     -- "difficulty adjust range" written into a create arg
local guids, rate_rows = {}, {}
local function guid_for(row)
    if not guids[row] then
        guids[row] = { __row = row, get_field = function(_, k)
            if k == "mData1" then return 0xD5A2B300 + row end
            if k == "mData2" then return 0x4244 end
            if k == "mData3" then return 0x4E85 end
            return 0xB0 + tonumber(k:match("(%d)$"))
        end }
    end
    return guids[row]
end
local NO_GUID = { __row = -1, get_field = function() return 0 end }
local function row_of_guid(g)
    return type(g) == "table" and rawget(g, "__row") or nil
end
local function rate_for(row)
    if not rate_rows[row] then
        local rv = row_values(row)
        local values = { get_Health = rv.health, get_Attack = rv.attack, get_RewardGrade = rv.grade }
        rate_rows[row] = { call = function(_, name) return values[name] end }
    end
    return rate_rows[row]
end
-- what holds the table: EnemyManager._Setting._Global._Difficulty2 (found by its type)
local TYPE_OF = { ["app.EnemyManager"] = "app.EnemyManager", _Setting = "app.user_data.EnemyManagerSetting",
    _Global = "app.user_data.EnemyGlobalParam", _Difficulty2 = "app.user_data.EmParamDifficulty2" }
local FIELDS = {
    ["app.EnemyManager"] = { { "_Setting", "app.user_data.EnemyManagerSetting" }, { "_Count", "System.Int32" } },
    ["app.user_data.EnemyManagerSetting"] = { { "_Zako", "app.user_data.EnemyZakoParam" },
        { "_List", "app.user_data.EnemyThing[]" }, { "_Global", "app.user_data.EnemyGlobalParam" } },
    ["app.user_data.EnemyGlobalParam"] = { { "_Difficulty2", "app.user_data.EmParamDifficulty2" } },
}

local RET = {
    get_LegendaryID = function(self) return LEGEND[self] or world.tier end,
    set_LegendaryID = function(self, v) LEGEND[self] = v end,
    get_RoleID = function() return 0 end,
    get_IsHardLegendary = function() return false end,
    set_DifficultyAdjustRange = function(self, n) FLOATR[self] = n end,
    get_DifficultyAdjustRange = function(self) return FLOATR[self] or 0 end,
    get_DifficultyRankId = function(self) return RANKID[self] or guid_for(world.row) end,
    set_DifficultyRankId = function(self, g) RANKID[self] = g end,
    get_DifficultyRate = function() return rate_for(world.row) end,
    getDifficultyRate = function(self, g) return rate_for(row_of_guid(g)) end,
    getDifficultyRankID = function(_, i)
        if type(i) == "number" and i >= 0 and i < TABLE_ROWS then return guid_for(i) end
        return NO_GUID
    end,
    getDifficultyRate2Index = function(_, g)
        -- (world.bad_index: from that row on the answer is wrong)
        if world.bad_index and (row_of_guid(g) or 0) >= world.bad_index then return 3 end
        return row_of_guid(g) or -1
    end,
    -- (asked with a row Guid, or with a monster on the map)
    getRewardRankFromDifficulty = function(_, x) return (row_of_guid(x) or world.row) < 4 and 9 or 10 end,
    getRewardGradeFromDifficulty = function(_, x) return row_values(row_of_guid(x) or world.row).grade end,
    get_Count = function() return TABLE_ROWS end,
    -- the steps the game drew for a monster on the map: System.Array's getters, boxed numbers
    get_Length = function(self) return rawget(self, "__kind") == "DifficultyRandomArray" and 3 or 0 end,
    GetValue = function(self, i)
        local v = ({ 0, 2, -1 })[i + 1]
        return { get_field = function(_, name) assert(name == "mValue"); return v end }
    end,
    requestCreate = function(self, sub, ctx_id, arg)
        world.requests = world.requests + 1
        if world.no_show then return nil end
        if type(arg) == "table" and EMID[arg] then world.em = EMID[arg] end
        if world.obey and type(arg) == "table" then
            if LEGEND[arg] then world.tier = LEGEND[arg] end
            if RANKID[arg] then world.row = row_of_guid(RANKID[arg]) end
        end
        world.max_hp, world.hp, world.items = nil, nil, nil -- a new monster: new objects, its own health
        -- (a monster whose strength floats: here the game always draws 6% more health)
        world.float = type(arg) == "table" and FLOATR[arg] and FLOATR[arg] > 0 and FLOATR[arg] or nil
        return nil
    end,
    -- health that can be set (only while a test asks for it: the hunter's health goes the same way)
    set_MaxHealth = function(_, v) if world.health_model then world.max_hp = v end end,
    set_Health = function(_, v) if world.health_model then world.hp = v end end,
    get_NumContactPoints = function() return 1 end,
    get_Health = function() return world.hp or 100.0 end,
    get_MaxHealth = function()
        -- (reset_in: the game gives the monster its own health again after that many reads)
        if world.max_hp and world.reset_in then
            world.reset_in = world.reset_in - 1
            if world.reset_in <= 0 then world.reset_in, world.max_hp, world.hp = nil, nil, nil end
        end
        return world.max_hp or (world.float and 212.0) or 200.0
    end,
    get_CurrentStage = function() return 1 end,
    -- 13 = "EM0001_00_0": the quest's own monster. A monster made on request is what was asked for
    -- (world.em) - unless the game does not make it at all (world.no_show: nothing new appears), or
    -- puts the quest's own monster there instead (world.own).
    get_EmID = function(self)
        if EMID[self] then return EMID[self] end
        if rawget(self, "__kind") == "get_Browser" and world.em and not world.own then return world.em end
        return 13
    end,
    set_EmID = function(self, v) EMID[self] = v end,
    get_IsDie = function() return false end,
    get_IsCapture = function() return false end,
    get_CharacterValid = function() return true end,
    get_ContextValid = function() return true end,
    get_IsActiveQuest = function() return false end,
    get_IsPlayingQuest = function() return false end,
    get_Enabled = function() return true end,
    get_Position = function() return vec(10, 5, 20) end,
    get_Pos = function() return vec(12, 5, 22) end,
    get_Parent = function() return nil end,
    getComponent = function() return nil end,
    get_Name = function() return "ObjName" end,
    get_Path = function() return "Stage/Folder" end,
    get_ResourcePath = function() return "Art/x.mesh" end,
    get = function() return "MonsterName" end,
    get_Item = function(self, i)
        -- (world.stable: the monsters on the map stay the same objects until the game makes a new one)
        if not world.stable then return mock("item") end
        world.items = world.items or {}
        world.items[i] = world.items[i] or mock("item")
        return world.items[i]
    end,
    get_Layer = function() return 3 end,
    get_Group = function() return 0 end,
    get_SubGroup = function() return 0 end,
    get_IgnoreSubGroup = function() return 0 end,
    get_MaskBits = function() return 255 end,
    get_Static = function() return true end,
    getCollidersCount = function() return 2 end,
    getColliders = function(self, i)
        COLS[self] = COLS[self] or {}
        COLS[self][i] = COLS[self][i] or mock("col")
        return COLS[self][i]
    end,
    get_Ground = function() return true end,
    get_Wall = function() return false end,
    get_NumGroundContactPoints = function() return 1 end,
    get_NumLayers = function() return 32 end,
    get_DrawSelf = function() return true end,
    get_ModelLocalAABB = function()
        return { get_field = function(_, k)
            if k == "minpos" then return vec(-1, -0.1, -2) end
            return vec(1, 0.1, 2)
        end }
    end,
}

-- a copy of a create arg keeps what was written into it
RET.MemberwiseClone = function(self)
    local copy = mock("MemberwiseClone")
    EMID[copy], LEGEND[copy], RANKID[copy], FLOATR[copy] = EMID[self], LEGEND[self], RANKID[self], FLOATR[self]
    return copy
end

function mock(kind)
    addr = addr + 8
    local o = { __kind = kind, __addr = addr }
    local function dispatch(name, ...)
        local base = name:match("^([%w_%.<>`]+)") or name
        if RET[base] then return RET[base](o, ...) end
        if base:find("^set_") or base == "resetKireaji" or base == "clearOptions"
            or base == "enableAllHits" or base == "enableNearSort" or base == "setRay" then
            return nil
        end
        return mock(base)
    end
    return setmetatable(o, {
        __index = function(_, k)
            if k == "call" then return function(_, name, ...) return dispatch(name, ...) end end
            if k == "add_ref" then return function(self) return self end end
            if k == "get_address" then return function(self) return self.__addr end end
            if k == "get_field" then
                return function(_, f)
                    if f == "Position" then return vec(10, 4.98, 20) end
                    return mock(f)
                end
            end
            if k == "set_field" then return function() end end
            if k == "get_elements" then
                return function()
                    if kind == "get_Components" then return { mock("comp"), mock("comp") } end
                    -- the steps a monster's strength floats by: one table of rates (the other is unreadable here)
                    if kind == "_RandomRateTblArray" then
                        local v = { _ValueM3 = 0.92, _ValueM2 = 0.95, _ValueM1 = 0.97, _Value0 = 1.0, _ValueP1 = 1.03,
                            _ValueP2 = 1.05, _ValueP3 = 1.08 }
                        return { { get_field = function(_, name) return v[name] end } }
                    end
                    -- (an array of plain numbers must never be read this way: its elements are not objects)
                    assert(kind ~= "DifficultyRandomArray", "get_elements on an array of numbers")
                    if not ELEMS[kind] then
                        local t = {}
                        for i = 1, 950 do t[i] = mock("elem") end
                        ELEMS[kind] = t
                    end
                    return ELEMS[kind]
                end
            end
            if k == "get_type_definition" then
                return function() return sdk.find_type_definition(TYPE_OF[kind] or "via.render.Mesh") end
            end
            if k == "_Count" then return world.count or 2 end -- (world.count = 0: no monster on the map)
            if k == "_Array" or k == "_EnemyListByCategory" or k == "_Character" then return mock(k) end
            return function(_, ...) return dispatch(k, ...) end
        end,
        __tostring = function() return "mock<" .. kind .. ">" end,
    })
end

local function typedef(name)
    local td = {}
    function td:get_full_name() return name end
    function td:get_parent_type() return nil end
    function td:get_method(sig)
        local m = {}
        function m:call(obj, ...)
            local base = sig:match("^([%w_]+)")
            if type(obj) == "table" and rawget(obj, "__methods") and obj.__methods[base] then
                return obj.__methods[base](obj, ...)
            end
            if RET[base] then return RET[base](obj, ...) end
            if base == "castRayImmediate" or base == "castRay" then return mock("rayresult") end
            return mock(base)
        end
        function m:get_name() return sig end
        function m:get_return_type() return typedef("System.Void") end
        function m:get_param_types() return { typedef("System.Int32") } end
        function m:get_param_names() return { "value" } end
        function m:is_static() return false end
        function m:get_num_params() return sig == "requestCreate" and 6 or 0 end
        return m
    end
    function td:get_methods()
        if name == "app.ColliderSwitcher" then
            -- as in the type dump: [flag,] [group,] id, then four more arguments
            local tail = { "System.Nullable`1<System.Boolean>", "app.Hit.HIT_ID_GROUP",
                "System.Nullable`1<System.Single>", "System.Nullable`1<System.Single>" }
            local out = { self:get_method("update") }
            for _, head in ipairs({ { "System.Boolean", "System.UInt32" },
                { "System.Boolean", "System.UInt32", "System.UInt32" },
                { "System.UInt32" }, { "System.UInt32", "System.UInt32" } }) do
                local m, types = self:get_method("activateAttack"), {}
                for _, t in ipairs(head) do types[#types + 1] = typedef(t) end
                for _, t in ipairs(tail) do types[#types + 1] = typedef(t) end
                function m:get_param_types() return types end
                out[#out + 1] = m
            end
            return out
        end
        return { self:get_method("doThing"), self:get_method("get_Thing"), self:get_method("get_Layer") }
    end
    function td:get_types_inheriting_from_this() return { typedef(name .. ".SubA"), typedef(name .. ".SubB") } end
    function td:get_fields()
        local out = {}
        if FIELDS[name] and not world.no_table then
            for i, f in ipairs(FIELDS[name]) do
                out[i] = {
                    get_name = function() return f[1] end,
                    get_type = function() return typedef(f[2]) end,
                    is_static = function() return false end,
                }
            end
            return out
        end
        for i, n in ipairs(ENUM_NAMES) do
            out[i] = {
                get_name = function() return n end,
                get_type = function() return typedef("System.Int32") end,
                is_static = function() return true end,
                get_data = function() return i end,
            }
        end
        return out
    end
    return td
end

local hooks = {}
local hook_lists = {} -- every hook of a method name, in the order they were made (overloads)
local singletons = {}
sdk = {
    find_type_definition = function(name)
        if name == "app.NoSuchType" then return nil end
        return typedef(name)
    end,
    get_managed_singleton = function(name)
        singletons[name] = singletons[name] or mock(name)
        return singletons[name]
    end,
    PreHookResult = { CALL_ORIGINAL = 0, SKIP_ORIGINAL = 1 },
    hook = function(m, pre, post)
        assert(type(pre) == "function" and type(post) == "function", "hook needs two functions")
        hooks[m:get_name()] = { pre = pre, post = post }
        hook_lists[m:get_name()] = hook_lists[m:get_name()] or {}
        table.insert(hook_lists[m:get_name()], { pre = pre, post = post, types = m:get_param_types() })
    end,
    to_int64 = function(x)
        if type(x) == "number" then return x end
        if type(x) == "table" then return x.__addr end
        return 0
    end,
    to_managed_object = function(x)
        if type(x) == "table" then return x end
        return nil
    end,
    to_float = function(x)
        if type(x) == "number" then return x end
        error("not a float argument")
    end,
    get_native_singleton = function(name) return mock(name) end,
    call_native_func = function(obj, td, sig, ...) return mock("scene") end,
    typeof = function(name) return mock("typeof:" .. name) end,
    create_resource = function(type_name, path)
        assert(type(type_name) == "string" and type(path) == "string")
        return {
            add_ref = function(self) return self end,
            create_holder = function(self, holder_type)
                assert(holder_type == type_name .. "Holder", "wrong holder type " .. tostring(holder_type))
                return mock(holder_type)
            end,
        }
    end,
    create_instance = function(name)
        if name == "via.physics.BoxShape" then
            local box = { __methods = { set_Box = function(self, obb) self.c, self.e = obb.__center, obb.__half end } }
            function box:add_ref() return self end
            function box:get_type_definition() return sdk.find_type_definition(name) end
            function box:call(n)
                if n == "get_Extent" then return self.e end
                if n == "get_Box" then
                    local c = self.c
                    return { call = function(_, m) if m == "get_Position" then return c end end }
                end
            end
            return box
        end
        return mock(name)
    end,
}

local function check_json(v, path, seen)
    local t = type(v)
    if t == "nil" or t == "boolean" or t == "number" or t == "string" then return end
    if t ~= "table" then error("not JSON-serialisable at " .. path .. ": " .. t) end
    if getmetatable(v) then error("game object stored in JSON at " .. path) end
    seen = seen or {}
    if seen[v] then error("cycle at " .. path) end
    seen[v] = true
    for k, x in pairs(v) do
        if type(k) ~= "string" and type(k) ~= "number" then error("bad key at " .. path) end
        check_json(x, path .. "." .. tostring(k), seen)
    end
    seen[v] = nil
end

local function deep_copy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = deep_copy(x) end
    return out
end

-- The files of the fight recorder are files in earnest here: what is written is a copy (the
-- recorder goes on to change what it handed over), and it can be read again.
local TRACE_DIR = "PracticeArena/trace/"
json = {
    dump_file = function(path, tbl)
        check_json(tbl, path)
        saved[#saved + 1] = path
        saved_tables[path] = path:sub(1, #TRACE_DIR) == TRACE_DIR and deep_copy(tbl) or tbl
        return true
    end,
    load_file = function(path)
        if path:sub(1, #TRACE_DIR) == TRACE_DIR then return deep_copy(saved_tables[path]) end
        return nil
    end,
}
log = {
    info = function(s) logs[#logs + 1] = s end,
    error = function(s) logs[#logs + 1] = "LOGERROR " .. s end,
}

local click = false
imgui = {
    tree_node = function() return true end,
    tree_pop = function() end,
    text = function(s) assert(type(s) == "string", "imgui.text needs a string") end,
    same_line = function() end,
    button = function(label) assert(type(label) == "string"); return click end,
    checkbox = function(label, v) assert(type(v) == "boolean", "checkbox value must be boolean"); return false, v end,
    slider_int = function(label, v) assert(type(v) == "number"); return false, v end,
    input_text = function(label, v) return false, v end,
    slider_float = function(label, v) assert(type(v) == "number"); return false, v end,
    combo = function(label, sel, values) assert(type(sel) == "number" and type(values) == "table"); return false, sel end,
    get_display_size = function() return { x = 2560, y = 1440 } end,
}

fs = { glob = function(filter, modifier) return {} end }

local notes_drawn = 0
draw = {
    world_to_screen = function(v) assert(type(v.x) == "number"); return { x = 1, y = 2 } end,
    line = function(x1, y1, x2, y2, c) assert(type(x1) == "number" and type(c) == "number") end,
    -- (draw.log: a list, while a test wants to see what is drawn)
    text = function(t, x, y, c)
        assert(type(t) == "string" and type(x) == "number" and type(c) == "number")
        notes_drawn = notes_drawn + 1
        if draw.log then draw.log[#draw.log + 1] = { t = t, x = x, y = y, c = c } end
    end,
    filled_rect = function(x, y, w, h, c)
        assert(type(x) == "number" and type(h) == "number" and type(c) == "number")
        if draw.log then draw.log[#draw.log + 1] = { x = x, y = y, w = w, h = h, c = c } end
    end,
}

local cb = { frame = {}, ui = {}, update = {}, reset = {}, save = {} }
re = {
    on_frame = function(f) cb.frame[#cb.frame + 1] = f end,
    on_draw_ui = function(f) cb.ui[#cb.ui + 1] = f end,
    on_pre_application_entry = function(name, f)
        assert(name == "UpdateBehavior")
        cb.update[#cb.update + 1] = f
    end,
    on_script_reset = function(f) cb.reset[#cb.reset + 1] = f end,
    on_config_save = function(f) cb.save[#cb.save + 1] = f end,
}
local key_down = false
reframework = { is_key_down = function(_, vk) return key_down end }

local function run(list) for _, f in ipairs(list) do f() end end

-- From here on a misspelt name must fail loudly instead of becoming a global.
setmetatable(_G, {
    __newindex = function(_, k) error("script writes the global '" .. tostring(k) .. "'", 2) end,
    __index = function(_, k) error("script reads the undefined global '" .. tostring(k) .. "'", 2) end,
})

dofile(AUTORUN .. "/practice_arena.lua")

run(cb.ui)                -- idle draw
for _ = 1, 30 do run(cb.update); run(cb.frame) end

-- The game spawns the quest monster: the watcher must learn from it.
do
    local spawn = require("practice_arena.spawn")
    assert(spawn.hook_status == "watching", "spawn hook: " .. tostring(spawn.hook_status))
    local h = hooks["requestCreate"]
    assert(h, "requestCreate was not hooked")
    assert(hooks["createMainTargetContext"] and hooks["requestChangeLayout"], "light hooks missing")
    assert(spawn.boss_template == nil)
    local rep0 = spawn.request(13, {})
    assert(rep0.refused, "on a map without known spawn values a request must be refused")
    -- in the arena the request data is put together from known values
    local real_stage = RET.get_CurrentStage
    RET.get_CurrentStage = function() return 2 end       -- "ST401" in this harness
    assert(spawn.status_text():find("experimental", 1, true), "status: " .. spawn.status_text())
    local repb = spawn.request(7, {})
    assert(repb.ok and repb.built == true, "built request failed: " .. tostring(repb.refused or repb.error))
    local t0 = spawn.boss_template
    assert(t0 and t0.built and t0.sub == 1 and t0.sync == 1 and t0.ctx_id == 1572865 and t0.stage == "ST401")
    assert(t0.entry.difficulty_from == "the monster on the map" and t0.entry.transform_from == "the monster on the map")
    assert(#t0.entry.set >= 15, "too few values were set: " .. #t0.entry.set)
    check_json(t0.entry, "built template")
    -- no monster on the map: difficulty and transform come from the saved values
    local enemy = require("practice_arena.enemy")
    local real_bosses = enemy.bosses
    enemy.bosses = function() return {} end
    spawn.boss_template = nil
    local okb, whyb = spawn.build_template()
    assert(okb, "build without a monster failed: " .. tostring(whyb))
    assert(spawn.boss_template.entry.difficulty_from == "saved values" and spawn.boss_template.entry.transform_from == "new")
    enemy.bosses = real_bosses
    -- switched off: refused again
    spawn.boss_template = nil
    spawn.allow_build = false
    assert(spawn.request(7, {}).refused, "building must be refused when switched off")
    spawn.allow_build = true
    RET.get_CurrentStage = real_stage
    local mgr = sdk.get_managed_singleton("app.EnemyManager")
    local res = h.pre({ [1] = 0, [2] = mgr, [3] = 0, [4] = -77, [5] = mock("createarg"), [6] = 2, [7] = 0, [8] = mock("cb") })
    assert(res == sdk.PreHookResult.CALL_ORIGINAL)
    assert(hooks["requestChangeLayout"].pre({ 0, mgr, 1, 9, 0 }) == sdk.PreHookResult.CALL_ORIGINAL)
    -- a call with an unexpected layout must be ignored, not crash
    assert(h.pre({ [1] = 0, [2] = mock("other"), [3] = 0, [4] = 1, [5] = 5, [6] = 0, [7] = 0, [8] = 0 }) == 0)
    run(cb.update)
    local t = spawn.boss_template
    assert(t and t.ctx_id == -77 and t.sub == 0 and t.sync == 2, "template not learned")
    assert(t.enum == "EM0001_00_0", "template monster is " .. tostring(t.enum))
    assert(#spawn.captures == 1 and spawn.captures[1].has_callback == true and spawn.captures[1].has_parent == false)
    check_json(spawn.captures, "captures")
    local rep = spawn.request(7, { pos = { x = 1, y = 2, z = 3 } })
    assert(rep.ok and not rep.refused, "request failed: " .. tostring(rep.error or rep.refused))
    for _, s in ipairs(rep.steps) do assert(s.ok, "spawn step failed: " .. s.name .. ": " .. tostring(s.note)) end
    assert(#rep.steps == 3, "expected 3 steps, got " .. #rep.steps)
    check_json(rep, "spawn report")
    local done_ok
    local clamped = 0
    local job = spawn.make_replace_job(7, { tag = "harness", distance = 18,
        ground_y = function() return 7.5 end, on_done = function(ok) done_ok = ok end,
        clamp = function(pos) clamped = clamped + 1; pos.x = pos.x + 1; return true end })
    for _ = 1, 5000 do if job() == nil then break end end
    assert(done_ok == true, "replace job did not finish with a monster")
    assert(clamped >= 2, "the spawn point was not checked against the arena's edge")

    -- Variant: normal / tempered / arch-tempered. Here the game's values are NONE 16,
    -- NORMAL 17, KING 18, and the quest's monster (so the spawn data too) is KING.
    assert(enemy.tier_value("KING") == 18 and enemy.tier_value("BOGUS") == nil and enemy.tier_value(nil) == nil)
    assert(select(2, enemy.tier_name(17)) == "tempered" and enemy.tier_name(99) == nil)
    assert(spawn.tier_index("same") == 1 and spawn.tier_index("KING") == 4 and spawn.tier_index("x") == nil)
    assert(#spawn.tier_labels == #spawn.TIERS)
    LEGEND[spawn.boss_template.arg] = 18
    world.tier = 18
    local same = spawn.request(7, { tier = "same" })
    assert(same.ok and same.tier == 18 and same.tier_key == "KING" and same.tier_asked == nil,
        "an unchanged request must stay arch-tempered, it says " .. tostring(same.tier))
    assert(#same.steps == 2, "an unchanged request has no variant step")
    local plain = spawn.request(7, { tier = "NONE" })
    assert(plain.ok and plain.tier == 16 and plain.tier_key == "NONE" and plain.tier_asked == "NONE",
        "normal variant: the request says " .. tostring(plain.tier))
    assert(#plain.steps == 3 and plain.steps[3].name == "variant" and plain.steps[3].ok)
    assert(world.tier == 16, "the request the game got must say NONE, it said " .. tostring(world.tier))
    -- ... on a copy: the spawn data itself still says what the quest's monster is
    assert(spawn.request(7, {}).tier == 18 and world.tier == 18, "a variant request changed the spawn data")
    local asked = world.requests
    local bogus = spawn.request(7, { tier = "BOGUS" })
    assert(bogus.refused and not bogus.ok and world.requests == asked, "an unknown variant must not reach the game")
    check_json(plain, "variant request")
    -- the job: asks for the tempered one, and reports what the monster itself says it is
    local tier_done
    local tier_job = spawn.make_replace_job(7, { tag = "harness_tier", tier = "NORMAL",
        on_done = function(ok) tier_done = ok end })
    for _ = 1, 5000 do if tier_job() == nil then break end end
    assert(tier_done == true, "the variant job did not finish with a monster")
    local trep = saved_tables["PracticeArena/spawn_harness_tier.json"]
    assert(trep and trep.request.tier_asked == "NORMAL" and trep.request.tier == 17)
    local about = trep.appeared.about
    assert(about and about.tier == 17 and about.tier_key == "NORMAL" and about.tier_word == "tempered",
        "the new monster must say it is tempered, it says " .. tostring(about and about.tier_key))
    assert(about.rank_id == "d5a2b305-4244-4e85-b0b1b2b3b4b5b6b7", "difficulty row: " .. tostring(about.rank_id))
    assert(about.role == 0 and about.hard == false)
    assert(about.random and #about.random == 3 and about.random[2] == 2 and about.random[3] == -1, "the steps its strength floated by")
    local str = about.strength
    assert(str and str.health == 3.5 and str.attack == 7 and str.grade == 2 and str.reward_rank == 10 and str.row == 5,
        "strength was not read")
    assert(not trep.tier_mismatch and trep.message:find(", tempered)", 1, true), "message: " .. tostring(trep.message))
    local line = enemy.about_text(about)
    assert(line:find("variant: tempered", 1, true) and line:find("health rate 3.50, attack rate 7.00", 1, true)
        and line:find("grade 2", 1, true), "menu line: " .. line)
    assert(enemy.about_text(nil) == "variant: could not be read")
    assert(enemy.about({ info = { get_Context = function() error("gone") end } }) == nil, "an unreadable monster gives nil")
    -- the game does not do as asked: that must be said, not hidden
    world.obey, world.tier = false, 18
    local warned_before = 0
    for _, l in ipairs(logs) do if l:find("WARNING - asked for the NONE variant", 1, true) then warned_before = warned_before + 1 end end
    local deaf_job = spawn.make_replace_job(7, { tag = "harness_deaf", tier = "NONE" })
    for _ = 1, 5000 do if deaf_job() == nil then break end end
    local drep = saved_tables["PracticeArena/spawn_harness_deaf.json"]
    assert(drep and drep.ok and drep.tier_mismatch == true and drep.appeared.about.tier_key == "KING",
        "a monster of another variant than asked for was not reported")
    local warned = 0
    for _, l in ipairs(logs) do if l:find("WARNING - asked for the NONE variant", 1, true) then warned = warned + 1 end end
    assert(warned == warned_before + 1, "no warning in the log for the wrong variant")
    world.obey = true

    -- Strength: the rows of the game's difficulty table, found and read once.
    -- (the script has read it by itself by now, with the first monster on the map: once more, from scratch)
    assert(spawn.strength and not spawn.strength.error, "the table was not read while a monster was on the map")
    spawn.forget_strength()
    assert(spawn.strength == nil and spawn.row_by_id("d5a2b305-4244-4e85-b0b1b2b3b4b5b6b7") == nil)
    spawn.update_strength()
    local stn = spawn.strength
    assert(stn and not stn.error, "the table was not read: " .. tostring(stn and stn.error))
    assert(#stn.rows == 10 and not stn.partial and stn.table_at == "EnemyManager._Setting._Global._Difficulty2",
        "rows " .. #stn.rows .. ", table at " .. tostring(stn.table_at))
    assert(#stn.ranks == 2 and stn.ranks[1].rank == 9 and stn.ranks[2].rank == 10,
        "ranks: " .. #stn.ranks .. " first " .. tostring(stn.ranks[1] and stn.ranks[1].rank) .. " rows[1] rank "
        .. tostring(stn.rows[1].rank) .. " grade " .. tostring(stn.rows[1].grade) .. " health " .. tostring(stn.rows[1].health))
    assert(#spawn.rank_labels == 3 and spawn.rank_labels[1] == "As the quest's monster" and spawn.rank_labels[3] == "Rank 10")
    local r5 = spawn.row_by_id("d5a2b305-4244-4e85-b0b1b2b3b4b5b6b7")
    assert(r5 and r5.row == 5 and r5.rank == 10 and r5.grade == 2 and r5.health == 3.5 and r5.attack == 7, "row 5")
    -- the choices of a rank: by health, the weakest first; rows with the same numbers are one choice
    local ten = stn.ranks[2].rows
    assert(#ten == 5 and ten[1].row == 9 and ten[2].row == 4 and ten[3] == r5 and ten[5].row == 7,
        "choices of rank 10: " .. #ten .. ", first row " .. tostring(ten[1] and ten[1].row))
    local gi, ri = spawn.place_of(r5)
    assert(gi == 2 and ri == 3 and stn.ranks[2].labels[3] == "health 3.50   attack 7.00   grade 2   (row 5)",
        "row 5 in the menu: " .. tostring(stn.ranks[2].labels[3]))
    local r8 = spawn.row_by_id("d5a2b308-4244-4e85-b0b1b2b3b4b5b6b7")
    local gi8, ri8 = spawn.place_of(r8)
    assert(r8 and r8.rep == r5 and gi8 == 2 and ri8 == 3, "a row with the numbers of another one is that choice")
    assert(spawn.nearest_in(2, 3.6) == r5 and spawn.nearest_in(2, 99).row == 7 and spawn.nearest_in(2, nil).row == 9
        and spawn.nearest_in(7, 1) == nil, "the choice nearest in health")
    local tfile = saved_tables["PracticeArena/difficulty_table.json"]
    assert(tfile and #tfile.rows == 10 and tfile.rows[8].id == "d5a2b307-4244-4e85-b0b1b2b3b4b5b6b7"
        and tfile.rows[9].same_as == 5 and tfile.rows[8].same_as == nil, "the table's file")
    assert(stn.random_rates and #stn.random_rates == 1 and stn.random_rates[1][1] == 0.92 and stn.random_rates[1][4] == 1.0
        and stn.random_rates[1][7] == 1.08 and stn.random_probs == nil and tfile.random_rates == stn.random_rates,
        "the steps a monster's strength floats by")
    -- a request for another row: on a copy, read back, and only rows that were read
    RANKID[spawn.boss_template.arg] = guid_for(5)
    world.row = 5
    assert(spawn.template_row() == r5, "the row of the quest's monster")
    local strong = spawn.request(7, { row = 7 })
    assert(strong.ok and strong.row_asked == 7 and strong.row_id == "d5a2b307-4244-4e85-b0b1b2b3b4b5b6b7" and world.row == 7,
        "strength: the game got row " .. tostring(world.row) .. " " .. tostring(strong.refused))
    assert(strong.steps[#strong.steps].name == "strength" and strong.steps[#strong.steps].ok)
    assert(spawn.request(7, {}).row_asked == nil and world.row == 5, "a strength request changed the spawn data")
    asked = world.requests
    assert(spawn.request(7, { row = 99 }).refused and world.requests == asked, "a row that was not read must not be asked for")
    assert(spawn.tier_for("KING") == 18, "variant value: " .. tostring(spawn.tier_for("KING")))
    assert(spawn.tier_for("same") == nil, "spawn data learned from the game: its variant is not known here")
    for k in pairs(spawn.unit_hp) do spawn.unit_hp[k] = nil end
    assert(spawn.estimate_hp(7, 18, 3.5) == nil, "no estimate before one of its kind was seen")
    -- the job: stronger row, half again the health on top; the game takes the health back once
    world.health_model, world.stable, world.reset_in = true, true, 6
    local strong_done
    local strong_job = spawn.make_replace_job(7, { tag = "harness_strong", tier = "KING", row = 6, health = 1.5,
        on_done = function(ok) strong_done = ok end })
    for _ = 1, 5000 do if strong_job() == nil then break end end
    local srep = saved_tables["PracticeArena/spawn_harness_strong.json"]
    assert(strong_done == true and srep and srep.request.row_asked == 6 and srep.appeared.about.strength.row == 6
        and srep.appeared.about.strength.health == 4 and not srep.row_mismatch, "the job did not ask for row 6")
    local sc = srep.appeared.scaled
    assert(sc and sc.k == 1.5 and sc.from == 200 and sc.to == 300, "health multiplier: " .. tostring(sc and sc.to))
    assert(sc.again == 1 and world.max_hp == 300 and world.reset_in == nil,
        "health taken back by the game must be set again, once: " .. tostring(sc.again) .. " / " .. tostring(world.max_hp))
    assert(world.hp == 150, "half health must stay half health, got " .. tostring(world.hp))
    assert(srep.message:find("(HP 300, arch-tempered)", 1, true), "message: " .. tostring(srep.message))
    -- what one of its kind had per 1.0 of health rate (before the multiplier): for the menu's estimate
    assert(spawn.unit_hp["7:18"] == 50 and spawn.estimate_hp(7, 18, 3.5) == 175 and spawn.estimate_hp(7, 17, 3.5) == nil)
    assert(saved_tables["PracticeArena/strength_seen.json"]["7:18"] == 50, "what was seen must be kept for the next session")
    local with_hp = spawn.labels_for(2, 7, 18, 2)
    assert(with_hp and #with_hp == 5 and with_hp[3] == "health 3.50   attack 7.00   grade 2   -> about 350 HP   (row 5)"
        and spawn.labels_for(2, 7, 17, 2)[3] == stn.ranks[2].labels[3] and spawn.labels_for(9, 7, 18, 1) == nil,
        "the menu's labels with health: " .. tostring(with_hp and with_hp[3]))
    world.health_model, world.stable, world.items, world.max_hp, world.hp = nil, nil, nil, nil, nil
    -- The strength may float: the request carries the range (0..3), on a copy.
    local fl = spawn.request(7, { float = 3 })
    assert(fl.ok and fl.float == 3 and fl.steps[#fl.steps].name == "float" and fl.steps[#fl.steps].ok and world.float == 3,
        "float: the game got range " .. tostring(world.float))
    assert(spawn.request(7, { float = 9 }).float == 3 and world.float == 3, "the range must stay within the game's four draws")
    assert(spawn.request(7, { float = 0 }).float == nil and world.float == nil and spawn.request(7, {}).float == nil,
        "no float asked for: the request is left as it is")
    assert(#spawn.FLOATS == 4)
    -- the job: a monster whose health was drawn says how it was drawn, and is not taken for what
    -- one of its kind "has" (unit_hp stays at 50 a unit; row 6 = health rate 4, so 200 is the usual)
    local float_job = spawn.make_replace_job(7, { tag = "harness_float", tier = "KING", row = 6, float = 2 })
    for _ = 1, 5000 do if float_job() == nil then break end end
    local frep = saved_tables["PracticeArena/spawn_harness_float.json"]
    assert(frep and frep.ok and frep.request.float == 2 and frep.appeared.max_hp == 212, "the job did not ask for a float")
    local fa = frep.appeared.float
    assert(fa and fa.range == 2 and fa.usual == 200 and math.abs(fa.ratio - 1.06) < 1e-9, "what was drawn: " .. tostring(fa and fa.ratio))
    assert(spawn.unit_hp["7:18"] == 50 and saved_tables["PracticeArena/strength_seen.json"]["7:18"] == 50,
        "a monster whose health was drawn must not change what one of its kind has: " .. tostring(spawn.unit_hp["7:18"]))
    world.float = nil
    -- no multiplier: health is left alone
    local plain_job = spawn.make_replace_job(7, { tag = "harness_plainhp", health = 1 })
    for _ = 1, 5000 do if plain_job() == nil then break end end
    assert(saved_tables["PracticeArena/spawn_harness_plainhp.json"].appeared.scaled == nil)
    -- the game makes another row than asked for: said, not hidden
    world.obey = false
    local row_job = spawn.make_replace_job(7, { tag = "harness_row", row = 2 })
    for _ = 1, 5000 do if row_job() == nil then break end end
    local rrep = saved_tables["PracticeArena/spawn_harness_row.json"]
    assert(rrep and rrep.ok and rrep.row_mismatch == true, "another row than asked for was not reported")
    world.obey = true

    -- A monster the game does not bring to this map (Zoh Shia in the arena, 2026-12-23): the game
    -- takes the request and nothing ever appears. The job must give up soon, say so, remember it,
    -- and hand back what it removed so that it can be brought back.
    do
        local logs_before = #logs
        local real_wait = spawn.WAIT_SECONDS
        spawn.WAIT_SECONDS = 0.05
        world.stable, world.no_show = true, true
        if not spawn.list then spawn.build_list() end
        local done, got = nil, nil
        local gone_job, ctl = spawn.make_replace_job(13, { tag = "harness_noshow", stage = "ST401", label = "Monster Seven",
            on_done = function(ok, out) done, got = ok, out end })
        assert(type(ctl) == "table" and not ctl.waiting() and not ctl.given_up())
        local steps = 0
        for _ = 1, 3000000 do
            steps = steps + 1
            if gone_job() == nil then break end
        end
        assert(done == false and got and got.no_show and not got.cancelled, "a monster that never comes: " .. tostring(done))
        assert(got.message:find("Monster Seven did not appear within 0 s", 1, true), got.message)
        assert(got.restore and got.restore.em_id ~= nil and got.restore.tier == "KING" and got.restore.row == world.row,
            "what was removed must be handed back: " .. tostring(got.restore and got.restore.tier))
        assert(spawn.last_result and spawn.last_result.ok == false and spawn.last_result.text:find("^FAILED %- "))
        assert(saved_tables["PracticeArena/spawn_failed.json"]["ST401:" .. got.em] == true, "it must be remembered")
        local marked = 0
        for i, label in ipairs(spawn.list_labels("ST401")) do
            if label:find("(did not appear on this map)", 1, true) then
                marked = marked + 1
                assert(spawn.list[i].enum == got.em)
            end
        end
        assert(marked == 1 and not spawn.list_labels("ST999")[1]:find("did not appear"), "the mark in the list: " .. marked)
        -- asked for something else while that one is being waited for: the waiting is given up
        done, got = nil, nil
        local wait_job, wctl = spawn.make_replace_job(13, { tag = "harness_cancel", stage = "ST401",
            on_done = function(ok, out) done, got = ok, out end })
        spawn.WAIT_SECONDS = 600
        for _ = 1, 100000 do
            if wctl.waiting() then break end
            assert(wait_job() ~= nil, "it ended before it waited")
        end
        assert(wctl.waiting() and done == nil)
        wctl.cancel("another monster was asked for")
        assert(not wctl.waiting() and wctl.given_up())
        assert(wait_job() == nil and done == false and got.cancelled and not got.no_show
            and got.message:find("given up: another monster was asked for", 1, true), "giving the waiting up")
        -- the quest puts its own monster there instead: that is not the monster that was asked for
        spawn.WAIT_SECONDS = 600
        world.no_show, world.own = nil, true
        done, got = nil, nil
        local own_job = spawn.make_replace_job(7, { tag = "harness_own", stage = "ST401",
            on_done = function(ok, out) done, got = ok, out end })
        for _ = 1, 100000 do if own_job() == nil then break end end
        assert(done == false and got.other == "EM0001_00_0" and got.message:find("but the game brought EM0001_00_0 instead", 1, true),
            "another monster than asked for: " .. tostring(got and got.message))
        -- and when it does come after all, the mark goes
        world.own = nil
        done = nil
        local back_job = spawn.make_replace_job(13, { tag = "harness_back", stage = "ST401", on_done = function(ok) done = ok end })
        for _ = 1, 100000 do if back_job() == nil then break end end
        assert(done == true and saved_tables["PracticeArena/spawn_failed.json"]["ST401:EM0001_00_0"] == nil
            and not table.concat(spawn.list_labels("ST401"), "|"):find("did not appear"), "the mark must go when it appears")
        spawn.WAIT_SECONDS = real_wait
        world.stable, world.items = nil, nil
        -- (these requests were meant to fail: not what the run counts as a failure)
        for i = logs_before + 1, #logs do logs[i] = logs[i]:gsub("spawn FAILED:", "spawn failed, as the test wants:") end
    end
    -- the table itself is not found: only rows that are known to exist are read, without numbers
    world.no_table = true
    spawn.forget_strength()
    spawn.update_strength()
    stn = spawn.strength
    assert(stn and not stn.error and stn.partial and stn.table_at == nil and #stn.rows == world.row + 1
        and stn.rows[1].health == nil and stn.rows[1].rank == 9 and stn.note, "partial table: " .. tostring(stn and #stn.rows))
    assert(stn.ranks[1].labels[1] == "grade 1   (row 0)", "label without numbers: " .. tostring(stn.ranks[1].labels[1]))
    world.no_table = nil
    -- row numbers that do not read back as themselves: nothing is ever asked for by number
    world.bad_index = 0
    spawn.forget_strength()
    asked = world.requests
    for _ = 1, 6 do spawn.update_strength() end
    assert(spawn.strength and spawn.strength.error and #spawn.strength.rows == 0, "a table that cannot be trusted was used")
    assert(spawn.request(7, { row = 3 }).refused and world.requests == asked)
    world.bad_index = 1                   -- (row 0 reads back right, the others do not)
    spawn.forget_strength()
    for _ = 1, 6 do spawn.update_strength() end
    assert(spawn.strength.error and #spawn.strength.rows == 0, "a table with one right row number was trusted")
    world.bad_index = nil
    spawn.forget_strength()
    spawn.update_strength()
    assert(spawn.strength and #spawn.strength.rows == 10)
    logs[#logs + 1] = "harness: spawn watcher + replace job ok"
end

-- The outline of the arena's real floor.
do
    local bounds = require("practice_arena.bounds")
    local b = bounds.get("ST401")
    assert(b and #b.points > 20, "no outline for ST401")
    assert(bounds.get("ST999") == nil)
    local cx, cz = b.center.x, b.center.z
    assert(bounds.inside(b, cx, cz) and not bounds.inside(b, cx + 500, cz))
    local x, z, moved = bounds.clamp(b, cx + 500, cz, 8)
    assert(moved and bounds.inside(b, x, z), "a far point must be brought inside")
    assert(bounds.edge_distance(b, x, z) >= 7.9 and x > cx + 10, "clamped point: wrong distance from the edge")
    local x2, z2, moved2 = bounds.clamp(b, cx, cz, 8)
    assert(not moved2 and x2 == cx and z2 == cz, "a point inside must stay")
    -- the monsters of the first in-game test appeared at their own start points, far outside
    assert(not bounds.inside(b, -367.97, 170.36) and bounds.inside(b, -266.66, 176.63))
    -- The line is drawn around the ground monsters have fought on (tools/make_bounds_from_fights.py):
    -- a slope south-west of the middle, which the terrain scan called floor and where no monster
    -- ever went, is outside it; ground to the north, where they do fight, is inside; so is not
    -- the spot in the east where monsters only waited for the fight
    assert(not bounds.inside(b, -340.0, 110.0) and bounds.inside(b, -290.0, 195.0) and not bounds.inside(b, -190.0, 143.0),
        "the outline is of where monsters fight")

    -- from a grid of cells to an outline: an L-shaped room with a pillar in it, plus a stray cell
    local n = 12
    local cells = {}
    local function put(i, j) cells[j * n + i] = true end
    for j = 2, 9 do for i = 2, 5 do put(i, j) end end       -- upright bar of the L, 4 x 8 cells
    for j = 2, 4 do for i = 6, 9 do put(i, j) end end       -- foot of the L, 4 x 3 cells
    cells[5 * n + 3] = nil                                  -- a pillar: must be closed
    put(11, 11)                                             -- a stray cell far away: must be ignored
    local pts = bounds.outline_from_cells(cells, n, 3 * n + 3, function(ci, cj) return ci * 2.0, cj * 2.0 end, 0.5)
    assert(pts and #pts == 6, "L-shape: expected 6 corners, got " .. tostring(pts and #pts))
    local shape = { center = { x = 7, z = 7 }, points = pts }
    local sum = 0
    for k = 1, #pts do
        local p, q = pts[k], pts[k % #pts + 1]
        sum = sum + p.x * q.z - q.x * p.z
    end
    assert(math.abs(math.abs(sum) / 2 - (32 + 12) * 4) < 1e-6, "L-shape area is wrong: " .. math.abs(sum) / 2)
    assert(bounds.inside(shape, 7, 11) and bounds.inside(shape, 17, 7) and not bounds.inside(shape, 17, 15))
    assert(bounds.outline_from_cells(cells, n, 0, function(ci, cj) return ci, cj end) == nil, "start outside must give nil")

    -- measuring in the game: the game says "inside" for a 60 m x 40 m box around (10, 20)
    local area = require("practice_arena.area")
    RET.isInIndividualArea = function(_, holder, p, flag)
        return (not flag) and math.abs(p.x - 10) <= 30 and math.abs(p.z - 20) <= 20
    end
    RET.isInEmSaftyZonePosition = function() return true end   -- "everywhere": not a usable answer
    local got
    local job = area.make_scan_job({ tag = "harness", stage = "ST401", holder = mock("holder"),
        center = { x = 10, y = 5, z = 20 }, monster = { x = 12, z = 22 }, radius = 60, step = 2,
        on_done = function(outline) got = outline end })
    for _ = 1, 500 do if job() == nil then break end end
    assert(got and area.last.chosen == "individual", "measurement not used: " .. tostring(area.last and area.last.counts))
    local sx, sz = 0, 0
    for _, p in ipairs(got.points) do sx, sz = math.max(sx, math.abs(p.x - 10)), math.max(sz, math.abs(p.z - 20)) end
    assert(#got.points == 4 and math.abs(sx - 31) < 1e-6 and math.abs(sz - 21) < 1e-6,
        "measured outline is wrong: " .. #got.points .. " points, " .. sx .. " x " .. sz)
    assert(bounds.set_measured("ST401", got) and bounds.is_measured("ST401"))
    assert(bounds.get("ST401") == got and bounds.inside(bounds.get("ST401"), 30, 30))
    -- an answer that leaves the known arena floor outside (a monster's small territory...) is not used
    got = "unset"
    job = area.make_scan_job({ tag = "harness2", stage = "ST401", holder = mock("holder"),
        center = { x = 10, y = 5, z = 20 }, radius = 60, step = 2, must_cover = bounds.core_points("ST401"),
        on_done = function(outline) got = outline end })
    for _ = 1, 500 do if job() == nil then break end end
    assert(got == nil and area.last.chosen == nil, "an answer that misses the arena floor must be rejected")
    assert(#bounds.core_points("ST401") > 20)
    bounds.forget_measured("ST401")
    assert(not bounds.is_measured("ST401") and bounds.get("ST401") == b, "the built-in outline must come back")
    RET.isInIndividualArea, RET.isInEmSaftyZonePosition = nil, nil
    logs[#logs + 1] = "harness: bounds ok"
end

-- Faint guard: a killing hit is trimmed to "health - 1", then the hunter is refilled.
do
    local revive = require("practice_arena.revive")
    local player = require("practice_arena.player")
    assert(revive.hook_status == "watching", "faint guard hook: " .. tostring(revive.hook_status))
    local h = hooks["update(System.Single, System.Boolean)"]
    assert(h, "cHunterHealth.update was not hooked")
    local function fake_health(address, hp0)
        local hp = hp0
        local fields = { _RequestedTotalDamage = 0, _RequestedTotalDamageNoDie = 0, _RequestedTotalRedDamage = 0 }
        local mgr = { call = function(_, n) if n == "get_Health" then return hp end end }
        local obj = { __addr = address, fields = fields }
        function obj:get_address() return self.__addr end
        function obj:get_field(k)
            if k == "<HealthMgr>k__BackingField" then return mgr end
            return fields[k]
        end
        function obj:set_field(k, v) fields[k] = v end
        function obj:call(n) if n == "get_IsDead" then return hp <= 0 end end
        function obj:set_hp(v) hp = v end
        return obj
    end
    local mine, other = fake_health(424242, 100), fake_health(515151, 100)
    local real_health, real_heal = player.health, player.heal
    local heals = 0
    player.health = function() return mine end
    player.heal = function() heals = heals + 1; mine:set_hp(200); return true end

    local f = 30
    local function tick(n) for _ = 1, n do f = f + 1; revive.update(f) end end
    -- off: nothing is read or changed
    revive.enabled = false
    revive.update(f)
    mine.fields._RequestedTotalDamage = 250
    assert(h.pre({ 0, mine }) == sdk.PreHookResult.CALL_ORIGINAL)
    assert(mine.fields._RequestedTotalDamage == 250 and #revive.samples == 0, "guard must do nothing while off")
    -- on, survivable hit: recorded, not changed
    revive.enabled = true
    tick(1)
    mine.fields._RequestedTotalDamage = 30
    assert(h.pre({ 0, mine }) == sdk.PreHookResult.CALL_ORIGINAL)
    assert(mine.fields._RequestedTotalDamage == 30 and revive.count == 0, "a survivable hit must stay as it is")
    assert(#revive.samples == 1 and revive.samples[1].lethal == false)
    mine:set_hp(70)
    tick(1)
    assert(revive.samples[1].health_after == 70, "sample must record the health after the hit")
    -- another hunter is never touched
    other.fields._RequestedTotalDamage = 999
    h.pre({ 0, other })
    assert(other.fields._RequestedTotalDamage == 999, "another hunter's damage was changed")
    -- on, killing hit: trimmed so that 1 HP is left
    mine.fields._RequestedTotalDamage = 250
    h.pre({ 0, mine })
    assert(mine.fields._RequestedTotalDamage == 69, "killing hit not trimmed: " .. tostring(mine.fields._RequestedTotalDamage))
    mine:set_hp(1)
    tick(1)
    assert(revive.count == 1 and revive.last.damage == 250 and revive.flash > 0, "killing hit not counted")
    -- a second hit before the refill: trimmed to nothing, still one "death"
    mine.fields._RequestedTotalDamage = 40
    h.pre({ 0, mine })
    assert(mine.fields._RequestedTotalDamage == 0)
    tick(40)
    assert(revive.count == 1 and heals == 1, "expected one death and one refill, got " .. revive.count .. "/" .. heals)
    -- the next killing hit counts again
    mine.fields._RequestedTotalDamage = 500
    h.pre({ 0, mine })
    tick(40)
    assert(revive.count == 2 and heals == 2)
    -- a death that got through is noticed
    mine:set_hp(0)
    tick(12)
    assert(revive.died_anyway == 1, "a faint that got through must be noticed")
    mine:set_hp(200)
    tick(12)
    assert(type(revive.status_text()) == "string")
    check_json(revive.describe(), "revive.json")
    -- a broken object must not raise out of the hook
    assert(h.pre({ 0, { __addr = 424242, get_field = function() error("boom") end } }) == 0)
    assert(revive.hook_error ~= nil, "hook error not recorded")
    revive.hook_error = nil
    player.health, player.heal = real_health, real_heal
    revive.enabled = false
    logs[#logs + 1] = "harness: faint guard ok"
end

-- Move reader: learns when a move reaches the hunter, then counts down to it.
do
    local moves = require("practice_arena.moves")
    local util = require("practice_arena.util")
    local player = require("practice_arena.player")
    local enemy = require("practice_arena.enemy")
    local real = { clock = util.clock, chars = enemy.characters, character = player.character,
        object = player.game_object, position = player.position, label_of = moves.label_of }
    moves.label_of = function(id) return "Monster " .. tostring(id) end
    -- (the tests below reach into the reader and change what it knows by hand: a recording of
    -- that could not be played back. The fight that is recorded comes at the end.)
    require("practice_arena.trace").stop("harness: the move reader tests begin")
    -- (the game's own animation data has tests of its own further down: off until then)
    moves.use_table = false
    local clock = 500.0
    util.clock = function() return clock end

    local function struct(a, b, ka, kb)
        return { get_field = function(_, k)
            if k == (ka or "_Category") then return a end
            if k == (kb or "_Index") then return b end
        end }
    end
    local st = { cat = 2, idx = 7, ncat = -1, nidx = -1, bank = 1, mot = 100, frame = 0, step = 1, dead = false }
    local ctrl = { get_field = function(_, k)
        if k == "_CurrentActionID" then return struct(st.cat, st.idx) end
        if k == "_NextActionID" then return struct(st.ncat, st.nidx) end
    end }
    local layer = {
        get_MotionBankID = function() return st.bank end,
        get_MotionID = function() return st.mot end,
        get_Frame = function() return st.frame end,
    }
    local names = { [5] = "app.cEm0099_00ActTailSwing", [6] = "cEm0099ActBite", [7] = "cEm0099ActWalk" }
    local dict = {
        getActionCategory = function() return 2 end,
        get_field = function(_, k)
            if k ~= "_ActionID" then return nil end
            return { get_field = function() return { get_DataArray = function()
                return { get_Item = function(_, i) return { get_field = function() return names[i] end } end }
            end } end }
        end,
    }
    local char = { __addr = 700700 }
    function char:get_address() return self.__addr end
    function char:get_Valid() return true end
    function char:get_BaseActionController() return ctrl end
    function char:get_MotionComponent() return { getLayer = function() return layer end } end
    function char:get_CharaParamHolder()
        return { get_ActionDictionary = function() return { get_field = function() return dict end } end }
    end
    -- the monster stands at the origin and looks along +z, except in two moves:
    --   13 "lunge": it runs forward, 0.2 m per frame, a ball 2 m ahead of it all the way
    --   14 "stab":  it turns toward where the hunter stood when the move began (frames 1..30),
    --               then a ball 3 m ahead of it is on during frames 40..50
    -- and it has a hurtbox and a ball that, in move 12, sweeps from its left to its right
    -- during frames 40..60; in move 15 ("snap") a small ball crosses 12 m in front of it in ten
    -- frames (30..40): much further between two samples of a recording than it is wide
    local function pose()
        if st.idx == 13 then return 0, st.frame * 0.2, 0 end
        if st.idx == 14 then return 0, 0, (st.aim or 0) * math.min(st.frame, 30) / 30 end
        return 0, 0, 0
    end
    function char:get_Pos()
        local x, z = pose()
        return vec(x, 0, z)
    end
    function char:get_AxisZ()
        local _, _, yaw = pose()
        return vec(math.sin(yaw), 0, math.cos(yaw))
    end
    local function user_data(name)
        return { get_type_definition = function() return { get_full_name = function() return name end } end }
    end
    -- as in the real game: a collidable's own user data does not say "attack"; its request set does
    -- ... its Enabled flag is always on and its set never looks registered: the attack is live in
    -- the frames in which the monster asks its collider switcher for it (activateAttack)
    local sweep_ball = {
        __addr = 700910, get_address = function(self) return self.__addr end,
        get_Enabled = function() return true end,
        get_UserData = function() return user_data("via.physics.RequestSetColliderUserData") end,
        get_TransformedShape = function()
            return {
                get_type_definition = function() return { get_name = function() return "SphereShape" end } end,
                get_Center = function() return vec(-3 + (st.frame - 40) * 0.3, 1.0, 3) end,
                get_Radius = function() return 1.0 end,
            }
        end,
    }
    local function ball(addr, centre, radius)
        return {
            __addr = addr, get_address = function(self) return self.__addr end,
            get_Enabled = function() return true end,
            get_UserData = function() return user_data("via.physics.RequestSetColliderUserData") end,
            get_TransformedShape = function()
                return {
                    get_type_definition = function() return { get_name = function() return "SphereShape" end } end,
                    get_Center = centre,
                    get_Radius = function() return radius or 1.0 end,
                }
            end,
        }
    end
    local lunge_ball = ball(700920, function()
        local x, z = pose()
        return vec(x, 1.0, z + 2)
    end)
    local stab_ball = ball(700930, function()
        local x, z, yaw = pose()
        return vec(x + 3 * math.sin(yaw), 1.0, z + 3 * math.cos(yaw))
    end)
    local snap_ball = ball(700940, function() return vec(-6 + (st.frame - 30) * 1.2, 1.0, 4) end, 0.4)
    -- move 20 ("jab") strikes on its right in animation 970 and on its left in animation 971
    local jab_ball = ball(700950, function() return vec(st.mot == 971 and -4 or 4, 1.0, 3) end)
    local attack_balls = { sweep_ball, lunge_ball, stab_ball, snap_ball, jab_ball }
    -- move 53 ("belly"): the monster rears up - its hitbox, live from then on, brushes whoever stands
    -- at (0, 0, 3) -, holds it high, and slams it down on that spot. (Move 54 does the same with
    -- the hitbox off in between: two attacks. Move 55, animation 996, comes down a sixth of a
    -- second after the brush.)
    attack_balls[6] = ball(700960, function()
        if st.mot == 998 then return vec(0, 1.0, 3) end -- (move 56: a wind-up, animation 997, then this strike)
        if st.frame <= 40 then return vec(0, 1.0, 4.3) end
        if st.frame < (st.mot == 996 and 51 or 80) then return vec(0, 6.0, 4.3) end
        return vec(0, 1.0, 3)
    end)
    local hurtbox = { get_Enabled = function() return true end,
        get_UserData = function() return user_data("app.col_user_data.ShapeParamEm0156") end }
    function char:get_RequestSetCollider()
        return {
            getRequestSetGroupsCount = function() return 1 end,
            getNumRequestSetsFromIndex = function() return 7 end,
            getNumCollidablesFromIndex = function() return 1 end,
            getCollidableFromIndex = function(_, g, set) return set == 0 and hurtbox or attack_balls[set] end,
            getRequestSetUserDataFromIndex = function(_, g, set)
                return user_data(set == 0 and "app.col_user_data.DamageParamEm" or "app.col_user_data.AttackParamEm")
            end,
            isRegisteredRequestSetFromIndex = function() return false end,
            getRequestSetId = function(_, g, set) return 100 + set end, -- an id is not a place
        }
    end
    local switcher = { __addr = 700900, get_address = function(self) return self.__addr end,
        get_AttackResourceIndex = function() return 0 end,
        get_field = function(_, k)
            if k == "_AttackActivateRequest_Num" or k == "_AttackActivateRequest_NumPrev" then return 0 end
            return nil
        end }
    function char:get_ColSwitcherComponent() return switcher end
    -- the four overloads, by how their arguments start
    local activate = {}
    for _, h in ipairs(hook_lists["activateAttack"] or {}) do
        local head = {}
        for i = 1, #h.types - 4 do head[i] = h.types[i]:get_full_name():match("([%w]+)$") end
        activate[table.concat(head, ",")] = h
    end
    local sweep_flag = nil -- nil: the plain overload; true / false: the overload with a leading flag
    local hpos = vec(0, 0, 0)
    local em_obj = { __addr = 700800, get_address = function(self) return self.__addr end }
    local hst = { idx = 44 }
    local hnames = { [44] = "cWp03Idle", [10] = "cWp03OverheadSlash", [20] = "cWp03MikiriSlash", [50] = "cHunterDodge" }
    local stamina_obj = { __addr = 900400, get_address = function(self) return self.__addr end }
    local status_obj = { __addr = 900300, get_address = function(self) return self.__addr end,
        get_field = function() return stamina_obj end }
    local hunter = { __addr = 900100, get_address = function(self) return self.__addr end,
        get_WeaponType = function() return 3 end,
        get_HunterStatus = function() return status_obj end,
        get_BaseActionController = function()
            return {
                get_field = function() return struct(1, hst.idx) end,
                get_CurrentAction = function()
                    return { get_type_definition = function()
                        return { get_name = function() return hnames[hst.idx] end,
                            get_full_name = function() return hnames[hst.idx] end }
                    end }
                end,
            }
        end }
    local hunter_obj = { __addr = 900200, get_address = function(self) return self.__addr end }
    enemy.characters = function()
        return { { info = { get_Pos = function() return vec(3, 0, 4) end }, char = char, obj = em_obj,
            em_id = 99, id_name = "EM0099_00_0", dead = st.dead, angry = true } }
    end
    player.character = function() return hunter end
    player.game_object = function() return hunter_obj end
    player.position = function() return hpos end

    local f = 3000
    local function tick(n)
        for _ = 1, n do
            f = f + 1
            clock = clock + 1 / 60
            st.frame = st.frame + st.step
            if st.idx == 12 and st.frame >= 40 and st.frame <= 60 then
                if sweep_flag == nil then
                    assert(activate["UInt32"].pre({ 0, switcher, 101 }) == sdk.PreHookResult.CALL_ORIGINAL)
                else
                    activate["Boolean,UInt32,UInt32"].pre({ 0, switcher, sweep_flag and 1 or 0, 0, 101 })
                end
                -- somebody else's switcher, and a set that is not an attack of this monster
                activate["UInt32,UInt32"].pre({ 0, { __addr = 5 }, 0, 101 })
                activate["UInt32,UInt32"].pre({ 0, switcher, 0, 100 })
            end
            -- as in the game: the overload with the flag, the flag mostly off
            if st.idx == 13 and st.frame >= 1 then
                activate["Boolean,UInt32,UInt32"].pre({ 0, switcher, st.frame == 1 and 1 or 0, 0, 102 })
            end
            if st.idx == 14 and st.frame >= 40 and st.frame <= 50 then
                activate["Boolean,UInt32,UInt32"].pre({ 0, switcher, 0, 0, 103 })
            end
            if st.idx == 15 and st.frame >= 30 and st.frame <= 40 then
                activate["Boolean,UInt32,UInt32"].pre({ 0, switcher, st.frame == 30 and 1 or 0, 0, 104 })
            end
            if st.idx == 20 and (st.mot == 970 or st.mot == 971) and st.frame >= 10 and st.frame <= 20 then
                activate["Boolean,UInt32,UInt32"].pre({ 0, switcher, st.frame == 10 and 1 or 0, 0, 105 })
            end
            if ((st.idx == 53 or st.idx == 55) and st.frame >= 30 and st.frame <= 100)
                or (st.idx == 54 and ((st.frame >= 30 and st.frame <= 40) or (st.frame >= 80 and st.frame <= 100)))
                or (st.idx == 56 and st.mot == 998 and st.frame >= 10 and st.frame <= 30) then
                activate["Boolean,UInt32,UInt32"].pre({ 0, switcher, st.frame == 30 and 1 or 0, 0, 106 })
            end
            moves.update(f)
        end
    end
    local function start(idx, mot)
        st.idx, st.mot, st.frame = idx, mot, 0
        st.aim = math.atan(hpos.x, hpos.z) -- which way the hunter is, for the move that turns toward them
    end
    local function hit_from(owner)
        return { call = function(_, n)
            if n == "getActualAttackOwner" then return owner end
            if n == "get_AttackIndex" then return struct(3, 12, "_Resource", "_Index") end
        end }
    end

    local real_load = json.load_file
    json.load_file = function(path)
        if path == "PracticeArena/hitboxes_EM0099_00_0.json" then
            return { version = 3, monster = "EM0099_00_0", moves = {
                ["2/6"] = { n = 2, ok = 3, bad = 1, bursts = { { t = 1.0, dur = 0.2, ax = 0.5, az = 4 } },
                    root = "0,0,0,0,1,0;0.5,0,1,0,1,0;1,0,2,0,1,0.5",
                    samples = {
                        { t = 1.0, mkey = "1:7", mf = 60, ids = "4n", s = "0,1,3,1;0,1,3,1,1,1,3;broken;1,2;0,x,3,1" },
                        { t = 1.1, s = "" }, { t = 1.2 },
                    } },
                ["2/77"] = { n = 1, bursts = { { t = 0, dur = 1 } }, samples = { { t = 0, s = "0,1,3,1" } } },
            } }
        end
        if path ~= "PracticeArena/moves_EM0099_00_0.json" then return nil end
        return { version = 1, monster = "EM0099_00_0", moves = { ["2/6"] = { name = "Bite", starts = 9, pts = {
            { t = 0.0, mkey = "1:9", mf = 2, n = 1 },                       -- landed at the change of moves
            { t = 1.0, mkey = "1:7", mf = 60, n = 3 },                      -- the bite...
            { t = 1.1, mkey = "1:7", mf = 66, n = 1 },                      -- ...whose hitbox stayed for
            { t = 1.25, mkey = "1:7", mf = 75, n = 2 },                     -- a quarter of a second
        }, hb = { v = 2, n = 2, bursts = { { t = 1.0, dur = 0.2 } }, samples = {
            { t = 1.0, mkey = "1:7", mf = 60, shapes = { { 0, 1, 3, 1 }, { 0, 1, 3, 1, 1, 1, 3 }, { "broken" } } },
            { t = 1.1, shapes = {} },
        } } }, ["2/7"] = { name = "Walk", starts = 3, pts = {},
            -- a recording from the time when every hitbox looked "on": must be thrown away
            hb = { n = 1, bursts = { { t = 0.0, dur = 2.0 } }, samples = { { t = 0.0, shapes = { { 0, 1, 3, 1 } } } } } } } }
    end
    moves.enabled = true
    moves.set_preset(1, 0.1)
    moves.update(f)
    local h_enter = hooks["doBaseActionEnter(ace.ACTION_ID)"]
    local h_touch = hooks["evHit_DamagePreProcess(app.HitInfo)"]
    local h_dmg = hooks["evHit_Damage(app.HitInfo)"]
    assert(h_enter and h_touch and h_dmg and hooks["evHit_ShellDamagePreProcess(app.HitInfo)"], "move reader hooks missing")
    assert(moves.hooks.touch == "watching" and moves.hooks.enter == "watching")

    tick(12)                              -- walking
    json.load_file = real_load
    local bite = moves.books["EM0099_00_0"].moves["2/6"]
    assert(bite and #bite.pts == 1, "an old file must be tidied: expected 1 hit point, got " .. (bite and #bite.pts or -1))
    assert(bite.pts[1].n == 3 and math.abs(bite.pts[1].dur - 0.25) < 1e-6 and bite.pts[1].t == 1.0)
    assert(bite.hb and bite.hb.n == 2 and #bite.hb.samples == 1 and #bite.hb.samples[1].shapes == 2,
        "a saved hitbox recording must be read back, without its broken parts")
    assert(bite.hb.ok == 3 and bite.hb.bad == 1 and #bite.hb.root == 3 and bite.hb.bursts[1].az == 4
        and bite.hb.samples[1].ids == "4n" and bite.hb.samples[1].s == "0,1,3,1;0,1,3,1,1,1,3"
        and bite.hb.samples[1].b == bite.hb.bursts[1] and math.abs(bite.hb.range - 4.16) < 0.05
        and bite.hb.travel == 2, "what a recording carries: " .. tostring(bite.hb.range))
    assert(moves.books["EM0099_00_0"].moves["2/7"].hb == nil and moves.books["EM0099_00_0"].dirty,
        "a recording of the old kind (kept in the moves file) must be dropped and the file written anew")
    assert(moves.books["EM0099_00_0"].moves["2/77"] == nil and moves.books["EM0099_00_0"].hb_dirty,
        "a recording of a move nobody knows must go")
    assert(moves.view and moves.view.name == "Walk", "current move not shown: " .. tostring(moves.view and moves.view.name))
    assert(moves.view.known == false and moves.view.angry == true)
    assert(moves.view.monster == "Monster 99", "monster label: " .. tostring(moves.view.monster))
    moves.draw()                          -- an unknown move must draw too

    -- first tail swing: the hit lands one second (60 frames) in
    start(5, 300)
    tick(60)
    assert(moves.view.name == "TailSwing", "name clean-up: " .. tostring(moves.view.name))
    assert(h_touch.pre({ 0, hunter, hit_from(em_obj) }) == sdk.PreHookResult.CALL_ORIGINAL)
    assert(h_touch.post(3) == 3)
    assert(h_dmg.pre({ 0, hunter, hit_from(em_obj) }) == sdk.PreHookResult.CALL_ORIGINAL)
    -- somebody else being hit is none of our business
    h_dmg.pre({ 0, { __addr = 123 }, hit_from(em_obj) })
    tick(1)
    local book = moves.books["EM0099_00_0"]
    local mv = book and book.moves["2/5"]
    assert(mv and #mv.pts == 1, "the hit was not learned")
    assert(mv.pts[1].n == 1, "touch + damage of one hit must count once, got " .. mv.pts[1].n)
    assert(mv.pts[1].mkey == "1:300" and math.abs(mv.pts[1].mf - 60) < 1.5 and math.abs(mv.pts[1].t - 1.0) < 0.05,
        "hit point is wrong")
    assert(moves.events[1].result == 3 and moves.events[1].attack == "3/12" and moves.events[1].player == "1/44")
    assert(moves.stats.touches == 1 and moves.stats.damages == 1 and moves.stats.learned == 1)

    -- second tail swing: half a second in, the hit must be announced half a second ahead
    start(7, 100); tick(30)
    start(5, 300); tick(30)
    local v = moves.view
    assert(v.known and #v.hits == 1, "learned hit not announced")
    assert(math.abs((v.hits[1].at - clock) - 0.5) < 0.06, "countdown is off: " .. tostring(v.hits[1].at - clock))
    moves.draw()
    tick(24)                              -- 0.1 s before the hit: the cue must be due
    assert(math.abs((moves.view.hits[1].at - clock) - 0.1) < 0.06)
    moves.draw()

    -- an enraged (twice as fast) monster: the countdown follows the animation, not the clock
    start(7, 100); tick(30)
    st.step = 2
    start(5, 300); tick(15)               -- animation frame 30 after a quarter of a second
    local eta = moves.view.hits[1].at - clock
    assert(eta > 0.2 and eta < 0.4, "fast monster: expected about 0.25 s, got " .. tostring(eta))
    tick(15)
    h_dmg.pre({ 0, hunter, hit_from(em_obj) })
    tick(1)
    assert(#mv.pts == 1 and mv.pts[1].n == 2, "same hit point must be confirmed, not doubled")
    st.step = 1

    -- the same move twice in a row is noticed through the hook
    local before = mv.starts
    tick(20)
    h_enter.pre({ 0, char, 0 })
    st.frame = 0
    tick(2)
    assert(mv.starts == before + 1 and moves.stats.reentries == 1, "repeated move not noticed")

    -- an attack made of two moves: a one-second charge, then the shot that hits 0.2 s in
    names[8], names[9], names[11] = "cEm0099ActCharge", "cEm0099ActToChargeShot", "cEm0099ActBeam"
    start(7, 100); tick(20)
    start(8, 400); tick(60)
    start(9, 401); tick(12)
    h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(0)
    tick(30)
    start(7, 100); tick(20)
    start(8, 400); tick(6)                -- the next charge has only just begun
    v = moves.view
    assert(v.name == "Charge" and #v.hits == 1 and v.hits[1].chained,
        "the hit of the follow-up move must be on the timeline during the charge")
    assert(math.abs((v.hits[1].at - clock) - 1.1) < 0.08, "charge countdown: " .. tostring(v.hits[1].at - clock))
    assert(v.next_name and v.next_name:find("ToChargeShot", 1, true), "follow-up: " .. tostring(v.next_name))
    tick(54)
    start(9, 401); tick(6)
    v = moves.view
    assert(v.name == "ToChargeShot" and #v.hits >= 1 and not v.hits[1].chained,
        "shot: " .. tostring(v.name) .. " hits " .. #v.hits .. " chained " .. tostring(v.hits[1] and v.hits[1].chained))
    assert(math.abs((v.hits[1].at - clock) - 0.1) < 0.05, "shot countdown: " .. tostring(v.hits[1].at - clock))
    moves.draw()
    -- a hitbox that stays on the hunter for half a second is one hit with a length
    start(7, 100); tick(20)
    start(11, 500); tick(30)
    for _ = 1, 30 do
        h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(2)
        tick(1)
    end
    local beam = book.moves["2/11"]
    assert(beam and #beam.pts == 1, "a lasting hit must be one hit point, got " .. (beam and #beam.pts or -1))
    assert(beam.pts[1].dur > 0.4 and beam.pts[1].dur < 0.55, "length of the lasting hit: " .. tostring(beam.pts[1].dur))
    start(7, 100); tick(80)
    -- learning by watching: the sweep runs once while I stand far away - nothing hits me
    names[12] = "cEm0099ActSweep"
    hpos = vec(50, 0, 50)
    start(12, 600); tick(80)
    start(7, 100); tick(5)
    local sweep = book.moves["2/12"]
    assert(sweep and sweep.hb and #sweep.pts == 0, "the sweep must be learned from its hitboxes alone")
    local hbmod = require("practice_arena.hitbox")
    local hbs = hbmod.stats
    assert(hbs.attack == 6 and hbs.collidables == 7 and hbs.found_by["set user data"] == 6,
        "the attack hitboxes must be recognised through their request sets")
    assert(moves.hooks.activate == "watching" and hbmod.hooked == 4, "all four activateAttack overloads must be hooked")
    assert(hbs.activate["id"].calls == 21 and hbs.live_max == 1 and hbs.unknown_requests == 21,
        "requests: " .. hbs.activate["id"].calls .. " live " .. hbs.live_max .. " unknown " .. hbs.unknown_requests)
    assert(hbs.ids_sample[1] == "group 0, place 1, id 101", "set ids: " .. tostring(hbs.ids_sample[1]))
    assert(#sweep.hb.bursts == 1 and math.abs(sweep.hb.bursts[1].t - 39 / 60) < 0.05
        and math.abs(sweep.hb.bursts[1].dur - 20 / 60) < 0.05, "hitbox burst is wrong")
    -- every other frame is kept, as text; nothing here was aimed at the far-away hunter
    assert(#sweep.hb.samples == 11 and math.abs(sweep.hb.samples[1].shapes[1][1] + 3) < 0.01
        and sweep.hb.samples[1].s == "-3,1,3,1" and sweep.hb.samples[1].ids == "101y" and sweep.hb.samples[1].h == nil,
        "hitbox samples are wrong: " .. #sweep.hb.samples .. " " .. tostring(sweep.hb.samples[1].s))
    assert(#sweep.hb.root >= 20 and sweep.hb.travel == 0 and sweep.hb.bursts[1].ax == nil and sweep.aim == nil,
        "the sweep stands still and aims at nobody")
    -- the timing depends on where I stand: on its left the ball arrives at once, on its right 0.2 s later
    start(12, 600); tick(10)
    hpos = vec(-2, 0, 3); tick(1)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].reach and not v.hits[1].info, "left of the monster: the sweep must reach me")
    local eta_left = v.hits[1].at - clock
    assert(math.abs(eta_left - 29 / 60) < 0.05, "left: expected about 0.48 s, got " .. tostring(eta_left))
    hpos = vec(2, 0, 3); tick(1)
    local eta_right = moves.view.hits[1].at - clock
    assert(moves.view.hits[1].reach and eta_right > eta_left + 0.12 and eta_right < eta_left + 0.25,
        "right: the sweep must arrive later than on the left, got " .. tostring(eta_right) .. " vs " .. tostring(eta_left))
    -- out of its reach: a faint mark for when the hitbox is on, but no cue to dodge
    hpos = vec(30, 0, 3); tick(1)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].info and not v.hits[1].reach, "out of reach: information only")
    local due, wait = moves.lane_state(v.lanes[1], v.hits, clock)
    assert(due == false and wait == nil, "no dodge cue for a hitbox that does not reach me")
    moves.draw()
    hpos = vec(0, 0, 0)
    start(7, 100); tick(80)
    -- the reader checks itself against real hits: a touch names the collidable that did it
    local function touch_by(col)
        local hit = hit_from(em_obj)
        local base = hit.call
        hit.call = function(self, n)
            if n == "get_AttackCollidable" then return col end
            return base(self, n)
        end
        h_touch.pre({ 0, hunter, hit }); h_touch.post(2)
    end
    local truth = hbs.truth
    local touches0 = truth.touches
    start(12, 600); tick(45)              -- the sweep is on: its set was asked for in this frame
    touch_by(sweep_ball)
    assert(truth.live == 1 and truth.silent == 0, "a touch by a live set must count as live")
    touch_by({ __addr = 31337, get_address = function(self) return self.__addr end })
    assert(truth.unknown == 1, "a touch by a foreign collidable (a projectile) is unknown")
    start(7, 100); tick(40)
    touch_by(sweep_ball)                  -- nothing asked for it: the rule missed this one
    assert(truth.silent == 1 and truth.silent_sample[1] == "group 0, place 1, id 101", "a missed touch must be noted")
    assert(truth.touches > touches0 + 2, "touches must be counted")
    -- that run of the sweep was cut short (5 frames of hitbox): it must not replace the whole one
    assert(sweep.hb.n == 1 and #sweep.hb.samples == 11, "a cut-short run must not replace a whole recording")
    -- the overload the monsters really use starts with a flag: a call counts whatever the flag says
    sweep_flag = false
    local recs = moves.stats.recordings
    start(12, 600); tick(80)
    start(7, 100); tick(5)
    assert(moves.stats.recordings == recs + 1 and hbs.activate["flag, group, id"].no == 21 and truth.false_only == 0,
        "flag off: live all the same")
    assert(sweep.hb.n == 2 and sweep.hb.samples[1].ids == "101n", "a second whole run replaces the first, once")
    sweep_flag = true
    start(12, 600); tick(80)
    start(7, 100); tick(5)
    assert(hbs.activate["flag, group, id"].yes == 21 and moves.stats.recordings == recs + 2
        and sweep.hb.n == 2 and sweep.hb.samples[1].ids == "101n", "flag on: live; the recording we have stays")
    sweep_flag = nil
    start(7, 100); tick(80)

    -- an attack that carries the monster along: it runs 12 m forward, a ball 2 m ahead of it
    names[13] = "cEm0099ActLunge"
    hpos = vec(30, 0, 0)                  -- I watch from the side
    start(13, 700); tick(60)
    start(7, 100); tick(5)
    local lunge = book.moves["2/13"]
    assert(lunge and lunge.hb and #lunge.hb.root >= 15 and lunge.hb.travel > 10 and lunge.hb.bursts[1].ax == nil,
        "the monster's own path must be in the recording")
    assert(#lunge.hb.samples >= 25 and #lunge.hb.samples <= 48 and lunge.hb.samples[1].ids == "102y"
        and lunge.hb.samples[2].ids == "102n", "samples of the lunge: " .. #lunge.hb.samples)
    -- now I stand 10 m ahead of where it starts: the ball arrives when it has run 6.6 m (frame 33)
    hpos = vec(0, 0, 10)
    start(13, 700); tick(6)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].reach, "the lunge must reach me although I am far from where it starts")
    local eta_lunge = v.hits[1].at - clock
    assert(math.abs(eta_lunge - 27 / 60) < 0.06, "the lunge arrives in about 0.45 s, got " .. tostring(eta_lunge))
    -- the hit comes when foretold: the recording is confirmed
    local geo = moves.stats.geo
    local geo_n, geo_ok, geo_late = geo.n, geo.ok, geo.late
    tick(27)
    touch_by(lunge_ball); tick(1)
    assert(geo.n == geo_n + 1 and geo.ok == geo_ok + 1 and lunge.hb.ok == 1 and lunge.hb.bad == 0,
        "a hit at the foretold moment must confirm the recording: " .. tostring(geo.errs[#geo.errs]))
    assert(#lunge.pts == 1 and lunge.pts[1].src == "body", "the hit is one of the monster's own body")
    tick(30)
    start(7, 100); tick(5)
    -- that run came close to me: where I was for the monster is where this move wants its victim
    assert(lunge.hb.n == 2 and lunge.hb.bursts[1].ax and math.abs(lunge.hb.bursts[1].ax) < 0.1
        and math.abs(lunge.hb.bursts[1].az - 9.8) < 0.3, "aim of the lunge")
    -- a hit long before the foretold moment: the recording was wrong
    start(13, 700); tick(10)
    touch_by(lunge_ball); tick(1)
    assert(geo.late == geo_late + 1 and lunge.hb.bad == 1, "a hit at another moment counts against the recording: "
        .. tostring(geo.errs[#geo.errs]))
    tick(50)
    start(7, 100); tick(5)
    -- off to its side the ball never comes to me: the hit I once took is not announced while the
    -- attack is under way (the recording knows better), only that hitboxes are on
    hpos = vec(-8, 0, 5)
    start(13, 700); tick(6)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].info and not v.hits[1].reach, "beside the lunge: information only, got " .. #v.hits)
    tick(54)
    start(7, 100); tick(5)
    -- I stood somewhere else and the monster did not turn after me: this move does not track
    assert(lunge.aim and lunge.aim.n >= 1 and lunge.aim.g == 0, "the lunge does not turn toward me")

    -- a move that turns toward its victim while it winds up, then stabs 3 m ahead (frames 40..50)
    names[14] = "cEm0099ActStab"
    hpos = vec(3, 0, 3)                   -- half right of it: it turns 45 degrees, the stab lands on me
    start(14, 800); tick(60)
    start(7, 100); tick(5)
    local stab = book.moves["2/14"]
    assert(stab and stab.hb and stab.hb.bursts[1].ax and math.abs(stab.hb.bursts[1].ax) < 0.3
        and math.abs(stab.hb.bursts[1].az - 4.24) < 0.3, "the stab was aimed at me")
    -- next time I stand half LEFT of it. It has only begun to turn: replaying the recorded turn
    -- (to the right) would aim the stab away from me - it must be announced all the same, in time
    hpos = vec(-3, 0, 3)
    start(14, 800); tick(5)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].reach,
        "winding up: the stab must be announced before the monster has turned to me, got " .. #v.hits
        .. " info " .. tostring(v.hits[1] and v.hits[1].info))
    local eta_stab = v.hits[1].at - clock
    assert(math.abs(eta_stab - 35 / 60) < 0.06, "the stab comes in about 0.58 s, got " .. tostring(eta_stab))
    due, wait = moves.lane_state(v.lanes[1], v.hits, clock)
    assert(due == false and wait and wait > 0.3, "the cue must come with time to spare, not at the last moment")
    tick(35)
    touch_by(stab_ball); tick(1)          -- it lands
    assert(stab.hb.ok == 1 and #stab.pts == 1, "the stab landed when foretold: " .. tostring(geo.errs[#geo.errs]))
    tick(20)
    start(7, 100); tick(5)
    assert(stab.aim and stab.aim.n == 1 and stab.aim.g > 0.9, "the stab turns toward me: " .. tostring(stab.aim and stab.aim.g))
    -- measured shares are noisy (I move while it turns): 0.6 is a move that follows me. The kept
    -- recording is of a stab to the half left; I stand half right and it has only begun to turn
    local kept_aim = stab.aim
    stab.aim = { g = 0.6, n = 5 }
    hpos = vec(3, 0, 3)
    start(14, 800); tick(5)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].reach, "a share of 0.6 must count as turning toward me, got " .. #v.hits
        .. " info " .. tostring(v.hits[1] and v.hits[1].info))
    tick(60)
    start(7, 100); tick(5)
    -- seen several times over NOT to turn after me: then the recorded stab is replayed as it was
    -- (to the half left, past me) and what is left is the hit I once took
    stab.aim = { g = 0.1, n = 5 }
    start(14, 800); tick(5)
    for _, h in ipairs(moves.view.hits) do assert(not h.reach, "a move that does not turn must not be turned") end
    tick(60)
    start(7, 100); tick(5)
    stab.aim = kept_aim
    -- a recording that was not aimed at anybody cannot tell where the stab will go while the
    -- monster still turns: then the hit I once took is announced (and not at the last moment)
    stab.hb.bursts[1].ax, stab.hb.bursts[1].az = nil, nil
    hpos = vec(3, 0, -3)
    start(14, 800); tick(5)
    v = moves.view
    local learned_hit, faint = nil, nil
    for _, h in ipairs(v.hits) do
        if h.info then faint = h elseif not h.reach then learned_hit = h end
    end
    assert(#v.hits == 2 and faint and learned_hit and math.abs((learned_hit.at - clock) - 35 / 60) < 0.06,
        "winding up, nothing known about the aim: the learned hit must be shown")
    -- far away from all of it: nothing to dodge
    hpos = vec(60, 0, -60)
    tick(1)
    for _, h in ipairs(moves.view.hits) do assert(h.info, "far away: information only") end
    tick(60)
    hpos = vec(0, 0, 0)
    start(7, 100); tick(80)

    -- a hitbox that is faster than the recording is fine-grained: between two samples the small ball
    -- goes 2.4 m. I stand in such a gap - it passes over me and must be foretold all the same
    names[15] = "cEm0099ActSnap"
    hpos = vec(50, 0, 50)
    start(15, 900); tick(60)
    start(7, 100); tick(5)
    local snap = book.moves["2/15"]
    assert(snap and snap.hb and #snap.hb.samples >= 5, "the snap was not recorded")
    local s3, s4 = snap.hb.samples[3], snap.hb.samples[4]
    assert(s4.link == s3 and s4.far > 2 and #s4.moved == 1 and snap.hb.samples[1].link == nil,
        "samples of one movement must be joined: " .. tostring(s4.far))
    local gap_x = (s3.shapes[1][1] + s4.shapes[1][1]) / 2
    assert(math.abs(s3.shapes[1][1] - gap_x) > 1.0, "the test needs a gap between two samples")
    hpos = vec(gap_x, 0, 4)
    start(15, 900); tick(5)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].reach, "between two samples: the ball passes over me, got " .. #v.hits
        .. " info " .. tostring(v.hits[1] and v.hits[1].info))
    local cross = math.floor(30 + (gap_x + 6) / 1.2 + 0.5) -- the frame in which the ball is on me
    local eta_snap = v.hits[1].at - clock
    assert(math.abs(eta_snap - (cross - 5) / 60) < 0.04, "the snap comes at frame " .. cross .. ", got " .. tostring(eta_snap))
    -- the cue check: how long before a real hit was the cue up? Here: since the move began
    local cue = moves.stats.cue
    local c_hits, c_early = cue.hits, cue.early
    tick(cross - 5)
    touch_by(snap_ball); tick(1)
    local last = cue.log[#cue.log]
    assert(cue.hits == c_hits + 1 and cue.early == c_early + 1 and last.what == "early" and last.src == "recording",
        "the hit was announced in time: " .. tostring(last and last.what) .. " " .. tostring(last and last.lead))
    assert(last.name == snap.name and math.abs(last.lead - (cross - 1) / 60) < 0.05 and math.abs(last.err) < 0.06
        and last.body == true and cue.moves[snap.name].early == 1, "cue check entry: lead " .. tostring(last.lead)
        .. " err " .. tostring(last.err))
    assert(moves.cue_note and not moves.cue_note.bad and moves.cue_note.text:find("before this hit", 1, true),
        "the cue check must say so on screen")
    assert(#snap.pts == 1 and snap.pts[1].src == "body", "the snap hit me with its own body")
    moves.draw()
    tick(30)
    start(7, 100); tick(5)
    -- hit where the timeline said "does not reach me": no cue at all, and that is said
    snap.pts[1].src = nil                 -- (a point from an older file: the next hit says what it was)
    hpos = vec(gap_x, 0, 20)
    start(15, 900); tick(cross - 1)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].info, "far behind the ball's way: a faint mark only, got " .. #v.hits)
    local c_none, c_faint = cue.none, cue.faint
    touch_by(snap_ball); tick(1)
    last = cue.log[#cue.log]
    assert(cue.none == c_none + 1 and cue.faint == c_faint + 1 and last.faint and last.lead == 0,
        "a hit without a cue must be counted: " .. tostring(last.what))
    assert(moves.cue_note.bad and moves.cue_note.text:find("NO CUE", 1, true), "... and said on screen")
    assert(snap.pts[1].src == "body", "an old point learns what hit me")
    tick(30)
    start(7, 100); tick(5)
    -- a cue that stays up to its moment while nothing touches me is a false alarm
    hpos = vec(gap_x, 0, 4)
    local c_false, c_all = cue.false_recording, cue.hits
    start(15, 900); tick(60)
    start(7, 100); tick(40)
    last = cue.false_log[#cue.false_log]
    assert(cue.false_recording == c_false + 1 and cue.hits == c_all and last.what == "false alarm"
        and cue.moves[snap.name].false_alarm == 1, "a cue for nothing must be counted: " .. tostring(last.what))
    hpos = vec(0, 0, 0)
    start(7, 100); tick(80)

    -- a charge that is held for a different time on every run: when the follow-up starts cannot be
    -- foretold. Its hit is on the timeline all the same - as a loose mark: no green, no "NOW"
    names[16], names[17] = "cEm0099ActHold", "cEm0099ActToHoldSlam"
    local function hold_run(frames)
        start(7, 100); tick(10)
        start(16, 950); tick(frames)
        start(17, 951); tick(12)
        h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(0)
        tick(30)
    end
    hold_run(40); hold_run(100); hold_run(40); hold_run(100)
    local hold_link = book.moves["2/16"].next["2/17"]
    assert(hold_link.n == 4 and hold_link.dev > 0.35 and hold_link.m["1:950"].n == 4
        and hold_link.m["1:950"].dev > 20, "the hold varies: " .. tostring(hold_link.dev))
    start(7, 100); tick(10)
    start(16, 950); tick(10)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].chained and v.hits[1].loose and not v.hits[1].info,
        "the hit behind a charge of unknown length must be on the timeline as a loose mark, got " .. #v.hits)
    assert(v.next_name:find("when varies", 1, true), "... and the title says so: " .. tostring(v.next_name))
    due, wait = moves.lane_state(v.lanes[1], v.hits, clock)
    assert(due == false and wait == nil, "a loose mark is no cue to press anything")
    moves.draw()
    -- the cue check counts that as a warning: the cue itself can only come when the slam starts
    local c_fast, c_warned = cue.fast, cue.warned
    tick(30)
    start(17, 951); tick(12)
    h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(0)
    tick(1)
    last = cue.log[#cue.log]
    assert(cue.fast == c_fast + 1 and cue.warned == c_warned + 1 and last.what == "fast" and last.warned > 0.5
        and moves.cue_note.text:find("warned", 1, true), "warned in time: " .. tostring(last.what) .. " "
        .. tostring(last.warned))
    tick(30)
    -- the same, but the long version of the charge has an animation of its own: by the animation
    -- that is playing, the start of the follow-up is known after all
    names[18], names[19] = "cEm0099ActWind", "cEm0099ActToWindSlam"
    local function wind_run(long)
        start(7, 100); tick(10)
        start(18, 960); tick(40)
        if long then
            st.mot, st.frame = 961, 0
            tick(60)
        end
        start(19, 962); tick(12)
        h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(0)
        tick(30)
    end
    wind_run(false); wind_run(true); wind_run(false); wind_run(true)
    local wind_link = book.moves["2/18"].next["2/19"]
    assert(wind_link.dev > 0.35 and wind_link.m["1:960"].n == 2 and math.abs(wind_link.m["1:960"].f - 40) < 1.5
        and wind_link.m["1:961"].n == 2 and math.abs(wind_link.m["1:961"].f - 60) < 1.5, "link timing by animation")
    start(7, 100); tick(10)
    start(18, 960); tick(10)
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].chained and not v.hits[1].loose, "by its animation the follow-up is foretold")
    assert(math.abs((v.hits[1].at - clock) - (30 / 60 + 0.2)) < 0.08, "short version: " .. tostring(v.hits[1].at - clock))
    tick(30)
    st.mot, st.frame = 961, 0             -- it is the long version
    tick(10)
    v = moves.view
    assert(#v.hits == 1 and not v.hits[1].loose and math.abs((v.hits[1].at - clock) - (50 / 60 + 0.2)) < 0.08,
        "long version: " .. tostring(v.hits[1] and (v.hits[1].at - clock)))
    tick(65)                              -- a quarter of a second past its usual end: anybody's guess
    v = moves.view
    assert(#v.hits == 1 and v.hits[1].loose, "an overdue follow-up is a loose mark")
    start(7, 100); tick(40)

    -- a move that strikes with its left or with its right, each with animations of its own:
    -- one recording per animation, and the animation that is playing says which one counts
    names[20] = "cEm0099ActJab"
    local function jab_run(left, frames)
        start(20, left and 969 or 968); tick(20)
        st.mot, st.frame = left and 971 or 970, 0
        tick(frames or 40)
    end
    local function cues_of(view)
        local n = 0
        for _, h in ipairs(view.hits) do
            if not h.info then n = n + 1 end
        end
        return n
    end
    hpos = vec(50, 0, 50)
    jab_run(false); start(7, 100); tick(5)
    jab_run(true); start(7, 100); tick(5)
    local jab = book.moves["2/20"]
    assert(jab.hbs and #jab.hbs == 2 and jab.hbs[1].vk == "1:970" and jab.hbs[1].pre[1] == "1:968"
        and jab.hbs[2].vk == "1:971" and jab.hbs[2].pre[1] == "1:969", "one recording per animation, got "
        .. tostring(jab.hbs and #jab.hbs))
    hpos = vec(4, 0, 3)                   -- on its right: where the right jab lands
    start(20, 968); tick(5)
    v = moves.view
    assert(cues_of(v) == 1 and v.hits[1].reach and math.abs((v.hits[1].at - clock) - 25 / 60) < 0.06,
        "the right jab comes to me: " .. cues_of(v))
    start(7, 100); tick(40)
    start(20, 969); tick(5)               -- the left jab: nothing comes to me
    v = moves.view
    assert(cues_of(v) == 0 and #v.hits >= 1 and v.hits[1].info, "the left jab does not come to me: " .. cues_of(v))
    start(7, 100); tick(40)
    -- hit by the right jab: in a left jab that hit is none of this run's business
    jab_run(false, 12); touch_by(jab_ball); tick(30)
    assert(jab.hbs[1].ok == 1, "the recording of the right jab foretold that hit")
    start(7, 100); tick(40)
    jab_run(false, 12); touch_by(jab_ball); tick(30)
    assert(#jab.pts == 1 and jab.pts[1].mkey == "1:970" and jab.pts[1].n == 2, "the right jab hit me twice: "
        .. tostring(jab.pts[1] and jab.pts[1].mkey))
    start(7, 100); tick(40)
    start(20, 968); tick(5)
    assert(cues_of(moves.view) == 1, "the right jab: one cue (the recording has the hit I took)")
    start(7, 100); tick(40)
    start(20, 969); tick(5)
    v = moves.view
    assert(cues_of(v) == 0, "a hit learned in the right jab must not be announced in a left jab")
    start(7, 100); tick(40)

    local function geo_hit(view)
        for _, h in ipairs(view.hits) do
            if h.b then return h end
        end
        return nil
    end
    -- This run winds up twice as fast: the countdown follows the animation of the wind-up (the
    -- recording knows when each animation began, how fast it played and when it ended). The speed
    -- holds for that animation only: the strike after it is taken at the speed it usually has.
    local mo968 = jab.hbs[1].mo["1:968"]
    assert(mo968 and math.abs(mo968.rate - 60) < 1 and mo968.t1 and math.abs(mo968.t1 - 20 / 60) < 0.04,
        "animations of the recorded run: " .. tostring(mo968 and mo968.t1))
    -- (the end of the last animation of a run can only be known from the file)
    assert(type(jab.hbs[1].mo["1:970"].t1) == "number" and jab.hbs[1].mo["1:970"].t1 > mo968.t1
        and #jab.hbs[1].mo_list == 2 and jab.hbs[1].mo_list[1] == mo968, "when each animation of the run ended")
    assert(math.abs((book.rates["1:968"] or 0) - 60) < 2 and math.abs((book.rates["1:970"] or 0) - 60) < 2,
        "what each animation usually runs at was not learned: " .. tostring(book.rates["1:968"]))
    hpos = vec(4, 0, 3)
    st.step = 2
    start(20, 968); tick(9)               -- frame 18 of 20; the strike comes 10 frames into the next one
    local gj = geo_hit(moves.view)
    assert(gj and gj.reach and math.abs((gj.at - clock) - 11 / 60) < 0.02,
        "wind-up at double speed, strike as usual: the hit is 0.18 s away, got " .. tostring(gj and (gj.at - clock)))
    st.step = 1
    start(7, 100); tick(40)
    assert(math.abs(book.rates["1:968"] - 60) > 5, "the fast run of the wind-up must count for what it usually runs at")
    -- a strike that usually plays half again as fast as it did in the recorded run: less time for it
    local usual968, usual970 = book.rates["1:968"], book.rates["1:970"]
    book.rates["1:968"], book.rates["1:970"] = 60, 90
    start(20, 968); tick(10)              -- frame 10 of 20: 10 frames of wind-up, then 10 of the strike
    gj = geo_hit(moves.view)
    assert(gj and gj.reach and math.abs((gj.at - clock) - (10 / 60 + 10 / 90)) < 0.02,
        "a strike that is usually faster than recorded: the hit is 0.28 s away, got " .. tostring(gj and (gj.at - clock)))
    start(7, 100); tick(40)
    -- the animation changes - a wind-up that runs at double speed, then the strike at its usual
    -- speed: the countdown must not step (the speed of the one that ended is not carried over)
    book.rates["1:968"], book.rates["1:970"] = 120, 60
    st.step = 2
    start(20, 968); tick(10)              -- the wind-up, to its end
    gj = geo_hit(moves.view)
    local before_switch = gj and (gj.at - clock)
    assert(before_switch and math.abs(before_switch - 10 / 60) < 0.02, "at the end of the wind-up: " .. tostring(before_switch))
    st.step = 1
    st.mot, st.frame = 970, 0
    tick(2)                               -- two frames into the strike
    gj = geo_hit(moves.view)
    assert(gj and math.abs((gj.at - clock) - (before_switch - 2 / 60)) < 0.02,
        "the countdown stepped when the animation changed: " .. tostring(before_switch) .. " -> " .. tostring(gj and (gj.at - clock)))
    start(7, 100); tick(40)
    book.rates["1:968"], book.rates["1:970"] = usual968, usual970
    -- The cue check says when a foretold time did step: by how much, which way, how far into the
    -- move and after what. Here the wind-up is cut short - the strike begins 12 frames early.
    local jcue = moves.stats.cue
    local j_all, j_anim = jcue.jumped, jcue.jump_why.anim or 0
    start(20, 968); tick(8)
    st.mot, st.frame = 970, 0
    tick(10); touch_by(jab_ball); tick(1)
    local jl = jcue.log[#jcue.log]
    assert(jl and jl.src == "recording" and jl.jump and math.abs(jl.jump - 12 / 60) < 0.05 and jl.jump_d < 0
        and jl.jump_why == "anim" and math.abs(jl.jump_el - 9 / 60) < 0.04, "a step in the foretold time: "
        .. tostring(jl and jl.jump) .. " " .. tostring(jl and jl.jump_why) .. " at " .. tostring(jl and jl.jump_el))
    assert(jcue.jumped == j_all + 1 and jcue.jump_why.anim == j_anim + 1, "the step was not counted by its cause")
    tick(30)
    start(7, 100); tick(40)
    -- A hit I took is matched to the recording by the frame of its animation, not by the clock: in
    -- another run the wind-up before it may have taken much longer. Behind the monster the right
    -- jab does not come to me, and once it is under way the hit I took in it is not announced...
    hpos = vec(0, 0, -6)
    jab_run(false, 9)
    assert(cues_of(moves.view) == 0, "behind the jab, under way: nothing to dodge, got " .. cues_of(moves.view))
    start(7, 100); tick(40)
    -- ... also when that hit was learned in runs whose wind-up took 0.6 s longer
    local jp = nil
    for _, pt in ipairs(jab.pts) do
        if pt.mkey == "1:970" then jp = pt end
    end
    assert(jp and jp.n >= 2 and jp.mf, "the hit I took in the right jab")
    local jp_t = jp.t
    jp.t = jp.t + 0.6
    jab_run(false, 9)
    assert(cues_of(moves.view) == 0, "a hit learned at another pace must still be matched to the recording, got "
        .. cues_of(moves.view))
    jp.t = jp_t
    start(7, 100); tick(40)
    -- A move that has not begun yet is foretold at the speed its animations usually have, not at the
    -- speed of the one run that was recorded. A lead-in of 30 frames, always followed by the jab:
    names[21] = "cEm0099ActPreJab"
    hpos = vec(4, 0, 3)
    for _ = 1, 3 do
        start(21, 990); tick(30)
        jab_run(false); start(7, 100); tick(40)
    end
    local lead_in = book.moves["2/21"]
    assert(lead_in and lead_in.next and lead_in.next["2/20"] and lead_in.next["2/20"].n == 3, "the lead-in to the jab")
    local keep968, keep970 = book.rates["1:968"], book.rates["1:970"]
    book.rates["1:968"], book.rates["1:970"] = 60, 60
    start(21, 990); tick(12)              -- 18 frames of lead-in left, then 20 of wind-up, then 10 into the strike
    gj = geo_hit(moves.view)
    assert(gj and gj.chained and gj.reach and math.abs((gj.at - clock) - 48 / 60) < 0.04,
        "the jab after its lead-in, at the recorded speed: " .. tostring(gj and (gj.at - clock)))
    book.rates["1:968"] = 90              -- its wind-up usually takes two thirds of the recorded time
    tick(1)
    gj = geo_hit(moves.view)
    assert(gj and gj.chained and math.abs((gj.at - clock) - (17 / 60 + 20 / 90 + 10 / 60)) < 0.03,
        "a move that has not begun must be foretold at its usual speed: " .. tostring(gj and (gj.at - clock)))
    tick(17)
    jab_run(false); start(7, 100); tick(40)
    -- The recording and the hits I took may disagree about WHEN the strike comes: a recording is one
    -- run, and its wind-up may have been drawn out. While they agree, the recording's mark is the cue...
    local jp_n = jp.n
    jp.n = 6
    book.rates["1:968"], book.rates["1:970"] = 60, 60 -- (the usual speeds: those of the recorded run)
    start(20, 968); tick(5)
    assert(cues_of(moves.view) == 1, "the recording and the hits I took agree: one cue, got " .. cues_of(moves.view))
    start(7, 100); tick(40)
    -- ... but when the hits I took came 0.4 s sooner than this recording has them, the hit I took
    -- stays on the timeline beside it, at its own time (the recording's mark would come too late)
    jp.t = jp_t - 0.4
    start(20, 968); tick(5)
    v = moves.view
    local first_cue = nil
    for _, h in ipairs(v.hits) do
        if not h.info and not first_cue then first_cue = h end
    end
    assert(cues_of(v) == 2 and first_cue and not first_cue.reach
        and math.abs((first_cue.at - clock) - (jp.t - 5 / 60)) < 0.03,
        "a recording of a drawn-out run must not hide when the hit usually comes: " .. cues_of(v) .. " cue(s)")
    jp.t = jp_t
    start(7, 100); tick(40)
    -- Such a recording - here of a run whose wind-up took 30 frames longer, made while nothing was
    -- known about when the strike usually comes...
    hpos = vec(50, 0, 50)
    local function long_jab()
        start(20, 968); tick(50)
        st.mot, st.frame = 970, 0
        tick(40)
    end
    jp.n = 1
    jab.hbs[1].on = jab.hbs[1].on - 0.1   -- (so that the next run "shows more")
    long_jab(); start(7, 100); tick(5)
    local drawn = jab.hbs[1]
    assert(math.abs(drawn.bursts[1].t - 60 / 60) < 0.05, "the drawn-out run was recorded: " .. tostring(drawn.bursts[1].t))
    -- ... goes as soon as a usual run comes along, once the hits I took say when the strike comes
    jp.n = 6
    jab_run(false); start(7, 100); tick(5)
    assert(jab.hbs[1] ~= drawn and math.abs(jab.hbs[1].bursts[1].t - 30 / 60) < 0.05,
        "the recording of an unusual run must be replaced by a usual one: " .. tostring(jab.hbs[1].bursts[1].t))
    -- and a usual recording is not replaced by an unusual run, even one that "shows more"
    local usual_rec = jab.hbs[1]
    usual_rec.on = usual_rec.on - 0.1
    long_jab(); start(7, 100); tick(5)
    assert(jab.hbs[1] == usual_rec, "an unusual run must not take the place of a usual recording")
    usual_rec.on = usual_rec.on + 0.1
    jp.n = jp_n
    book.rates["1:968"], book.rates["1:970"] = keep968, keep970
    hpos = vec(4, 0, 3)
    start(7, 100); tick(40)
    -- a recording from before the animations of a run were kept: the next whole run takes its
    -- place, and where the move wants its victim is carried over
    local old_rec = jab.hbs[1]
    old_rec.mo_s, old_rec.mo, old_rec.n = nil, {}, 5
    old_rec.bursts[1].ax, old_rec.bursts[1].az = 1.5, 2
    hpos = vec(50, 0, 50)
    jab_run(false); start(7, 100); tick(5)
    assert(jab.hbs[1] ~= old_rec and jab.hbs[1].vk == "1:970" and jab.hbs[1].mo["1:968"]
        and jab.hbs[1].bursts[1].ax == 1.5 and jab.hbs[1].bursts[1].az == 2,
        "an old recording must be replaced by the next whole run, keeping its aim")
    local new_rec = jab.hbs[1]
    jab_run(false); start(7, 100); tick(5)
    assert(jab.hbs[1] == new_rec, "... and that one stays")
    new_rec.bursts[1].ax, new_rec.bursts[1].az = nil, nil
    start(7, 100); tick(40)
    -- its left jab has hit me twice, but (say) was never recorded: the recording of the right jab
    -- says nothing about a left jab
    hpos = vec(-4, 0, 3)
    jab_run(true, 12); touch_by(jab_ball); tick(30)
    start(7, 100); tick(40)
    jab_run(true, 12); touch_by(jab_ball); tick(30)
    start(7, 100); tick(40)
    local both = jab.hbs
    assert(#both == 2 and both[1].vk == "1:970" and #jab.pts == 2, "two jabs, two hits learned: " .. #jab.pts)
    jab.hbs = { both[1] }
    hpos = vec(4, 0, 3)                   -- where the RIGHT jab lands
    jab_run(true, 5)                      -- five frames into the left strike
    v = moves.view
    assert(geo_hit(v) == nil and cues_of(v) == 1 and math.abs((v.hits[1].at - clock) - 8 / 60) < 0.03,
        "a strike animation without a recording: only the hit I took in it, got " .. cues_of(v) .. " geo "
        .. tostring(geo_hit(v) ~= nil) .. " eta " .. tostring(v.hits[1] and (v.hits[1].at - clock)))
    jab.hbs = both
    book.hb_dirty = true                  -- (the file may have been written while one was taken away)
    start(7, 100); tick(40)
    -- a move whose recordings were wrong about real hits again and again: the hit I took is
    -- announced even where the recording says that the hitbox does not come to me
    hpos = vec(gap_x, 0, 7)
    start(15, 900); tick(32)
    assert(cues_of(moves.view) == 0, "the recording is believed: " .. cues_of(moves.view))
    snap.gk, snap.gb = 1, 4
    tick(1)
    assert(cues_of(moves.view) == 1, "a recording that was wrong too often must not overrule a hit I took")
    snap.gk, snap.gb = nil, nil
    start(7, 100); tick(60)
    -- a cue that is up stays up while the hitbox still passes close by: no flicker as I step about
    local sx = snap.hb.samples[3].shapes[1][1]
    hpos = vec(sx, 0, 4)
    start(15, 900); tick(5)
    local gh = geo_hit(moves.view)
    assert(gh and gh.reach and not gh.near, "the ball comes to me")
    hpos = vec(sx, 0, 5.2)                -- a step back: now it passes 0.8 m in front of me
    tick(1)
    gh = geo_hit(moves.view)
    assert(gh and gh.reach and gh.near and not gh.info, "a cue that was up stays up for a hitbox that passes close by")
    tick(24)                              -- ... but only for a moment: it does not come to me any more
    gh = geo_hit(moves.view)
    assert(gh and gh.info and not gh.reach, "after 0.4 s out of its way the cue must be gone")
    start(7, 100); tick(60)
    start(15, 900); tick(5)               -- standing there from the start: it never was a cue
    gh = geo_hit(moves.view)
    assert(gh and gh.info and not gh.reach, "passing close by alone is a faint mark")
    -- ... but the hit I took from this move stays announced there while the attack is under way: at
    -- the edge of what a recording shows, the next run may reach a little further
    tick(27)                              -- frame 32: the ball is out and passes 0.8 m in front of me
    assert(cues_of(moves.view) == 1, "a hit I took must stay announced where a hitbox passes close by me, got "
        .. cues_of(moves.view))
    start(7, 100); tick(80)
    -- a cue for nothing right after I was hurt is no false alarm: attacks pass through a hunter who is down
    hpos = vec(gap_x, 0, 4)
    local c_unsure, c_false2 = cue.unsure, cue.false_recording
    start(15, 900); tick(20)
    h_dmg.pre({ 0, hunter, hit_from(em_obj) })
    tick(40)
    start(7, 100); tick(40)
    assert(cue.unsure == c_unsure + 1 and cue.false_recording == c_false2, "not a false alarm after a hit: unsure "
        .. cue.unsure .. " false " .. cue.false_recording)
    hpos = vec(0, 0, 0)
    start(7, 100); tick(80)

    -- what goes to disk: the moves file without recordings, and the recordings as text
    moves.save_all()
    local mfile = saved_tables["PracticeArena/moves_EM0099_00_0.json"]
    local hfile = saved_tables["PracticeArena/hitboxes_EM0099_00_0.json"]
    assert(mfile and mfile.version == 2 and mfile.moves["2/12"] and mfile.moves["2/12"].hb == nil
        and mfile.moves["2/14"].aim.n == 1 and mfile.moves["2/13"].pts[1].src == "body", "moves file is wrong")
    assert(hfile and hfile.version == 3 and type(hfile.moves["2/13"].root) == "string"
        and type(hfile.moves["2/13"].samples[1].s) == "string" and hfile.moves["2/13"].samples[1].shapes == nil
        and hfile.moves["2/13"].samples[1].b == nil and hfile.moves["2/13"].bursts[1].az
        and hfile.moves["2/12"].samples[1].ids == "101n", "hitbox file is wrong")
    assert(hfile.moves["2/20"].pre == "1:968" and hfile.moves["2/20~2"].pre == "1:969"
        and hfile.moves["2/20~2"].samples[1].mkey == "1:971", "both recordings of the jab must be saved")
    assert(mfile.moves["2/18"].next["2/19"].m["1:961"].n == 2, "link timing by animation must be saved")
    assert(type(hfile.moves["2/20"].mo) == "string" and hfile.moves["2/20"].mo:find("1:968,", 1, true)
        and mfile.moves["2/20"].gk >= 1, "the animations of a recorded run and the per-move count must be saved")

    -- a hit caused by the hunter's own object teaches nothing
    local learned = moves.stats.learned
    h_dmg.pre({ 0, hunter, hit_from(hunter_obj) })
    tick(1)
    assert(moves.stats.learned == learned and moves.stats.unattributed == 1, "own hit must be ignored")

    -- my own moves: an attack chained into Foresight Slash, learned from the game's own signals
    local h_nohit, h_mikiri, h_dodge = hooks["startNoHitTimer"], hooks["doHitMikiri"], hooks["beginDodgeNoHit"]
    assert(h_nohit and h_mikiri and h_dodge and hooks["startHyperArmorTimer"], "hooks on my own moves missing")
    local _, wnames = util.enum("app.WeaponDef.TYPE")
    local wname = wnames[3]
    assert(moves.view.lanes[1].label == "DODGE", "nothing learned yet: the menu answer must be used")
    hst.idx = 10; tick(20)
    hst.idx = 20; tick(3)
    assert(h_nohit.pre({ 0, hunter, 0.4 }) == sdk.PreHookResult.CALL_ORIGINAL) -- no-hit time of 0.4 s begins
    h_nohit.pre({ 0, { __addr = 5 }, 0.4 })                                      -- another hunter: ignored
    tick(9)
    h_mikiri.pre({ 0, hunter, hit_from(em_obj), 1 })                           -- the counter catches a hit
    tick(1)
    local ab = moves.answers[wname]
    local fs = ab and ab.acts["1/20"]
    assert(fs, "Foresight Slash was not learned")
    assert(fs.name == "MikiriSlash" and fs.uses == 1 and fs.from["1/10"] == 1, "answer bookkeeping is wrong")
    assert(math.abs(fs.begin_at - 2 / 60) < 0.02 and math.abs(fs.len - 0.4) < 1e-6, "no-hit time is wrong")
    assert(fs.ok_n == 1 and math.abs(fs.ok_min - 11 / 60) < 0.02 and fs.kind == "counter", "caught hit is wrong")
    assert(moves.feedback and moves.feedback.text:sub(1, 2) == "OK", "no feedback after a caught hit")
    assert(#moves.hero_events == 2, "expected 2 notes, got " .. #moves.hero_events)
    -- a roll out of the idle stance
    hst.idx = 44; tick(5)
    hst.idx = 50; tick(1)
    h_dodge.pre({ 0, hunter, 2 })
    tick(1)
    local roll = ab.acts["1/50"]
    assert(roll and roll.from["1/44"] == 1 and roll.len == nil and roll.begin_at < 0.05, "roll was not learned")
    -- an attack that reaches me during the roll and does nothing shows how long the roll protects
    -- (only counted when I was not hit in the second before: after a hit the game lets attacks pass anyway)
    hst.idx = 44; tick(40)
    hst.idx = 50; tick(1)
    h_dodge.pre({ 0, hunter, 0 })
    tick(6)
    h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(2)
    tick(1)
    assert(roll.ok_n == 1 and math.abs(roll.ok_max - 0.1) < 0.03, "evaded hit not noted: " .. tostring(roll.ok_max))
    -- An attack that passes through me AFTER the counter has caught one says nothing about how long
    -- the counter protects (seen in the game: a mod that shields the hunter after a catch made
    -- Foresight Slash look good for 1.4 s). Only the catch counts.
    do
        local keep = {}
        for k, v in pairs(fs) do keep[k] = v end
        keep.from = {}
        for k, v in pairs(fs.from) do keep.from[k] = v end
        local feedback, n_events = moves.feedback, #moves.hero_events
        hst.idx = 44; tick(80)                -- (more than a second since anything hit me)
        hst.idx = 20; tick(2)
        h_nohit.pre({ 0, hunter, 0.4 })
        tick(10)
        h_mikiri.pre({ 0, hunter, hit_from(em_obj), 1 })
        tick(70)                              -- 1.2 s later the attack still touches me, and passes
        h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(2)
        tick(1)
        assert(fs.ok_n == 2 and fs.ok_max < 0.3 and fs.catch_n == 2 and fs.catch_max == fs.ok_max,
            "a pass after a catch must not stretch the counter: " .. tostring(fs.ok_n) .. " " .. tostring(fs.ok_max))
        -- A window that was stretched that way before is taken back, once three fresh catches all came
        -- much earlier ...
        local function catch_once(wait)
            hst.idx = 44; tick(5)
            hst.idx = 20; tick(2 + (wait or 0))
            h_mikiri.pre({ 0, hunter, hit_from(em_obj), 1 })
            tick(1)
        end
        local log_n = #logs
        fs.ok_max, fs.catch_n, fs.catch_max = 1.39, 0, nil
        for i = 1, 3 do
            catch_once(i == 1 and 8 or 0)     -- the first of them comes latest
            assert((fs.ok_max == 1.39) == (i < 3), "taken back with the third catch, not before: catch " .. i
                .. ", " .. tostring(fs.ok_max))
        end
        assert(fs.catch_n == 3 and fs.ok_max == fs.catch_max and fs.ok_max > 0.1 and fs.ok_max < 0.25,
            "taken back to the latest of the catches: " .. tostring(fs.ok_max))
        local told = false
        for i = log_n + 1, #logs do
            if logs[i]:find("MikiriSlash was remembered to protect until 1.39 s", 1, true) then told = true end
        end
        assert(told, "taking a window back must be said in the log")
        -- ... while a window that fits its catches is left alone
        fs.ok_max = 0.5
        catch_once()
        assert(fs.ok_max == 0.5 and fs.catch_n == 4, "a window of half a second must be believed: " .. tostring(fs.ok_max))
        -- the game's own catches are kept in the file and read from it again
        moves.save_all()
        local file = saved_tables["PracticeArena/answers_" .. wname .. ".json"]
        assert(file and file.acts["1/20"].catch_n == 4 and file.acts["1/20"].catch_max == fs.catch_max,
            "the catches must be saved with my own moves")
        local plain_load = json.load_file
        json.load_file = function(path) return deep_copy(saved_tables[path]) end
        moves.answers[wname] = nil
        tick(2)
        json.load_file = plain_load
        ab = moves.answers[wname]
        assert(ab and ab.acts["1/20"] ~= fs and ab.acts["1/20"].catch_n == 4
            and ab.acts["1/20"].catch_max == fs.catch_max and ab.acts["1/50"].ok_n == 1,
            "the catches must be read from the file again")
        fs, roll = ab.acts["1/20"], ab.acts["1/50"]
        -- (what follows knows this move as the first test left it)
        for k in pairs(fs) do fs[k] = nil end
        for k, v in pairs(keep) do fs[k] = v end
        moves.feedback = feedback
        while #moves.hero_events > n_events do table.remove(moves.hero_events) end
        hst.idx = 44; tick(80)
    end
    -- guarding: the game reports each guarded hit with its reaction level; a "just" one is a perfect guard
    local h_guard, h_apply = hooks["useGuardStamina"], hooks["applyDamage"]
    assert(h_guard and h_apply and hooks["requestUseSlidingStamina"] and hooks["set_ParryDamageReduceRate"],
        "research hooks missing")
    hnames[60] = "cWp01GuardStart"
    hst.idx = 44; tick(5)
    hst.idx = 60; tick(7)                 -- the guard has been up for 0.1 s
    local just = 0
    for i, name in ipairs(ENUM_NAMES) do if name == "JUST_GUARD" then just = i end end
    assert(h_guard.pre({ 0, { __addr = 1 }, just, 0, 0 }) == sdk.PreHookResult.CALL_ORIGINAL) -- someone else's
    assert(h_guard.pre({ 0, stamina_obj, 2, 3, 1 }) == sdk.PreHookResult.CALL_ORIGINAL)       -- an ordinary guard
    tick(1)
    local notes_before = #moves.hero_events
    h_guard.pre({ 0, stamina_obj, 0, 0, 1 })                                                  -- a hit that was not guarded
    tick(1)
    assert(#moves.hero_events == notes_before, "an unguarded hit must not be listed as a guard")
    assert(ab.acts["1/60"] == nil, "an ordinary guard must not count as a perfect one")
    hst.idx = 44; tick(5)
    hst.idx = 60; tick(7)
    h_guard.pre({ 0, stamina_obj, just, 0, 1 })
    h_apply.pre({ 0, status_obj, mock("damageinfo"), hunter })
    tick(1)
    local guard = ab.acts["1/60"]
    assert(guard and guard.kind == "guard" and guard.ok_n == 1 and math.abs(guard.ok_max - 0.1) < 0.03,
        "perfect guard not learned")
    assert(moves.feedback.text:find("perfect guard", 1, true), "no feedback after a perfect guard")
    local last_note = moves.hero_events[#moves.hero_events]
    assert(last_note.kind == "guard" and last_note.flag == true and last_note.label:find("JUST_GUARD", 1, true))
    assert(#moves.probe >= 1 and moves.probe[1].kind == "damage_info", "damage details were not recorded")
    check_json(moves.probe, "probe_hits.json")
    local found_guard_class = false
    for _, c in ipairs(moves.research_types) do if c == "cWp01GuardStart" then found_guard_class = true end end
    assert(found_guard_class, "the guard move's class was not queued for a type dump")
    assert(moves.pass_seen[wname .. ":1/50"] and moves.pass_seen[wname .. ":1/50"].n == 1, "passed attack not listed")
    -- the rows follow my state: idle -> the roll first; after the attack -> Foresight Slash first
    hst.idx = 44; tick(1)
    local lanes = moves.view.lanes
    assert(#lanes == 3 and lanes[1].label == "HunterDodge" and lanes[1].bright, "idle: the roll must come first")
    assert(lanes[2].label == "GuardStart" and lanes[2].bright and not lanes[3].bright,
        "idle: the guard is the second row, Foresight Slash (not reachable from idle) the dim third")
    assert(math.abs(lanes[1].e - lanes[1].s - 0.25) < 1e-6, "unknown length must use the assumed window")
    hst.idx = 10; tick(1)
    lanes = moves.view.lanes
    assert(lanes[1].label == "MikiriSlash" and lanes[1].bright and not lanes[2].bright, "after an attack: Foresight first")
    assert(lanes[1].s < 0.05 and math.abs(lanes[1].e - (fs.begin_at + 0.4)) < 0.01, "Foresight window is wrong")
    -- when to start it for a hit 0.3 s / 1.0 s away
    local on, wait = moves.lane_state(lanes[1], { { at = clock + 0.3, n = 2 } }, clock)
    assert(on == true and wait == nil)
    on, wait = moves.lane_state(lanes[1], { { at = clock + 1.0, n = 2 } }, clock)
    assert(on == false and math.abs(wait - (1.0 - lanes[1].e)) < 1e-6)
    moves.draw()
    -- started too early: the hit lands after the protection is over
    hst.idx = 20; tick(1); tick(36)
    h_dmg.pre({ 0, hunter, hit_from(em_obj) })
    tick(1)
    assert(moves.feedback.text:sub(1, 9) == "TOO EARLY", "feedback: " .. moves.feedback.text)
    -- started too late: the hit lands before the protection begins
    hst.idx = 10; tick(3)
    hst.idx = 20; tick(1)
    h_dmg.pre({ 0, hunter, hit_from(em_obj) })
    tick(1)
    assert(moves.feedback.text:sub(1, 8) == "TOO LATE", "feedback: " .. moves.feedback.text)
    assert(fs.uses == 1 and fs.ok_n == 1, "runs without a signal from the game must not be counted")
    moves.draw()

    tick(60)
    assert(#moves.summary >= 4, "menu summary missing")
    assert(type(moves.status_text()) == "string")
    check_json(moves.describe(), "moves_log.json")
    h_dmg.pre({ 0, hunter, hit_from(em_obj) }) -- something new to save, whenever the last timed save was
    tick(1)
    local n_saved = #saved
    moves.save_all()
    assert(#saved > n_saved, "learned moves were not saved")
    local found_answers = false
    for _, path in ipairs(saved) do
        if path == "PracticeArena/answers_" .. wname .. ".json" then found_answers = true end
    end
    assert(found_answers, "my own moves were not saved")

    -- The fight recorder. It writes down what the reader reads; run_smoke.py then plays the
    -- recording back through tools/replay and must come to the very same numbers. So this is a
    -- fight with a bit of everything in it: every move of the monster, hits that land, hits that
    -- are rolled through, a projectile, a faster monster, the monster gone for a moment, the
    -- hunter nowhere for a moment, a setting changed and learned moves forgotten on the way.
    -- (in a function of its own: a Lua function can have 200 local variables, and this one is full)
    ;(function()
        local trace = require("practice_arena.trace")
        -- up to here the script ran with nothing saved: recording is off then, nothing was recorded
        assert(not trace.active and trace.last == nil, "nothing may be recorded before it is asked for")
        for path in pairs(saved_tables) do
            assert(not path:find(TRACE_DIR, 1, true), "nothing may be recorded before it is asked for: " .. path)
        end
        moves.save_all()
        local plain_load = json.load_file
        json.load_file = function(path) return deep_copy(saved_tables[path]) end -- the reader's files, as in the game
        local hits_before = moves.stats.cue.hits
        trace.start()
        assert(trace.active and moves.tap, "the recorder did not start: " .. tostring(trace.state))
        assert(moves.stats.cue.hits == 0 and next(moves.books) == nil and hits_before > 0,
            "a recording begins with the reader started over: " .. tostring(moves.stats.cue.hits) .. " "
            .. tostring(next(moves.books)) .. " " .. tostring(hits_before))
        local seed = 20261223
        local function rnd(n)
            seed = (seed * 1103515245 + 12345) % 2147483648
            return (seed // 65536) % n
        end
        local function live_ball()
            if st.idx == 12 and st.frame >= 40 and st.frame <= 60 then return sweep_ball end
            if st.idx == 13 and st.frame >= 1 then return lunge_ball end
            if st.idx == 14 and st.frame >= 40 and st.frame <= 50 then return stab_ball end
            if st.idx == 15 and st.frame >= 30 and st.frame <= 40 then return snap_ball end
            if st.idx == 20 and (st.mot == 970 or st.mot == 971) and st.frame >= 10 and st.frame <= 20 then return jab_ball end
            return nil
        end
        local function on_me(ball)
            local sh = ball.get_TransformedShape()
            local c, r = sh.get_Center(), sh.get_Radius()
            local dx, dy, dz = c.x - hpos.x, c.y - 0.9, c.z - hpos.z
            return math.sqrt(dx * dx + dy * dy + dz * dz) <= r + 0.45
        end
        local function struck(col, result, hurts, owner)
            local hit = hit_from(owner or em_obj)
            local base = hit.call
            hit.call = function(self, n)
                if n == "get_AttackCollidable" then return col end
                return base(self, n)
            end
            h_touch.pre({ 0, hunter, hit }); h_touch.post(result)
            if hurts then h_dmg.pre({ 0, hunter, hit }) end
        end
        local pellet = { __addr = 700999, get_address = function(self) return self.__addr end } -- nobody's hitbox
        local picks = { 12, 13, 14, 15, 20, 5, 12, 14, 40, 40 }
        -- A beam: what a monster shoots is a game object of its own (a "shell", component app.AppShell,
        -- the shooter is its owner) with a collider switcher of its own. Move 40 shoots one from frame
        -- 30 to 60: 12 m long and 0.6 m thick, sweeping from the monster's left to its right. Its
        -- request sets have the ids 5 (nothing in it) and 9 (the beam).
        local shells = require("practice_arena.shells")
        local hbox = require("practice_arena.hitbox")
        names[40] = "cEm0099ActLaser"
        em_obj.get_Name = function() return "em0099_00" end
        local function beam_ends()
            local a = (st.frame - 45) * 0.03
            return vec(2 * math.sin(a), 1.0, 2 * math.cos(a)), vec(14 * math.sin(a), 1.0, 14 * math.cos(a))
        end
        local function typed(name) return function() return { get_full_name = function() return name end } end end
        local beam_go, beam_switcher
        local beam_col = { __addr = 701130, get_address = function(self) return self.__addr end,
            get_Enabled = function() return true end, get_GameObject = function() return beam_go end,
            get_TransformedShape = function()
                return { get_type_definition = function() return { get_name = function() return "CapsuleShape" end } end,
                    get_PosA = function() return (beam_ends()) end,
                    get_PosB = function() return select(2, beam_ends()) end,
                    get_Radius = function() return 0.6 end }
            end }
        local beam_rsc = {
            getRequestSetGroupsCount = function() return 1 end,
            getNumRequestSetsFromIndex = function() return 2 end,
            getRequestSetId = function(_, g, place) return 5 + place * 4 end,
            getNumCollidablesFromIndex = function(_, g, place) return place == 1 and 1 or 0 end,
            getCollidableFromIndex = function() return beam_col end,
            getRequestSetUserDataFromIndex = function() return { get_type_definition = typed("app.col_user_data.AttackParamShell") } end,
        }
        local function shell_object(addr, name, owner)
            local comp = { get_ShellOwner = function() return owner end, get_type_definition = typed("app.EmShellLaser") }
            local go = { __addr = addr, get_address = function(self) return self.__addr end, get_Name = function() return name end }
            local sw = { __addr = addr + 1, get_address = function(self) return self.__addr end,
                get_GameObject = function() return go end, get_RequestSetCollider = function() return beam_rsc end,
                get_AttackResourceIndex = function() return 0 end, get_type_definition = typed("app.ColliderSwitcher") }
            function go:call(what, t)
                if what == "getComponent(System.Type)" then
                    return type(t) == "table" and rawget(t, "__kind") == "typeof:app.AppShell" and comp or nil
                end
                if what == "get_Components" then return { get_elements = function() return { comp, sw } end } end
                return nil
            end
            comp.get_GameObject = function() return go end
            return go, sw
        end
        beam_go, beam_switcher = shell_object(701110, "em0099_00_shell_laser", em_obj)
        local _, my_shot = shell_object(701210, "wp03_shell_slash", hunter_obj)   -- a shell of my own: none of the reader's business
        local _, stray = shell_object(701310, "gm000_shell_rock", nil)            -- a shell that is nobody's
        local function beam_live() return st.idx == 40 and st.frame >= 30 and st.frame <= 60 end
        local function shoot()
            if beam_live() then
                activate["UInt32"].pre({ 0, beam_switcher, 5 })
                activate["Boolean,UInt32,UInt32"].pre({ 0, beam_switcher, st.frame == 30 and 1 or 0, 0, 9 })
                activate["Boolean,UInt32,UInt32"].pre({ 0, beam_switcher, 0, 0, 9 }) -- (asked twice in one update: read once)
            end
            if st.idx == 5 and st.frame >= 20 and st.frame <= 24 then
                activate["UInt32,UInt32"].pre({ 0, my_shot, 0, 9 })
                activate["UInt32,UInt32"].pre({ 0, stray, 0, 9 })
            end
        end
        local shells_before = shells.stats.shells
        names[31] = "app.cEm0099_00ActRoarNeverSeenBefore" -- a move no file knows: its name comes from the game
        local function f32(v) return (string.unpack("<f", string.pack("<f", v))) end
        local landed, rolled, shells_hit, beamed = 0, 0, 0, 0
        for round = 1, 120 do
            local pick = picks[rnd(#picks) + 1]
            -- where I stand: mostly where that move reaches, now and then anywhere
            if rnd(5) == 0 then
                hpos = vec(rnd(13) - 6 + rnd(10) / 10, 0, 1 + rnd(8) + rnd(10) / 10)
            elseif pick == 13 then
                hpos = vec(rnd(11) / 10 - 0.5, 0, 3 + rnd(9))
            elseif pick == 15 then
                hpos = vec(rnd(9) - 4 + rnd(10) / 10, 0, 3.5 + rnd(10) / 10)
            elseif pick == 20 then
                hpos = vec((rnd(2) == 0 and 4 or -4) + rnd(10) / 10 - 0.5, 0, 2.5 + rnd(10) / 10)
            elseif pick == 40 then
                hpos = vec(rnd(7) - 3 + rnd(10) / 10, 0, 4 + rnd(7))
            else
                hpos = vec(rnd(5) - 2 + rnd(10) / 10, 0, 2 + rnd(20) / 10)
            end
            -- (the game's numbers are 32-bit floats; the harness's own are not: both kinds)
            if round % 2 == 0 then hpos = vec(f32(hpos.x + 0.0123), 0, f32(hpos.z + 0.0456)) end
            -- (twice as fast now and then, and now and then at a speed that gives frames in between)
            st.step = round % 7 == 3 and 2 or (round % 7 == 5 and 1.3 or 1)
            hst.idx = 44
            start(7, 100); tick(8 + rnd(25))
            if round % 9 == 4 then h_enter.pre({ 0, char, 0 }); tick(20) end   -- the walk, begun anew
            if round % 8 == 6 then struck(pellet, 0, true, hunter_obj); tick(3) end -- my own barrel bomb
            if round % 8 == 2 then                                              -- something that is nobody's
                struck(pellet, 0, true, { __addr = 700998, get_address = function(self) return self.__addr end })
                tick(3)
            end
            if round % 10 == 5 then start(31, 631); tick(30) end
            if pick == 20 then
                start(21, 968); tick(20)
                start(20, rnd(2) == 0 and 970 or 971)
            else
                start(pick, 600 + pick)
            end
            local roll_at = round % 3 == 0 and (15 + rnd(35)) or nil
            for i = 1, 75 do
                if i == roll_at then
                    hst.idx = 50
                    h_dodge.pre({ 0, hunter, 2 }); h_nohit.pre({ 0, hunter, 0.4 })
                elseif roll_at and i == roll_at + 30 then
                    hst.idx = 44
                end
                shoot()
                tick(1)
                local ball = live_ball()
                if beam_live() then
                    local a, b = beam_ends()
                    if hbox.distance({ a.x, a.y, a.z, 0.6, b.x, b.y, b.z }, hpos.x, 0.9, hpos.z) <= 0.45 then
                        struck(beam_col, hst.idx == 50 and 2 or 0, hst.idx ~= 50, beam_go)
                        beamed = beamed + 1
                    end
                elseif ball and on_me(ball) then
                    if hst.idx == 50 then
                        struck(ball, 2, false); rolled = rolled + 1
                    else
                        struck(ball, 0, true); landed = landed + 1
                    end
                elseif pick == 5 and st.frame == 60 and round % 2 == 0 then
                    struck(pellet, 0, true); shells_hit = shells_hit + 1
                end
            end
            if round == 40 then
                st.dead = true; tick(12); st.dead = false; tick(12)      -- the monster is gone, and back
            elseif round == 60 then
                local there = player.position
                player.position = function() return nil end; tick(5)     -- the hunter is nowhere
                player.position = there
            elseif round == 70 then
                moves.set_preset(2, 0.2)                                  -- another answer picked in the menu
            elseif round == 50 then
                hunter.get_WeaponType = function() error("not now") end   -- no weapon type to be read
            elseif round == 52 then
                hunter.get_WeaponType = function() return -1 end          -- "INVALID", as the game has it at times
            elseif round == 54 then
                hunter.get_WeaponType = function() return 3 end
            elseif round == 80 then
                moves.show_single = false                                 -- hits seen once are no cue any more
            elseif round == 90 then
                moves.forget_answers()
            elseif round == 100 then
                moves.forget()                                            -- and everything about the monster
            end
        end
        st.step = 1
        assert(landed >= 20 and rolled >= 3 and shells_hit >= 2 and beamed >= 10, string.format(
            "the recorded fight must have hits in it: %d landed, %d rolled through, %d projectiles, %d by the beam",
            landed, rolled, shells_hit, beamed))
        -- the shells: found, their hitboxes read, the hits by them known for what they are
        local ps = shells.probe.shells["em0099_00_shell_laser"]
        assert(shells.stats.shells - shells_before >= 8 and ps and ps.n >= 5, "every beam is a shell of its own: "
            .. tostring(shells.stats.shells - shells_before))
        assert(ps.owner == "em0099_00" and ps.type == "app.EmShellLaser" and ps.max_shapes == 1 and ps.kinds.CapsuleShape
            and math.abs(ps.length - 12) < 1e-6 and math.abs(ps.radius - 0.6) < 1e-9 and ps.flag_on >= 1 and ps.flag_off > ps.flag_on,
            "what the probe says about the beam: " .. tostring(ps.owner) .. " " .. tostring(ps.length))
        assert(#ps.components == 2 and ps.collider[1] == "1 group(s)" and ps.collider[3]:find("id 9: 1 collidable", 1, true),
            "what the beam is made of: " .. tostring(ps.collider[3]))
        assert(shells.stats.hits_known >= beamed and shells.stats.no_set == 0 and #shells.probe.hits >= 3,
            "hits by the beam: " .. shells.stats.hits_known .. " of " .. beamed)
        local close = nil
        for _, d in ipairs(shells.probe.hits) do
            if d.collidable_of == "em0099_00_shell_laser" then close = d end
        end
        assert(close and close.heard_from and close.kind == "CapsuleShape" and close.shell_owner_collidable == "em0099_00"
            and close.actual_owner == "em0099_00_shell_laser", "the close look at a hit by the beam")
        assert(shells.probe.shells["wp03_shell_slash"] and shells.probe.shells["gm000_shell_rock"].owner == "none")
        local wanted = {}
        for _, name in ipairs(shells.types) do wanted[name] = true end
        assert(wanted["app.EmShellLaser"] and wanted["app.ColliderSwitcher"], "the types a shell is made of must be asked for")
        local c, geo = moves.stats.cue, moves.stats.geo
        assert(c.hits >= 40 and c.early >= 10 and c.early < c.hits, string.format(
            "the recorded fight must have cues that came in time and cues that did not: %d hits, %d early", c.hits, c.early))
        local id, n_frames = trace.active.id, trace.active.frames
        assert(moves.books["EM0099_00_0"].moves["2/31"].name == "RoarNeverSeenBefore", "the new move's name")
        assert(moves.answers["WP-1"], "a weapon type of -1 is a weapon like any other to the reader")
        trace.stop("harness")
        moves.set_preset(1, 0.1)
        moves.show_single = true
        -- Switched on in the menu, the recorder runs by itself: it begins when there is a monster -
        -- here in the middle of a fight, even of a move -, ends after its time and begins anew.
        local t_max, b_max = trace.MAX_SECONDS, trace.MAX_BYTES
        trace.MAX_SECONDS = 2
        hpos = vec(0.5, 0, 3)
        start(12, 612); tick(30)
        trace.update(true)
        assert(trace.active and trace.active.id ~= id and trace.state == "recording", "it must begin by itself: " .. trace.state)
        local id2 = trace.active.id
        for _ = 1, 110 do
            tick(1)
            local ball = live_ball()
            if ball and on_me(ball) then struck(ball, 0, true) end
            trace.update(true)
        end
        assert(trace.active and trace.active.id == id2, "two seconds are not over yet")
        start(14, 614)
        for _ = 1, 15 do tick(1); trace.update(true) end
        assert(trace.last.id == id2 and trace.last.why == "time limit", "its time is over: it must end")
        local id3 = trace.active and trace.active.id
        assert(id3 and id3 ~= id2, "... and the next one must begin with the next update")
        for _ = 1, 70 do
            tick(1)
            local ball = live_ball()
            if ball and on_me(ball) then struck(ball, 0, true) end
        end
        assert(trace.status_text():find("^recording 0:01, ") and #trace.summary() == 3, "menu text: " .. trace.status_text())
        -- no monster for a while: the recording ends
        trace.IDLE_SECONDS, st.dead = 0.5, true
        for _ = 1, 50 do tick(1); trace.update(true) end
        st.dead, trace.IDLE_SECONDS, trace.MAX_SECONDS = false, 10, t_max
        assert(not trace.active and trace.last.id == id3 and trace.last.why == "no monster" and trace.state == "waiting for a monster",
            "no monster: " .. tostring(trace.last.why) .. " / " .. trace.state)
        -- enough written: no new one until recording is switched off and on again
        tick(12)
        trace.MAX_BYTES = 1
        trace.update(true)
        assert(not trace.active and trace.blocked and trace.state:find("^stopped: "), "the limit: " .. trace.state)
        trace.update(false)
        assert(trace.blocked == nil and trace.state == "off" and trace.written == 0)
        trace.MAX_BYTES = b_max
        -- the reader switched off: nothing is recorded
        moves.enabled = false
        trace.update(true)
        assert(not trace.active and trace.state:find("^waiting for the move reader"), trace.state)
        moves.enabled = true
        trace.update(false)
        json.load_file = plain_load
        assert(not trace.active and moves.tap == nil and trace.last and n_frames > 9000, "the recorder did not stop cleanly")
        local first = saved_tables[TRACE_DIR .. id .. "_c0000.json"]
        local last_file = saved_tables[string.format("%s%s_c%04d.json", TRACE_DIR, id, n_frames // 600)]
        assert(first and first.start and first.count == 600 and type(first.frames[#first.frames]) == "string"
            and first.frames[#first.frames]:find("^F%d+,"), "the first file of a recording")
        assert(last_file and last_file.last == true and last_file.why == "harness", "the last file of a recording")
        -- both ways of writing numbers were used, and what is not numbers is there
        local seen = {}
        for n = 0, n_frames // 600 do
            for _, e in ipairs(saved_tables[string.format("%s%s_c%04d.json", TRACE_DIR, id, n)].frames) do
                if type(e) == "table" then
                    seen[e.k] = (seen[e.k] or 0) + 1
                else
                    if e:find("|P%-?%d") then seen.p9 = true end
                    if e:find("|Pd") then seen.p17 = true end
                    if e:find(";pd") then seen.m17 = true end
                    if e:find(";p%-?%d") then seen.m9 = true end
                    if e:find(";s[^;|]*:d") then seen.s17 = true end
                    if e:find(";e") then seen.entered = true end
                    if e:find("|Eh,t,") then seen.touch = true end
                    if e:find("|Eh,d,") then seen.damage = true end
                    if e:find("|S%d+;5y 9[yn]:") then seen.beam = (seen.beam or 0) + 1 end
                    if e:find("|S%d+;5y 9[yn]:[^/|]+/") then seen.beam_twice = true end
                    if e:find("|Eh,t,[^,]+,u,3/12,0,0,%d+") then seen.beam_hit = true end
                    for n in e:gmatch("|S(%d+);") do seen.shell_numbers = math.max(seen.shell_numbers or 0, tonumber(n)) end
                    if e:find("|H1,1,x") then seen.no_weapon = true end
                    if e:find("|H1,1,%-1") then seen.invalid_weapon = true end
                    if e:find("|Eh,t,[^,]+,h,") then seen.own = true end
                    if e:find("|Eh,t,[^,]+,u,") then seen.stranger = true end
                    if e:find("|Eh,t,[^,]+,m1,3/12,1,0") then seen.body = true end
                    if e:find("|Eh,t,[^,]+,m1,3/12,0,0") then seen.not_body = true end
                    if e:find("|En,dodge,") then seen.dodge = true end
                    if e:find("|En,nohit,[^,]+,0%.4") then seen.nohit = true end
                    if e:find(";x") then seen.gone = true end
                end
            end
        end
        for _, k in ipairs({ "mon", "mv", "act", "cfg", "ctl", "book", "p9", "p17", "m9", "m17", "s17", "entered", "touch",
            "damage", "dodge", "nohit", "own", "stranger", "body", "not_body", "shell", "no_weapon", "invalid_weapon" }) do
            assert(seen[k], "the recording has no '" .. k .. "' in it")
        end
        assert(seen.ctl == 2 and seen.cfg == 2 and seen.mon == 1, "what was done on the way: " .. seen.ctl .. " " .. seen.cfg)
        -- the beams: one line per update each, their hitbox read once; my own shell is left out
        assert(seen.beam and seen.beam > 200 and not seen.beam_twice and seen.beam_hit, "the beam in the recording: "
            .. tostring(seen.beam) .. " " .. tostring(seen.beam_twice) .. " " .. tostring(seen.beam_hit))
        assert(seen.shell and seen.shell == seen.shell_numbers and seen.shell >= 10, "every shell is told of once: "
            .. tostring(seen.shell) .. " " .. tostring(seen.shell_numbers))
        local owners = {}
        for n = 0, n_frames // 600 do
            for _, e in ipairs(saved_tables[string.format("%s%s_c%04d.json", TRACE_DIR, id, n)].frames) do
                if type(e) == "table" and e.k == "shell" then owners[e.name .. " " .. e.owner] = true end
            end
        end
        assert(owners["em0099_00_shell_laser m1"] and owners["gm000_shell_rock -"] and not next(owners, next(owners, next(owners))),
            "whose the shells in the recording are")
        local ended = saved_tables[TRACE_DIR .. id .. "_end.json"]
        assert(ended and ended.frames == n_frames and ended.log.stats.cue.hits == c.hits, "the end file of a recording")
        assert(saved_tables[TRACE_DIR .. id .. "_b1_moves_EM0099_00_0.json"]
            and saved_tables[TRACE_DIR .. id .. "_b1_hitboxes_EM0099_00_0.json"]
            and saved_tables[TRACE_DIR .. id .. "_b1_answers_" .. wname .. ".json"],
            "the files the reader read while recording must be kept with the recording")
        logs[#logs + 1] = string.format("harness: recorded a fight (%s): %d updates, %d landed, %d rolled through, "
            .. "%d projectiles; cue check: %d hits (%d early, %d late, %d fast, %d none), %d false alarms, %d jumped, "
            .. "%d withdrawn; recordings right %d of %d", id, n_frames, landed, rolled, shells_hit, c.hits, c.early, c.late,
            c.fast, c.none, c.false_recording + c.false_learned + c.false_shell, c.jumped, c.withdrawn,
            geo.ok, geo.n)
    end)()
    moves.forget()
    assert(next(moves.books["EM0099_00_0"].moves) == nil, "forget did not clear the moves")
    moves.forget_answers()
    assert(next(moves.answers[wname].acts) == nil, "forget did not clear my own moves")
    -- The hit table: hits the reader has not learned, from the game's own animation data
    -- (hit_table.lua). An animation that plays has a stretch in the table: from which of its frames
    -- to which its hitboxes are live. (In a function of its own: a function holds 200 names at most.)
    ;(function()
        local real_load2 = json.load_file
        local TABLE = "PracticeArena/hit_table_EM0099_00_0.json"
        local table_reads = 0
        -- (how long an animation is - which is what lets the table rule a mark out - is given only
        -- for the animations of the tests of that, further down)
        -- (1:895 is a blend of 1:896 and 1:897)
        local the_table = { version = 3, monster = "EM0099_00_0", n = 9, listed = 15, anims = {
            ["1:800"] = { { 30, 45, 4 } }, ["1:821"] = { { 43, 44, 2 } }, ["1:831"] = { { 0, 20, 2 } },
            ["1:840"] = { { 30, 45, 4 } }, ["1:850"] = { { 20, 40, 6 } }, ["1:880"] = { { 40, 50, 3 } },
            ["1:881"] = { { 5, 10, 3 } }, ["1:896"] = { { 60, 70, 3 } }, ["1:897"] = { { 64, 80, 3 } } },
            shells = { ["1:860"] = 10 },
            len = { ["1:860"] = 90, ["1:870"] = 200, ["1:880"] = 100, ["1:881"] = 20, ["1:896"] = 120, ["1:897"] = 110 },
            trees = { ["1:895"] = { "1:896", "1:897" } }, blends = 1 }
        json.load_file = function(path)
            if path == TABLE then
                table_reads = table_reads + 1
                return deep_copy(the_table)
            end
            return real_load2(path)
        end
        names[30], names[32], names[33], names[34], names[35] = "cEm0099ActPounce", "cEm0099ActSlam", "cEm0099ActSwipe",
            "cEm0099ActStomp", "cEm0099ActGore"
        local function touch()
            h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(3)
            h_dmg.pre({ 0, hunter, hit_from(em_obj) })
            tick(1)
        end
        local function count(view, what)              -- "cue": a cue of the table; "band"; "faint"; "own": a cue of the reader's own
            local n = 0
            for _, h in ipairs(view.hits) do
                local is = (h.band and "band") or (h.tab and (h.info and "faint" or "cue")) or (not h.info and "own") or "other"
                if is == what then n = n + 1 end
            end
            return n
        end
        local c = moves.stats.cue
        -- What is on the screen: the game's data has a row of its own above the rows of my moves
        -- (the screen is 2560 x 1440: the rows begin at y 1065, the row of the game's data is at
        -- 1043, "now" is at x 1051 and a second is 283.2 wide).
        local function drawn()
            draw.log = {}
            moves.draw()
            local log = draw.log
            draw.log = nil
            return log
        end
        local function purple(log)                    -- the purple that is drawn: bars in the row, and anything else
            local bars, other, lit = {}, 0, false
            for _, d in ipairs(log) do
                if d.h and d.c & 0xFFFFFF == 0xE040C0 then
                    if d.y == 1045 and d.h == 14 then
                        bars[#bars + 1] = d
                    elseif d.y == 1043 and d.h == 18 and d.w == 190 then
                        lit = true
                    else
                        other = other + 1
                    end
                end
            end
            return bars, other, lit
        end
        local function text_drawn(log, text)
            for _, d in ipairs(log) do
                if d.t == text then return d end
            end
            return nil
        end
        hpos = vec(0, 0, 3)
        -- switched off: no mark, and the file is not read
        start(7, 100); tick(200)
        start(30, 800); tick(6)
        assert(#moves.view.hits == 0 and table_reads == 0 and moves.view.from_table == nil,
            "switched off, the table says nothing and is not read: " .. #moves.view.hits .. " " .. table_reads)
        local log = drawn()
        local function title_of(drawn_log)
            for _, d in ipairs(drawn_log) do
                if d.t then return d end -- (the title is the first text that is drawn)
            end
            return nil
        end
        assert(not text_drawn(log, "Hitbox on (game data)") and #purple(log) == 0 and title_of(log) and title_of(log).y == 1043,
            "switched off: no row for the game's data: " .. tostring(title_of(log) and title_of(log).t))
        -- switched on: a cue for the stretch of the animation that plays, from its first frame on
        moves.use_table = true
        tick(1)
        local v = moves.view
        assert(#v.hits == 1 and v.hits[1].tab and not v.hits[1].info and not v.hits[1].band and v.hits[1].n == 2
            and v.from_table == true, "an animation never seen: its hit is on the timeline: " .. #v.hits)
        assert(math.abs((v.hits[1].at - clock) - (30 - 7) / 60) < 0.02 and math.abs(v.hits[1].dur - 15 / 60) < 0.02,
            "when its hitboxes go live, and for how long: " .. tostring(v.hits[1].at - clock) .. " " .. tostring(v.hits[1].dur))
        assert(v.hits[1].mv == moves.books["EM0099_00_0"].moves["2/30"], "it is a mark of the running move")
        -- on the screen: a row of its own, with the stretch as a thick purple bar - and no purple elsewhere
        log = drawn()
        local bars, other, lit = purple(log)
        assert(#bars == 1 and other == 0 and not lit and math.abs(bars[1].x - (1051 + 23 / 60 * 283.2)) < 6
            and math.abs(bars[1].w - 15 / 60 * 283.2) < 6,
            "the stretch is a bar in the row of the game's data: " .. #bars .. " " .. other)
        local label = text_drawn(log, "Hitbox on (game data)")
        assert(label and label.y == 1045 and label.x == 801 and not text_drawn(log, "no data for this animation"), "the row has its name")
        local title = title_of(log)
        assert(title and title.y == 1021 and title.t:find("[game data]", 1, true), "the title is above the row: " .. tostring(title and title.t))
        local green, red = 0, 0
        for _, d in ipairs(log) do
            if d.h and d.c & 0xFFFFFF == 0x40E060 then green = green + 1 end
            if d.h and d.c & 0xFFFFFF == 0x3030FF then red = red + 1 end
        end
        assert(green >= 1 and red == 0, "when to start my move is green in the rows of my moves, as ever: " .. green .. " " .. red)
        local now_line = nil
        for _, d in ipairs(log) do
            if d.h and d.c == 0xFFFFFFFF and d.w == 4 then now_line = d end
        end
        assert(now_line and now_line.y == 1040 and now_line.y + now_line.h > 1065 + 18, "the line of 'now' runs through the row as well")
        -- it comes: the cue check says where the cue came from
        tick(26)
        -- (the hitboxes are on now: the row's name says so)
        log = drawn()
        bars, other, lit = purple(log)
        assert(#bars == 1 and lit and other == 0 and text_drawn(log, "Hitbox ON (game data)") and bars[1].x < 1051
            and bars[1].x + bars[1].w > 1051, "while the stretch is running the row is lit")
        local hits_before = c.hits
        touch()
        local last = c.log[#c.log]
        assert(c.hits == hits_before + 1 and last.src == "table" and last.lead > 0.35 and last.lead < 0.5
            and last.name == "Pounce", "a hit that the table's cue foretold: " .. tostring(last.src) .. " " .. tostring(last.lead))
        -- from now on the reader has seen this animation for itself: its own mark is the cue, and the
        -- table's stretch is only drawn, as a band
        start(7, 100); tick(200)
        start(30, 800); tick(6)
        v = moves.view
        assert(count(v, "own") == 1 and count(v, "band") == 1 and count(v, "cue") == 0 and #v.hits == 2
            and v.from_table == nil, "an animation the reader knows: its own cue, and the table as a band: "
            .. count(v, "own") .. " " .. count(v, "band") .. " " .. count(v, "cue"))
        for _, h in ipairs(v.hits) do
            assert(not h.band or (h.tab and h.info == true and math.abs(h.dur - 0.25) < 0.02), "a band is no cue")
        end
        moves.draw()
        -- the hit lands late in that stretch, a while after the reader's own mark: the band, which
        -- is only drawn, must not be taken for the mark that foretold it
        tick(38); touch()
        last = c.log[#c.log]
        assert(last.name == "Pounce" and last.src == "learned" and last.what ~= "none" and not last.faint,
            "a band is not followed by the cue check: " .. tostring(last.src) .. " " .. tostring(last.what))
        -- another animation of a move whose hit is known: the timeline has a cue for that time already
        start(7, 100); tick(200)
        start(33, 830); tick(12); touch()
        start(7, 100); tick(200)
        start(33, 831); tick(3)
        v = moves.view
        assert(count(v, "own") >= 1 and count(v, "cue") == 0 and count(v, "band") == 0,
            "a stretch the timeline has a cue for gets none from the table: " .. count(v, "own") .. " " .. count(v, "cue"))
        -- a cue of the reader's own a little later than the table's: they are two marks. The hit
        -- comes when the reader's own says, and that cue has been up since the move began
        start(7, 100); tick(200)
        start(32, 820); tick(60); touch()
        start(7, 100); tick(200)
        start(32, 821); tick(10)
        v = moves.view
        assert(count(v, "own") == 1 and count(v, "cue") == 1, "both are on the timeline: " .. count(v, "own") .. " " .. count(v, "cue"))
        -- (the animation speeds up for a moment: the table's mark, which goes by the frame, moves
        -- away from the reader's own, which goes by the clock here)
        st.step = 2
        tick(5)
        st.step = 1
        tick(45); touch()
        last = c.log[#c.log]
        assert(last.name == "Slam" and last.src == "learned" and last.what == "early" and last.lead > 0.95,
            "the table's mark does not take the place of the reader's own in the cue check: " .. tostring(last.src)
            .. " " .. tostring(last.what) .. " " .. tostring(last.lead))
        -- a cue of the table, and nothing comes: counted apart
        local false_own = c.false_learned + c.false_recording
        start(7, 100); tick(200)
        start(34, 840); tick(120)
        assert(c.false_table == 1 and c.false_learned + c.false_recording == false_own
            and c.false_log[#c.false_log].src == "table",
            "a false alarm of the table: " .. tostring(c.false_table))
        -- far from the monster the table's mark is a faint one
        hpos = vec(0, 0, 40)
        start(7, 100); tick(5)
        start(34, 840); tick(6)
        v = moves.view
        assert(count(v, "faint") == 1 and count(v, "cue") == 0, "far away: faint: " .. count(v, "faint"))
        hpos = vec(0, 0, 3)
        tick(1)
        assert(count(moves.view, "cue") == 1, "near again: a cue")
        -- an enraged monster plays its animations faster: the stretch comes sooner by the clock
        st.step = 2
        start(7, 100); tick(40)
        start(34, 840); tick(8)
        v = moves.view
        -- (14 frames to go: a quarter of a second at the usual speed, an eighth at this one; the
        -- reader does not go by an animation's first steps, is catching up, and says a sixth)
        assert(count(v, "cue") == 1 and v.hits[1].at - clock > 0.11 and v.hits[1].at - clock < 0.2,
            "a faster animation: " .. tostring(v.hits[1] and v.hits[1].at - clock))
        st.step = 1
        start(7, 100); tick(40)
        -- the menu says what there is, and the file was read once
        local said = false
        for _ = 1, 120 do
            tick(1)
            for _, line in ipairs(moves.summary) do
                if line == "Game data: 10 animations of Monster 99 are known to switch attack hitboxes on" then said = true end
            end
        end
        assert(said and table_reads == 1, "the menu says what the table holds; it is read once: " .. table_reads)
        moves.use_table = false
        start(7, 100); tick(5)
        start(34, 840); tick(6)
        assert(#moves.view.hits == 0, "switched off again: nothing")

        -- What the table rules out. The monster's body hits only inside a stretch of the animation
        -- that is playing; a projectile that hits was made before it hit.
        moves.use_table = true
        names[36], names[37], names[38], names[39] = "cEm0099ActLie", "cEm0099ActFling", "cEm0099ActBlast", "cEm0099ActLoad"
        local nobody = { __addr = 700997, get_address = function(self) return self.__addr end }
        local function struck_by(col)                 -- sweep_ball: the monster's own body; nobody: a projectile
            local hit = hit_from(em_obj)
            local base = hit.call
            hit.call = function(self, n)
                if n == "get_AttackCollidable" then return col end
                return base(self, n)
            end
            h_touch.pre({ 0, hunter, hit }); h_touch.post(3)
            h_dmg.pre({ 0, hunter, hit })
            tick(1)
        end
        -- an animation without any stretch (the monster lies on the ground): a hit of its body that
        -- was learned there cannot be
        start(7, 100); tick(200)
        start(36, 870); tick(30); struck_by(sweep_ball)
        local lie = moves.books["EM0099_00_0"].moves["2/36"].pts[1]
        assert(lie.src == "body" and lie.mkey == "1:870", "a hit of the body, learned: " .. tostring(lie.src))
        local out_before = moves.stats.ruled_out or 0
        start(7, 100); tick(200)
        start(36, 870); tick(6)
        assert(#moves.view.hits == 0 and moves.stats.ruled_out > out_before,
            "the body cannot hit in an animation that never switches a hitbox on: " .. #moves.view.hits)
        log = drawn()
        assert(text_drawn(log, "Hitbox on (game data)") and #purple(log) == 0 and not text_drawn(log, "no data for this animation"),
            "an animation that switches no hitbox on: the row is there, and empty")
        moves.use_table = false
        tick(1)
        assert(count(moves.view, "own") == 1, "without the table it is shown as before")
        moves.use_table = true
        -- an animation with a stretch from frame 40 to 50: a hit at 45 stands, one at 81 cannot be
        start(7, 100); tick(200)
        start(37, 880); tick(45); struck_by(sweep_ball); tick(35); struck_by(sweep_ball)
        start(7, 100); tick(200)
        start(37, 880); tick(6)
        v = moves.view
        local stands = nil
        for _, h in ipairs(v.hits) do
            if not h.tab then stands = h end
        end
        assert(count(v, "own") == 1 and count(v, "band") == 1 and #v.hits == 2 and math.abs((stands.at - clock) - 39 / 60) < 0.05,
            "a learned hit inside a stretch stands, one far outside it goes: " .. count(v, "own"))
        -- an animation that has been seen: its stretch is in the row all the same, as thick, and the
        -- learned hit is where it was, red across the rows of my moves
        log = drawn()
        bars, other = purple(log)
        local reds = 0
        for _, d in ipairs(log) do
            if d.h and d.c & 0xFFFFFF == 0x3030FF and d.y == 1065 then reds = reds + 1 end
        end
        assert(#bars == 1 and other == 0 and math.abs(bars[1].x - (1051 + 34 / 60 * 283.2)) < 6 and reds == 1,
            "a seen animation: the game's stretch in its row, the learned hit in mine: " .. #bars .. " " .. reds)
        -- a stretch that was watched counts like one of the table: with hitboxes seen live from
        -- frame 75 to 90, the hit at frame 81 is inside one
        local b99 = moves.books["EM0099_00_0"]
        b99.live["1:880"], b99.merged = { { 75, 90 } }, nil
        tick(1)
        assert(count(moves.view, "own") == 2, "a learned hit inside a watched stretch stands: " .. count(moves.view, "own"))
        b99.live["1:880"], b99.merged = nil, nil
        tick(1)
        assert(count(moves.view, "own") == 1, "(and goes again without it)")
        -- the same move with another, shorter animation: the hit learned at 0.75 s lies after that
        -- animation has ended - what plays then is not known, the mark stands
        start(7, 100); tick(200)
        start(37, 881); tick(6)
        assert(count(moves.view, "own") >= 1, "a moment after the playing animation is not ruled on")
        -- a projectile hit learned in a move that makes none, after a move that makes none: chance
        start(7, 100); tick(200)
        start(38, 870); tick(30); struck_by(nobody)
        local blast = moves.books["EM0099_00_0"].moves["2/38"].pts[1]
        assert(blast.src == "shell", "a hit by a projectile, learned: " .. tostring(blast.src))
        start(7, 100); tick(200)
        start(38, 870); tick(6)
        assert(#moves.view.hits == 0, "no animation of this move or of the one before makes a projectile: " .. #moves.view.hits)
        -- the move before made one: it may be that one
        start(7, 100); tick(200)
        start(39, 860); tick(30)
        start(38, 870); tick(6)
        assert(count(moves.view, "own") == 1, "the move before made a projectile: the hit stands")
        -- a hit from before body and projectile were told apart is left alone
        blast.src = nil
        start(7, 100); tick(200)
        start(38, 870); tick(6)
        assert(count(moves.view, "own") == 1, "a hit nobody knows the kind of is not ruled on")
        blast.src = "shell"
        -- two moves back does not count: what was made then has long landed
        start(7, 100); tick(200)
        start(39, 860); tick(30)
        start(7, 100); tick(30)
        start(38, 870); tick(6)
        assert(#moves.view.hits == 0, "a projectile made two moves ago is not this hit")
        -- an animation the table has no length for (a blend): nothing is ruled on
        names[43] = "cEm0099ActBlend"
        start(7, 100); tick(200)
        start(43, 890); tick(30); struck_by(sweep_ball)
        start(7, 100); tick(200)
        start(43, 890); tick(6)
        assert(count(moves.view, "own") == 1, "an animation of unknown length is not ruled on")
        log = drawn()
        assert(text_drawn(log, "Hitbox on (game data)") and text_drawn(log, "no data for this animation") and #purple(log) == 0,
            "an animation the table knows nothing of: the row says so")
        -- A blend of animations stands for them: the stretches of both as one, from frame 60 to 80
        names[44] = "cEm0099ActCharge"
        start(7, 100); tick(200)
        start(44, 895); tick(6)
        v = moves.view
        assert(#v.hits == 1 and count(v, "cue") == 1 and math.abs((v.hits[1].at - clock) - (60 - 6) / 60) < 0.03
            and math.abs(v.hits[1].dur - 20 / 60) < 0.02,
            "a blend never seen: the stretches of its animations are on the timeline: " .. #v.hits)
        -- and it is ruled on as far as the shorter of the two goes: a hit of the body learned at
        -- its frame 20 cannot be
        tick(14); struck_by(sweep_ball)
        start(7, 100); tick(200)
        start(44, 895); tick(6)
        v = moves.view
        assert(count(v, "own") == 0 and count(v, "band") == 1 and count(v, "cue") == 0,
            "a blend that has been seen: its stretch is a strip, a learned hit outside it goes: " .. count(v, "own"))
        moves.use_table = false

        -- A recorded fight with the table: the recorder writes down that it is used and keeps the
        -- table with the recording (the playback outside the game must come to the same numbers).
        local trace = require("practice_arena.trace")
        saved_tables[TABLE] = nil
        moves.save_all()
        json.load_file = function(path) return deep_copy(saved_tables[path]) end
        trace.start()
        assert(trace.active and moves.tap, "the recorder did not start: " .. tostring(trace.state))
        start(7, 100); tick(30)
        moves.use_table = true
        start(34, 840); tick(20)
        assert(#moves.view.hits == 0, "the monster has no table yet: nothing")
        -- its table is made while the fight goes on (hit_table.step): the reader is told
        saved_tables[TABLE] = deep_copy(the_table)
        moves.table_ready("EM0099_00_0")
        start(7, 100); tick(100)
        start(34, 840); tick(120)                     -- a cue of the table, and nothing comes
        start(7, 100); tick(200)
        start(35, 850); tick(25); touch()             -- a cue of the table, and it comes
        tick(60)
        local id, cue = trace.active.id, moves.stats.cue
        assert(cue.false_table == 1 and cue.hits == 1 and cue.log[#cue.log].src == "table",
            "the recorded fight has a hit and a false alarm of the table: " .. tostring(cue.false_table) .. " " .. cue.hits)
        trace.stop("harness: the hit table")
        moves.use_table = false
        json.load_file = real_load2
        assert(saved_tables[TRACE_DIR .. id .. "_b1_hit_table_EM0099_00_0.json"] == nil
            and saved_tables[TRACE_DIR .. id .. "_b2_hit_table_EM0099_00_0.json"],
            "the table the reader read - the second time it asked - is kept with the recording")
        local told, ready = false, false
        for path, t in pairs(saved_tables) do
            if path:sub(1, #TRACE_DIR + #id + 2) == TRACE_DIR .. id .. "_c" then
                for _, e in ipairs(t.frames) do
                    if type(e) == "table" and e.k == "cfg" and e.use_table == true then told = true end
                    if type(e) == "table" and e.k == "ctl" and e.what == "table EM0099_00_0" then ready = true end
                end
            end
        end
        assert(told and ready, "the recording says that the table was switched on, and when it was there")
        saved_tables[TABLE] = nil
        logs[#logs + 1] = "harness: hit table in the move reader ok"
    end)()

    -- Projectiles, by where I stand (moves.lua: watch_shells). A bolt of lightning is announced: a
    -- shell without a hitbox appears where it will strike, a second ahead. Which kind announces
    -- which strike is learned by watching; then a live announcement is a mark - a cue when the
    -- strike will be on me, a faint one when not. And a learned projectile hit whose moment keeps
    -- coming with no projectile there was chance. (In a function of its own, as above.)
    ;(function()
        local shells = require("practice_arena.shells")
        local real_take, real_note, real_load3 = shells.take, shells.note_hit, json.load_file
        local live_now, hit_shell = {}, nil           -- the shells that are live: id -> { name, sets, shapes }
        shells.take = function()
            local ids, out = {}, {}
            for id in pairs(live_now) do ids[#ids + 1] = id end
            table.sort(ids)
            for i, id in ipairs(ids) do
                local sh = live_now[id]
                out[i] = { key = 800000 + id, id = id, owner = 700800, name = sh.name, sets = sh.sets, shapes = sh.shapes }
            end
            return out
        end
        shells.note_hit = function(_, ev) ev.shell = hit_shell end
        local MARK, BOLT, BEAM = "Em0099_Shell#MARK", "Em0099_Shell#BOLT", "Em0099_Shell#BEAM"
        local function mark(id, x, z, name) live_now[id] = { name = name or MARK, sets = "p", shapes = { { x, 0, z, 0 } } } end
        local function bolt(id, x, z, name) live_now[id] = { name = name or BOLT, sets = "15y", shapes = { { x, 0, z, 2.0 } } } end
        local function beam(id, x, z) live_now[id] = { name = BEAM, sets = "3y", shapes = { { x, 0, z, 0.8, x, 0, z + 9 } } } end
        local function gone(id) live_now[id] = nil end
        local nobody = { __addr = 700998, get_address = function(self) return self.__addr end }
        local function shell_hit(id)                  -- the hunter is hit by a projectile (that shell, or one nobody knows)
            hit_shell = id
            local hit = hit_from(em_obj)
            local base = hit.call
            hit.call = function(self, n)
                if n == "get_AttackCollidable" then return nobody end
                return base(self, n)
            end
            h_touch.pre({ 0, hunter, hit }); h_touch.post(3)
            h_dmg.pre({ 0, hunter, hit })
            tick(1)
            hit_shell = nil
        end
        local function marks(view, what)              -- "told": announced strikes; "learned": learned projectile hits
            local out = {}
            for _, h in ipairs(view.hits) do
                local is = h.shell and (h.id.marker and "told" or "learned") or "other"
                if is == what then out[#out + 1] = h end
            end
            return out
        end
        local book = moves.books["EM0099_00_0"]
        local c = moves.stats.cue
        names[41], names[42] = "cEm0099ActStorm", "cEm0099ActHowl"
        assert(moves.use_shells == true, "projectiles are judged by where I stand unless that is switched off")

        -- A learned projectile hit that told me to act, and nothing came, has cried wolf. First, while
        -- no projectile of this monster has been followed: nothing touching me is all there is to go
        -- by - and when I have just been hit (nothing can touch me then) that says nothing.
        names[46] = "cEm0099ActSpit"
        local function body_hit()
            h_touch.pre({ 0, hunter, hit_from(em_obj) }); h_touch.post(3)
            h_dmg.pre({ 0, hunter, hit_from(em_obj) })
            tick(1)
        end
        for _ = 1, 2 do
            start(7, 100); tick(200)
            start(46, 930); tick(30); shell_hit(nil)
        end
        local spit = book.moves["2/46"].pts[1]
        assert(spit.src == "shell" and spit.n == 2 and spit.fa == nil, "a projectile hit taken twice: " .. tostring(spit.n))
        local wolves = moves.stats.wolf or 0
        start(7, 100); tick(200)
        start(46, 930); tick(3); body_hit(); tick(70)
        assert(spit.fa == nil, "nothing is known of its projectiles, and nothing could touch me: " .. tostring(spit.fa))
        start(7, 100); tick(200)
        start(46, 930); tick(20)
        assert(#marks(moves.view, "learned") == 1, "a cue, as before")
        tick(80)
        assert(spit.fa == 1 and moves.stats.wolf == wolves + 1, "on my feet, and nothing touched me: it cried wolf: " .. tostring(spit.fa))
        start(7, 100); tick(200)
        start(46, 930); tick(20)
        assert(#marks(moves.view, "learned") == 0, "once, for a hit taken twice: it is not shown any more")
        assert(next(book.watched) == nil, "while no projectile of the monster has been followed, no play of an animation counts as watched")

        -- a volley nobody has seen: a shell without a hitbox, and a second later a ball at its place
        hpos = vec(30, 0, 30)
        start(7, 100); tick(200)
        start(41, 900); tick(10)
        mark(1, 5, 5); tick(1)
        local t_mark = clock
        mark(90, 50, 50, "Em0099_Shell#OTHER")        -- (another one, elsewhere: it announces nothing)
        tick(30)
        assert(#marks(moves.view, "told") == 0 and next(book.tele) == nil, "a shell that announces nothing known is no mark")
        tick(30); gone(1); bolt(2, 5, 5); tick(1)
        gone(90)
        assert(book.tele["Em0099_Shell#OTHER"] == nil, "a shell elsewhere did not announce this strike")
        local t = book.tele[MARK]
        assert(t and t.to == BOLT and t.n == 1 and math.abs(t.d - (clock - t_mark)) < 0.01 and #t.shapes == 1
            and t.shapes[1][1] == 0 and t.shapes[1][3] == 0 and t.shapes[1][4] == 2.0,
            "a hitbox appears where a shell without one was: that kind announces this strike, this long ahead")
        tick(29); gone(2); tick(12)
        assert(math.abs(t.dur - 0.48) < 0.04, "and how long the strike lasts: " .. tostring(t.dur))

        -- the next one, where I stand: a cue from the moment it is announced
        start(7, 100); tick(200)
        start(41, 900); tick(10)
        hpos = vec(8, 0, 8)
        mark(3, 8, 8); tick(1)
        local m = marks(moves.view, "told")
        assert(#m == 1 and not m[1].info and m[1].n == 2 and math.abs((m[1].at - clock) - t.d) < 0.01 and m[1].dur == t.dur
            and m[1].mv == book.moves["2/41"], "an announced strike that will be on me: a cue, a second ahead: " .. #m)
        hpos = vec(30, 0, 30); tick(1)
        m = marks(moves.view, "told")
        assert(#m == 1 and m[1].info == true, "I have walked away: it will not be on me - faint")
        hpos = vec(9.5, 0, 8); tick(1)
        m = marks(moves.view, "told")
        assert(#m == 1 and not m[1].info, "a step and a half from its middle is inside a ball of 2 m: a cue again")
        hpos = vec(8, 0, 8)
        moves.draw()
        tick(58); gone(3); bolt(4, 8, 8); tick(1)
        assert(#marks(moves.view, "told") == 0, "the strike is there: its announcement is no mark any more")
        local hits_before = c.hits
        shell_hit(4)
        local last = c.log[#c.log]
        assert(c.hits == hits_before + 1 and last.src == "shell" and last.what == "early" and last.lead > 0.9 and last.name == "Storm",
            "the cue check: the cue was up a second before the bolt hit: " .. tostring(last.what) .. " " .. tostring(last.lead))
        tick(17); gone(4); tick(12)
        local pt = book.moves["2/41"].pts[1]
        assert(#book.moves["2/41"].pts == 1 and pt.src == "shell" and pt.kind == BOLT and t.n == 2,
            "the hit is noted with the kind of projectile it was: " .. tostring(pt.kind))

        -- a projectile hit of a kind that is announced is not shown by itself
        start(7, 100); tick(200)
        start(41, 900); tick(20)
        assert(#moves.view.hits == 0, "a learned hit of an announced kind gives way to the announcement: " .. #moves.view.hits)
        mark(5, 20, 20)
        moves.use_shells = false
        tick(1)
        assert(#marks(moves.view, "learned") == 1 and #marks(moves.view, "told") == 0,
            "switched off: the learned hit as before, and no announcement")
        moves.use_shells = true
        tick(1)
        assert(#marks(moves.view, "learned") == 0 and #marks(moves.view, "told") == 1 and marks(moves.view, "told")[1].info == true,
            "switched on again")
        gone(5)

        -- a beam starts where a shell without a hitbox was, too - but where it goes is not known:
        -- it is no announcement. Nor is a shell that comes with its strike.
        start(7, 100); tick(200)
        mark(6, 2, 2); tick(61); gone(6); beam(7, 2, 2); tick(1)
        assert(book.tele[MARK] == t and t.n == 2 and t.to == BOLT, "a beam is not an announced strike")
        tick(17); gone(7); tick(12)
        mark(8, 1, 1, "Em0099_Shell#AURA"); tick(12); bolt(9, 1, 1, "Em0099_Shell#PULSE"); tick(1)
        assert(book.tele["Em0099_Shell#AURA"] == nil, "a strike that comes with its shell was not announced")
        gone(8); gone(9); tick(200)
        -- an announcement may be gone a moment before its strike comes
        mark(13, 3, 3, "Em0099_Shell#EARLY"); tick(61); gone(13); tick(19); bolt(14, 3, 3, "Em0099_Shell#LATE"); tick(1)
        assert(book.tele["Em0099_Shell#EARLY"] and math.abs(book.tele["Em0099_Shell#EARLY"].d - 80 / 60) < 0.01,
            "a strike a third of a second after its announcement went is still that one's")
        gone(14); tick(200)

        -- a projectile hit that was learned by being hit, in a move that shoots nothing: chance.
        -- Its moment comes twice with no projectile there: it is not shown any more.
        start(42, 910); tick(30); shell_hit(nil)
        local howl = book.moves["2/42"].pts[1]
        assert(howl.src == "shell" and howl.kind == nil and howl.miss == nil, "a hit by a projectile nobody followed")
        howl.n = 20 -- (a hit taken often: crying wolf a few times does not take it away - see below)
        for run = 1, 2 do
            start(7, 100); tick(200)
            start(42, 910); tick(20)
            assert(#marks(moves.view, "learned") == 1, "shown as before, run " .. run)
            tick(60)
            assert(howl.miss == run and howl.seen == nil, "its moment came and no projectile was there: " .. tostring(howl.miss))
            assert(howl.fa == run, "and it had told me to act: " .. tostring(howl.fa))
        end
        start(7, 100); tick(200)
        start(42, 910); tick(20)
        assert(#moves.view.hits == 0, "twice: it was chance, and is not shown")
        moves.use_shells = false
        tick(1)
        assert(#marks(moves.view, "learned") == 1, "switched off: every learned hit as before")
        moves.use_shells = true
        -- being hit there again brings it back
        tick(10); shell_hit(nil)
        assert(howl.miss == nil and howl.fa == nil and howl.n == 21, "hit there again: it does come")
        start(7, 100); tick(200)
        start(42, 910); tick(20)
        assert(#marks(moves.view, "learned") == 1, "and is shown again")
        -- a projectile that nothing announced is live around its moment: that may be it
        beam(10, 40, 40); tick(20); gone(10); tick(40)
        assert(howl.seen == 1 and howl.miss == nil, "a projectile was there: " .. tostring(howl.seen))
        -- an announced strike around its moment does not count: that one has its own mark
        start(7, 100); tick(150)
        mark(11, 40, 40); tick(50)
        start(42, 910); tick(11)
        gone(11); bolt(12, 40, 40); tick(18); gone(12); tick(40)
        assert(howl.seen == 1 and howl.miss == 1, "only an announced strike was there: " .. tostring(howl.seen)
            .. " " .. tostring(howl.miss))
        assert(howl.fa == 2, "(neither projectile was of a kind it is known to be, or at me: " .. tostring(howl.fa) .. ")")

        -- Crying wolf, with the monster's projectiles followed. A cue that is taken back with its
        -- move a moment before its time had told me to act all the same.
        names[45] = "cEm0099ActSnarl"
        for _ = 1, 2 do
            start(7, 100); tick(200)
            start(45, 920); tick(30); shell_hit(nil)
        end
        local snarl = book.moves["2/45"].pts[1]
        assert(#book.moves["2/45"].pts == 1 and snarl.n == 2 and snarl.fa == nil, "a projectile hit taken twice: " .. tostring(snarl.n))
        start(7, 100); tick(200)
        start(45, 920); tick(22)
        assert(#marks(moves.view, "learned") == 1, "a cue, a moment before its time")
        start(7, 100); tick(60)
        assert(snarl.fa == 1, "taken back with its move, and nothing came: " .. tostring(snarl.fa))
        tick(140)
        start(45, 920); tick(20)
        assert(#marks(moves.view, "learned") == 0, "not shown any more")
        -- a cue that never came close to its time told me nothing
        names[47] = "cEm0099ActGrowl"
        for _ = 1, 2 do
            start(7, 100); tick(200)
            start(47, 940); tick(90); shell_hit(nil)
        end
        local growl = book.moves["2/47"].pts[1]
        start(7, 100); tick(200)
        start(47, 940); tick(20)
        assert(growl.n == 2 and #marks(moves.view, "learned") == 1, "a cue, more than a second ahead")
        start(7, 100); tick(200)
        assert(growl.fa == nil, "its move ended long before its time: " .. tostring(growl.fa))
        start(47, 940); tick(70)
        start(7, 100); tick(200)
        assert(growl.fa == 1, "a third of a second before its time: " .. tostring(growl.fa))
        -- a projectile's hitbox at me at its moment (it may have gone through me): no wolf
        snarl.fa = nil
        start(45, 920); tick(25); bolt(40, 9.5, 8, "Em0099_Shell#STRAY"); tick(10); gone(40); tick(60)
        assert(snarl.fa == nil, "something was at me: " .. tostring(snarl.fa))
        -- the hit is of a kind that is followed, and one of that kind is there at its moment, far
        -- from me: it was real, and passed me by
        start(7, 100); tick(200)
        start(45, 920); tick(29); bolt(41, 8, 8, "Em0099_Shell#STRAY"); tick(1); shell_hit(41); gone(41)
        assert(snarl.kind == "Em0099_Shell#STRAY" and snarl.n == 3, "the kind of projectile that hit: " .. tostring(snarl.kind))
        snarl.n = 4
        start(7, 100); tick(200)
        start(45, 920); tick(25); bolt(42, 40, 40, "Em0099_Shell#STRAY"); tick(10); gone(42); tick(60)
        assert(snarl.fa == nil, "one of its kind was there, elsewhere: " .. tostring(snarl.fa))
        -- one of another kind, elsewhere, says nothing about it. Twice, for a hit taken four times
        start(7, 100); tick(200)
        start(45, 920); tick(25); beam(43, 40, 40); tick(10); gone(43); tick(60)
        assert(snarl.fa == 1, "another kind, elsewhere: " .. tostring(snarl.fa))
        start(7, 100); tick(200)
        start(45, 920); tick(20)
        assert(#marks(moves.view, "learned") == 1, "once is not enough for a hit taken four times")
        tick(70)
        assert(snarl.fa == 2, "twice: " .. tostring(snarl.fa))
        start(7, 100); tick(200)
        start(45, 920); tick(20)
        assert(#marks(moves.view, "learned") == 0, "twice is")
        -- I have just been hit, and nothing of the monster's is at me: it cries wolf all the same
        tick(10); shell_hit(nil)
        assert(snarl.fa == nil and snarl.n == 5, "hit there again: " .. tostring(snarl.n))
        start(7, 100); tick(200)
        start(45, 920); tick(3); body_hit(); tick(70)
        assert(snarl.fa == 1, "down, and nothing was at me: " .. tostring(snarl.fa))
        -- ... but not when a projectile's hitbox was: it may have gone through me
        start(7, 100); tick(200)
        start(45, 920); tick(3); body_hit(); tick(21); bolt(44, 8, 8.5, "Em0099_Shell#OTHER"); tick(10); gone(44); tick(60)
        assert(snarl.fa == 1, "down, and something was at me: " .. tostring(snarl.fa))
        -- a hit that goes on runs over the mark of a second hit: that one was touched - no wolf
        names[48] = "cEm0099ActDrone"
        for _ = 1, 2 do
            start(7, 100); tick(200)
            start(48, 950); tick(30); shell_hit(nil); tick(19); shell_hit(nil)
        end
        local drone = book.moves["2/48"].pts
        assert(#drone == 2 and drone[1].n == 2 and drone[2].n == 2, "two projectile hits in one move: " .. #drone)
        start(7, 100); tick(200)
        start(48, 950); tick(30)
        for _ = 1, 22 do shell_hit(nil) end
        tick(80)
        assert(drone[1].fa == nil and drone[2].fa == nil, "one hit that lasted over both marks: neither cried wolf")
        -- a hit of the monster's body is not judged this way (where I stand decides that)
        names[51] = "cEm0099ActNip"
        for _ = 1, 2 do
            start(7, 100); tick(200)
            start(51, 980); tick(30); body_hit()
        end
        local nip = book.moves["2/51"].pts[1]
        start(7, 100); tick(200)
        start(51, 980); tick(20)
        assert(nip.n == 2 and nip.src ~= "shell" and #moves.view.hits >= 1, "a learned hit that is no projectile's: a cue")
        tick(80)
        assert(nip.fa == nil, "only a projectile's hit can cry wolf: " .. tostring(nip.fa))
        -- a forecast for the move that is expected next told me nothing if that move never came
        names[49], names[50] = "cEm0099ActWind", "cEm0099ActSpark"
        for _ = 1, 3 do
            start(7, 100); tick(200)
            start(49, 960); tick(60)
            start(50, 970); tick(24); shell_hit(nil)
        end
        local spark = book.moves["2/50"].pts[1]
        start(7, 100); tick(200)
        start(49, 960); tick(75)
        local forecast = marks(moves.view, "learned")
        assert(spark.n == 3 and #forecast == 1 and forecast[1].chained and forecast[1].at - clock <= 0.45,
            "the hit of the move that is due next, as a forecast: " .. #forecast)
        start(7, 100); tick(100)
        assert(spark.fa == nil, "the move never came: its hit did not cry wolf: " .. tostring(spark.fa))

        -- kept with the moves, and read again
        moves.save_all()
        local file = saved_tables["PracticeArena/moves_EM0099_00_0.json"]
        assert(file.tele[MARK].to == BOLT and file.tele[MARK].n == 3 and file.tele[MARK].shapes[1][4] == 2.0
            and file.tele["Em0099_Shell#EARLY"].to == "Em0099_Shell#LATE",
            "what announces what is saved with the moves")
        local copy = deep_copy(file)
        copy.tele["Em0099_Shell#BROKEN"] = { to = "x", d = 1, shapes = { { 0, 0, 0, 1, 2, 2, 2 } } }
        json.load_file = function(path)
            if path == "PracticeArena/moves_EM0099_00_0.json" then return deep_copy(copy) end
            return real_load3(path)
        end
        moves.books["EM0099_00_0"] = nil
        start(7, 100); tick(5)
        book = moves.books["EM0099_00_0"]
        local again = book.moves["2/42"].pts[1]
        assert(book.tele[MARK].d == t.d and book.tele[MARK].shapes[1][4] == 2.0 and book.tele["Em0099_Shell#BROKEN"] == nil
            and book.moves["2/41"].pts[1].kind == BOLT and again.seen == 1 and again.miss == 1 and again.fa == 2
            and book.moves["2/45"].pts[1].fa == 1,
            "and read back - without what is not a ball")
        json.load_file = real_load3

        -- a recorded fight with projectiles: the playback outside the game must come to the same
        local trace = require("practice_arena.trace")
        moves.save_all()
        json.load_file = function(path) return deep_copy(saved_tables[path]) end
        trace.start()
        assert(trace.active and moves.tap, "the recorder did not start: " .. tostring(trace.state))
        hpos = vec(8, 0, 8)
        start(7, 100); tick(30)
        start(41, 900); tick(10)
        mark(21, 8, 8); tick(61); gone(21); bolt(22, 8, 8); tick(1); shell_hit(22); tick(17); gone(22); tick(20)
        start(7, 100); tick(100)
        start(41, 900); tick(10)
        mark(23, 20, 20); tick(61); gone(23); bolt(24, 20, 20); tick(18); gone(24); tick(20)
        moves.use_shells = false
        start(7, 100); tick(60)
        start(41, 900); tick(10)
        mark(25, 8, 8); tick(61); gone(25); bolt(26, 8, 8); tick(18); gone(26); tick(20)
        moves.use_shells = true
        tick(30)
        local id, cue = trace.active.id, moves.stats.cue
        assert(cue.hits == 1 and cue.early == 1 and cue.log[1].src == "shell",
            "the recorded fight: a bolt that was announced where I stood, and hit: " .. cue.hits .. " " .. cue.early)
        trace.stop("harness: projectiles")
        json.load_file = real_load3
        local off, shells_written = false, 0
        for path, tbl in pairs(saved_tables) do
            if path:sub(1, #TRACE_DIR + #id + 2) == TRACE_DIR .. id .. "_c" then
                for _, e in ipairs(tbl.frames) do
                    if type(e) == "table" and e.k == "cfg" and e.use_shells == false then off = true end
                    if type(e) == "string" and e:find("|S", 1, true) then shells_written = shells_written + 1 end
                end
            end
        end
        assert(off and shells_written > 200, "the recording has the shells, and says when they were not used: " .. shells_written)
        shells.take, shells.note_hit = real_take, real_note
        hpos = vec(0, 0, 0)
        tick(12)
        moves.forget()
        assert(next(moves.books["EM0099_00_0"].tele) == nil and next(moves.books["EM0099_00_0"].moves) == nil,
            "forgetting a monster forgets what announces what")
        logs[#logs + 1] = "harness: projectiles by where I stand ok"
    end)()
    -- Two things that made cues come early (2026-12-27). (In a function of its own, as above.)
    ;(function()
        local book = moves.books["EM0099_00_0"]
        local function cues(view)                     -- the marks of the running move's recording: the cues, and the faint ones
            local on, faint = {}, {}
            for _, h in ipairs(view.hits) do
                if not h.chained and (h.b or (h.id and h.id.dur and h.id.t and not h.id.n)) then
                    if h.reach and not h.info then on[#on + 1] = h elseif h.info then faint[#faint + 1] = h end
                end
            end
            return on, faint
        end
        -- 1. A monster that rears up before it slams down has its hitboxes on from the rearing: the
        -- recording has them brush me then, a second before the slam. The hits I took say which of
        -- the two moments is the strike.
        names[53] = "cEm0099ActBelly"
        hpos = vec(0, 0, 3)
        start(7, 100); tick(200)
        start(53, 995); tick(110)
        start(7, 100); tick(200)
        local belly = book.moves["2/53"]
        assert(belly and belly.hbs and #belly.hbs == 1 and #belly.hbs[1].bursts == 1 and #belly.pts == 0,
            "the belly slam, learned by watching: one stretch of live hitboxes")
        start(53, 995); tick(6)
        local on, faint = cues(moves.view)
        assert(#on == 2 and math.abs((on[1].at - clock) - 24 / 60) < 0.05 and math.abs((on[2].at - clock) - 74 / 60) < 0.06,
            "nothing is known of where it hits: the brush and the slam are both cues: " .. #on)
        -- hit by the slam, time and again - never by the brush
        for run = 1, 5 do
            tick(79); touch_by(attack_balls[6]); tick(1)
            start(7, 100); tick(200)
            start(53, 995); tick(6)
            on, faint = cues(moves.view)
            if run < 5 then
                assert(#on == 2, "hit by the slam " .. run .. " time(s): too little to go by: " .. #on)
            end
        end
        local slam = belly.pts[1]
        assert(#belly.pts == 1 and slam.n == 5 and slam.src == "body", "five hits, all at the slam: " .. tostring(slam and slam.n))
        assert(#on == 1 and math.abs((on[1].at - clock) - 74 / 60) < 0.06 and #faint >= 1
            and math.abs((faint[1].at - clock) - 24 / 60) < 0.05,
            "the hits I took are all at the slam: the brush is shown faintly, the slam is the cue: " .. #on .. " " .. #faint)
        local due = moves.lane_state({ s = 0, e = 0.5 }, moves.view.hits, clock)
        assert(due == false, "and nothing tells me to act at the brush")
        -- (a projectile that hit me around the rearing is no hit of the monster's body)
        belly.pts[2] = { t = 0.55, n = 5, src = "shell" }
        tick(1)
        on = cues(moves.view)
        assert(#on == 1, "a projectile's hit does not count: " .. #on)
        belly.pts[2] = nil
        -- hit by the brush once: one in six is no longer next to nothing
        tick(26); touch_by(attack_balls[6]); tick(1)
        start(7, 100); tick(200)
        start(53, 995); tick(6)
        on = cues(moves.view)
        assert(#belly.pts == 2 and #on == 2, "hit at the rearing too, once in six: a cue again: " .. #on .. " " .. #belly.pts)
        belly.pts[2].n = 0
        tick(1)
        on = cues(moves.view)
        assert(#on == 1, "(and not without that hit)")
        tick(120)
        start(7, 100); tick(200)
        -- two attacks of one move - the hitbox is off in between - are not a brush and a strike:
        -- that I am hit by the second only may be because I dodge the first
        names[54], names[55] = "cEm0099ActTwice", "cEm0099ActQuick"
        start(54, 995); tick(110)
        for _ = 1, 5 do
            start(7, 100); tick(200)
            start(54, 995); tick(85); touch_by(attack_balls[6]); tick(1)
        end
        start(7, 100); tick(200)
        local twice = book.moves["2/54"]
        start(54, 995); tick(6)
        on = cues(moves.view)
        local seen = {}
        for i, h in ipairs(on) do seen[i] = string.format("%.2f+%.2f", h.at - clock, h.dur or 0) end
        assert(#twice.hbs[1].bursts == 2 and twice.pts[1].n == 5 and #on == 2,
            "two attacks, hit by the second only: both are cues: " .. table.concat(seen, " ") .. " of " .. #twice.hbs[1].bursts
            .. " recordings " .. #twice.hbs)
        tick(120)
        start(7, 100); tick(200)
        -- nor are two moments a sixth of a second apart
        start(55, 996); tick(110)
        for _ = 1, 5 do
            start(7, 100); tick(200)
            start(55, 996); tick(60); touch_by(attack_balls[6]); tick(1)
        end
        start(7, 100); tick(200)
        local quick = book.moves["2/55"]
        start(55, 996); tick(6)
        on = cues(moves.view)
        assert(#quick.hbs[1].bursts == 1 and quick.pts[1].n == 5 and #on == 2 and on[2].at - (on[1].at + on[1].dur) < 0.3,
            "a brush and a strike a sixth of a second apart: too close to tell: " .. #on)
        tick(120)
        start(7, 100); tick(200)

        -- 2. How fast an animation plays is not read from its first steps - they skip frames - and
        -- one step that jumps counts for twice the speed at most.
        local shells = require("practice_arena.shells")
        names[52] = "cEm0099ActPurr"
        local function struck()                       -- hit by something that is not the monster's body
            local hit = hit_from(em_obj)
            local base = hit.call
            hit.call = function(self, n)
                if n == "get_AttackCollidable" then return { __addr = 700998, get_address = function(o) return o.__addr end } end
                return base(self, n)
            end
            h_touch.pre({ 0, hunter, hit }); h_touch.post(3)
            h_dmg.pre({ 0, hunter, hit })
            tick(1)
        end
        for _ = 1, 2 do
            start(7, 100); tick(200)
            start(52, 990); tick(40); struck()
        end
        local purr = book.moves["2/52"].pts[1]
        assert(purr.n == 2 and purr.mkey == "1:990" and math.abs(purr.mf - 40.5) < 1, "a hit at frame 40 of its animation: "
            .. tostring(purr.n) .. " " .. tostring(purr.mkey) .. " " .. tostring(purr.mf) .. " of " .. #book.moves["2/52"].pts)
        start(7, 100); tick(200)
        start(52, 990); tick(1)
        st.frame = st.frame + 5; tick(1)              -- (in the game: 4.8 frames in the second step, 2.7 in the third)
        st.frame = st.frame + 1.5; tick(1)
        local function eta_of_purr()
            for _, h in ipairs(moves.view.hits) do
                if h.id == purr then return h.at - clock end
            end
            return nil
        end
        local eta = eta_of_purr()
        assert(eta and math.abs(eta - (purr.mf - st.frame) / 60) < 0.02,
            "the first steps of an animation skip frames - its speed is not read from them: " .. tostring(eta))
        tick(2)
        eta = eta_of_purr()
        assert(eta and math.abs(eta - (purr.mf - st.frame) / 60) < 0.02, "nor a moment later: " .. tostring(eta))
        st.frame = st.frame + 6; tick(1)              -- (one step that jumps: seven frames in a sixtieth of a second)
        tick(2)
        eta = eta_of_purr()
        assert(eta and eta > (purr.mf - st.frame) / 100 and eta < (purr.mf - st.frame) / 80,
            "one step that jumps counts for twice the speed at most: " .. tostring(eta))
        tick(19); struck()
        start(7, 100); tick(200)
        -- ... and it is measured afresh with each animation
        -- (what this animation usually runs at has taken note of the run with the jumps)
        local usual = book.rates["1:990"]
        st.step = 2
        start(7, 100); tick(6)                        -- (ends two steps into a stretch that is being summed up)
        st.step = 1
        start(52, 990); tick(4)
        eta = eta_of_purr()
        assert(usual > 60 and eta and math.abs(eta - (purr.mf - st.frame) / usual) < 0.02,
            "what was summed up in the animation before does not count: " .. tostring(eta) .. " at " .. tostring(usual))
        tick(36); struck()
        start(7, 100); tick(200)
        hpos = vec(0, 0, 0)
        tick(12)
        logs[#logs + 1] = "harness: cues that came early ok"
    end)()
    -- The row of the game's data shows what is still to come: the stretches of the animations that
    -- follow in the move (the recording has their order), those of the move that is expected
    -- next, and the projectiles an animation makes. (In a function of its own, as above.)
    ;(function()
        local shells = require("practice_arena.shells")
        local real_take, real_load4, real_note4 = shells.take, json.load_file, shells.note_hit
        local live_now, hit_shell = {}, nil
        shells.note_hit = function(_, ev) ev.shell = hit_shell end
        local function shell_hit(id)                  -- the hunter is hit by a projectile (that shell, or one nobody follows)
            hit_shell = id
            local hit = hit_from(em_obj)
            local base = hit.call
            hit.call = function(self, n)
                if n == "get_AttackCollidable" then return { __addr = 700998, get_address = function(o) return o.__addr end } end
                return base(self, n)
            end
            h_touch.pre({ 0, hunter, hit }); h_touch.post(3)
            h_dmg.pre({ 0, hunter, hit })
            tick(1)
            hit_shell = nil
        end
        shells.take = function()
            local ids, out = {}, {}
            for id in pairs(live_now) do ids[#ids + 1] = id end
            table.sort(ids)
            for i, id in ipairs(ids) do
                local sh = live_now[id]
                out[i] = { key = 800000 + id, id = id, owner = 700800, name = sh.name, sets = sh.sets, shapes = sh.shapes }
            end
            return out
        end
        -- the game's data: animation 998 has attack hitboxes on from frame 10 to 30; 997 makes a
        -- projectile at frame 20, 998 at frame 44
        -- (the table has the strike's stretch end at frame 18: there is a second attack track in
        -- that animation, from 18 to 30, which the game's data does not hand out)
        local my_table = { version = 3, monster = "EM0099_00_0", n = 1, listed = 4,
            anims = { ["1:998"] = { { 10, 18, 6 } } }, shells = { ["1:997"] = 20, ["1:998"] = 44 },
            len = { ["1:997"] = 40, ["1:998"] = 60 }, trees = {}, blends = 0 }
        json.load_file = function(path)
            if path == "PracticeArena/hit_table_EM0099_00_0.json" then return deep_copy(my_table) end
            return real_load4(path)
        end
        local book = moves.books["EM0099_00_0"]
        local function row_marks(view)                -- what the row of the game's data holds: body, shot, tick
            local body, shot, tick = {}, {}, {}
            for _, h in ipairs(view.hits) do
                if h.tab then body[#body + 1] = h elseif h.tick then tick[#tick + 1] = h elseif h.shot then shot[#shot + 1] = h end
            end
            return body, shot, tick
        end
        names[56], names[57] = "cEm0099ActThrust", "cEm0099ActCrouch"
        hpos = vec(0, 0, 3)
        -- the move, watched once: 30 frames of wind-up, then the strike
        -- (the strike's animation does not begin at its frame 0, but at its frame 6)
        local function strike() st.mot, st.frame = 998, 6 end
        local function thrust(frames_of_strike)
            start(56, 997); tick(30)
            strike()
            tick(frames_of_strike or 50)
        end
        start(7, 100); tick(200)
        thrust()
        start(7, 100); tick(200)
        local th = book.moves["2/56"]
        assert(th and th.hbs and #th.hbs[1].mo_list == 2 and th.hbs[1].mo_list[2].k == "1:998",
            "the recording has the animations of the move in their order")
        -- what was seen of when its hitboxes are live: frames 10 to 30 of the strike
        local live = book.live["1:998"]
        assert(live and #live == 1 and math.abs(live[1][1] - 10) <= 2 and math.abs(live[1][2] - 30) <= 2 and book.live["1:997"] == nil,
            "the frames in which the strike's hitboxes were live, by watching: " .. tostring(live and live[1][1]) .. ".."
            .. tostring(live and live[1][2]))
        -- switched off: nothing of this
        start(56, 997); tick(6)
        local body, shot, tick_marks = row_marks(moves.view)
        assert(#body == 0 and #shot == 0 and #tick_marks == 0, "the game's data switched off: no marks of it")
        start(7, 100); tick(200)
        -- switched on: the stretch of the strike is in the row while the wind-up still plays
        moves.use_table = true
        moves.table_ready("EM0099_00_0")
        start(56, 997); tick(6)
        body, shot, tick_marks = row_marks(moves.view)
        local f0 = th.hbs[1].mo_list[2].f0
        assert(math.abs(f0 - 7) < 1.5, "the frame the strike's animation began at: " .. tostring(f0))
        assert(#body == 1 and body[1].ahead and body[1].band and body[1].info
            and math.abs((body[1].at - clock) - ((30 - 6) / 60 + (10 - f0) / 60)) < 0.06 and math.abs(body[1].dur - 20 / 60) < 0.03,
            "the strike's stretch, while the wind-up plays: " .. #body .. " " .. tostring(body[1] and body[1].at - clock))
        local due, wait = moves.lane_state({ s = 0, e = 2 }, { body[1] }, clock)
        assert(due == false and wait == nil, "it is in the row of the game's data, and no cue")
        -- (that stretch is the table's and the watched one as one: without what was watched, it ends at frame 18)
        book.live["1:998"], book.merged = nil, nil
        tick(1)
        body = row_marks(moves.view)
        assert(#body == 1 and math.abs(body[1].dur - 8 / 60) < 0.03, "the table alone: " .. tostring(body[1] and body[1].dur))
        book.live["1:998"], book.merged = live, nil
        tick(1)
        body, shot, tick_marks = row_marks(moves.view)
        assert(#body == 1 and math.abs(body[1].dur - 20 / 60) < 0.03, "and with what was watched again")
        tick(-2 + 2)
        -- the game's own "a projectile is made here", for the animation that plays and for the one to come
        assert(#tick_marks == 2 and math.abs((tick_marks[1].at - clock) - (20 - 8) / 60) < 0.03
            and math.abs((tick_marks[2].at - clock) - ((30 - 8) / 60 + (44 - f0) / 60)) < 0.06 and tick_marks[2].dur == 0,
            "where the game's data has an animation make a projectile: a line: " .. #tick_marks)
        -- drawn: purple for the stretch, cyan for the lines - all in the row (y 1043 .. 1061)
        draw.log = {}
        moves.draw()
        local purple, cyan, thin, red = 0, 0, 0, 0
        for _, d in ipairs(draw.log) do
            if d.h and d.y == 1045 and d.h == 14 then
                if d.c & 0xFFFFFF == 0xE040C0 then purple = purple + 1 end
                if d.c & 0xFFFFFF == 0xE0D040 then
                    cyan = cyan + 1
                    if d.w == 3 then thin = thin + 1 end
                end
            end
            if d.h and d.c & 0xFFFFFF == 0x3030FF then red = red + 1 end
        end
        draw.log = nil
        assert(purple == 1 and cyan == 2 and thin == 2 and red == 0,
            "drawn in the row, and nowhere else: " .. purple .. " " .. cyan .. " " .. thin .. " " .. red)
        -- the strike begins: its stretch is the playing animation's now - one mark, not two
        tick(22)
        strike()
        tick(2)
        body = row_marks(moves.view)
        assert(#body == 1 and not body[1].ahead and math.abs((body[1].at - clock) - (10 - st.frame) / 60) < 0.03
            and math.abs(body[1].dur - 20 / 60) < 0.03, "the strike plays: one mark for its stretch: " .. #body)
        tick(60)
        start(7, 100); tick(200)
        -- a recording of the move that is expected next: its stretches too (the crouch is always
        -- followed by the thrust, after a second)
        for _ = 1, 3 do
            start(57, 999); tick(60)
            thrust()
            start(7, 100); tick(200)
        end
        start(57, 999); tick(20)
        body = row_marks(moves.view)
        assert(moves.view.next_name and moves.view.next_name:find("Thrust", 1, true) and #body == 1 and body[1].chained
            and body[1].ahead and math.abs((body[1].at - clock) - ((60 - 20) / 60 + 30 / 60 + (10 - f0) / 60)) < 0.12,
            "the stretch of the move that is expected next: " .. #body .. " " .. tostring(body[1] and body[1].at - clock))
        tick(40)
        thrust()
        start(7, 100); tick(200)

        -- Projectiles: what an animation makes is learned by watching - which kind, at which frame,
        -- for how long - and is in the row from then on
        local function beam(id) live_now[id] = { name = "Em0099_Shell#RAY", sets = "3y", shapes = { { 40, 0, 40, 0.8, 40, 0, 49 } } } end
        local function sign(id) live_now[id] = { name = "Em0099_Shell#SIGN", sets = "p", shapes = { { 40, 0, 40, 0 } } } end
        start(56, 997); tick(30)
        strike()
        tick(14); sign(1); tick(22); live_now[1] = nil; beam(2); tick(18); live_now[2] = nil; tick(12)
        start(7, 100); tick(200)
        local seen = book.shots["1:998"]
        assert(seen and #seen == 2 and seen[1].p == true and seen[1].k == "Em0099_Shell#SIGN" and math.abs(seen[1].f - 21) < 2
            and seen[2].p == nil and seen[2].k == "Em0099_Shell#RAY" and math.abs(seen[2].f - 43) < 2 and seen[2].n == 1
            and math.abs(seen[2].d - 0.3) < 0.05,
            "what the strike's animation makes, watched: a sign at frame 21, a beam at 43 that lasts 0.3 s: " .. tostring(seen and #seen)
            .. " " .. tostring(seen and seen[1] and seen[1].f) .. " " .. tostring(seen and seen[2] and seen[2].f))
        start(56, 997); tick(6)
        body, shot, tick_marks = row_marks(moves.view)
        assert(#shot == 1 and shot[1].id == seen[2] and math.abs((shot[1].at - clock) - ((30 - 6) / 60 + (seen[2].f - f0) / 60)) < 0.06
            and math.abs(shot[1].dur - seen[2].d) < 0.01 and shot[1].info and shot[1].band,
            "the beam of the animation to come is in the row, as long as it lasts: " .. #shot)
        assert(#tick_marks == 1 and math.abs((tick_marks[1].at - clock) - (20 - 6) / 60) < 0.03,
            "the game's line for frame 44 has given way to the beam that was watched; the sign is no mark: " .. #tick_marks)
        -- the strike plays: the beam by the frame of the playing animation
        tick(24)
        strike()
        tick(7)
        body, shot = row_marks(moves.view)
        assert(#shot == 1 and math.abs((shot[1].at - clock) - (seen[2].f - st.frame) / 60) < 0.03,
            "the beam of the animation that plays: " .. #shot)
        -- seen again, three frames later in the animation: the same one
        tick(32); beam(3); tick(18); live_now[3] = nil; tick(12)
        assert(#seen == 2 and seen[2].n == 2 and math.abs(seen[2].f - 44.5) < 2, "seen again: the same projectile: " .. seen[2].n
            .. " " .. tostring(seen[2].f))
        start(7, 100); tick(200)
        -- A learned projectile hit at a frame its animation has been watched past, twice and more,
        -- without it ever making a projectile there, was chance: lightning that another move had
        -- called. First the real thing: hit by the beam itself - a cue from then on
        local function learned(view)
            local out = {}
            for _, h in ipairs(view.hits) do
                if h.shell and not h.band and h.id and h.id.src == "shell" then out[#out + 1] = h end
            end
            return out
        end
        for _ = 1, 2 do
            start(56, 997); tick(30)
            strike()
            tick(38); beam(4); tick(1); shell_hit(4); tick(16); live_now[4] = nil; tick(12)
            start(7, 100); tick(200)
        end
        local ray = nil
        for _, p in ipairs(book.moves["2/56"].pts) do
            if p.src == "shell" and math.abs(p.mf - 46) < 4 then ray = p end
        end
        assert(ray and ray.n == 2 and ray.kind == "Em0099_Shell#RAY" and ray.unseen == nil and seen[2].n >= 4,
            "hit by the beam twice: " .. tostring(ray and ray.n) .. " " .. tostring(seen[2].n))
        assert(book.watched["1:998"] and #book.watched["1:998"] == 4 and book.watched["1:998"][4] > 60,
            "how far the last plays of the animation went, while its projectiles were followed: "
            .. tostring(book.watched["1:998"] and #book.watched["1:998"]))
        start(56, 997); tick(30)
        strike()
        tick(6)
        assert(#learned(moves.view) == 1 and learned(moves.view)[1].id == ray, "the beam's hit is a cue: the animation makes a beam there")
        -- lightning that happens to land early in the strike, once: a projectile was there that one time
        tick(2); live_now[5] = { name = "Em0099_Shell#BOLT2", sets = "15y", shapes = { { 0, 0, 3, 2.0 } } }
        tick(1); shell_hit(5); tick(16); live_now[5] = nil; tick(60)
        start(7, 100); tick(200)
        local stray = nil
        for _, p in ipairs(book.moves["2/56"].pts) do
            if p.src == "shell" and p.mf < 30 then stray = p end
        end
        assert(stray and stray.n == 1 and stray.kind == "Em0099_Shell#BOLT2" and stray.unseen == nil, "a stray bolt hit me early in the strike")
        stray.n = 2 -- (as if it had happened twice in all the fights)
        start(56, 997); tick(30)
        strike()
        tick(2)
        assert(#learned(moves.view) == 1 and learned(moves.view)[1].id == ray,
            "the animation went past that frame often, and makes no projectile there: the stray hit is no cue: " .. #learned(moves.view))
        -- ... unless it came from something the watching does not see: that is not judged
        stray.unseen = true
        tick(1)
        assert(#learned(moves.view) == 2, "a hit by a projectile nobody follows is left as it is: " .. #learned(moves.view))
        stray.unseen = nil
        -- ... or the animation has not been watched that far twice
        local kept = book.watched["1:998"]
        book.watched["1:998"] = { 9, 80 }
        tick(1)
        assert(#learned(moves.view) == 2, "watched past that frame once only: not judged")
        book.watched["1:998"] = kept
        -- ... and a projectile seen there twice is what the animation makes
        local once = nil
        for _, sh in ipairs(book.shots["1:998"]) do
            if sh.k == "Em0099_Shell#BOLT2" then once = sh end
        end
        assert(once and once.n == 1, "the stray bolt was noted for the animation, once")
        once.n = 2
        tick(1)
        assert(#learned(moves.view) == 2, "seen there twice: the animation makes it")
        once.n = 1
        -- (a sign - a shell without a hitbox - at that frame is no projectile)
        local sign_f, sign_n = seen[1].f, seen[1].n
        seen[1].f, seen[1].n = stray.mf, 2
        tick(1)
        assert(seen[1].p == true and #learned(moves.view) == 1, "a sign there is no projectile: " .. #learned(moves.view))
        seen[1].f, seen[1].n = sign_f, sign_n
        -- a hit by something that is none of the projectiles being followed marks the hit so
        tick(1); shell_hit(nil)
        assert(stray.unseen == true and stray.n == 3, "hit there by something nobody follows: " .. tostring(stray.unseen))
        tick(80)
        start(7, 100); tick(200)
        -- A projectile that outlives its animation is one of the next animation as well, from its start
        start(56, 997); tick(24); beam(6); tick(6)
        strike()
        tick(12); live_now[6] = nil; tick(60)
        start(7, 100); tick(200)
        local carried = nil
        for _, sh in ipairs(book.shots["1:998"]) do
            if sh.k == "Em0099_Shell#RAY" and sh.f < 12 then carried = sh end
        end
        local made = book.shots["1:997"] and book.shots["1:997"][1]
        assert(made and made.k == "Em0099_Shell#RAY" and math.abs(made.f - 25) < 2 and math.abs(made.d - 0.3) < 0.05
            and carried and math.abs(carried.f - 7) < 2 and carried.n == 1 and math.abs(carried.d - 0.2) < 0.05,
            "a beam made in the wind-up and still there when the strike begins: noted for both: "
            .. tostring(made and made.f) .. " " .. tostring(carried and carried.f) .. " " .. tostring(carried and carried.d))
        -- An animation the table knows nothing of, but whose hitboxes were seen live: the row has it
        start(53, 995); tick(3)
        assert(moves.view.table_row == "on" and #row_marks(moves.view) == 1,
            "an animation the table does not have, watched: " .. tostring(moves.view.table_row))
        -- Hitboxes that stay on while the animation changes: a stretch of each animation
        tick(57)
        st.mot, st.frame = 994, 70
        tick(40)
        start(7, 100); tick(200)
        local l5, l6 = book.live["1:995"], book.live["1:994"]
        assert(l5 and l6 and math.abs(l6[1][1] - 71) <= 2 and math.abs(l6[#l6][2] - 100) <= 2 and l5[1][1] <= 32,
            "live through a change of animation: each animation has its stretch: " .. tostring(l6 and l6[1][1]))
        -- Hitboxes that go off and on again in one animation are two stretches. First a play that is
        -- cut short after the first of them, then a whole one: the row has both from then on
        start(54, 993); tick(50)
        start(7, 100); tick(200)
        local two = book.live["1:993"]
        assert(two and #two == 1 and math.abs(two[1][1] - 30) <= 2 and math.abs(two[1][2] - 41) <= 2,
            "the first stretch: " .. tostring(two and #two))
        start(54, 993); tick(3)
        assert(#row_marks(moves.view) == 1, "one stretch is known: " .. #row_marks(moves.view))
        tick(110)
        start(7, 100); tick(200)
        assert(#two == 2 and math.abs(two[2][1] - 80) <= 2 and math.abs(two[2][2] - 100) <= 2,
            "off and on again: two stretches: " .. #two .. " " .. tostring(two[1][2]))
        start(54, 993); tick(3)
        local both = 0
        for _, h in ipairs(row_marks(moves.view)) do
            if not h.chained then both = both + 1 end
        end
        assert(both == 2, "and the row has the new one, too: " .. both)
        tick(110)
        start(7, 100); tick(200)
        -- (an animation that starts over has played, too)
        start(57, 999); tick(37)
        st.frame = 0
        tick(3)
        local loops = book.watched["1:999"]
        assert(loops and loops[#loops] == 37, "an animation that starts over: how far it went: " .. tostring(loops and loops[#loops]))
        start(7, 100); tick(200)
        -- (with the game's data switched off there is no row, and nothing of this)
        moves.use_table = false
        start(56, 997); tick(6)
        body, shot, tick_marks = row_marks(moves.view)
        assert(#body == 0 and #shot == 0 and #tick_marks == 0 and moves.view.table_row == nil, "switched off again: nothing")
        tick(100)
        start(7, 100); tick(200)
        moves.use_table = true
        -- kept with the moves, and read again
        moves.save_all()
        local file = saved_tables["PracticeArena/moves_EM0099_00_0.json"]
        assert(file.shots and #file.shots["1:998"] == 4 and file.shots["1:998"][2].k == "Em0099_Shell#RAY"
            and file.watched and #file.watched["1:998"] == 4 and file.live and #file.live["1:998"] == 1, "saved with the moves")
        local copy = deep_copy(file)
        copy.shots["1:998"][5] = { f = "x" }
        copy.shots["1:9"] = "x"
        copy.watched["1:998"][5], copy.watched["1:9"] = 99, "x"
        copy.live["1:998"][2], copy.live["1:9"], copy.live["1:995"] = { 50, 40 }, "x", nil
        local recordings = saved_tables["PracticeArena/hitboxes_EM0099_00_0.json"]
        assert(recordings and recordings.moves["2/53"], "the recordings are saved, too")
        json.load_file = function(path)
            if path == "PracticeArena/moves_EM0099_00_0.json" then return deep_copy(copy) end
            if path == "PracticeArena/hitboxes_EM0099_00_0.json" then return deep_copy(recordings) end
            if path == "PracticeArena/hit_table_EM0099_00_0.json" then return deep_copy(my_table) end
            return real_load4(path)
        end
        moves.books["EM0099_00_0"] = nil
        start(7, 100); tick(5)
        book = moves.books["EM0099_00_0"]
        assert(book.shots["1:998"] and #book.shots["1:998"] == 4 and book.shots["1:998"][1].p == true
            and book.shots["1:998"][2].d and book.shots["1:9"] == nil, "and read back")
        local again
        for _, p in ipairs(book.moves["2/56"].pts) do
            if p.src == "shell" and p.mf < 30 then again = p end
        end
        assert(#book.watched["1:998"] == 4 and book.watched["1:9"] == nil and again and again.unseen == true,
            "with how far the animations were watched, and which hit is not judged by that")
        assert(#book.live["1:998"] == 1 and book.live["1:9"] == nil, "and the watched stretches - without what is none")
        -- (what the file does not have, the recordings do: the belly slam's hitboxes were live from frame 30 to 100)
        assert(book.live["1:995"] and book.live["1:995"][1][1] <= 32 and book.live["1:995"][#book.live["1:995"]][2] >= 98,
            "the recordings say when hitboxes were live in their animations: " .. tostring(book.live["1:995"] and book.live["1:995"][1][1]))
        moves.forget()
        assert(next(moves.books["EM0099_00_0"].shots) == nil and next(moves.books["EM0099_00_0"].watched) == nil
            and next(moves.books["EM0099_00_0"].live) == nil, "forgetting a monster forgets what its animations shoot")
        json.load_file, shells.take, shells.note_hit = real_load4, real_take, real_note4
        moves.use_table = false
        hpos = vec(0, 0, 0)
        tick(12)
        logs[#logs + 1] = "harness: the game's data ahead of its time ok"
    end)()

    -- a dead monster is dropped
    st.dead = true
    tick(11)
    assert(moves.view == nil, "panel must go away with the monster")
    moves.draw()

    util.clock, enemy.characters = real.clock, real.chars
    player.character, player.game_object, player.position = real.character, real.object, real.position
    moves.label_of = real.label_of
    logs[#logs + 1] = "harness: move reader ok"
end

-- The hit table itself (hit_table.lua): made from what the research probe listed, kept small.
do
    local hit_table = require("practice_arena.hit_table")
    local A = hit_table.ATTACK
    local function keys(list)                         -- { frame, width, set } ... -> the keys of _RequestSetID
        local out = {}
        for i, k in ipairs(list) do out[i] = { f = k[1], w = k[2], v = k[3] } end
        return { valid = true, type = "U32", count = #out, keys = out }
    end
    local listed = { version = 1, monster = "EM0077_00_0", done = true, motions = {
        -- one range: where it begins with its width, and its last frame
        { b = 2, m = 24, name = "bite", ["end"] = 31.0, keys = { [A] = { _RequestSetID = keys({ { 16, 16, 0 }, { 31, 1, 0 } }) } } },
        -- two ranges on one track
        { b = 2, m = 187, name = "spin", ["end"] = 360.0, keys = { [A] = { _RequestSetID = keys({ { 94, 31, 3 }, { 124, 1, 3 },
            { 168, 58, 15 }, { 225, 1, 15 } }) } } },
        -- written longer than the animation is
        { b = 2, m = 27, name = "glide", ["end"] = 42.0, keys = { [A] = { _RequestSetID = keys({ { 0, 61, 7 }, { 60, 1, 7 } }) } } },
        -- no attack track; one that was not answered; one whose keys are not valid
        { b = 4, m = 1, name = "walk", ["end"] = 292.0 },
        { b = 2, m = 30, name = "odd", ["end"] = 50.0, keys = { [A] = { _RequestSetID = false } } },
        { b = 2, m = 31, name = "odd2", ["end"] = 50.0,
            keys = { [A] = { _RequestSetID = { valid = false, keys = { { f = 1, w = 5, v = 2 } } } } } },
        -- makes a projectile, from frame 5 on (and at 20); one that makes one with a track of its own kind
        { b = 2, m = 32, name = "shot", ["end"] = 50.0, game = { 111, hit_table.hash_name("app.motion_track.ShellCreate") },
            keys = { ["app.motion_track.ShellCreate"] = { _RequestSetID = keys({ { 5, 1, 0 }, { 20, 1, 0 } }) } } },
        { b = 2, m = 33, name = "wing", ["end"] = 70.0,
            game = { hit_table.hash_name("app.motion_track.Em0164_50MotionTrack.CallWingSlashShell") } },
        -- a blend of animations has no length
        { b = 50, m = 7, name = "tree", ["end"] = -1.0 },
    } }
    local made = hit_table.convert(listed)
    assert(made and made.version == 2 and made.monster == "EM0077_00_0" and made.n == 3 and made.listed == 9,
        "three animations with attack hitboxes: " .. tostring(made and made.n))
    assert(made.shells["2:32"] == 5 and made.shells["2:33"] == 0 and made.shells["2:24"] == nil,
        "from which frame on an animation makes a projectile")
    assert(made.len["2:24"] == 31 and made.len["4:1"] == 292 and made.len["50:7"] == nil,
        "how long every animation is - a blend has no length")
    local bite, spin, glide = made.anims["2:24"], made.anims["2:187"], made.anims["2:27"]
    assert(#bite == 1 and bite[1][1] == 16 and bite[1][2] == 31 and bite[1][3] == 0,
        "a range: its first frame, its last, the request set - the key of its last frame is no range of its own")
    assert(#spin == 2 and spin[1][1] == 94 and spin[1][2] == 125 and spin[1][3] == 3 and spin[2][1] == 168
        and spin[2][2] == 226 and spin[2][3] == 15, "two ranges of one animation")
    assert(#glide == 1 and glide[1][2] == 42, "a range ends with its animation")
    assert(made.anims["4:1"] == nil and made.anims["2:30"] == nil and made.anims["2:31"] == nil and made.anims["2:32"] == nil,
        "nothing for an animation without a track of attack hitboxes")
    check_json(made, "hit_table.json")
    listed.done = false
    assert(hit_table.convert(listed) == nil and hit_table.convert(nil) == nil, "a list that was not finished makes no table")
    listed.done = true
    -- read back: what is broken is left out
    local parsed = hit_table.parse({ version = 2, anims = { ["2:24"] = { { 16, 31, 0 } }, ["2:9"] = { { 5, 2, 1 }, "x", { 7 } },
        ["2:10"] = { { 3, 8 } } }, shells = { ["2:32"] = 5, ["2:40"] = "x" }, len = { ["2:24"] = 31 } })
    assert(parsed.anims["2:24"][1][2] == 31 and parsed.anims["2:9"] == nil and parsed.anims["2:10"][1][3] == -1,
        "a table is read back; a range that ends before it begins is left out")
    assert(parsed.shells["2:32"] == 5 and parsed.shells["2:40"] == nil and parsed.len["2:24"] == 31,
        "with what makes a projectile and how long the animations are")
    local bare = hit_table.parse({ version = 2, anims = {} })
    assert(bare and next(bare.shells) == nil and next(bare.len) == nil, "a table without those parts is a table")
    assert(hit_table.parse({ version = 1, anims = {} }) == nil and hit_table.parse("x") == nil
        and hit_table.parse({ version = 5, anims = {} }) == nil, "a version that cannot be read is no table")
    -- a blend stands for the animations it is made of
    local blent = hit_table.parse({ version = 3,
        anims = { ["2:1"] = { { 10, 20, 1 } }, ["2:2"] = { { 50, 60, 2 }, { 18, 30, 1 } }, ["2:3"] = { { 70, 80, 3 } } },
        shells = { ["2:2"] = 44, ["2:4"] = 12 }, len = { ["2:1"] = 100, ["2:2"] = 90, ["2:3"] = 120, ["2:4"] = 60 },
        trees = { ["50:1"] = { "2:1", "2:2" }, ["50:2"] = { "50:1", "2:4" }, ["50:3"] = { "2:1", "2:9" },
            ["50:4"] = { "50:5" }, ["50:5"] = { "50:4", "2:3" }, ["50:6"] = "x", ["50:7"] = { 5 }, ["50:8"] = { "2:4" } } })
    local b1 = blent.anims["50:1"]
    assert(#b1 == 2 and b1[1][1] == 10 and b1[1][2] == 30 and b1[2][1] == 50 and b1[2][2] == 60,
        "the stretches of its animations, those that overlap as one: " .. #b1)
    assert(blent.shells["50:1"] == 44 and blent.len["50:1"] == 90,
        "the first projectile any of them makes, and the length of the shortest")
    assert(blent.anims["2:1"][1][2] == 20 and #blent.anims["2:2"] == 2, "the animations themselves are as they were")
    assert(#blent.anims["50:2"] == 2 and blent.shells["50:2"] == 12 and blent.len["50:2"] == 60, "a blend of a blend")
    assert(#blent.anims["50:3"] == 1 and blent.len["50:3"] == nil, "one animation of unknown length: no length for the blend")
    assert(blent.anims["50:4"][1][1] == 70 and blent.len["50:4"] == 120 and blent.anims["50:5"][1][2] == 80,
        "blends that name each other come to an end")
    assert(blent.trees["50:6"] == nil and blent.trees["50:7"] == nil and blent.anims["50:6"] == nil, "what is no list of animations is left out")
    assert(blent.anims["50:8"] == nil and blent.shells["50:8"] == 12 and blent.len["50:8"] == 60, "a blend without any stretch has none")
    local old = hit_table.parse({ version = 2, anims = { ["2:1"] = { { 10, 20, 1 } } } })
    assert(old and old.anims["2:1"] and next(old.trees) == nil, "a table of the kind before is still read")
    -- the file of a monster: read; or made, once, from the probe's list
    local real_load, files, read = json.load_file, {}, {}
    json.load_file = function(path)
        read[#read + 1] = path
        return deep_copy(files[path])
    end
    local told = {}
    local tap = { loaded = function(name, saved) told[#told + 1] = name .. (saved == nil and " (none)" or "") end }
    assert(hit_table.load("EM0077_00_0", tap) == nil and #read == 2 and told[1] == "hit_table_EM0077_00_0.json (none)"
        and told[2] == "tracks_table_EM0077_00_0.json (none)" and saved_tables["PracticeArena/hit_table_EM0077_00_0.json"] == nil,
        "no table and no list: nothing - and the recorder is told of both reads")
    files["PracticeArena/tracks_table_EM0077_00_0.json"] = listed
    local got = hit_table.load("EM0077_00_0", nil)
    local written = saved_tables["PracticeArena/hit_table_EM0077_00_0.json"]
    assert(got and got.anims["2:187"][2][1] == 168 and got.shells["2:32"] == 5 and written and written.n == 3
        and written.anims["2:24"][1][2] == 31, "made from the probe's list, and written down")
    files["PracticeArena/hit_table_EM0077_00_0.json"] = written
    files["PracticeArena/tracks_table_EM0077_00_0.json"] = nil
    read, told = {}, {}
    got = hit_table.load("EM0077_00_0", tap)
    assert(got and got.anims["2:27"][1][2] == 42 and #read == 1 and #told == 1 and told[1] == "hit_table_EM0077_00_0.json",
        "next time the table itself is read, and nothing else")
    -- a table of the older kind is made anew from the list
    files["PracticeArena/hit_table_EM0077_00_0.json"] = { version = 1, anims = { ["2:24"] = { { 16, 31, 0 } } } }
    files["PracticeArena/tracks_table_EM0077_00_0.json"] = listed
    saved_tables["PracticeArena/hit_table_EM0077_00_0.json"] = nil
    got = hit_table.load("EM0077_00_0", nil)
    assert(got and got.len["2:24"] == 31 and saved_tables["PracticeArena/hit_table_EM0077_00_0.json"].version == 2,
        "a table of the older kind is made anew")
    saved_tables["PracticeArena/hit_table_EM0077_00_0.json"] = nil

    -- Making a table from the game (hit_table.step): a large monster that has no table gets one,
    -- a few animations per game update.
    local util = require("practice_arena.util")
    local real_find, real_create = sdk.find_type_definition, sdk.create_instance
    local function enum_type(name, pairs_of)
        local t = real_find(name)
        function t:get_fields()
            local out = {}
            for i, pair in ipairs(pairs_of) do
                out[i] = { get_name = function() return pair[1] end, is_static = function() return true end,
                    get_data = function() return pair[2] end }
            end
            return out
        end
        return t
    end
    local enums = {
        ["via.motion.SequenceCategory"] = enum_type("via.motion.SequenceCategory", { { "Game", 1 }, { "VFX", 4 } }),
        ["via.timeline.PropertyType"] = enum_type("via.timeline.PropertyType", { { "Bool", 1 }, { "F32", 5 }, { "U32", 9 } }),
    }
    sdk.find_type_definition = function(name) return enums[name] or real_find(name) end
    -- the animations of this monster: bank 2 has number 24 (an attack), 187 (two ranges), 300 (no
    -- attack track; it makes a projectile, from frame 12 on), 301 (an attack track whose keys are
    -- flags, not numbers), 302 (one whose keys the game says are not valid) and 303 (it makes a
    -- projectile with a track of a monster's own kind); bank 9 has number 5, whose range is written
    -- longer than the animation is
    local ANIMS = {
        ["2:24"] = { length = 31, keys = { { 16, 16, 0 }, { 31, 1, 0 } } },
        ["2:187"] = { length = 360, keys = { { 94, 31, 3 }, { 124, 1, 3 }, { 168, 58, 15 }, { 225, 1, 15 } } },
        ["2:300"] = { length = 50, shell = { { 12, 1, 0 }, { 30, 1, 0 } } },
        ["2:303"] = { length = 60, other_shell = true },
        ["2:301"] = { length = 50, keys = { { 5, 9, 1 } }, ptype = 1 },
        ["2:302"] = { length = 50, keys = { { 5, 9, 1 } }, invalid = true },
        ["9:5"] = { length = 42, keys = { { 0, 61, 7 }, { 60, 1, 7 } } },
        -- blends: of three animations, and of that blend and a fourth
        ["50:7"] = { length = -1, kids = { { 2, 24 }, { 2, 187 }, { 9, 5 } } },
        ["50:8"] = { length = -1, kids = { { 50, 7 }, { 2, 300 } } },
    }
    local asked, made_objects = {}, 0
    local world
    local GUARD = "PracticeArena/hit_table_blends.json"
    local kid_calls, guard_then = 0, {}
    local function key_set()
        local o = { valid = false, ptype = 0, keys = {} }
        function o:add_ref() return self end
        function o:call(n, i)
            if n == "get_IsValid" then return self.valid end
            if n == "get_PropertyType" then return self.ptype end
            if n == "get_KeyCount" then return #self.keys end
            if n == "getFrame" then return self.keys[i + 1][1] end
            if n == "getWidth" then return self.keys[i + 1][2] end
            if n == "getUIntValue" then return self.keys[i + 1][3] end
            error("no such method: " .. n)
        end
        return o
    end
    local function info()
        local o = { cur = nil }
        function o:add_ref() return self end
        function o:call(n, a, b, c)
            local anim = ANIMS[self.cur]
            if n == "getTracksCount" then
                assert(a == 1, "the tracks of the Game category")
                return 2
            end
            if n == "getTracksNameHash" then
                if b == 1 and anim.keys then return hit_table.hash_name(A) end
                if b == 0 and anim.shell then return hit_table.hash_name("app.motion_track.ShellCreate") end
                if b == 0 and anim.other_shell then
                    return hit_table.hash_name("app.motion_track.Em0164_50MotionTrack.CallWingSlashShell")
                end
                return 111
            end
            if n == "getSequencePropertyKeyTblByNameHash" then
                assert(b == hit_table.hash_name("_RequestSetID") and c.keys, "the keys of the request set")
                if a == hit_table.hash_name("app.motion_track.ShellCreate") then
                    assert(anim.shell, "asked only of an animation that has that track")
                    c.valid, c.ptype, c.keys = true, 9, anim.shell
                    return true
                end
                assert(a == hit_table.hash_name(A) and anim.keys, "of the attack track, where there is one")
                c.valid, c.ptype, c.keys = not anim.invalid, anim.ptype or 9, anim.keys
                return true
            end
            if n == "get_MotionEndFrame" then return anim.length end
            if n == "get_ChildMotionCount" then return anim.kids and #anim.kids or 0 end
            if n == "getChildMotionBankID" or n == "getChildMotionID" then
                assert(anim.kids and a >= 0 and a < #anim.kids, "asked only for an animation a blend has")
                kid_calls = kid_calls + 1
                guard_then[#guard_then + 1] = saved_tables[GUARD] and saved_tables[GUARD].state or "none"
                if world.kid_error then error("the game does not answer this") end
                return anim.kids[a + 1][n == "getChildMotionBankID" and 1 or 2]
            end
            error("no such method: " .. n)
        end
        return o
    end
    sdk.create_instance = function(name)
        if name == "via.motion.MotionInfo" then
            made_objects = made_objects + 1
            return info()
        end
        if name == "via.timeline.ClipKeyDataSet" then
            made_objects = made_objects + 1
            return key_set()
        end
        return real_create(name)
    end
    world = { enum = "EM0088_00_0", here = true, throws = false, nothing = false, kid_error = false }
    local char = { get_MotionComponent = function()
        if world.no_motion then return nil end
        return { call = function(_, sig, bank, id, out)
            assert(sig == "getMotionInfo(System.UInt32, System.UInt32, via.motion.MotionInfo)", "asked the way the type dump says")
            if world.throws then error("the game does not like this") end
            asked[bank .. ":" .. id] = (asked[bank .. ":" .. id] or 0) + 1
            if world.nothing or not ANIMS[bank .. ":" .. id] then return false end
            out.cur = bank .. ":" .. id
            return true
        end }
    end }
    -- (twin: another of its kind is listed after it, one that is being put away)
    local leaving = { get_MotionComponent = function() return nil end }
    local function characters()
        if not world.here then return {} end
        local list = { { char = char, id_name = world.enum, dead = false } }
        if world.twin then list[2] = { char = leaving, id_name = world.enum, dead = false } end
        return list
    end
    local files_now = {}
    json.load_file = function(path) return deep_copy(files_now[path]) end
    hit_table.state, hit_table.job, hit_table.blends = {}, nil, nil
    local frame, finished = 0, nil
    local function steps(n)
        for _ = 1, n do
            frame = frame + 1
            local done = hit_table.step(frame, characters)
            if done then finished = done end
        end
    end
    steps(59)
    assert(hit_table.job == nil and made_objects == 0, "a look for monsters without a table once a second, not every update")
    steps(1)
    assert(hit_table.job and hit_table.job.enum == "EM0088_00_0" and made_objects == 2
        and hit_table.status_text():find("making the table of EM0088_00_0 (bank 1 of 42", 1, true),
        "a monster without a table: one is being made: " .. hit_table.status_text())
    steps(1)
    local n_asked = 0
    for _ in pairs(asked) do n_asked = n_asked + 1 end
    assert(n_asked == 16 and asked["0:0"] and asked["0:15"] and not asked["0:16"], "sixteen animations per update: " .. n_asked)
    steps(520)
    local file = saved_tables["PracticeArena/hit_table_EM0088_00_0.json"]
    assert(finished == "EM0088_00_0" and hit_table.job == nil and hit_table.state["EM0088_00_0"] == "made" and file,
        "the table is finished, and the caller is told: " .. tostring(finished))
    assert(file.version == 4 and file.monster == "EM0088_00_0" and file.n == 3 and file.listed == 9,
        "three of its nine animations have attack hitboxes: " .. tostring(file.n) .. " of " .. tostring(file.listed))
    assert(#file.anims["2:24"] == 1 and file.anims["2:24"][1][1] == 16 and file.anims["2:24"][1][2] == 31
        and file.anims["2:24"][1][3] == 0 and #file.anims["2:187"] == 2 and file.anims["2:187"][2][1] == 168
        and file.anims["2:187"][2][3] == 15 and file.anims["9:5"][1][2] == 42 and file.anims["2:300"] == nil
        and file.anims["2:301"] == nil and file.anims["2:302"] == nil,
        "its ranges, as the table made from the probe's list has them")
    assert(file.shells["2:300"] == 12 and file.shells["2:303"] == 0 and file.shells["2:24"] == nil
        and file.len["2:300"] == 50 and file.len["9:5"] == 42,
        "from when on an animation makes a projectile, and how long each is")
    assert(hit_table.parse(file).anims["2:187"][1][2] == 125, "and it reads as a table")
    -- the blends: which animations each is made of
    assert(file.blends == 2 and #file.trees["50:7"] == 3 and file.trees["50:7"][1] == "2:24" and file.trees["50:7"][3] == "9:5"
        and file.trees["50:8"][1] == "50:7" and file.trees["50:8"][2] == "2:300" and file.trees["2:24"] == nil
        and file.anims["50:7"] == nil and file.len["50:7"] == nil,
        "a blend is listed with the animations it is made of: " .. tostring(file.blends))
    local read = hit_table.parse(file)
    assert(#read.anims["50:7"] == 3 and read.anims["50:7"][1][1] == 0 and read.anims["50:7"][1][2] == 42
        and read.len["50:7"] == 31 and read.shells["50:8"] == 12 and #read.anims["50:8"] == 3,
        "and read, it stands for them")
    -- before the game was asked that for the first time, a note said so; it was taken back
    assert(kid_calls == 10 and guard_then[1] == "asking" and guard_then[2] == "asking" and guard_then[#guard_then] == "ok"
        and saved_tables[GUARD].state == "ok" and hit_table.blends == "ok",
        "the note that the game is being asked for a blend's animations: " .. kid_calls .. " " .. tostring(guard_then[1]))
    local said_blend = 0
    for _, line in ipairs(util.log_lines) do
        if line:find("asking the game which animations a blend is made of", 1, true) then said_blend = said_blend + 1 end
    end
    assert(said_blend == 1, "and the log said so, once: " .. said_blend)
    for key, times in pairs(asked) do assert(times == 1, "every animation is asked for once: " .. key) end
    assert(asked["0:149"] and not asked["0:150"] and asked["2:603"] and not asked["2:604"] and asked["9:305"]
        and not asked["9:306"] and asked["39:149"] and not asked["40:0"] and asked["50:308"] and not asked["50:309"]
        and asked["51:149"] and not asked["52:0"],
        "an empty bank is left after 150 numbers, a bank after 300 numbers in a row with nothing")
    check_json(file, "hit_table.json")
    assert(hit_table.status_text() == "1 table(s) made in this session", hit_table.status_text())
    -- a monster that has a table is left alone
    files_now["PracticeArena/hit_table_EM0077_00_0.json"] = { version = 4, anims = {} }
    world.enum, finished, asked = "EM0077_00_0", nil, {}
    steps(120)
    assert(hit_table.state["EM0077_00_0"] == "there" and hit_table.job == nil and next(asked) == nil, "it has one: nothing is asked")
    -- one that has a table of the kind before (it knows no blends) gets a new one
    files_now["PracticeArena/hit_table_EM0078_00_0.json"] = { version = 3, anims = {} }
    world.enum = "EM0078_00_0"
    steps(60 - frame % 60)
    assert(hit_table.job and hit_table.job.enum == "EM0078_00_0", "a table of the older kind is made anew")
    steps(520)
    assert(finished == "EM0078_00_0" and saved_tables["PracticeArena/hit_table_EM0078_00_0.json"].version == 4, "and finished")
    assert(kid_calls == 20 and guard_then[11] == "ok", "the note is written the first time only")
    finished, asked = nil, {}
    -- the game does not answer for a blend's animations: the table is made without them
    world.enum, world.kid_error, kid_calls = "EM0079_00_0", true, 0
    steps(60 - frame % 60)
    steps(520)
    local bare_file = saved_tables["PracticeArena/hit_table_EM0079_00_0.json"]
    assert(finished == "EM0079_00_0" and bare_file.version == 4 and bare_file.n == 3 and bare_file.blends == 0
        and next(bare_file.trees) == nil and kid_calls == 1 and hit_table.blends == "off",
        "no answer for a blend: the rest of the table is made, and it is not asked again: " .. kid_calls)
    world.kid_error, finished, asked = false, nil, {}
    -- the note is still there from the last time the game ran: it stopped there - not asked again
    hit_table.blends, kid_calls = nil, 0
    files_now[GUARD] = { state = "asking", monster = "EM0079_00_0", blend = "50:7" }
    world.enum = "EM0080_00_0"
    steps(60 - frame % 60)
    steps(520)
    local wary = saved_tables["PracticeArena/hit_table_EM0080_00_0.json"]
    assert(finished == "EM0080_00_0" and wary.n == 3 and wary.blends == 0 and kid_calls == 0 and hit_table.blends == "off",
        "the game stopped the last time a blend was asked for: not again")
    -- a note that says it went well: asked without another note
    hit_table.blends, kid_calls, guard_then = nil, 0, {}
    files_now[GUARD] = { state = "ok" }
    saved_tables[GUARD] = nil
    world.enum = "EM0081_00_0"
    steps(60 - frame % 60)
    steps(520)
    assert(finished == "EM0081_00_0" and saved_tables["PracticeArena/hit_table_EM0081_00_0.json"].blends == 2
        and kid_calls == 10 and saved_tables[GUARD] == nil, "it went well before: asked, and no note")
    finished, asked = nil, {}
    -- the monster goes away while its table is being made: another time, from the start
    world.enum = "EM0066_00_0"
    steps(60 - frame % 60)
    steps(5)
    assert(hit_table.job and hit_table.job.enum == "EM0066_00_0" and hit_table.job.asked == 80, "a third monster: under way")
    world.here = false
    steps(60 - frame % 60)
    assert(hit_table.job == nil and hit_table.state["EM0066_00_0"] == nil, "it is gone: the work is dropped")
    world.here = true
    steps(60)
    assert(hit_table.job and hit_table.job.asked <= 16, "it is back: from the start")
    steps(520)
    assert(finished == "EM0066_00_0" and saved_tables["PracticeArena/hit_table_EM0066_00_0.json"].n == 3, "and finished")
    -- A blend names an animation of a bank that is not among those tried: that bank is tried too
    ANIMS["50:9"] = { length = -1, kids = { { 77, 3 }, { 77, 3 } } }
    ANIMS["77:3"] = { length = 20, keys = { { 2, 6, 1 }, { 7, 1, 1 } } }
    world.enum, finished, asked = "EM0069_00_0", nil, {}
    steps(60 - frame % 60)
    steps(560)
    local far = saved_tables["PracticeArena/hit_table_EM0069_00_0.json"]
    assert(finished == "EM0069_00_0" and far.trees["50:9"][1] == "77:3" and far.n == 4 and far.anims["77:3"]
        and far.anims["77:3"][1][2] == 8 and far.len["77:3"] == 20 and asked["77:149"] and not asked["78:0"] and not asked["76:0"] and asked["77:3"] == 1,
        "a bank that only a blend names is tried as well: " .. tostring(far and far.n))
    assert(#hit_table.parse(far).anims["50:9"] == 1, "and the blend stands for its animation")
    ANIMS["50:9"], ANIMS["77:3"] = nil, nil
    finished, asked = nil, {}
    -- The monster is put away while its table is being made (the arena swaps it for another of
    -- its kind): no animation component any more. That is no failure: the work stops...
    world.enum, finished, asked = "EM0067_00_0", nil, {}
    steps(60 - frame % 60)
    steps(5)
    assert(hit_table.job and hit_table.job.asked == 80, "another monster: under way")
    world.no_motion = true
    steps(1)
    assert(hit_table.job and hit_table.job.asked == 80 and hit_table.state["EM0067_00_0"] == "being made",
        "it has no animation component any more: nothing is asked, nothing has failed")
    steps(1)
    assert(hit_table.job == nil and hit_table.state["EM0067_00_0"] == nil, "none of its kind can be asked: another time")
    local objects_then = made_objects
    steps(120)
    assert(hit_table.job == nil and hit_table.state["EM0067_00_0"] == nil and made_objects == objects_then,
        "while none of its kind can be asked no table is begun")
    -- ...and is taken up when one of its kind can be asked, also while the one being put away is still listed
    world.no_motion, world.twin = false, true
    steps(60 - frame % 60)
    steps(520)
    assert(finished == "EM0067_00_0" and saved_tables["PracticeArena/hit_table_EM0067_00_0.json"].n == 3,
        "one of its kind is there again: its table is made: " .. tostring(finished))
    -- the one that is asked is put away, another of its kind is there: the work goes on with that one
    world.enum, finished, asked, world.twin = "EM0068_00_0", nil, {}, false
    steps(60 - frame % 60)
    steps(5)
    local real_get, real_characters = char.get_MotionComponent, characters
    local other = { get_MotionComponent = real_get }
    char.get_MotionComponent = function() return nil end
    characters = function()
        return { { char = char, id_name = world.enum, dead = false }, { char = other, id_name = world.enum, dead = false } }
    end
    steps(2)
    assert(hit_table.job and hit_table.job.char == other and hit_table.job.asked == 96,
        "with another of its kind, from where it had got to: " .. tostring(hit_table.job and hit_table.job.asked))
    steps(520)
    assert(finished == "EM0068_00_0" and saved_tables["PracticeArena/hit_table_EM0068_00_0.json"].listed == 9, "and finished")
    for key, times in pairs(asked) do assert(times == 1, "every animation was asked for once: " .. key) end
    char.get_MotionComponent, characters = real_get, real_characters
    finished, asked = nil, {}
    -- a game that will not be asked: given up, not tried again
    world.enum, world.throws, finished = "EM0055_00_0", true, nil
    steps(60 - frame % 60)
    steps(1)
    assert(hit_table.job == nil and hit_table.state["EM0055_00_0"]:find("^failed: ") and finished == nil
        and hit_table.status_text():find("no table for EM0055_00_0 failed", 1, true), "given up: " .. hit_table.status_text())
    world.throws = false
    steps(180)
    assert(hit_table.job == nil and saved_tables["PracticeArena/hit_table_EM0055_00_0.json"] == nil, "and not tried again")
    -- a game that answers for no animation at all: no table is written
    world.enum, world.nothing = "EM0044_00_0", true
    steps(60 - frame % 60)
    steps(520)
    assert(hit_table.state["EM0044_00_0"] == "failed: the game answered for no animation"
        and saved_tables["PracticeArena/hit_table_EM0044_00_0.json"] == nil, "nothing answered: no table")
    sdk.find_type_definition, sdk.create_instance, json.load_file = real_find, real_create, real_load
    hit_table.state, hit_table.job = {}, nil

    -- the box in the menu: on unless it was switched off
    local moves = require("practice_arena.moves")
    for _ = 1, 130 do run(cb.update) end
    assert(moves.use_table == true, "with nothing saved the game's data is used")
    local real_checkbox, set = imgui.checkbox, false
    imgui.checkbox = function(label, v)
        if label:find("^The game's own animation data: a row") and set ~= nil then return true, set end
        return real_checkbox(label, v)
    end
    run(cb.ui)
    set = nil
    hit_table.state, hit_table.job = {}, nil
    for _ = 1, 130 do run(cb.update) end
    assert(moves.use_table == false and next(hit_table.state) == nil
        and saved_tables["PracticeArena/config.json"].move_table == false,
        "switched off: the hit table is not used, none is made, and the choice is stored")
    set = true
    run(cb.ui)
    set = nil
    for _ = 1, 130 do run(cb.update) end
    assert(moves.use_table == true and saved_tables["PracticeArena/config.json"].move_table == true,
        "ticked in the menu, the reader uses the table, and the choice is stored")
    assert(next(hit_table.state) ~= nil, "and the script looks for monsters without a table")
    -- a table that has just been made: the reader is told, and reads it when it next needs it
    local real_step, real_ready, told = hit_table.step, moves.table_ready, nil
    hit_table.step = function() return "EM0033_00_0" end
    moves.table_ready = function(enum) told = enum end
    run(cb.update)
    hit_table.step, moves.table_ready = real_step, real_ready
    assert(told == "EM0033_00_0", "a finished table is handed on to the reader: " .. tostring(told))
    moves.books["EM0033_00_0"] = { table = false }
    moves.table_ready("EM0033_00_0")
    assert(moves.books["EM0033_00_0"].table == nil, "the reader forgets that there was none")
    moves.books["EM0033_00_0"] = nil
    set = false
    run(cb.ui)
    imgui.checkbox = real_checkbox
    run(cb.update)
    assert(moves.use_table == false, "unticked: off")
    -- projectiles by where I stand: on unless switched off
    assert(moves.use_shells == true, "projectiles are judged by where I stand unless that is switched off")
    set = false
    imgui.checkbox = function(label, v)
        if label:find("^Lightning and the like") and set ~= nil then return true, set end
        return real_checkbox(label, v)
    end
    run(cb.ui)
    set = nil
    for _ = 1, 130 do run(cb.update) end
    assert(moves.use_shells == false and saved_tables["PracticeArena/config.json"].move_shell_place == false,
        "unticked in the menu: off, and stored")
    set = true
    run(cb.ui)
    imgui.checkbox = real_checkbox
    run(cb.update)
    assert(moves.use_shells == true, "ticked again: on")
    logs[#logs + 1] = "harness: hit table ok"
end

-- The second way to find shells (shells.lua): the game calls every live shell's own lateUpdate
-- once a frame; a hook on that call reads where the shell is and what its hitboxes are.
do
    local shells = require("practice_arena.shells")
    local util = require("practice_arena.util")
    local real_clock, clock = util.clock, 9000.0
    util.clock = function() return clock end
    shells.enabled = true
    shells.update(1, false)
    local h = hooks["lateUpdate"]
    assert(h and shells.hook == "watching", "the hook on app.AppShell.lateUpdate: " .. tostring(shells.hook))
    shells.take()
    local function object(name, addr, at)             -- a game object
        return { get_address = function() return addr end, get_Name = function() return name end,
            get_Transform = function() return { get_Position = function() return vec(at[1], at[2], at[3]) end } end,
            call = function() return { get_elements = function() return {} end } end }
    end
    local shooter = object("Em0099_00_0_1_0", 440100, { 0, 0, 0 })
    -- a shell: its game object, its shooter, which of the shooter's shells, and a request-set
    -- collider with two sets - set 7 (nothing in it) and set 3 (one ball)
    local function shell(addr, name, hash, owner, st)
        local go = object(name, addr + 1, st.at)
        local col = { get_Enabled = function() return st.enabled end,
            get_GameObject = function() return go end,
            get_TransformedShape = function()
                return { get_type_definition = function() return { get_name = function() return "SphereShape" end } end,
                    get_Center = function() return vec(st.at[1], st.at[2] + 1, st.at[3]) end,
                    get_Radius = function() return 0.8 end }
            end }
        local rsc = {
            getRequestSetGroupsCount = function() return 1 end,
            getNumRequestSetsFromIndex = function() return 2 end,
            getRequestSetId = function(_, _, i) return i == 0 and 7 or 3 end,
            getNumCollidablesFromIndex = function(_, _, s) return s == 1 and 1 or 0 end,
            getCollidableFromIndex = function() return col end,
        }
        local hit = { get_field = function(_, n)
            if n == "_ReqSetCol" then return rsc end
            if n == "_CollisionResourceIndex" then return 0 end
        end, call = function(_, n) assert(n == "getAttackCollisionID"); return st.set end }
        return { __addr = addr, col = col,
            get_GameObject = function() return go end,
            get_ShellOwner = function() return owner end,
            get_NameHash = function() return hash end,
            get_type_definition = function() return { get_full_name = function() return "app.AppShell" end } end,
            get_field = function(_, n)
                if n == "_ColHitComponent" then return hit end
                if n == "_LifeTimer" then return { get_field = function() return 5.0 end } end
                if n == "_ShellUniqueIndex" then return 12 end
            end }
    end
    local st = { at = { 10, 0, 20 }, enabled = true, set = 3 }
    local bolt = shell(550100, "Em0099_00_Shell", 0xABCD, shooter, st)
    local seen, places = shells.stats.shells, shells.stats.places
    assert(h.pre({ 0, bolt }) == sdk.PreHookResult.CALL_ORIGINAL and h.post(5) == 5, "the game's own call goes on")
    h.pre({ 0, bolt })                                -- (twice in one update: one look)
    local live = shells.take()
    local e = live[1]
    assert(#live == 1 and e.name == "Em0099_00_Shell#0000ABCD" and e.owner == 440100 and e.sets == "3y"
        and #e.shapes == 1 and e.shapes[1][1] == 10 and e.shapes[1][2] == 1 and e.shapes[1][3] == 20 and e.shapes[1][4] == 0.8,
        "a live shell: which of its shooter's shells, whose, and the hitbox of the set it names: "
        .. tostring(e and e.name) .. " " .. tostring(e and e.sets))
    assert(shells.stats.shells == seen + 1, "one shell")
    -- the next update: it has moved; its hitbox does not say that it is on - it is read all the same
    clock = clock + 0.02
    st.at[1], st.enabled = 12, false
    h.pre({ 0, bolt })
    live = shells.take()
    assert(#live == 1 and live[1].id == e.id and live[1].sets == "3n" and live[1].shapes[1][1] == 12,
        "followed from update to update: " .. tostring(live[1] and live[1].sets))
    -- no set to read: the place it is at
    clock = clock + 0.02
    st.set = -1
    h.pre({ 0, bolt })
    live = shells.take()
    assert(#live == 1 and live[1].sets == "p" and #live[1].shapes == 1 and live[1].shapes[1][1] == 12
        and live[1].shapes[1][2] == 0 and live[1].shapes[1][4] == 0 and shells.stats.places == places + 1,
        "nothing to read: where it is, without a size: " .. tostring(live[1] and live[1].sets))
    st.set = 3
    -- the hunter's own shells are counted and left alone
    local mine = shell(550200, "Wp03Shell", 0x11, object("hunter", 440200, { 0, 0, 0 }), { at = { 1, 0, 1 }, enabled = true, set = 3 })
    h.pre({ 0, mine })
    assert(#shells.take() == 0 and shells.probe.others["Wp03Shell"].n == 1, "a shell of the hunter's is not a monster's")
    -- a hit by the shell is known for what it is
    local ev = { kind = "touch", body = true }
    shells.note_hit({ call = function(_, n) return n == "get_AttackCollidable" and bolt.col or nil end }, ev)
    assert(ev.shell == e.id, "a hit by a shell that is being read: " .. tostring(ev.shell))
    -- what the probe file says about this kind of shell
    local pe = shells.probe.shells["Em0099_00_Shell#0000ABCD"]
    assert(pe and pe.n == 1 and pe.calls == 3 and pe.owner == "Em0099_00_0_1_0" and pe.type == "app.AppShell"
        and pe.ids["3"] == 2 and pe.ids["-1"] == 1 and pe.enabled == 1 and pe.not_enabled == 2 and pe.life == 5.0
        and pe.unique_index == 12 and pe.radius == 0.8 and #pe.collider == 3,
        "the probe file: how often, which sets, how big: " .. tostring(pe and pe.calls))
    assert(#pe.tracks == 1 and #pe.tracks[1] == 3 and pe.tracks[1][2] == "0.020,12.00,0.00,20.00,3n,12.00,1.00,20.00,0.80",
        "the way of the first shells of a kind is written down: " .. tostring(pe.tracks[1] and pe.tracks[1][2]))
    -- shells are taken from a pool and put back: the same object, later, is another shell
    clock = clock + 2
    h.pre({ 0, bolt })
    live = shells.take()
    assert(#live == 1 and live[1].id ~= e.id and shells.stats.shells == seen + 2 and pe.n == 2,
        "the same object after a while: the next shell")
    assert(shells.status_text():find("1 time(s) only a place", 1, true), "the menu: " .. shells.status_text())
    -- a hook that cannot be made is said, once
    local real_find, real_hook = sdk.find_type_definition, shells.hook
    shells.hook = nil
    sdk.find_type_definition = function(name)
        if name == "app.AppShell" then return { get_method = function() return nil end } end
        return real_find(name)
    end
    shells.update(2, false)
    shells.update(3, false)
    sdk.find_type_definition = real_find
    assert(shells.hook:find("^failed: ") and shells.status_text():find("hook failed", 1, true),
        "a hook that cannot be made: " .. tostring(shells.hook))
    shells.hook = real_hook
    util.clock = real_clock
    logs[#logs + 1] = "harness: shells by their own update ok"
end

for _ = 1, 100 do run(cb.update); run(cb.frame) end   -- monster list gets built
assert(notes_drawn > 0, "the on-screen note for a caught killing hit was not drawn")
-- Recording fights is for whoever works on the timing logic: with nothing saved, it is off.
do
    local real_checkbox, shown = imgui.checkbox, nil
    imgui.checkbox = function(label, v)
        if label:find("^Record my fights") then
            assert(shown == nil, "the box for recording fights is in the menu twice")
            shown = v
        end
        return real_checkbox(label, v)
    end
    run(cb.ui)
    assert(shown == false, "with nothing saved, fights must not be recorded; the menu shows " .. tostring(shown))
    local trace = require("practice_arena.trace")
    assert(not trace.active and trace.state == "off", "the recorder must be off: " .. tostring(trace.state))
    -- ... and ticked in the menu it is on: from here on the script itself runs the recorder
    local tick_it = true
    imgui.checkbox = function(label, v)
        if label:find("^Record my fights") then
            if tick_it then return true, true end
            shown = v
        end
        return real_checkbox(label, v)
    end
    shown = nil
    run(cb.ui)
    tick_it, shown = false, nil
    run(cb.ui)
    imgui.checkbox = real_checkbox
    assert(shown == true, "ticked in the menu, the box must stay ticked: " .. tostring(shown))
    cb.recorded_before = trace.last and trace.last.id or "-"   -- (looked at again when the script has run for a while)
    logs[#logs + 1] = "harness: fights are not recorded unless asked for"
end
-- Picking a variant in the menu: it is stored, and the next spawn asks for it.
do
    local real_combo = imgui.combo
    imgui.combo = function(label, sel, values)
        if label == "Variant" then
            assert(sel == 1 and #values == 4, "the variant box must start at 'as the quest's monster'")
            return true, 3
        end
        if label == "Strength: rank" then
            assert(sel == 1 and #values == 3, "the strength box must start at 'as the quest's monster'")
            return true, 3                -- rank 10
        end
        assert(label ~= "Strength: health / attack", "no list of strengths before a rank is chosen")
        if label == "Strength floats" then
            assert(sel == 1 and #values == 4, "the float box must start at 'no'")
            return true, 3                -- two steps each way
        end
        return real_combo(label, sel, values)
    end
    local real_slider = imgui.slider_float
    imgui.slider_float = function(label, v, lo, hi)
        if label:find("^Health multiplier") then
            assert(v == 1 and lo == 1.0 and hi == 4.0)
            return true, 1.52
        end
        return real_slider(label, v, lo, hi)
    end
    run(cb.ui)
    imgui.slider_float = real_slider
    -- rank 10 is chosen now: its strengths show, weakest first, and the one nearest to that of the
    -- quest's monster (row 5, health 3.5) is the one chosen
    local listed = false
    imgui.combo = function(label, sel, values)
        if label == "Strength: rank" then assert(sel == 3, "the strength box must show rank 10, shows " .. sel) end
        if label == "Strength: health / attack" then
            listed = true
            assert(sel == 3 and #values == 5 and values[1]:find("^health 0.50") and values[3]:find("(row 5)", 1, true),
                "list of strengths: " .. tostring(sel) .. " " .. tostring(values[1]))
            return true, 5
        end
        return real_combo(label, sel, values)
    end
    run(cb.ui)
    imgui.combo = real_combo
    assert(listed, "the strengths of the chosen rank were not listed")
end
click = true; run(cb.ui); click = false   -- click every button once
key_down = true; run(cb.update); key_down = false
for _ = 1, 6000 do run(cb.update); run(cb.frame) end
run(cb.ui)
do
    local stored = saved_tables["PracticeArena/config.json"]
    assert(stored and stored.spawn_tier == "NORMAL", "the chosen variant was not stored: " .. tostring(stored and stored.spawn_tier))
    -- recording was ticked in the menu further up: that is stored, and the script has recorded since
    do
        local trace = require("practice_arena.trace")
        local now = trace.active and trace.active.id or (trace.last and trace.last.id) or "-"
        assert(stored.record == true, "the tick at 'Record my fights' was not stored: " .. tostring(stored.record))
        assert(cb.recorded_before and now ~= cb.recorded_before, "ticked in the menu, the script must record by itself: "
            .. tostring(trace.state))
    end
    assert(stored.spawn_row_id == "d5a2b307-4244-4e85-b0b1b2b3b4b5b6b7" and stored.spawn_health == 1.5
        and stored.spawn_float == 2, "the chosen strength was not stored: " .. tostring(stored.spawn_row_id) .. " x"
        .. tostring(stored.spawn_health) .. " float " .. tostring(stored.spawn_float))
    local said, asked = false, false
    for _, l in ipairs(logs) do
        if l:find("=== SPAWN", 1, true)
            and l:find("(variant: Tempered; strength: rank 10 grade 4, row 7, floats 2; health x1.50) ===", 1, true) then
            said = true
        end
    end
    for path, t in pairs(saved_tables) do
        if path:find("^PracticeArena/spawn_") and type(t) == "table" and type(t.request) == "table"
            and t.request.tier_asked == "NORMAL" and t.request.tier == 17 and t.ok == true
            and t.request.row_asked == 7 and t.request.float == 2 and t.appeared.scaled and t.appeared.scaled.k == 1.5 then
            asked = true
        end
    end
    assert(said, "the spawn from the menu did not name the chosen variant and strength")
    assert(asked, "the spawn from the menu did not ask the game for the chosen variant and strength")
    logs[#logs + 1] = "harness: variant from the menu ok"
end

-- Flatten v2, success path: every collider now looks like a stage terrain collider.
do
    local flatten = require("practice_arena.flatten")
    local scenery_path = "MainContents/Field/FieldScenes/st401/st401_master_Body/Environment_Master/DrawGrid/x"
    RET.get_Path = function() return scenery_path end
    RET.get_ResourcePath = function() return "System/Collision/Filter/Terrain/TerrainGround_Default.cfil" end
    RET.get_UpdateShape = function() return false end
    -- colliders remember their enabled flag, so the read-back check is real
    local enabled = setmetatable({}, { __mode = "k" })
    RET.set_Enabled = function(self, flag) enabled[self] = flag end
    RET.get_Enabled = function(self)
        if enabled[self] == nil then return true end
        return enabled[self]
    end
    -- one Colliders component with three colliders that keep their identity
    local the_cols = mock("Colliders")
    local three = { mock("col"), mock("col"), mock("col") }
    RET.getCollidersCount = function() return 3 end
    RET.getColliders = function(self, i) return three[i + 1] end
    local real_find = sdk.call_native_func
    local scene_obj = { call = function(_, sig) return { get_elements = function() return { the_cols } end } end }
    sdk.call_native_func = function() return scene_obj end

    local rep = flatten.apply(7.5, 300)
    assert(not rep.refused, "flatten refused: " .. tostring(rep.refused))
    assert(#rep.errors == 0, "flatten errors: " .. tostring(rep.errors[1]))
    assert(#rep.boxed == 1 and #rep.disabled == 2, "expected 1 box + 2 disabled, got " .. #rep.boxed .. "/" .. #rep.disabled)
    assert(rep.still_enabled == nil, "a collider stayed enabled")
    local on = 0
    for _, c in ipairs(three) do if RET.get_Enabled(c) then on = on + 1 end end
    assert(on == 1, "exactly the boxed collider must be enabled, got " .. on)
    assert(flatten.active and flatten.top_y == 7.5)
    assert(flatten.apply(7.5, 300).refused, "second flatten must be refused")
    -- map reload detection: same colliders -> still there; all new -> gone
    assert(flatten.still_there() == true, "colliders must be reported as still there")
    local old_three = three
    three = { mock("col"), mock("col"), mock("col") }
    assert(flatten.still_there() == false, "a reloaded map must be noticed")
    three = old_three
    assert(flatten.still_there() == true)
    -- visuals while flat: one floor candidate (2 x 0.2 x 4 m), hide, grid, undo
    local visual = require("practice_arena.visual")
    assert(visual.collect_candidates() == 1, "expected one floor candidate")
    visual.use_custom = false
    assert(visual.spawn_floor(flatten.top_y, flatten.center, 150), "floor not spawned")
    assert(visual.floor and visual.floor.top_y == 7.5)
    assert(visual.floor.custom == false, "stand-in floor expected while use_custom is off")
    -- custom floor: mesh ready -> used; mesh never ready -> falls back
    visual.use_custom = true
    RET.get_MeshReady = function() return true end
    assert(visual.spawn_floor(7.5, flatten.center, 150) and visual.floor.custom, "custom floor not used")
    visual.check_floor()
    assert(visual.floor.checked, "ready custom floor must pass the check")
    RET.get_MeshReady = function() return false end
    assert(visual.spawn_floor(7.5, flatten.center, 150) and visual.floor.custom)
    for _ = 1, 40 do visual.check_floor() end
    assert(visual.floor and visual.floor.custom == false, "unready custom floor must fall back")
    assert(visual.use_custom == false)
    visual.cycle(1)
    assert(visual.floor, "floor lost after cycling")
    check_json(visual.describe_floor(), "floor description")
    local hide = visual.make_hide_job()
    for _ = 1, 50 do if hide() == nil then break end end
    assert(#visual.hidden == 1, "expected one hidden object, got " .. #visual.hidden)
    assert(visual.show_scenery() == 1)
    -- sky platform: the (root, unanchored) stage object is moved down, not hidden
    local moved_to
    RET.set_Position = function(self, pos) moved_to = pos end
    RET.get_StaticMesh = function() return true end
    RET.get_WorldAABB = RET.get_ModelLocalAABB
    RET.get_BoundingAabb = RET.get_ModelLocalAABB
    local dropjob = visual.make_scenery_job(100)
    for _ = 1, 50 do if dropjob() == nil then break end end
    assert(#visual.dropped == 1 and #visual.hidden == 0, "expected 1 moved / 0 hidden, got " .. #visual.dropped .. "/" .. #visual.hidden)
    assert(moved_to and moved_to.y == 5 - 100, "scenery not moved down by 100 m")
    assert(#visual.unstatic == 1, "static flag not cleared")
    assert(flatten.plane_height() == 0.1, "plane height reading")
    assert(visual.show_scenery() == 1 and moved_to.y == 5, "scenery position not restored")
    -- game logic (enemy layout points...) is never moved, or new monsters appear far below the floor
    scenery_path = "MainContents/Field/FieldScenes/st401/st401_Layout_Loaded/st401_Loaded_Enemy"
    moved_to = nil
    dropjob = visual.make_scenery_job(300)
    for _ = 1, 50 do if dropjob() == nil then break end end
    assert(#visual.dropped == 0 and moved_to == nil, "a game-logic object was moved")
    assert(visual.show_scenery() == 1)
    -- the big map's own ground (hills, cliffs): moved with the scenery, and in "hidden" mode moved
    -- out of sight, because switching its drawing off does nothing
    scenery_path = "MainContents/Field/FieldScenes/st100/a03/Ground_03"
    moved_to = nil
    dropjob = visual.make_scenery_job(300)
    for _ = 1, 50 do if dropjob() == nil then break end end
    assert(#visual.dropped == 1 and moved_to and moved_to.y == 5 - 300, "the terrain must move with the scenery")
    assert(visual.show_scenery() == 1 and moved_to.y == 5)
    dropjob = visual.make_scenery_job(0)
    for _ = 1, 50 do if dropjob() == nil then break end end
    assert(#visual.dropped == 1 and #visual.hidden == 0 and moved_to.y == 5 - 5000,
        "hidden mode: the terrain must be moved out of sight")
    assert(visual.show_scenery() == 1 and moved_to.y == 5, "terrain position not restored")
    scenery_path = "MainContents/Field/FieldScenes/st401/st401_master_Body/Environment_Master/DrawGrid/x"
    -- the edge line: one flat bar per piece of the outline
    local square = { { x = 0, z = 0 }, { x = 10, z = 0 }, { x = 10, z = 10 }, { x = 0, z = 10 } }
    assert(visual.spawn_bounds(square, 7.5, 0.6) == 4 and #visual.bars == 4, "edge line not drawn")
    RET.get_AxisZ = function() return vec(1, 0, 0) end   -- every bar claims to point along x
    visual.bar_turn = nil
    assert(visual.spawn_bounds(square, 7.5, 0.6) == 4)
    assert(visual.bar_status:find("could not be turned", 1, true), "bars that cannot be turned must be reported")
    RET.get_AxisZ = nil
    assert(visual.remove_bounds() == 4 and #visual.bars == 0)
    -- an anchored object (it has a Colliders component) is hidden instead of moved
    RET.getComponent = function() return mock("anchor") end
    dropjob = visual.make_scenery_job(100)
    for _ = 1, 50 do if dropjob() == nil then break end end
    assert(#visual.dropped == 0 and #visual.hidden == 1, "anchored object must be hidden, not moved")
    RET.getComponent = function() return nil end
    visual.grid = true
    visual.draw_grid({ x = 10, y = 5, z = 20 }, 7.5)
    assert(visual.show_scenery() == 1)
    visual.remove_floor()
    assert(visual.floor == nil)
    assert(flatten.restore() == 3, "restore count mismatch")
    for _, c in ipairs(three) do assert(RET.get_Enabled(c), "collider not re-enabled by restore") end
    assert(not flatten.active)
    -- forget: after a reload nothing is restored and nothing is touched
    assert(not flatten.apply(7.5, 300).refused and flatten.active)
    assert(visual.spawn_floor(7.5, flatten.center, 150))
    flatten.forget()
    visual.forget()
    assert(not flatten.active and visual.floor == nil and flatten.restore() == 0)
    for _, c in ipairs(three) do RET.set_Enabled(c, true) end
    -- the job, quick path: plane exactly at the hunter's feet (y = 5), no measuring
    local job = flatten.make_job("quick", { auto_height = false, sky_height = 0, half_xz = 300 })
    local steps = 0
    for _ = 1, 200 do
        steps = steps + 1
        if job() == nil then break end
    end
    assert(flatten.active, "quick path did not flatten")
    assert(math.abs(flatten.top_y - 5.01) < 1e-6, "quick path: plane must be at the hunter's feet, got " .. tostring(flatten.top_y))
    assert(steps < 30, "quick path took " .. steps .. " updates")
    assert(flatten.restore() == 3)
    -- the job, measured path: auto height + diagnose
    job = flatten.make_job("slow", { auto_height = true, sky_height = 0, half_xz = 300, diagnose = true })
    steps = 0
    for _ = 1, 5000 do
        steps = steps + 1
        if job() == nil then break end
    end
    assert(flatten.active and steps > 60, "measured path did not run (" .. steps .. " updates)")
    assert(math.abs(flatten.top_y - 5.03) < 1e-6, "auto height: expected 4.98 + 0.05, got " .. tostring(flatten.top_y))
    assert(flatten.restore() == 3)
    check_json(rep, "flatten report")
    sdk.call_native_func = real_find
    logs[#logs + 1] = "harness: flatten v2 success path ok"
end

-- No fainting belongs to practice mode - unless it is asked for in any quest: a monster that the game
-- does not bring to the arena is practised on its own map, which is left as it is.
do
    local flatten = require("practice_arena.flatten")
    local revive = require("practice_arena.revive")
    assert(not flatten.active, "practice mode must be off here")
    run(cb.update)
    assert(revive.enabled == false, "outside practice mode the faint guard must be off")
    assert(revive.status_text():find("off (practice mode is off)", 1, true), "why it is off: " .. revive.status_text())
    local real_checkbox, shown, set = imgui.checkbox, {}, {}
    imgui.checkbox = function(label, v)
        local which = label:find("without practice mode", 1, true) and "anywhere" or (label:find("^No fainting") and "main")
        if which then
            assert(shown[which] == nil, "the box is in the menu twice: " .. label)
            shown[which] = v
            if set[which] ~= nil then return true, set[which] end
        end
        return real_checkbox(label, v)
    end
    local function menu(to)
        shown, set = {}, to or {}
        run(cb.ui)
        set = {}
        run(cb.update)
    end
    menu()
    assert(shown.main == true and shown.anywhere == false, "with nothing saved: no fainting, in practice mode only")
    menu({ anywhere = true })
    assert(revive.enabled == true and revive.status_text():find("^ON"),
        "asked for in any quest, the guard must be on without practice mode: " .. revive.status_text())
    menu({ main = false })
    assert(shown.anywhere == true and revive.enabled == false
        and revive.status_text():find("off (switched off)", 1, true),
        "the first box switches the guard off altogether: " .. revive.status_text())
    menu({ main = true, anywhere = false })
    imgui.checkbox = real_checkbox
    assert(revive.enabled == false, "as it was: in practice mode only")
    assert(not flatten.apply(7.5, 300).refused and flatten.active)
    run(cb.update)
    assert(revive.enabled == true, "in practice mode the guard is on as before")
    assert(flatten.restore() >= 0 and not flatten.active)
    for _ = 1, 130 do run(cb.update) end
    local stored = saved_tables["PracticeArena/config.json"]
    assert(stored and stored.no_faint == true and stored.no_faint_anywhere == false,
        "both boxes must be stored: " .. tostring(stored and stored.no_faint_anywhere))
    logs[#logs + 1] = "harness: no fainting outside practice mode ok"
end

-- Out of the arena for a moment too long: the hunter is put back in its middle.
do
    local flatten = require("practice_arena.flatten")
    local bounds = require("practice_arena.bounds")
    local player = require("practice_arena.player")
    local enemy = require("practice_arena.enemy")
    local spawn = require("practice_arena.spawn")
    local scan = require("practice_arena.scan")
    local util = require("practice_arena.util")
    local real = { pos = player.position, bosses = enemy.bosses, place = spawn.place_hunter, ctx = scan.context,
        clock = util.clock, checkbox = imgui.checkbox }
    local b = bounds.get("ST401")
    local cx, cz = b.center.x, b.center.z
    local at, now, placed, monsters = { x = cx, y = 7.5, z = cz }, 700.0, {}, {}
    player.position = function() return at end
    enemy.bosses = function() return monsters end
    spawn.place_hunter = function(pos)
        placed[#placed + 1] = pos
        at = { x = pos.x, y = pos.y, z = pos.z }
        return true
    end
    scan.context = function() return { stage_name = "ST401" } end
    util.clock = function() return now end
    local function pass(seconds)                      -- game updates, sixty a second
        for _ = 1, math.floor(seconds * 60 + 0.5) do
            now = now + 1 / 60
            run(cb.update)
        end
    end
    -- a point east of the arena, so many metres outside its line
    local function east(metres)
        local x = cx
        while bounds.inside(b, x, cz) do x = x + 0.5 end
        while bounds.edge_distance(b, x, cz) < metres do x = x + 0.25 end
        return { x = x, y = 7.5, z = cz }
    end
    assert(not flatten.active, "practice mode must be off here")
    at = east(30)
    pass(3)
    assert(#placed == 0, "not in practice mode: the hunter is left where they are")
    assert(not flatten.apply(7.5, 300).refused and flatten.active)
    at = { x = cx, y = 7.5, z = cz }
    pass(3)
    assert(#placed == 0, "in the arena: nothing")
    at = east(4)
    pass(3)
    assert(#placed == 0, "four metres outside the line: a step out is no leaving")
    at = east(20)
    pass(1.2)
    assert(#placed == 0, "twenty metres outside for a second: not yet")
    at = { x = cx, y = 7.5, z = cz }
    pass(0.3)
    at = east(20)
    pass(1.2)
    assert(#placed == 0, "in again and out again: the time starts anew")
    pass(0.6)
    assert(#placed == 1 and placed[1].x == cx and placed[1].z == cz and math.abs(placed[1].y - (flatten.top_y + 0.05)) < 1e-6,
        "outside for a second and a half: back in the middle of the arena, on the floor: " .. #placed)
    pass(3)
    assert(#placed == 1, "and that is that")
    -- shown on the screen for a moment
    now = now - 3
    draw.log = {}
    run(cb.frame)
    local told = false
    for _, d in ipairs(draw.log) do
        if d.t == "RETURNED TO THE ARENA" then told = true end
    end
    assert(told, "the screen says that I was brought back")
    now = now + 3.5
    draw.log = {}
    run(cb.frame)
    for _, d in ipairs(draw.log) do assert(d.t ~= "RETURNED TO THE ARENA", "three seconds later it says so no more") end
    draw.log = nil
    -- the monster stands in the middle: eight metres from it
    monsters = { { dead = false, pos = { x = cx + 1, y = 7.5, z = cz } }, { dead = true, pos = { x = cx, y = 7.5, z = cz } } }
    at = east(20)
    pass(1.8)
    local d = placed[2] and math.sqrt((placed[2].x - (cx + 1)) ^ 2 + (placed[2].z - cz) ^ 2)
    assert(#placed == 2 and math.abs(d - 8) < 0.01 and placed[2].x < cx and bounds.inside(b, placed[2].x, placed[2].z),
        "the monster is in the middle: eight metres from it, on the side of the middle: " .. tostring(d))
    monsters = {}
    -- switched off in the menu: left alone; and on again
    local function box(to)
        imgui.checkbox = function(label, v)
            if label:find("^Bring me back to the middle") then return true, to end
            return false, v
        end
        run(cb.ui)
        imgui.checkbox = real.checkbox
    end
    box(false)
    at = east(20)
    pass(3)
    assert(#placed == 2, "switched off: the hunter may go where they like")
    box(true)
    pass(1.8)
    assert(#placed == 3, "switched on again")
    for _ = 1, 130 do run(cb.update) end
    assert(saved_tables["PracticeArena/config.json"].auto_return == true, "the choice is stored")
    assert(flatten.restore() >= 0 and not flatten.active)
    player.position, enemy.bosses, spawn.place_hunter, scan.context, util.clock = real.pos, real.bosses, real.place, real.ctx, real.clock
    logs[#logs + 1] = "harness: back to the middle of the arena ok"
end

-- The probe of the motion tracks (research): it reads objects nobody has seen yet - their fields,
-- the first elements of their lists, every object once, not too deep - and lists the types it meets.
-- Round 2: the controllers of the track manager, a trail of which of them are active, and what a
-- MotionInfo says about every animation.
do
    local tracks = require("practice_arena.tracks")
    local enemy = require("practice_arena.enemy")
    local next_addr = 50000
    local function td(name, fields, parent, by_value)  -- a type
        local t = { name = name, fields = fields or {}, parent = parent }
        function t:get_full_name() return self.name end
        function t:get_parent_type() return self.parent end
        function t:is_value_type() return by_value == true end
        function t:get_fields()
            local out = {}
            for _, f in ipairs(self.fields) do
                out[#out + 1] = { get_name = function() return f end, is_static = function() return f:sub(1, 2) == "s_" end }
            end
            return out
        end
        return t
    end
    local function obj(t, values, addr)               -- an object of that type
        next_addr = next_addr + 16
        local o = { __td = t, __v = values or {}, __a = addr or next_addr }
        function o:get_type_definition() return self.__td end
        function o:get_address() return self.__a end
        function o:get_field(n) return self.__v[n] end
        function o:call(n, i)
            if n == "get_Count" then return self.__v.count or #self.__v.items end
            if n == "get_Item" then return self.__v.items[i + 1] end
            if n == "get_Length" and self.__td.name:sub(-2) == "[]" then return #self.__v.items end
            error("no such method: " .. n)
        end
        function o:get_elements() error("get_elements() does not answer with a Lua table in the game") end
        function o:get_element(i) return self.__v.items[i + 1] end
        return o
    end
    local object_t = td("System.Object")
    local base_t = td("ace.cMotionTrackBase", { "_Start", "_End" }, object_t)
    local attack_t = td("app.cMotionTrackAttack", { "_SetID", "s_Count" }, base_t)
    local list_t = td("System.Collections.Generic.List`1<ace.cMotionTrackBase>", { "_items", "_size" }, object_t)
    local ids_t = td("System.UInt32[]", {}, object_t)
    local component_t = td("via.Component", {}, object_t)
    local chara_t = td("app.EnemyBossCharacter", { "_Hp" }, td("app.CharacterBase", {}, component_t))
    local event_t = td("ace.cSafeEvent`1<System.Boolean>", { "_Handlers" }, object_t)
    local holder_t = td("app.Holder", { "_Name" }, object_t)
    local entry_t = td("System.Collections.Generic.Dictionary`2.Entry<System.UInt64,app.Holder>", { "key", "value" },
        td("System.ValueType"), true)
    local dict_t = td("System.Collections.Generic.Dictionary`2<System.UInt64,app.Holder>", { "_entries", "_count" }, object_t)
    local manager_t = td("app.mcMotionTrackManager", { "_Character", "_Event", "_Tracks", "_Self", "_Ids", "_Name", "_Flag",
        "_Holders" }, td("ace.mcBase", { "_Owner" }, object_t))
    local all = {}
    for i = 0, 44 do all[#all + 1] = obj(attack_t, { _Start = i * 10, _End = i * 10 + 5, _SetID = i, s_Count = 99 }) end
    -- (the entries of a dictionary are values: copies, which may all report one address)
    local entries = obj(td("System.Collections.Generic.Dictionary`2.Entry<System.UInt64,app.Holder>[]", {}, object_t), { items = {
        obj(entry_t, { key = 7, value = obj(holder_t, { _Name = "seven" }) }, 777),
        obj(entry_t, { key = 9, value = obj(holder_t, { _Name = "nine" }) }, 777),
    } })
    local single_t = td("System.Single", { "m_value" }, td("System.ValueType"), true)
    local function floats(list)                       -- an array of numbers in their boxes, with empty places
        local items = {}
        for i, x in ipairs(list) do items[i] = obj(single_t, { m_value = x }) end
        return obj(td("System.Single[]", {}, object_t), { items = items })
    end
    local manager = obj(manager_t, { _Tracks = obj(list_t, { items = all }), _Ids = obj(ids_t, { items = { 3, 4, 5 } }),
        _Name = "em", _Flag = true, _Character = obj(chara_t, { _Hp = 100 }), _Event = obj(event_t, { _Handlers = 1 }),
        _Holders = obj(dict_t, { _entries = entries, _count = 2, count = 2 }) })
    manager.__v._Self = manager
    local w = tracks.walk(manager, 5)
    assert(w["$type"] == "app.mcMotionTrackManager" and w._Name == "em" and w._Flag == true and w._Owner == nil,
        "an object is read with its type and its plain fields: " .. tostring(type(w) == "table" and w["$type"] or w)
        .. " / " .. tostring(type(w) == "table" and w._Name) .. " / " .. tostring(type(w) == "table" and w._Flag)
        .. " / " .. tostring(type(w) == "table" and w._Owner))
    assert(w._Tracks["$count"] == 45 and #w._Tracks["$items"] == 40, "a list: how long it is, and its first forty: "
        .. tostring(#w._Tracks["$items"]))
    local third = w._Tracks["$items"][3]
    assert(third["$type"] == "app.cMotionTrackAttack" and third._Start == 20 and third._End == 25 and third._SetID == 2
        and third.s_Count == nil, "an element with the fields of its base type, without static ones")
    assert(type(w["$id"]) == "number" and w._Self["$again"] == w["$id"] and w._Self._Name == nil,
        "an object met again is not read again: it is named by the number it was given")
    assert(w._Ids["$count"] == 3 and w._Ids["$items"][2] == 4, "an array of numbers")
    local boxed = tracks.walk(floats({ 40.5, 55 }), 2)
    assert(boxed["$count"] == 2 and boxed["$items"][1] == 40.5 and boxed["$items"][2] == 55,
        "an array of numbers in their boxes: the numbers")
    local holes = obj(td("app.Thing[]", {}, object_t), { items = { obj(holder_t, { _Name = "a" }) } })
    holes.call = function(_, n) assert(n == "get_Length"); return 3 end
    local holed = tracks.walk(holes, 2)
    assert(holed["$count"] == 3 and holed["$items"][1]._Name == "a" and holed["$items"][2] == "<null>"
        and holed["$items"][3] == "<null>", "an array with empty places: they are said")
    assert(tracks.hash_name("app.motion_track.AttackCollision_Em") == 1311491576
        and tracks.hash_name("app.motion_track.ShellCreate") == 553743717
        and tracks.hash_name("via.effect.script.VFXRangeTrack") == 897506926,
        "the hash of a track's name, as the game says it (odd and even lengths)")
    assert(w._Character["$type"] == "app.EnemyBossCharacter" and w._Character["$skip"] == true and w._Character._Hp == nil
        and w._Event["$skip"] == true and w._Event._Handlers == nil,
        "a component (the monster itself) and an event are named, not read: they lead away from the tracks")
    local held = w._Holders
    assert(held["$count"] == 2 and #held["$items"] == 2 and held["$items"][1].key == 7 and held["$items"][2].key == 9
        and held["$items"][2].value._Name == "nine" and held["$items"][2]["$again"] == nil,
        "a dictionary: how many, and its entries with key and value - also when the copies share an address")
    local shallow = tracks.walk(manager, 1)
    assert(shallow._Tracks["$cut"] == true and shallow._Tracks["$items"] == nil and shallow._Name == "em",
        "no deeper than asked for")
    local small = tracks.walk(manager, 5, 12)
    local cut = 0
    for _, item in ipairs(small._Tracks["$items"] or {}) do cut = cut + (item["$cut"] and 1 or 0) end
    assert(cut > 20, "no more objects than allowed: the rest is cut (" .. cut .. ")")
    local met, roots = {}, {}
    for _, n in ipairs(tracks.types) do met[n] = true end
    for _, n in ipairs(tracks.roots) do roots[n] = true end
    assert(met["app.mcMotionTrackManager"] and met["ace.mcBase"] and met["app.cMotionTrackAttack"]
        and met["ace.cMotionTrackBase"] and met["app.Holder"] and not met["System.Object"] and not met["System.UInt32[]"]
        and not met["app.EnemyBossCharacter"] and not met["via.Component"],
        "the types that were met, with their base types, are listed for a type dump - not what was only named")
    assert(roots["ace.cMotionTrackBase"] and not roots["app.cMotionTrackAttack"] and not roots["ace.mcBase"],
        "a base type named like a track is listed for its subtypes")

    -- the list for the type dump: the names, what their signatures name (some steps away), the
    -- controllers that have to do with attacks, and a few of the others
    local real_find = sdk.find_type_definition
    local function sig_td(name, field_types, param_types, return_type, subs)
        local t = real_find(name)
        function t:get_parent_type() return nil end
        function t:get_fields()
            local out = {}
            for i, ft in ipairs(field_types or {}) do
                out[i] = { get_name = function() return "_f" .. i end, get_type = function() return real_find(ft) end,
                    is_static = function() return false end }
            end
            return out
        end
        function t:get_methods()
            local m = {}
            function m:get_return_type() return real_find(return_type or "System.Void") end
            function m:get_param_types()
                local out = {}
                for i, pt in ipairs(param_types or {}) do out[i] = real_find(pt) end
                return out
            end
            return { m }
        end
        function t:get_types_inheriting_from_this()
            local out = {}
            for i, s in ipairs(subs or {}) do out[i] = real_find(s) end
            return out
        end
        return t
    end
    local others = { "app.EmCtrl.cPosAdjust" }
    for i = 1, 20 do others[#others + 1] = "app.EmCtrl.cOther" .. i end
    others[#others + 1] = "app.EmCtrl.cAttackCollision"
    local special = {
        ["via.motion.MotionInfo"] = sig_td("via.motion.MotionInfo", {}, { "System.UInt32", "via.timeline.ClipKeyDataSet" },
            "via.motion.MotionType"),
        ["via.timeline.ClipKeyDataSet"] = sig_td("via.timeline.ClipKeyDataSet", { "via.timeline.ClipKey[]" }),
        ["via.timeline.ClipKey"] = sig_td("via.timeline.ClipKey", { "via.timeline.KeyValue" }),
        ["via.timeline.KeyValue"] = sig_td("via.timeline.KeyValue", { "via.timeline.TooFar" }),
        ["app.cMotionTrackControllerBase"] = sig_td("app.cMotionTrackControllerBase", {}, {}, nil, others),
    }
    sdk.find_type_definition = function(name) return special[name] or real_find(name) end
    local list = tracks.type_list()
    sdk.find_type_definition = real_find
    local in_list, twice = {}, nil
    for _, n in ipairs(list) do
        if in_list[n] then twice = n end
        in_list[n] = true
    end
    assert(in_list["app.motion_track.AttackCollision_Em"] and in_list["via.motion.MotionNodeCtrl"] and not twice,
        "the names that are known, each once: " .. tostring(twice))
    assert(in_list["via.timeline.ClipKey"] and in_list["via.timeline.KeyValue"] and in_list["via.motion.MotionType"]
        and not in_list["via.timeline.TooFar"] and not in_list["System.UInt32"] and not in_list["via.timeline.ClipKey[]"],
        "what the signatures name, two steps away - no further, no basic types, an array as its element")
    assert(in_list["app.EmCtrl.cAttackCollision"] and in_list["app.EmCtrl.cPosAdjust"] and in_list["app.EmCtrl.cOther11"]
        and not in_list["app.EmCtrl.cOther12"], "the controllers of attacks (wherever they are), and twelve of the others")

    -- in a fight
    local ATTACK_T = "app.motion_track.AttackCollision_Em"
    local ATTACK_CTRL = "app.mcAttackCollisionController`1.cAttackCollision<app.motion_track.AttackCollision_Em>"
    local BOX_SIG = "getSequenceBoxKeyTblByNo(via.motion.SequenceCategory, System.UInt32, via.timeline.ClipBoxKeyDataSet)"
    local KEY_SIG = "getSequencePropertyKeyTblByNo(via.motion.SequenceCategory, System.UInt32, System.UInt32, "
        .. "via.timeline.ClipKeyDataSet)"
    local st = { cat = 2, idx = 7, live = 0, prev = 0, sets = {}, prev_sets = {}, motion = 31 }
    -- the animations of this monster: the ranges of their track of attack hitboxes (first frame,
    -- last frame, request set); 34 exists and has none; 32 does not answer by the name of a property
    local RANGES = { [31] = { { 40, 55, 12 } }, [32] = { { 10, 20, 3 }, { 30, 50, 4 } }, [33] = { { 5, 9, 7 } } }
    local NAMES = { [31] = "atk_tail", [32] = "atk_bite", [33] = "atk_roar", [34] = "idle" }
    local NO_NAME = { [32] = true }
    local function fill_keys(set, motion, prop)
        local ranges = RANGES[motion]
        set.valid, set.keys = false, {}
        if not ranges or (prop ~= "_RequestSetID" and prop ~= "_On") then return false end
        set.valid, set.ptype = true, prop == "_On" and 1 or 9
        for i, r in ipairs(ranges) do set.keys[i] = { f = r[1], w = r[2] - r[1], v = prop == "_On" or r[3] } end
        return true
    end
    local function key_set()                          -- a via.timeline.ClipKeyDataSet
        local o = { valid = false, ptype = 0, keys = {} }
        function o:add_ref() return self end
        function o:call(n, i)
            if n == "get_IsValid" then return self.valid end
            if n == "get_PropertyType" then return self.ptype end
            if n == "get_KeyCount" then return #self.keys end
            if n == "getFrame" then return self.keys[i + 1].f end
            if n == "getWidth" then return self.keys[i + 1].w end
            if n == "getUIntValue" then
                assert(self.ptype == 9, "a number is read only from a property that holds numbers")
                return self.keys[i + 1].v
            end
            if n == "getBoolValue" then
                assert(self.ptype == 1, "a flag is read only from a property that holds flags")
                return self.keys[i + 1].v
            end
            error("no such method: " .. n)
        end
        return o
    end
    local function box_set()                          -- a via.timeline.ClipBoxKeyDataSet
        local o = { valid = false, boxes = {} }
        function o:add_ref() return self end
        function o:call(n, i)
            if n == "get_Valid" then return self.valid end
            if n == "get_BoxKeyCount" then return #self.boxes end
            if n == "getFrame" then return self.boxes[i + 1][1] end
            if n == "getWidth" then return self.boxes[i + 1][2] end
            error("no such method: " .. n)
        end
        return o
    end
    local layer = obj(td("via.motion.TreeLayer", { "_Weight" }, object_t), { _Weight = 1.0 })
    function layer:get_MotionBankID() return 1 end
    function layer:get_MotionID() return st.motion end
    function layer:get_Frame() return 12.5 end
    function layer:get_EndFrame() return 80 end
    local box_asked, number_asked = {}, {}
    local node = obj(td("via.motion.MotionNodeCtrl", {}, object_t), {})
    function node:call(sig, cat, no, a, b)
        if sig == "get_MotionBankID" then return 1 end
        if sig == "get_MotionID" then return st.node_motion or st.motion end
        if sig == "get_MotionName" then return NAMES[st.motion] end
        if sig == "get_Frame" then return 12.5 end
        if sig == "getSequenceTracksCount" then
            assert(cat == 0, "the category of the controller")
            return 6
        end
        if sig == BOX_SIG then
            assert(cat == 0 and type(a) == "table" and a.boxes, "the ranges are asked for the way the type dump says")
            box_asked[#box_asked + 1] = no
            if no ~= 0 then return false end
            a.valid, a.boxes = true, {}
            for i, r in ipairs(RANGES[st.motion]) do a.boxes[i] = { r[1], r[2] - r[1] } end
            return true
        end
        if sig == KEY_SIG then
            assert(cat == 0 and type(b) == "table" and b.keys, "the keys are asked for the way the type dump says")
            number_asked[#number_asked + 1] = no .. ":" .. a
            if no == 0 and a == 0 then return fill_keys(b, st.motion, "_RequestSetID") end
            return false
        end
        error("no such method: " .. tostring(sig))
    end
    function layer:get_HighestWeightMotionNode() return node end
    local info_t = td("via.motion.MotionInfo", {}, object_t)
    local name_asked = 0
    local function info(motion)                       -- what the game says about an animation
        local o = obj(info_t, {})
        o.motion = motion
        function o:add_ref() return self end
        function o:call(n, a, b, c)
            if n == "get_BankID" then return 1 end
            if n == "get_MotionID" then return self.motion end
            if n == "get_MotionName" then return NAMES[self.motion] end
            if n == "get_MotionEndFrame" then return 80.0 end
            if n == "get_TracksCount" then return 3 end
            if n == "getTracksCount" then return a == 1 and 2 or (a == 4 and 1 or 0) end
            if n == "getTracksNameHash" then
                if a == 1 and b == 0 then return RANGES[self.motion] and tracks.hash_name(ATTACK_T) or 111 end
                return a * 1000 + b + self.motion
            end
            if n == "getSequencePropertyKeyTblByNameHash" then
                name_asked = name_asked + 1
                assert(type(c) == "table" and c.keys, "a table of keys to fill")
                if a ~= tracks.hash_name(ATTACK_T) or NO_NAME[self.motion] then return false end
                if b == tracks.hash_name("_RequestSetID") then return fill_keys(c, self.motion, "_RequestSetID") end
                if b == tracks.hash_name("_On") then return fill_keys(c, self.motion, "_On") end
                return false
            end
            if n:sub(1, 4) == "get_" then return 0 end
            error("no such method: " .. n)
        end
        return o
    end
    local cached = info(31)
    local ctrl_base = td("app.cMotionTrackControllerBase", { "_Track", "_Start" }, object_t)
    local range_t = td("app.cMotionTrackControllerRangeBase`1.cTrackInfoRange<app.motion_track.AttackCollision_Em>",
        { "_TrackNo", "_RangeCount", "_StartFrames", "_EndFrames", "_RangeWidths", "_IsFilterFailed" }, object_t)
    local track_t = td(ATTACK_T, { "_On", "_RequestSetID" }, td("via.motion.Tracks", {}, object_t))
    local hit_ctrl = obj(td(ATTACK_CTRL, { "_TrackInfos", "_Tracks", "_CurrentNode", "_TrackCount",
        "<SequenceCategory>k__BackingField" }, ctrl_base),
        { _Track = obj(attack_t, { _Start = 40, _End = 55, _SetID = 12 }), _Start = 40, _CurrentNode = node, _TrackCount = 1,
            ["<SequenceCategory>k__BackingField"] = 0 })
    local function play(motion)                       -- an animation begins: the controller has its ranges at once
        st.motion = motion
        local starts, ends, widths = {}, {}, {}
        for i, r in ipairs(RANGES[motion]) do starts[i], ends[i], widths[i] = r[1], r[2], r[2] - r[1] end
        hit_ctrl.__v._TrackInfos = obj(td("System.Collections.Generic.List`1<app.cMotionTrackControllerBase.cTrackInfo>", {},
            object_t), { items = { obj(range_t, { _TrackNo = 0, _RangeCount = #starts, _StartFrames = floats(starts),
                _EndFrames = floats(ends), _RangeWidths = floats(widths), _IsFilterFailed = false }) } })
        hit_ctrl.__v._Tracks = obj(td(ATTACK_T .. "[]", {}, object_t), { items = { obj(track_t, { _On = false, _RequestSetID = 0 }) } })
    end
    play(31)
    local pos_ctrl = obj(td("app.EmCtrl.cPosAdjust", {}, ctrl_base), { _Start = 3 })
    local active = obj(td("System.Collections.Generic.List`1<app.cMotionTrackControllerBase>", {}, object_t),
        { items = { hit_ctrl, pos_ctrl } })
    local fight_t = td("app.mcMotionTrackManager", { "_Character", "_ActiveControllers", "_EndControllers",
        "_PreSetupControllers", "_ControllerHolders", "_KeyFrameOffsets" }, object_t)
    local empty = function() return obj(td("System.Collections.Generic.List`1<app.cMotionTrackControllerBase>", {}, object_t), { items = {} }) end
    local fight = obj(fight_t, { _Character = obj(chara_t, { _Hp = 100 }), _ActiveControllers = active,
        _EndControllers = empty(), _PreSetupControllers = empty(), _ControllerHolders = obj(dict_t, { _entries = entries, count = 2 }),
        _KeyFrameOffsets = obj(td("System.Collections.Generic.List`1<System.Single>", {}, object_t), { items = { 0.5, 1.5 } }) })
    local id_t = td("ace.ACTION_ID", { "_Category", "_Index" }, object_t)
    local asked = {}
    local char = {}
    function char:get_BaseActionController()
        return obj(td("ace.cActionController", {}, object_t), { _CurrentActionID = obj(id_t, { _Category = st.cat, _Index = st.idx }) })
    end
    function char:get_MotionComponent()
        return {
            getLayer = function(_, i) assert(i == 0); return layer end,
            call = function(_, sig, bank, motion, out)
                assert(sig == "getMotionInfo(System.UInt32, System.UInt32, via.motion.MotionInfo)"
                    and type(out) == "table" and out.__td == info_t, "the game is asked the way its type dump says")
                asked[#asked + 1] = bank .. ":" .. motion
                if bank ~= 1 or not NAMES[motion] then return false end
                out.motion = motion
                return true
            end,
        }
    end
    function char:get_ColSwitcherComponent()
        return obj(td("app.ColliderSwitcher", {}, object_t), { _AttackActivateRequest_Num = st.live,
            _AttackActivateRequest_NumPrev = st.prev, _AttackActivateRequest_SetID = obj(ids_t, { items = st.sets }),
            _AttackActivateRequest_SetIDPrev = obj(ids_t, { items = st.prev_sets }) })
    end
    function char:get_MotionTrackManager() return fight end
    function char:get_MotionTrackExternalParamHolder() error("no such thing in this game") end
    function char:get_field(n) return n == "_CacheCurrentMotionInfo" and cached or nil end
    local real_characters, real_create = enemy.characters, sdk.create_instance
    enemy.characters = function() return { { char = char, id_name = "EM0099_00_0", dead = false } } end
    local function saves_of(path)
        local n = 0
        for _, p in ipairs(saved) do n = n + (p == path and 1 or 0) end
        return n
    end
    local made_n, saves_at_create, sets_made, saves_at_sets = 0, nil, 0, nil
    sdk.create_instance = function(name)
        if name == "via.motion.MotionInfo" then
            made_n = made_n + 1
            saves_at_create = saves_of("PracticeArena/tracks_probe.json")
            return info(0)
        end
        if name == "via.timeline.ClipKeyDataSet" or name == "via.timeline.ClipBoxKeyDataSet" then
            sets_made = sets_made + 1
            saves_at_sets = saves_at_sets or saves_of("PracticeArena/tracks_probe.json")
            return name == "via.timeline.ClipKeyDataSet" and key_set() or box_set()
        end
        return real_create(name)
    end
    local function enum_t(name, pairs_of)
        local t = real_find(name)
        function t:get_fields()
            local out = {}
            for i, pair in ipairs(pairs_of) do
                out[i] = { get_name = function() return pair[1] end, is_static = function() return pair[1] ~= "value__" end,
                    get_data = function() return pair[2] end }
            end
            return out
        end
        return t
    end
    local enums = {
        ["via.motion.SequenceCategory"] = enum_t("via.motion.SequenceCategory", { { "Game", 1 }, { "VFX", 4 }, { "value__", 0 } }),
        ["via.timeline.PropertyType"] = enum_t("via.timeline.PropertyType", { { "Bool", 1 }, { "F32", 5 }, { "U32", 9 } }),
    }
    sdk.find_type_definition = function(name) return enums[name] or real_find(name) end
    local logs_before = #logs
    local function logged(text)
        for i = logs_before + 1, #logs do
            if logs[i]:find(text, 1, true) then return true end
        end
        return false
    end
    local function file() return saved_tables["PracticeArena/tracks_probe.json"] end
    local function trail() return saved_tables["PracticeArena/tracks_trail.json"] end
    local function all_motions() return saved_tables["PracticeArena/tracks_table_EM0099_00_0.json"] end
    saved_tables["PracticeArena/tracks_probe.json"], saved_tables["PracticeArena/tracks_trail.json"] = nil, nil
    tracks.enabled = false
    tracks.update(1)
    assert(file() == nil and trail() == nil and tracks.status_text() == "off", "switched off, the probe does nothing")
    tracks.enabled = true
    tracks.update(2)
    assert(file() and #file().snapshots == 1 and file().snapshots[1].kind == "first", "a first look")
    local first = file().snapshots[1]
    assert(first.active["$count"] == 2 and first.active["$items"][1]["$type"] == ATTACK_CTRL
        and first.active["$items"][1]._Start == 40 and first.active["$items"][1]._Track._SetID == 12
        and first.active["$items"][1]._Track._End == 55, "what is read first: the controllers that are active, with their track")
    assert(first.active["$items"][1]._TrackInfos["$items"][1]._StartFrames["$items"][1] == 40
        and first.active["$items"][1]._Tracks["$count"] == 1, "with the arrays they hold")
    assert(first.manager._Character["$skip"] == true and first.manager._ActiveControllers["$again"] == first.active["$id"]
        and first.manager._KeyFrameOffsets["$items"][2] == 1.5 and first.holders["$count"] == 2
        and first.holders["$items"][1].value._Name == "seven",
        "then the rest of the manager: the monster itself is only named, what was read is not read twice")
    assert(first.node["$type"] == "via.motion.MotionNodeCtrl" and type(first.holder) == "string"
        and first.holder:find("^<no get_MotionTrackExternalParamHolder"),
        "the animation's node - and what the game does not have is said")
    assert(first.info.MotionName == "atk_tail" and first.info.MotionEndFrame == 80.0 and first.info.TracksCount == 3
        and first.info.tracks.Game.count == 2 and first.info.tracks.Game.hashes[2] == 1032
        and first.info.tracks.VFX.count == 1 and #first.info.tracks.VFX.hashes == 1
        and first.info.tracks.VFX.hashes[1] == 4031 and first.info.tracks.Sound == nil,
        "what the game's own MotionInfo says: the name, the length, the name hashes of the tracks by category")
    assert(trail() and #trail().rows == 1 and trail().names[1] == ATTACK_CTRL
        and trail().names[2] == "app.EmCtrl.cPosAdjust" and trail().rows[1].k[1] == 1 and trail().rows[1].k[2] == 2
        and trail().rows[1].f == 12.5 and trail().rows[1].a == "2/7" and trail().rows[1].m == 31 and #trail().rows[1].l == 0
        and type(trail().rows[1].c) == "number",
        "the trail: which controllers are active, at which frame of which animation, and when")
    assert(#file().controllers == 2 and file().controllers[1].name == ATTACK_CTRL
        and file().controllers[1].data._Track._Start == 40 and file().controllers[1].state.motion == 31
        and file().controllers[2].data._Start == 3, "every kind of controller is read by itself once")
    assert(#file().motions == 1 and file().motions[1].cached.MotionName == "atk_tail" and file().motions[1].made == nil
        and made_n == 0, "the animation is described once; nothing is asked of the game this early")
    -- the ranges of the tracks that can hurt: there as soon as the animation is, fields only
    local range = file().ranges[1]
    assert(#file().ranges == 1 and range.bank == 1 and range.motion == 31 and range.name == 1 and range.count == 1
        and range.frame == 12.5 and range.end_frame == 80 and range.action == "2/7",
        "the ranges of the attack controller are written down for the animation")
    local info_1 = range.infos["$items"][1]
    assert(range.infos["$count"] == 1 and info_1._TrackNo == 0 and info_1._RangeCount == 1
        and info_1._StartFrames["$items"][1] == 40 and info_1._EndFrames["$items"][1] == 55
        and info_1._RangeWidths["$items"][1] == 15 and info_1._IsFilterFailed == false,
        "per track: its number, and the first and the last frame of each range")
    assert(#file().lives == 0 and #file().keys == 0 and sets_made == 0 and #asked == 0,
        "no hitbox is live yet; and nothing is asked of the game")
    tracks.update(3)
    assert(#file().snapshots == 1 and #trail().rows == 1 and #file().controllers == 2 and #file().motions == 1
        and #file().ranges == 1, "nothing new: no new look, no new line")
    st.idx = 8
    tracks.update(4)
    assert(#file().snapshots == 2 and file().snapshots[2].kind == "move" and file().snapshots[2].state.action == "2/8",
        "a look when a move begins")
    assert(#trail().rows == 2 and trail().rows[2].a == "2/8" and trail().rows[2].u == 4, "a line of the trail for the new move")
    tracks.update(5)
    assert(file().motions[1].cached_later and file().motions[1].cached_later.MotionID == 31,
        "the game's own MotionInfo is read once more three updates later (it may lag)")
    active.__v.items = { pos_ctrl }
    tracks.update(6)
    assert(#trail().rows == 3 and #trail().rows[3].k == 1 and trail().rows[3].k[1] == 2 and #trail().rows[3].e == 0,
        "a controller is no longer active: a line of the trail")
    fight.__v._EndControllers = obj(active.__td, { items = { hit_ctrl } })
    tracks.update(7)
    assert(#trail().rows == 4 and #trail().rows[4].k == 1 and trail().rows[4].e[1] == 1,
        "it is among those that ended: a line, also when nothing else changed")
    fight.__v._EndControllers = empty()
    active.__v.items = { hit_ctrl, pos_ctrl }
    tracks.update(8)
    assert(#trail().rows == 5 and #trail().rows[5].k == 2 and #trail().rows[5].e == 0, "it is back: a line")
    -- a hitbox is live. By the time the probe looks, the game has counted its requests back to
    -- zero: what it kept of the update before says so.
    st.prev, st.prev_sets = 1, { 12 }
    hit_ctrl.__v._Tracks.__v.items[1].__v._On, hit_ctrl.__v._Tracks.__v.items[1].__v._RequestSetID = true, 12
    tracks.update(9); tracks.update(10); tracks.update(11)
    local shots = file().snapshots
    assert(#shots == 5 and shots[3].kind == "live" and shots[4].kind == "after" and shots[5].kind == "after",
        "a look while an attack is live, and on the two updates after the first such look: " .. #shots)
    assert(shots[3].state.live_sets[1] == 12 and shots[3].state.bank == 1 and shots[3].state.motion == 31
        and shots[3].state.frame == 12.5 and shots[3].state.end_frame == 80, "with the animation and the live sets")
    assert(#trail().rows == 6 and trail().rows[6].l[1] == 12 and trail().rows[6].u == 9 and #trail().rows[6].k == 2,
        "the trail says when a hitbox went live, also when nothing else changed")
    local live = file().lives[1]
    assert(#file().lives == 1 and live.motion == 31 and live.sets[1] == 12 and live.frame == 12.5 and live.update == 9
        and live.tracks["$items"][1]._On == true and live.tracks["$items"][1]._RequestSetID == 12,
        "the tracks of the attack controller, read once while that set is live: which set they switch on")
    st.prev, st.prev_sets = 2, { 12, 13 }
    tracks.update(12)
    assert(#file().lives == 2 and file().lives[2].sets[2] == 13 and file().lives[2].update == 12 and #file().snapshots == 5
        and #trail().rows == 7 and trail().rows[7].l[2] == 13,
        "another set goes live in the same animation: read again, and a line of the trail")
    -- a new animation: a controller of an attack is read again (once per animation), another kind
    -- is not; and the animation is described
    st.prev, st.prev_sets = 0, {}
    play(32)
    cached.motion = 32
    tracks.update(13)
    assert(#file().controllers == 3 and file().controllers[3].name == ATTACK_CTRL
        and file().controllers[3].state.motion == 32, "a controller of an attack: once per animation")
    assert(#file().motions == 2 and file().motions[2].cached.MotionName == "atk_bite" and file().motions[2].made == nil
        and #asked == 0, "five looks so far: still nothing is asked of the game")
    local two = file().ranges[2].infos["$items"][1]
    assert(#file().ranges == 2 and file().ranges[2].motion == 32 and two._RangeCount == 2
        and two._StartFrames["$items"][2] == 30 and two._EndFrames["$items"][2] == 50,
        "the ranges of the next animation: two of them")
    st.idx = 9
    tracks.update(14)
    assert(#file().snapshots == 6 and file().snapshots[6].kind == "move", "a sixth look")
    play(33)
    local saves_before = saves_of("PracticeArena/tracks_probe.json")
    tracks.update(15)
    assert(saves_at_create == saves_before + 1,
        "everything found so far is saved before the game is asked: " .. tostring(saves_at_create) .. " / " .. saves_before)
    local third_motion = file().motions[3]
    assert(made_n == 1 and asked[1] == "1:33" and third_motion.made and third_motion.made.found == true
        and third_motion.made.MotionName == "atk_roar" and third_motion.made.tracks.Game.hashes[1] == tracks.hash_name(ATTACK_T)
        and third_motion.made.tracks.Game.hashes[2] == 1034,
        "after six looks the game is asked to fill a MotionInfo of our own for the animation that begins")
    assert(third_motion.cached.MotionName == "atk_bite", "next to what its own MotionInfo says (here: still the animation before)")
    assert(logged("asking the game to fill a MotionInfo of my own") and logged("it answered true"),
        "the log says so before it is tried, and how it went")
    assert(not logged("listing every animation"), "the list of all animations does not begin with the first key table")
    -- with three animations' ranges written down and a MotionInfo of our own, the key tables
    assert(sets_made == 2 and saves_at_sets == saves_at_create + 1 and logged("asking the game for the key tables of a track")
        and logged("motion tracks probe: it answered"),
        "the tables to fill are made once, after another save and a line in the log: " .. sets_made)
    local k = file().keys[1]
    assert(#file().keys == 1 and k.motion == 33 and k.bank == 1 and k.cat == 0 and k.name == 1 and k.node.motion == 33
        and k.node.bank == 1 and k.node.name == "atk_roar" and k.node.tracks == 6 and k.node_from == nil,
        "the key tables of the attack track of the animation that plays, asked of the node the controller keeps")
    assert(#k.tracks == 1 and k.tracks[1].no == 0 and k.tracks[1].box.valid == true and k.tracks[1].box.count == 1
        and k.tracks[1].box.boxes[1].f == 5 and k.tracks[1].box.boxes[1].w == 4 and #box_asked == 1 and box_asked[1] == 0,
        "the ranges of the track, by its number: first frame and width")
    assert(k.by_name._RequestSetID.valid == true and k.by_name._RequestSetID.type == "U32" and k.by_name._RequestSetID.count == 1
        and k.by_name._RequestSetID.keys[1].f == 5 and k.by_name._RequestSetID.keys[1].w == 4
        and k.by_name._RequestSetID.keys[1].v == 7 and k.by_name._On.type == "Bool" and k.by_name._On.keys[1].v == true
        and k.by_name.RequestSetID == false and k.by_name.On == false and k.by_name._HitIDGroup == false,
        "the keys of its properties, by name: which request set from which frame; a name that is not there is not found")
    assert(k.tracks[1].props == nil and #number_asked == 0, "a name was answered: no property is asked for by number")
    -- the node plays something else than the layer says: nothing is asked of it
    play(31)
    st.node_motion = 99
    tracks.update(16)
    local k2 = file().keys[2]
    assert(#file().keys == 2 and k2.motion == 31 and k2.node.motion == 99 and #k2.tracks == 0 and #box_asked == 1
        and k2.by_name._RequestSetID.keys[1].v == 12, "a node that plays another animation is not asked; the MotionInfo is")
    st.node_motion = nil
    -- no name is answered: the first two properties by number
    play(32)
    tracks.update(17)
    local k3 = file().keys[3]
    assert(#file().keys == 3 and k3.motion == 32 and k3.by_name._RequestSetID == false and k3.by_name._On == false
        and k3.tracks[1].box.count == 2 and k3.tracks[1].box.boxes[2].f == 30 and k3.tracks[1].box.boxes[2].w == 20,
        "an animation that answers to no name: its ranges all the same")
    assert(#k3.tracks[1].props == 2 and k3.tracks[1].props[1].type == "U32" and k3.tracks[1].props[1].keys[2].f == 30
        and k3.tracks[1].props[1].keys[2].v == 4 and k3.tracks[1].props[2] == false and #number_asked == 2
        and number_asked[1] == "0:0" and number_asked[2] == "0:1",
        "and its first two properties by number")
    assert(#file().motions == 3 and made_n == 1 and sets_made == 2, "an animation that was described is not described again")
    -- then every animation of the monster is listed: a few per update
    assert(logged("listing every animation of EM0099_00_0") and all_motions() == nil,
        "after three key tables the list of all animations begins")
    assert(tracks.status_text():find(", 3 ranges, 3 key tables, listing animations (bank 1 of 11)", 1, true),
        "the menu says so: " .. tracks.status_text())
    local name_asked_before = name_asked
    for u = 18, 990 do tracks.update(u) end
    local listed = all_motions()
    assert(listed and listed.done == true and listed.monster == "EM0099_00_0" and #listed.motions == 4
        and logged("4 animations listed, 3 with a track of attack hitboxes"),
        "all of them: " .. tostring(listed and #listed.motions))
    local seen_asks = {}
    for _, a in ipairs(asked) do seen_asks[a] = true end
    assert(#asked >= 7700 and seen_asks["0:0"] and seen_asks["9:699"] and seen_asks["50:699"] and not seen_asks["50:700"],
        "every number of every bank is asked for once: " .. #asked)
    local m31, m32, m34 = listed.motions[1], listed.motions[2], listed.motions[4]
    assert(m31.b == 1 and m31.m == 31 and m31.name == "atk_tail" and m31["end"] == 80.0 and m31.tracks == 3
        and m31.game[1] == tracks.hash_name(ATTACK_T) and m31.game[2] == 1032,
        "an animation: its name, its length, the tracks of its Game category")
    assert(m31.keys[ATTACK_T]._RequestSetID.keys[1].f == 40 and m31.keys[ATTACK_T]._RequestSetID.keys[1].w == 15
        and m31.keys[ATTACK_T]._RequestSetID.keys[1].v == 12 and m31.keys[ATTACK_T]._On.keys[1].v == true
        and m31.keys[ATTACK_T].RequestSetID == nil and m31.keys[ATTACK_T]._HitIDGroup == nil,
        "with the keys of its attack track - asked only by the names the game has answered to")
    assert(m32.m == 32 and m32.keys[ATTACK_T]._RequestSetID == false and m34.m == 34 and m34.name == "idle"
        and m34.keys == nil and m34.game[1] == 111, "an animation without that track has no keys")
    assert(name_asked - name_asked_before == 6 and listed.good_props[ATTACK_T]._RequestSetID == true
        and listed.good_props[ATTACK_T]._On == true, "two names for each of three animations")
    tracks.save()
    assert(file().made == "ok" and file().key_state == "ok" and file().stats.motions == 3
        and file().stats.controllers == #file().controllers and file().stats.rows == #trail().rows
        and file().stats.ranges == 3 and file().stats.keys == 3 and file().stats.lives == 2,
        "the files say how far the probe got")
    tracks.enabled = false
    local rows = #trail().rows
    st.idx = 10
    tracks.update(991)
    assert(#file().snapshots == 6 and #trail().rows == rows, "switched off again: no more looks, no more lines")
    check_json(file(), "tracks_probe.json")
    check_json(trail(), "tracks_trail.json")
    check_json(listed, "tracks_table.json")
    assert(tracks.status_text() == "off" and tracks.stats.errors == 0, "no errors: " .. tostring(tracks.stats.first_error))
    tracks.enabled = true
    assert(tracks.status_text():find("6 looks, 4 controllers, 3 animations, " .. rows .. " trail lines, own MotionInfo: ok, "
        .. "3 ranges, 3 key tables, all 4 animations listed", 1, true), "the menu says how far it got: " .. tracks.status_text())
    tracks.enabled = false
    enemy.characters, sdk.create_instance, sdk.find_type_definition = real_characters, real_create, real_find

    -- the box in the menu: with nothing saved the probe is off; ticked, the script also asks for the
    -- type dumps of this round, once
    run(cb.update)
    assert(tracks.enabled == false and saved_tables["PracticeArena/types/_tracks1_done.json"] == nil,
        "research is off unless asked for")
    local real_checkbox, set = imgui.checkbox, true
    imgui.checkbox = function(label, v)
        if label:find("^Research: read what the game keeps") and set ~= nil then return true, set end
        return real_checkbox(label, v)
    end
    run(cb.ui)
    set = nil
    for _ = 1, 1400 do run(cb.update) end
    assert(tracks.enabled == true, "ticked in the menu, the probe is on")
    assert(saved_tables["PracticeArena/types/_tracks1_done.json"]
        and saved_tables["PracticeArena/types/app.motion_track.AttackCollision_Em.json"]
        and saved_tables["PracticeArena/types/via.timeline.ClipKeyDataSet.json"]
        and saved_tables["PracticeArena/types/_missing_tracks1.json"]
        and saved_tables["PracticeArena/types/_subtypes_app.cMotionTrackControllerBase.json"]
        and saved_tables["PracticeArena/types/_subtypes_app.motion_track.MotionTrackManagedBase.json"],
        "the types of this round must be dumped once, with the lists of all controllers and of all tracks")
    set = false
    run(cb.ui)
    imgui.checkbox = real_checkbox
    run(cb.update)
    assert(tracks.enabled == false, "unticked: off")

    -- what is found is not written every update: a line of the trail waits for the next save. It is
    -- left waiting here - the reset of the scripts at the very end must save it.
    enemy.characters = function() return { { char = char, id_name = "EM0099_00_0", dead = false } } end
    tracks.enabled = true
    for _ = 1, 40 do                                  -- (until the probe has found this monster again)
        st.idx = st.idx + 1
        tracks.update(nil)
    end
    local before, lines = saves_of("PracticeArena/tracks_trail.json"), #tracks.trail.rows
    for _ = 1, 5 do
        st.idx = st.idx + 1
        tracks.update(nil)
    end
    assert(#tracks.trail.rows == lines + 5 and saves_of("PracticeArena/tracks_trail.json") == before,
        "a new line of the trail is not saved at once: " .. #tracks.trail.rows .. " / " .. lines)
    tracks.enabled = false
    enemy.characters = real_characters
    logs[#logs + 1] = "harness: motion tracks probe ok"
end

-- The look for the edge of a map: every kind of ray, all around, from every origin; and the ground.
do
    local scan = require("practice_arena.scan")
    local probe = scan.make_edge_probe_job("harness", { { x = 1, y = 2, z = 3 }, { x = 30, y = 2, z = -9 } })
    local steps = 0
    for _ = 1, 5000 do
        steps = steps + 1
        if probe() == nil then break end
    end
    local e = saved_tables["PracticeArena/edge_harness.json"]
    assert(e and steps > 30 and steps < 400, "the edge probe must take a moment, not for ever: " .. steps .. " updates")
    assert(#e.errors == 0 and #e.types == #ENUM_NAMES and e.dirs == 72 and #e.origins == 2, "every kind of ray: " .. #e.types)
    for _, t in ipairs(e.types) do
        assert(#t.rings == 4 and #t.hit == 4 and #t.down == 2 and not t.error, t.name .. ": two origins at two heights")
        local n = 0
        for _ in t.rings[1]:gmatch("[^,]+") do n = n + 1 end
        assert(n == 72 and t.rings[1]:find("^%d+%.%d,"), t.name .. ": 72 distances, got " .. n)
    end
    assert(#e.objects >= 1 and #e.floors == 2 and e.floors[1].name == "TERRAIN_PLAYER" and e.floors[2].name == "TERRAIN_EM_BOSS")
    -- (the game of this harness has no ray of the monsters' own: that is said, and the job goes on)
    local f = e.floors[1]
    assert(f.size == 111 and #f.rows == 111 and f.row == nil and not f.error, f.name .. ": the ground, row by row")
    local n = 0
    for _ in f.rows[111]:gmatch("[^,]+") do n = n + 1 end
    assert(n == 111 and f.rows[1]:find("^5%.0,"), f.name .. ": " .. f.rows[1]:sub(1, 20))
    assert(e.floors[2].error == "no such kind of ray" and #e.floors[2].rows == 0)
    check_json(e, "edge probe")
end

-- The same from the menu: the monster that is asked for does not come, so the one that made room
-- for it is brought back - and a click during the waiting is not lost.
do
    local spawn = require("practice_arena.spawn")
    local logs_before = #logs
    local function logged(text)
        for i = logs_before + 1, #logs do
            if logs[i]:find(text, 1, true) then return true end
        end
        return false
    end
    local real_button, real_wait = imgui.button, spawn.WAIT_SECONDS
    local function click_spawn()
        imgui.button = function(label) return label == "SPAWN (replaces the current monster)" end
        run(cb.ui)
        imgui.button = real_button
    end
    spawn.WAIT_SECONDS = 0.05
    world.stable, world.no_show = true, true
    click_spawn()
    for _ = 1, 400000 do
        run(cb.update)
        if logged("asked the game for") then world.count = 0 end -- the old monster is gone by now
        if logged("bringing ") then break end
    end
    assert(logged("did not appear within 0 s: the game does not bring it to this map") and logged("bringing EM"),
        "a monster that does not come: the one before it must be brought back\n" .. table.concat(logs, "\n", math.max(1, #logs - 12)))
    world.no_show, world.count = nil, nil
    for _ = 1, 400000 do
        run(cb.update)
        if logged(" is here (HP") then break end
    end
    assert(logged(" - brought back ===") and logged(" is here (HP") and spawn.last_result.ok == true,
        "the monster that was there before must be back: " .. tostring(spawn.last_result and spawn.last_result.text))
    -- a second request while the first one waits for its monster: the first is given up, the second runs
    spawn.WAIT_SECONDS = 600
    world.no_show = true
    logs_before = #logs
    click_spawn()
    for _ = 1, 400000 do
        run(cb.update)
        if logged("asked the game for") then break end
    end
    assert(logged("asked the game for") and not logged("FAILED"))
    world.no_show, world.count = nil, 0     -- (the monster that made room is gone)
    click_spawn()
    for _ = 1, 400000 do
        run(cb.update)
        if logged("given up: ") then world.count = nil end
        if logged(" is here (HP") then break end
    end
    assert(logged("given up: another monster was asked for") and logged(" is here (HP") and not logged("still working"),
        "a request made while another waits for its monster must take its place")
    assert(not logged("bringing "), "a request that was given up for another brings nothing back")
    spawn.WAIT_SECONDS = real_wait
    world.stable, world.items = nil, nil
    for i = 1, #logs do logs[i] = logs[i]:gsub("spawn FAILED:", "spawn failed, as the test wants:") end
end

local function trail_saves()
    local n = 0
    for _, p in ipairs(saved) do n = n + (p == "PracticeArena/tracks_trail.json" and 1 or 0) end
    return n
end
local trail_saves_before = trail_saves()
run(cb.save)
run(cb.reset)
assert(trail_saves() == trail_saves_before + 1,
    "a reset of the scripts must save what the motion tracks probe has not saved yet")

local trace_files = {}
for path, t in pairs(saved_tables) do
    if path:sub(1, #TRACE_DIR) == TRACE_DIR then trace_files[path:sub(#TRACE_DIR + 1)] = t end
end
return { saved = saved, logs = logs, trace = trace_files }
