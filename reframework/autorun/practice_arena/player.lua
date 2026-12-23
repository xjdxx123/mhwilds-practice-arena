-- Local hunter: position, refill, buffs.
-- Type / method names are taken from open-source Wilds mods
-- (Bimmr/MHWS-Buffer, Diegoeyza/meal-buffet, zombine04 SeikretAutoSharpening).
local util = require("practice_arena.util")
local M = {}

function M.info()
    local pm = sdk.get_managed_singleton("app.PlayerManager")
    if not pm then return nil end
    return pm:getMasterPlayer()
end

function M.character()
    local info = M.info()
    return info and info:get_Character()
end

function M.game_object()
    local info = M.info()
    return info and info:get_Object()
end

function M.transform()
    local obj = M.game_object()
    return obj and obj:get_Transform()
end

-- Returns a Vector3f, or nil when there is no hunter yet (title screen, loading).
function M.position()
    local ok, pos = pcall(function()
        local tr = M.transform()
        return tr and tr:get_Position()
    end)
    return ok and pos or nil
end

function M.status()
    local ch = M.character()
    return ch and ch:get_HunterStatus()
end

-- The hunter's app.cHunterHealth (damage requests, red health), or nil.
function M.health()
    local st = M.status()
    return st and st:get_field("_Health")
end

function M.heal()
    return util.try("player.heal", function()
        local st = M.status()
        if not st then error("no hunter status") end
        local health = st:get_field("_Health")
        local mgr = health:get_field("<HealthMgr>k__BackingField")
        local max = mgr:get_MaxHealth()
        mgr:set_Health(max)
        health:set_field("_RedHealth", max)
        local stamina = st:get_field("_Stamina")
        stamina:set_field("_RequestHealStaminaMax", true)
        return true
    end)
end

function M.sharpen()
    return util.try("player.sharpen", function()
        local ch = M.character()
        if not ch then error("no hunter character") end
        local weapon = ch:call("get_WeaponHandling")
        local kireaji = weapon and weapon:call("get_Kireaji")
        if not kireaji then error("weapon has no sharpness object") end
        kireaji:call("resetKireaji")
        return true
    end)
end

-- Restocks pouch items and ammo from the item box (the game's own restock).
function M.restock()
    local a = util.try("player.restock items", function()
        util.static("app.ItemUtil", "fillPouchItems")
        return true
    end)
    local b = util.try("player.restock ammo", function()
        util.static("app.ItemUtil", "fillShellPouchItems")
        return true
    end)
    return a and b
end

-- Names from the enum app.HunterDef.ITEM_BUFF_TYPE. Same-slot pairs
-- (drug / mega drug, seed / pill) overwrite each other, so the preset
-- holds one of each slot.
M.BUFFS = {
    { key = "KIJIN_DRINK_G", label = "Mega Demondrug" },
    { key = "KOUKA_G",       label = "Mega Armorskin" },
    { key = "KAIRIKI",       label = "Might Seed" },
    { key = "NINTAI",        label = "Adamant Seed" },
    { key = "KIJIN_POWDER",  label = "Demon Powder" },
    { key = "KOUKA_POWDER",  label = "Hardshell Powder" },
    { key = "DASH_JUICE",    label = "Dash Juice" },
    { key = "IMMUNIZER",     label = "Immunizer" },
    { key = "HOT_DRINK",     label = "Hot Drink" },
    { key = "COOLER_DRINK",  label = "Cool Drink" },
}

-- enabled: table key -> bool. Returns the number of buffs applied.
function M.apply_buffs(enabled)
    return util.try("player.apply_buffs", function()
        local st = M.status()
        if not st then error("no hunter status") end
        local item_buff = st:get_field("_ItemBuff")
        if not item_buff then error("hunter status has no _ItemBuff") end
        local by_name = util.enum("app.HunterDef.ITEM_BUFF_TYPE")
        if not by_name then error("enum app.HunterDef.ITEM_BUFF_TYPE not found") end
        local n = 0
        for _, b in ipairs(M.BUFFS) do
            if enabled[b.key] then
                local id = by_name[b.key]
                if id == nil then
                    util.log("buff enum name missing: " .. b.key)
                else
                    local ok, err = pcall(item_buff.call, item_buff,
                        "activateItemBuff(app.HunterDef.ITEM_BUFF_TYPE, System.Single, System.Single)",
                        id, 1.0, 1.0)
                    if ok then n = n + 1 else util.log("buff " .. b.key .. " failed: " .. tostring(err)) end
                end
            end
        end
        return n
    end)
end

return M
