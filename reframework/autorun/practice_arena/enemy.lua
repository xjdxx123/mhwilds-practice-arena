-- Large monsters on the current map: list, HP, remove, kill.
-- Call chains are taken from open-source Wilds mods
-- (KrisCris ClearQuest, Aetherall seamless-coop, DotcYuanJia AutoBot).
local util = require("practice_arena.util")
local M = {}

local CATEGORY_BOSS = 0 -- app.EnemyDef.CATEGORY.BOSS
local SYNC_ONLY_LOCAL = 2 -- app.EnemyDef.SYNC_TYPE

local function manager()
    return sdk.get_managed_singleton("app.EnemyManager")
end

local function read_hp(info)
    local ok, hp, max = pcall(function()
        local holder = info:get_Context()
        local mgr = holder:get_Chara():get_HealthManager()
        return mgr:get_Health(), mgr:get_MaxHealth()
    end)
    if ok then return hp, max end
    ok, hp, max = pcall(function()
        local mgr = info:get_Character():get_HealthMgr()
        return mgr:get_Health(), mgr:get_MaxHealth()
    end)
    if ok then return hp, max end
    return nil, nil
end

local function read_name(em_id)
    local ok, name = pcall(function()
        local guid = util.static("app.EnemyDef", "EnemyName(app.EnemyDef.ID)", em_id)
        return util.static("via.gui.message", "get(System.Guid)", guid)
    end)
    if ok and type(name) == "string" then return name end
    return nil
end

-- Returns a list of { info, browser, em_id, id_name, name, hp, max_hp, pos, dead }.
function M.bosses()
    local out = {}
    util.try("enemy.bosses", function()
        local em = manager()
        if not em then return end
        local list = em._EnemyListByCategory:get_Item(CATEGORY_BOSS)
        if not list then return end
        local _, id_names = util.enum("app.EnemyDef.ID")
        for i = 0, list._Count - 1 do
            local info = list._Array:get_Item(i)
            if info and info:get_CharacterValid() and info:get_ContextValid() then
                local browser = info:get_Browser()
                local em_id = browser and browser:get_EmID()
                local hp, max = read_hp(info)
                local ok_pos, pos = pcall(info.get_Pos, info)
                out[#out + 1] = {
                    info = info,
                    browser = browser,
                    em_id = em_id,
                    id_name = (id_names and em_id and id_names[em_id]) or tostring(em_id),
                    name = em_id and read_name(em_id),
                    hp = hp,
                    max_hp = max,
                    pos = ok_pos and pos or nil,
                    dead = browser and (browser:get_IsDie() or browser:get_IsCapture()) or false,
                }
            end
        end
    end)
    return out
end

-- Light list for callers that run often: no names, no health.
-- Returns a list of { info, char, obj, em_id, id_name, dead, angry }.
function M.characters()
    local out = {}
    local em = manager()
    if not em then return out end
    local list = em._EnemyListByCategory:get_Item(CATEGORY_BOSS)
    if not list then return out end
    local _, id_names = util.enum("app.EnemyDef.ID")
    for i = 0, list._Count - 1 do
        local info = list._Array:get_Item(i)
        if info and info:get_CharacterValid() and info:get_ContextValid() then
            local browser = info:get_Browser()
            local em_id = browser and browser:get_EmID()
            out[#out + 1] = {
                info = info,
                char = info:get_Character(),
                obj = info:get_Object(),
                em_id = em_id,
                id_name = (id_names and em_id and id_names[em_id]) or tostring(em_id),
                dead = browser and (browser:get_IsDie() or browser:get_IsCapture()) or false,
                angry = browser and browser:get_IsAngry() == true or false,
            }
        end
    end
    return out
end

------------------------------------------------------------------------
-- What a monster says about itself: variant and strength
--
-- The game's word for "tempered" is LEGENDARY. app.EnemyDef.LEGENDARY_ID is
-- NONE / NORMAL / KING, and the game has three names for a monster:
-- EnemyName, EnemyLegendaryName and EnemyLegendaryKingName. So NONE is the
-- normal monster, NORMAL the tempered one and KING the arch-tempered one.
-- Strength (health, attack...) is something else: a row of the game's
-- difficulty table, named by a Guid.
------------------------------------------------------------------------

M.TIER_WORDS = { NONE = "normal", NORMAL = "tempered", KING = "arch-tempered" }

-- Value of app.EnemyDef.LEGENDARY_ID -> the game's name for it, and ours.
function M.tier_name(value)
    local _, by_value = util.enum("app.EnemyDef.LEGENDARY_ID")
    local key = by_value and value ~= nil and by_value[value] or nil
    return key, key and M.TIER_WORDS[key] or nil
end

-- The game's name ("NONE", "NORMAL", "KING") -> the value, or nil.
function M.tier_value(key)
    local by_name = util.enum("app.EnemyDef.LEGENDARY_ID")
    local v = by_name and key ~= nil and by_name[key] or nil
    return type(v) == "number" and v or nil
end

local function int(v)
    return math.tointeger(v) or math.floor(v)
end

-- A System.Guid as text ("5ffe9dda-6926-4fd8-a3dee9eafcf0fa50"), or nil.
function M.guid_text(g)
    if g == nil then return nil end
    local ok, s = pcall(function()
        local parts = { string.format("%08x-%04x-%04x-", int(g:get_field("mData1")) & 0xFFFFFFFF,
            int(g:get_field("mData2")) & 0xFFFF, int(g:get_field("mData3")) & 0xFFFF) }
        for i = 0, 7 do
            parts[#parts + 1] = string.format("%02x", int(g:get_field("mData4_" .. i)) & 0xFF)
        end
        return table.concat(parts)
    end)
    return ok and s or nil
end

-- The game's own English name for this monster as this variant (nil when
-- it cannot be read, or cannot be drawn in the menu font).
local name_cache, name_tries = {}, {}
local function variant_name(em_id, role, tier)
    local key = tostring(em_id) .. ":" .. tostring(role) .. ":" .. tostring(tier)
    if name_cache[key] then return name_cache[key] end
    if (name_tries[key] or 0) >= 5 then return nil end
    name_tries[key] = (name_tries[key] or 0) + 1
    local ok, name = pcall(function()
        local langs = util.enum("via.Language")
        local en = langs and langs.English
        if en == nil then return nil end
        local guid = util.static("app.EnemyDef",
            "Name(app.EnemyDef.ID, app.EnemyDef.ROLE_ID, app.EnemyDef.LEGENDARY_ID)", em_id, role, tier)
        local s = util.static("via.gui.message", "get(System.Guid, via.Language)", guid, en)
        if type(s) ~= "string" or s == "" then return nil end
        if s:find("[\128-\255]") or s:find("<", 1, true) or s:find("#", 1, true) then return nil end
        return s
    end)
    if ok and name then name_cache[key] = name end
    return ok and name or nil
end

-- The row of the difficulty table this monster uses. Only reads.
local function read_strength(holder, ctx, guid)
    local out = {}
    pcall(function()
        local rate = ctx:get_DifficultyRate()
        if rate == nil then return end
        local function num(getter)
            local ok, v = pcall(function() return rate:call(getter) end)
            return ok and type(v) == "number" and v or nil
        end
        out.health, out.attack = num("get_Health"), num("get_Attack")
        out.parts, out.grade = num("get_PartsVital"), num("get_RewardGrade")
    end)
    local function ask(sig, arg)
        local ok, v = pcall(function() return util.static("app.EnemyUtil", sig, arg) end)
        return ok and type(v) == "number" and v or nil
    end
    out.reward_rank = ask("getRewardRankFromDifficulty(app.cEnemyContextHolder)", holder)
    if out.reward_rank == nil and guid ~= nil then
        out.reward_rank = ask("getRewardRankFromDifficulty(System.Guid)", guid)
    end
    if out.reward_rank ~= nil then
        local _, names = util.enum("app.QuestDef.EM_REWARD_RANK")
        out.reward_rank_name = names and names[out.reward_rank] or nil
    end
    if guid ~= nil then out.row = ask("getDifficultyRate2Index(System.Guid)", guid) end
    -- what else the game multiplies in: a rate of this monster's own for this row (if there is
    -- one), and the rate for the number of hunters
    local function rate_of(sig, ...)
        local args = table.pack(...)
        local ok, v = pcall(function()
            local r = util.static("app.EnemyUtil", sig, table.unpack(args, 1, args.n))
            return r and r:call("get_Health") or nil
        end)
        return ok and type(v) == "number" and v or nil
    end
    local okx, own = pcall(function()
        return util.static("app.EnemyUtil", "isExistDifficultyRateUnique(app.cEnemyContextHolder)", holder)
    end)
    if okx and own == true then
        out.own_health = rate_of("getDifficultyRateUnique(app.cEnemyContextHolder)", holder)
    end
    out.multi_health = rate_of("getDifficultyRateMulti2(app.cEnemyContextHolder, System.Boolean)", holder, false)
    return out
end

local about_cache = {}

-- Returns { tier, tier_key, tier_word, role, role_key, hard, name, rank_id,
-- strength = { health, attack, parts, grade, reward_rank, reward_rank_name, row },
-- param_tier, param_tier_key, param_flag } - whatever could be read - or nil.
-- Everything in it follows from the monster id, role, variant and difficulty
-- row, so it is worked out once for each such combination.
function M.about(boss)
    local out = nil
    pcall(function()
        local holder = boss.info:get_Context()
        local ctx = holder:get_Em()
        local tier, role = ctx:get_LegendaryID(), ctx:get_RoleID()
        if type(tier) ~= "number" then tier = nil end
        if type(role) ~= "number" then role = nil end
        local hard = nil
        pcall(function()
            local h = ctx:get_IsHardLegendary()
            if type(h) == "boolean" then hard = h end
        end)
        local guid = nil
        pcall(function() guid = ctx:get_DifficultyRankId() end)
        local rank_id = M.guid_text(guid)
        local key = table.concat({ tostring(boss.em_id), tostring(role), tostring(tier), tostring(hard),
            tostring(rank_id) }, ":")
        if about_cache[key] then
            out = about_cache[key]
            return
        end
        local a = { tier = tier, role = role, hard = hard, rank_id = rank_id }
        a.tier_key, a.tier_word = M.tier_name(tier)
        local _, roles = util.enum("app.EnemyDef.ROLE_ID")
        a.role_key = roles and role ~= nil and roles[role] or nil
        if tier ~= nil and boss.em_id ~= nil then a.name = variant_name(boss.em_id, role or 0, tier) end
        a.strength = read_strength(holder, ctx, guid)
        if next(a.strength) == nil then a.strength = nil end
        -- the steps by which the game let this monster's strength "float" (none: all zero)
        pcall(function()
            -- (an array of plain numbers: read through System.Array's own getters, one boxed value
            -- at a time - its elements are not objects)
            local arr = ctx:get_field("DifficultyRandomArray")
            local n = arr:call("get_Length")
            local list = {}
            for i = 0, math.min(type(n) == "number" and n or 0, 16) - 1 do
                local v = arr:call("GetValue(System.Int32)", i)
                if type(v) ~= "number" then v = v:get_field("mValue") end
                if type(v) == "number" then list[#list + 1] = v end
            end
            if #list > 0 then a.random = list end
        end)
        -- which variant's values the game itself looks up for this monster
        pcall(function()
            local pair = util.static("app.EnemyUtil", "getLegendaryID_LegendaryParam(app.cEnemyContextHolder)", holder)
            local first, second = pair:get_field("Item1"), pair:get_field("Item2")
            if type(first) == "number" then
                a.param_tier = first
                a.param_tier_key = M.tier_name(first)
            end
            if type(second) == "boolean" then a.param_flag = second end
        end)
        out = a
        -- kept only once it is complete: right after a monster appears the
        -- game may not have given it its strength yet
        if tier ~= nil and rank_id ~= nil and a.strength and a.strength.health then about_cache[key] = a end
    end)
    return out
end

-- One line for the menu and the log.
function M.about_text(a)
    if type(a) ~= "table" then return "variant: could not be read" end
    local variant = a.tier_word or (a.tier_key and a.tier_key:lower()) or (a.tier and ("number " .. tostring(a.tier)))
        or "could not be read"
    if a.hard == true then variant = variant .. " (hard)" end
    local parts = { "variant: " .. variant }
    if a.name then parts[#parts + 1] = '"' .. a.name .. '"' end
    local s = a.strength
    if s then
        local bits = {}
        if s.reward_rank_name or s.reward_rank then
            bits[#bits + 1] = "rank " .. tostring(s.reward_rank_name or s.reward_rank)
        end
        if s.grade then bits[#bits + 1] = "grade " .. tostring(math.tointeger(s.grade) or s.grade) end
        if s.health then bits[#bits + 1] = string.format("health rate %.2f", s.health) end
        if s.attack then bits[#bits + 1] = string.format("attack rate %.2f", s.attack) end
        if #bits > 0 then parts[#parts + 1] = "strength: " .. table.concat(bits, ", ") end
    end
    return table.concat(parts, "   ")
end

-- Removes the monster from the map without a death animation (local only).
function M.remove(boss)
    return util.try("enemy.remove", function()
        local em = manager()
        local holder = boss.info:get_Context()
        em:call("requestRemove(app.cEnemyContextHolder, app.EnemyDef.SYNC_TYPE, System.Boolean)",
            holder, SYNC_ONLY_LOCAL, false)
        return true
    end)
end

-- Sets the monster's health back to its maximum.
function M.refill(boss)
    return util.try("enemy.refill", function()
        local mgr = boss.info:get_Context():get_Chara():get_HealthManager()
        mgr:set_Health(mgr:get_MaxHealth())
        return true
    end)
end

-- Sets the most health the monster can have to `value`; the health it has
-- goes along (full stays full, half stays half). Returns the new maximum as
-- the game reads it back, or nil.
function M.set_max_health(boss, value)
    return util.try("enemy.set_max_health", function()
        local mgr = boss.info:get_Context():get_Chara():get_HealthManager()
        local max, hp = mgr:get_MaxHealth(), mgr:get_Health()
        if type(max) ~= "number" or max <= 0 or type(hp) ~= "number" then error("health could not be read") end
        mgr:set_MaxHealth(value)
        mgr:set_Health(value * math.max(0, math.min(1, hp / max)))
        local now = mgr:get_MaxHealth()
        return type(now) == "number" and now or nil
    end)
end

-- Kills the monster through the game's own "external damage" path.
function M.kill(boss)
    return util.try("enemy.kill", function()
        local char = boss.browser._Character
        local stock = char:get_StockDamage()
        stock:stockExternalDamageForceDie(char:get_GameObject())
        return true
    end)
end

return M
