-- When can a monster's animation hit? The game knows, and says so before the
-- animation has run.
--
-- An attack animation carries one track of the class
-- app.motion_track.AttackCollision_Em. Its property _RequestSetID has a key
-- wherever a set of attack hitboxes is switched on: the frame it goes live,
-- for how many frames, and which request set. via.motion.MotionInfo hands
-- these keys out for any animation of a monster, playing or not (see the
-- research in tracks.lua, which asks for them and writes
-- tracks_table_<monster>.json: every animation with its name, its length and
-- these keys).
--
-- Checked on Rey Dau (2026-12-26) against 736 stretches of live hitboxes in
-- 12 recorded fights: 735 were in an animation that has such a range with the
-- same request set, none began before the range does, and 733 began 1 to 4.3
-- frames after it (the recorder sees a hitbox an update late). 11 of its 41
-- attack animations had never been seen live in any recording.
--
-- This module turns that list into what the move reader needs - per
-- animation ("bank:id") the ranges { first frame, last frame, request set } -
-- and keeps it as hit_table_<monster>.json, which is small. It asks nothing
-- of the game.
--
-- What a range does not say: whether the hitbox comes to where the hunter
-- stands, and what follows the animation. It is known when the animation
-- starts, not before.
local util = require("practice_arena.util")
local M = {}

M.VERSION = 1
M.ATTACK = "app.motion_track.AttackCollision_Em"

-- What the research probe listed -> { version, monster, n, anims = { ["bank:id"] = { { first, last, set }, ... } } },
-- or nil when the list is not there or was not finished.
function M.convert(listed)
    if type(listed) ~= "table" or listed.done ~= true or type(listed.motions) ~= "table" then return nil end
    local anims, n = {}, 0
    for _, m in ipairs(listed.motions) do
        local tracks = type(m.keys) == "table" and m.keys[M.ATTACK] or nil
        local sets = type(tracks) == "table" and tracks._RequestSetID or nil
        if type(sets) == "table" and sets.valid == true and type(sets.keys) == "table"
            and type(m.b) == "number" and type(m.m) == "number" then
            local length = tonumber(m["end"]) or math.huge
            local ranges, before = {}, nil
            for _, k in ipairs(sets.keys) do
                if type(k.f) == "number" and type(k.w) == "number" then
                    -- a range is written as two keys: where it begins, with its width, and its last
                    -- frame, one frame wide
                    local closes = before ~= nil and k.w <= 1 and before.w > 1
                        and math.abs(k.f - (before.f + before.w - 1)) < 0.01 and k.v == before.v
                    if not closes then
                        -- (a range may be written longer than the animation is: it ends with it)
                        ranges[#ranges + 1] = { k.f, math.min(k.f + k.w, length), math.tointeger(tonumber(k.v) or -1) or -1 }
                    end
                    before = k
                end
            end
            if #ranges > 0 then
                anims[math.tointeger(m.b) .. ":" .. math.tointeger(m.m)] = ranges
                n = n + 1
            end
        end
    end
    return { version = M.VERSION, monster = listed.monster, n = n, anims = anims }
end

-- hit_table_<monster>.json as read from the file -> animation -> ranges, or nil when it is not one.
function M.parse(saved)
    if type(saved) ~= "table" or tonumber(saved.version) ~= M.VERSION or type(saved.anims) ~= "table" then return nil end
    local out = {}
    for key, ranges in pairs(saved.anims) do
        if type(key) == "string" and type(ranges) == "table" then
            local list = {}
            for _, r in ipairs(ranges) do
                local first, last = type(r) == "table" and tonumber(r[1]) or nil, type(r) == "table" and tonumber(r[2]) or nil
                if first and last and last >= first then
                    list[#list + 1] = { first, last, tonumber(r[3]) or -1 }
                end
            end
            if #list > 0 then out[key] = list end
        end
    end
    return out
end

-- The table of a monster, or nil when there is none: hit_table_<monster>.json, made - once - from
-- the list the research probe wrote, when that is there. tap: the fight recorder's hook (every
-- file that is read here is told to it, so that a playback is given the same).
function M.load(enum, tap)
    local name = "hit_table_" .. enum .. ".json"
    local saved = util.load_json(name)
    if tap then tap.loaded(name, saved) end
    if saved == nil then
        local listed_name = "tracks_table_" .. enum .. ".json"
        local listed = util.load_json(listed_name)
        if tap then tap.loaded(listed_name, listed) end
        saved = M.convert(listed)
        if saved then
            util.save_json(name, saved, true)
            util.log(string.format("hit table: %s - %d animations with attack hitboxes, from the game's own data",
                enum, saved.n))
        end
    end
    return M.parse(saved)
end

return M
