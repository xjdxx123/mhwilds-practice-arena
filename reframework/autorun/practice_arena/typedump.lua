-- Writes the methods and fields of game types to JSON, one file per type,
-- so that exact method signatures can be looked up outside the game.
local util = require("practice_arena.util")
local M = {}

-- Types we already know we need to look inside.
M.PRESET = {
    -- player
    "app.PlayerManager", "app.cPlayerManageInfo", "app.HunterCharacter",
    "app.cHunterStatus", "app.cHunterItemBuff", "app.cHunterMealEffect",
    "app.cHunterHealth", "app.cHunterStamina", "app.PlayerUtil",
    -- monsters
    "app.EnemyManager", "app.cEnemyManageInfo", "app.EnemyCharacter",
    "app.cEnemyContextHolder", "app.cEnemyContext", "app.cEnemyBrowser",
    "app.EnemyUtil", "app.cHealthManager",
    -- quest / field
    "app.MissionManager", "app.cQuestDirector", "app.MissionUtil", "app.QuestUtil",
    "app.MasterFieldManager", "app.EnvironmentManager", "app.GameFlowManager",
    "app.FieldUtil",
    -- engine
    "via.GameObject", "via.Transform", "via.Folder", "via.Scene", "via.SceneManager",
    "via.render.Mesh", "via.physics.System", "via.physics.FilterInfo",
    "via.physics.CastRayQuery", "via.physics.CastRayResult", "via.physics.Colliders",
    "via.physics.Collider", "via.physics.CharacterController",
}

-- Round 2: collision, shapes, navigation, spawning, warping.
M.PRESET2 = {
    "via.physics.Shape", "via.physics.BoxShape", "via.physics.MeshShape",
    "via.physics.HeightFieldShape", "via.physics.SphereShape", "via.physics.CapsuleShape",
    "via.physics.Collidable", "via.physics.UserData", "via.physics.ContactPoint",
    "via.physics.CollisionHeightFieldEditor", "via.physics.ColliderSet",
    "via.landscape.Ground", "via.landscape.Foliage", "via.OBB", "via.AABB",
    "via.navigation.AIMap", "via.navigation.AIMapSection", "via.navigation.AIMapEffector",
    "via.navigation.NavigationSurface", "via.navigation.Navigation",
    "app.AppRaycastManager", "app.CharacterBase", "app.cGroundInfo", "app.cCharacterGroundInfo",
    "app.cCharacterGravity", "app.ColliderSwitcher",
    "app.cContextCreateArg_Enemy", "app.cContextCreateArg", "app.WarpDef.SITUATION_INFO",
    "app.cExFieldEvent_PopEnemy", "app.cEnemyBrowser",
}

-- Round 3: spawning, quests, names. Dumped once, automatically.
M.PRESET3 = {
    "app.cContextTransform", "app.cContextInstantiateCondition", "app.cContextInstantiateConditionEnemy",
    "app.EnemyManager.cCreateRequest", "app.EnemyManager.cLayoutInfo", "app.EnemyManager.cPackageHolder",
    "app.EnemyManager.cLayoutChangeRequest", "app.EnemyDef", "app.cEnemyNetMemberInfo", "app.ContextLayouter",
    "app.cGameContextHolder", "app.cCharacterContext", "app.EnemyController", "app.cEmModuleBasic",
    "app.cEnemyLayoutTag", "app.cEnemyCatalogHolder", "app.cActiveQuestData", "app.cQuestAcceptArg",
    "app.MissionManager", "app.cQuestDirector", "app.QuestDef", "app.user_data.EmParamDifficulty2.cDifficultyRate",
    "via.gui.message", "System.Guid", "app.cEnemyStockDamage", "app.cEmModuleTarget",
}

-- Round 4: how the game handles a hit on the hunter (looking for the
-- signals of a perfect guard, of slides and of other protected moves).
M.PRESET4 = {
    "app.cHunterDamageInfo", "app.cHunterMikiriInfo", "app.mcHunterGuardSafetySpace", "app.mcHunterSlidingControl",
    "app.cHunterSlidingParam", "app.mcHunterFlagTimer", "app.cHunterStockDamage", "app.cHunterApplyDamageEntity",
    "app.HitInfo", "app.cDamageParamBase", "app.cDamageParamPl", "app.cAttackParamBase", "app.cAttackParamEm",
    "app.HunterDef", "app.cHunterWeaponHandlingBase", "app.cHunterWp01Handling", "app.cHunterSkill",
    "ace.cActionController", "ace.cActionBase", "app.cHunterStamina", "app.Hit",
}

-- Round 5: what an attack request set carries (to find a better "this attack is live" signal).
M.PRESET5 = {
    "app.cRequestSetAttackParamRuntimeData", "app.cRequestSetRuntimeDataBase", "app.col_user_data.AttackParamEm",
    "app.col_user_data.AttackParam", "via.physics.RequestSetColliderUserData", "app.col_user_data.PressParam",
    "app.mcEnemyAttackAreaDetector", "app.cEnemyStockAttackHit",
}

-- Round 6: where the game keeps its difficulty table (a monster's strength), to be able
-- to offer a choice of strength next to the choice of variant.
M.PRESET6 = {
    "app.user_data.EmParamDifficulty2", "app.user_data.EmParamDifficulty2.cMultiRate",
    "app.user_data.EmParamDifficulty2.cUniqueRate", "app.cEmParamGuid_Difficulty2_MultiRateTbl",
    "app.VariousDataManager", "app.user_data.VariousDataManagerSetting", "app.cEnemyContextHolder",
}

-- Round 7: what holds that table, how a monster's health "floats" from run to run (the
-- random rate tables), and what a tempered / arch-tempered variant changes.
M.PRESET7 = {
    "app.user_data.EnemyManagerSetting", "app.user_data.EmParamDifficulty2.cRandomRateTable",
    "app.user_data.EmParamDifficulty2.cRandomProbabilityTable", "app.user_data.EmParamDifficulty2.cUniqueRateTable",
    "app.user_data.EmParamDifficulty2.cMultiRateTable", "app.user_data.EmParamLegendary", "app.EnemyParamHolder",
    "app.user_data.EnemyGlobalParam", "app.cEmModuleBasic", "app.cRandomHolder",
}

-- Round 8: projectiles, beams and clouds ("shells"). app.AppShell and app.mcShellColHit are
-- names other mods in the user's game use; the rest are guesses (what does not exist is listed
-- in types/_missing_round8.json). The types of the components shells really carry are dumped
-- as shells.lua finds them.
M.PRESET8 = {
    "app.AppShell", "app.mcShellColHit", "ace.ShellBase", "app.ShellBase", "app.AppShellBase", "app.ShellManager",
    "app.AppShellManager", "ace.ShellManager", "app.EnemyShell", "app.EmShell", "app.cShellCreateArg",
    "app.col_user_data.AttackParamShell", "app.col_user_data.AttackParamEmShell", "app.cAttackParamShell",
    "app.cAttackParamEmShell", "app.cRequestSetAttackParamRuntimeData",
}
M.SUBTYPE_ROOTS8 = { "app.AppShell", "ace.ShellBase", "app.col_user_data.AttackParam" }

-- Base types whose subclasses we want listed (the type database cannot be
-- searched by keyword from Lua, but it can list everything deriving from a type).
M.SUBTYPE_ROOTS = { "via.physics.Shape", "via.physics.UserData", "via.navigation.NavigationSurface" }

local function tname(td)
    if not td then return "?" end
    local ok, n = pcall(td.get_full_name, td)
    return ok and n or "?"
end

local function method_sig(m)
    local parts = {}
    local ok_t, ptypes = pcall(m.get_param_types, m)
    local ok_n, pnames = pcall(m.get_param_names, m)
    ptypes = ok_t and ptypes or {}
    pnames = ok_n and pnames or {}
    for i, pt in ipairs(ptypes) do
        parts[i] = tname(pt) .. " " .. tostring(pnames[i] or ("arg" .. i))
    end
    local ok_r, ret = pcall(m.get_return_type, m)
    local ok_s, static = pcall(m.is_static, m)
    return ((ok_s and static) and "static " or "")
        .. tname(ok_r and ret or nil) .. " " .. m:get_name()
        .. "(" .. table.concat(parts, ", ") .. ")"
end

local function field_sig(f)
    local ok_t, ft = pcall(f.get_type, f)
    local ok_s, static = pcall(f.is_static, f)
    return ((ok_s and static) and "static " or "") .. tname(ok_t and ft or nil) .. " " .. f:get_name()
end

-- Returns a table describing the type, or nil if the type does not exist.
function M.describe(name)
    local td = sdk.find_type_definition(name)
    if not td then return nil end
    local out = { name = name, chain = {} }
    local cur, depth = td, 0
    while cur and depth < 10 do
        local cur_name = tname(cur)
        if cur_name == "System.Object" or cur_name == "System.ValueType" then break end
        local level = { type = cur_name, methods = {}, fields = {} }
        local ok_m, methods = pcall(cur.get_methods, cur)
        for _, m in ipairs(ok_m and methods or {}) do
            local ok, sig = pcall(method_sig, m)
            level.methods[#level.methods + 1] = ok and sig or "?"
        end
        local ok_f, fields = pcall(cur.get_fields, cur)
        for _, f in ipairs(ok_f and fields or {}) do
            local ok, sig = pcall(field_sig, f)
            level.fields[#level.fields + 1] = ok and sig or "?"
        end
        table.sort(level.methods)
        table.sort(level.fields)
        out.chain[#out.chain + 1] = level
        local ok_p, parent = pcall(cur.get_parent_type, cur)
        cur = ok_p and parent or nil
        depth = depth + 1
    end
    return out
end

local function file_name(type_name)
    return "types/" .. type_name:gsub("[^%w%._]", "_") .. ".json"
end

function M.dump(name)
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return false end
    local desc = util.try("typedump " .. name, M.describe, name)
    if not desc then
        util.log("type not found: " .. name)
        return false
    end
    return util.save_json(file_name(name), desc)
end

-- Saves the names of all types deriving from `root` to types/_subtypes_<root>.json.
function M.dump_subtypes(root)
    return util.try("subtypes " .. root, function()
        local td = sdk.find_type_definition(root)
        if not td then error("type not found: " .. root) end
        local names = {}
        for _, sub in ipairs(td:get_types_inheriting_from_this()) do
            names[#names + 1] = tname(sub)
        end
        table.sort(names)
        return util.save_json("types/_subtypes_" .. root:gsub("[^%w%._]", "_") .. ".json", names)
    end)
end

-- Job: dumps a list of type names a few per frame. `list` may be a function
-- returning the list (evaluated when the job starts).
function M.make_list_job(list, label)
    local i = 1
    local missing = {}
    local names
    return function()
        if not names then names = type(list) == "function" and list() or list end
        for _ = 1, 3 do
            local name = names[i]
            if not name then
                if #missing > 0 then util.log("types not found: " .. table.concat(missing, ", ")) end
                util.save_json("types/_missing_" .. label .. ".json", missing)
                return nil
            end
            if not M.dump(name) then missing[#missing + 1] = name end
            i = i + 1
        end
        return (i - 1) / math.max(1, #names)
    end
end

-- Job: dumps the preset list a few types per frame.
function M.make_preset_job()
    local i = 1
    local missing = {}
    return function()
        for _ = 1, 3 do
            local name = M.PRESET[i]
            if not name then
                if #missing > 0 then util.log("types not found: " .. table.concat(missing, ", ")) end
                util.save_json("types/_missing.json", missing)
                return nil
            end
            if not M.dump(name) then missing[#missing + 1] = name end
            i = i + 1
        end
        return (i - 1) / #M.PRESET
    end
end

return M
