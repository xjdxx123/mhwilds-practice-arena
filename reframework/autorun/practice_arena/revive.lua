-- "No fainting": a hit that would kill the hunter is trimmed so that 1 HP is
-- left, and a moment later the hunter is refilled. The game never sees a
-- death: no trip back to camp, no faint counted, the fight simply goes on.
--
-- How (from the type dump of app.cHunterHealth): damage is first collected in
-- the field _RequestedTotalDamage (requestDamage) and taken off the health
-- later, in update(). A hook in front of update() lowers a killing amount to
-- "current health - 1". Only memory is touched, only for the local hunter,
-- and only while M.enabled is true: in practice mode, or in any quest when the
-- user asked for that in the menu (the main script decides).
--
-- NOT yet confirmed in the real game: M.samples records the first damage
-- events (requested / health before / health after) to check the idea.
local util = require("practice_arena.util")
local player = require("practice_arena.player")
local M = {}

local TYPE = "app.cHunterHealth"
local UPDATE_SIG = "update(System.Single, System.Boolean)"
local KEEP = 1.0          -- health left after a killing hit
local HEAL_DELAY = 30     -- game updates between the hit and the refill
local MAX_SAMPLES = 12

M.enabled = false         -- set by the main script every game update
M.off_reason = nil        -- ... and, for the menu, why it is off
M.hook_status = "not installed"
M.hook_error = nil        -- first error inside the hook, if any
M.count = 0               -- killing hits caught since the script was loaded
M.died_anyway = 0         -- faints that got through although the guard was on
M.last = nil              -- { damage, health } of the last caught hit
M.flash = 0               -- frames left for the on-screen note
M.samples = {}            -- first damage events seen by the hook

local my_addr = nil       -- address of the local hunter's cHunterHealth
local inbox = {}          -- filled by the hook, emptied by M.update()
local heal_at = nil
local was_dead = false
local now = 0
local samples_open = false

local function num(v)
    if type(v) == "number" then return v end
    return nil
end

local function current_health()
    local ok, hp = pcall(function()
        local h = player.health()
        local mgr = h and h:get_field("<HealthMgr>k__BackingField")
        return mgr and mgr:call("get_Health")
    end)
    return ok and num(hp) or nil
end

-- Runs inside the game's own health update, for every hunter.
local function guard(args)
    if sdk.to_int64(args[2]) ~= my_addr then return end
    local health = sdk.to_managed_object(args[2])
    if not health then return end
    local dmg = num(health:get_field("_RequestedTotalDamage"))
    if not dmg or dmg <= 0 then return end
    local mgr = health:get_field("<HealthMgr>k__BackingField")
    local hp = num(mgr and mgr:call("get_Health"))
    if not hp then return end
    local lethal = dmg >= hp - KEEP
    if #M.samples < MAX_SAMPLES then
        M.samples[#M.samples + 1] = {
            requested = dmg, health_before = hp, lethal = lethal, update = now,
            no_die = num(health:get_field("_RequestedTotalDamageNoDie")),
            red = num(health:get_field("_RequestedTotalRedDamage")),
        }
        samples_open = true
    end
    if not lethal then return end
    local allowed = hp - KEEP
    if allowed < 0 then allowed = 0 end
    health:set_field("_RequestedTotalDamage", allowed)
    inbox[#inbox + 1] = { damage = dmg, health = hp }
end

local function on_health_update(args)
    if M.enabled and my_addr then
        local ok, err = pcall(guard, args)
        if not ok and not M.hook_error then M.hook_error = tostring(err) end
    end
    return sdk.PreHookResult.CALL_ORIGINAL
end

function M.install_hooks()
    if M.hook_status ~= "not installed" then return end
    local ok, err = pcall(function()
        local td = sdk.find_type_definition(TYPE)
        if not td then error("type not found: " .. TYPE) end
        local m = td:get_method(UPDATE_SIG)
        if not m then error("method not found: " .. TYPE .. "." .. UPDATE_SIG) end
        sdk.hook(m, on_health_update, function(ret) return ret end)
    end)
    M.hook_status = ok and "watching" or ("FAILED: " .. tostring(err))
    util.log("faint guard: " .. M.hook_status)
end

function M.describe()
    return {
        hook_status = M.hook_status,
        hook_error = M.hook_error,
        enabled = M.enabled == true,
        caught = M.count,
        died_anyway = M.died_anyway,
        last = M.last,
        samples = M.samples,
    }
end

function M.save()
    util.save_json("revive.json", M.describe(), true)
end

function M.status_text()
    if M.hook_status ~= "watching" then return "not working (" .. M.hook_status .. ")" end
    local s = M.enabled and "ON" or ("off (" .. (M.off_reason or "practice mode is off") .. ")")
    s = s .. "   killing hits caught: " .. M.count
    if M.died_anyway > 0 then
        s = s .. "   FAINTED ANYWAY " .. M.died_anyway .. "x - tell Claude"
    end
    if M.hook_error then s = s .. "   hook error - tell Claude" end
    return s
end

-- Called every game update by the main script.
function M.update(frame)
    now = frame or (now + 1)

    if now % 30 == 0 or (M.enabled and not my_addr) then
        local addr = nil
        local ok, h = pcall(player.health)
        if ok and h then
            local ok2, a = pcall(h.get_address, h)
            if ok2 and type(a) == "number" then addr = a end
        end
        my_addr = addr
    end

    -- what the health really was after the game handled a recorded hit
    if samples_open then
        local open = false
        local hp = nil
        for _, s in ipairs(M.samples) do
            if s.health_after == nil then
                if s.update < now then
                    hp = hp or current_health() or -1
                    s.health_after = hp
                else
                    open = true
                end
            end
        end
        samples_open = open
        if not open then M.save() end
    end

    if #inbox > 0 then
        local list = inbox
        inbox = {}
        if not heal_at then -- several hits before the refill count as one
            local hit = list[1]
            M.count = M.count + 1
            M.last = hit
            M.flash = 180
            heal_at = now + HEAL_DELAY
            util.log(string.format("faint guard: caught killing hit #%d (%.0f damage at %.0f health)",
                M.count, hit.damage, hit.health))
        end
    end

    if heal_at and now >= heal_at then
        heal_at = nil
        util.log("faint guard: refilled = " .. tostring(player.heal()))
        M.save()
    end

    if M.enabled and now % 10 == 0 then
        local ok, dead = pcall(function()
            local h = player.health()
            return h and h:call("get_IsDead") == true
        end)
        dead = ok and dead == true
        if dead and not was_dead then
            M.died_anyway = M.died_anyway + 1
            util.log("faint guard: the hunter fainted anyway - the guard did not catch it")
            M.save()
        end
        was_dead = dead
    end
end

return M
