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
-- This module holds what the move reader needs - per animation ("bank:id")
-- the ranges { first frame, last frame, request set } - as
-- hit_table_<monster>.json, which is small. The table of a monster comes
-- from one of two places:
--   * the list the research probe wrote (convert), or
--   * the game itself (M.step): for a large monster that has no table, every
--     animation number of every bank is asked for, a few per game update -
--     the very calls the research probe made on Rey Dau (some 7700 of them,
--     no error): Motion.getMotionInfo, MotionInfo.getTracksCount /
--     getTracksNameHash, and for an animation with an attack track
--     getSequencePropertyKeyTblByNameHash for its _RequestSetID keys. It
--     takes about a quarter of a minute per monster, once.
-- Reading a table (load, parse) asks nothing of the game.
--
-- What a range does not say: whether the hitbox comes to where the hunter
-- stands, and what follows the animation. It is known when the animation
-- starts, not before.
local util = require("practice_arena.util")
local M = {}

M.VERSION = 1
M.ATTACK = "app.motion_track.AttackCollision_Em"
M.PER_UPDATE = 16         -- animations asked for per game update while a table is being made
M.state = {}              -- monster -> "there" / "made" / "failed: ..." (in this session)
M.job = nil               -- the table that is being made: { enum, bank, id, ... }

local INFO_SIG = "getMotionInfo(System.UInt32, System.UInt32, via.motion.MotionInfo)"
-- The animation banks that are tried, and how far: a bank is left once nothing was found in
-- its first EMPTY numbers, or for GAP numbers in a row (Rey Dau: banks 0 to 6, 9 and 50, the
-- highest number 368).
local BANKS = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 50, 51 }
local EMPTY, GAP, MAX_ID = 150, 300, 3000
local MAX_TRACKS, MAX_KEYS = 64, 32
local LOOK_EVERY = 60     -- game updates between two looks for a monster that has no table
local NUMBER_TYPES = { U8 = true, U16 = true, U32 = true, S8 = true, S16 = true, S32 = true }

-- The keys of an attack track's _RequestSetID ({ f = frame, w = width, v = request set }) ->
-- its ranges { first frame, last frame, request set }, in an animation `length` frames long.
local function ranges_of(keys, length)
    local ranges, before = {}, nil
    for _, k in ipairs(keys) do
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
    return ranges
end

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
            local ranges = ranges_of(sets.keys, tonumber(m["end"]) or math.huge)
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

------------------------------------------------------------------------
-- Making a table from the game
------------------------------------------------------------------------

-- How the engine hashes the name of a track or of a property: murmur3 (32 bit, seed 0xFFFFFFFF)
-- of the name in UTF-16 (plain letters: every byte followed by a zero). Checked against the
-- game: "app.motion_track.AttackCollision_Em" is 1311491576.
local function hash_name(name)
    local function mix(k)
        k = (k * 0xcc9e2d51) & 0xFFFFFFFF
        k = ((k << 15) | (k >> 17)) & 0xFFFFFFFF
        return (k * 0x1b873593) & 0xFFFFFFFF
    end
    local h, n = 0xFFFFFFFF, #name * 2
    for i = 1, #name - 1, 2 do -- two letters are four bytes
        h = h ~ mix(name:byte(i) | (name:byte(i + 1) << 16))
        h = ((h << 13) | (h >> 19)) & 0xFFFFFFFF
        h = (h * 5 + 0xe6546b64) & 0xFFFFFFFF
    end
    if #name % 2 == 1 then h = h ~ mix(name:byte(#name)) end
    h = h ~ n
    h = h ~ (h >> 16)
    h = (h * 0x85ebca6b) & 0xFFFFFFFF
    h = h ~ (h >> 13)
    h = (h * 0xc2b2ae35) & 0xFFFFFFFF
    return h ~ (h >> 16)
end
M.hash_name = hash_name

local function number_of(v)
    if type(v) == "number" then return v end
    if v == nil then return nil end
    for _, name in ipairs({ "m_value", "mValue", "value__" }) do
        local ok, got = pcall(function() return v:get_field(name) end)
        if ok and type(got) == "number" then return got end
    end
    return nil
end

-- An object of a game type, to be filled by the game: a value type is made as a value.
local function new_object(name)
    local td = sdk.find_type_definition(name)
    if not td then error("no type " .. name) end
    local okv, by_value = pcall(td.is_value_type, td)
    if okv and by_value then
        local value_type = rawget(_G, "ValueType")
        if not value_type then error(name .. " is a value, and there is no ValueType") end
        return value_type.new(td)
    end
    local inst = sdk.create_instance(name)
    if inst == nil then error("no instance of " .. name) end
    pcall(function() inst = inst:add_ref() end)
    return inst
end

-- The values of an enum type of the game: name -> value and value -> name.
local function enum_of(type_name)
    local td = sdk.find_type_definition(type_name)
    if not td then error("no type " .. type_name) end
    local by_name, by_value = {}, {}
    for _, f in ipairs(td:get_fields()) do
        if f:is_static() then
            local ok, v = pcall(f.get_data, f, nil)
            if ok and type(v) == "number" then
                by_name[f:get_name()] = v
                by_value[v] = f:get_name()
            end
        end
    end
    return by_name, by_value
end

-- The job of making the table of monster `enum`: what is asked with, and where it has got to.
local function new_job(enum)
    local game = enum_of("via.motion.SequenceCategory").Game
    if type(game) ~= "number" then error("no sequence category 'Game'") end
    local _, types = enum_of("via.timeline.PropertyType")
    return { enum = enum, bank = 1, id = 0, miss = 0, found = false, asked = 0, listed = 0, anims = {}, n = 0,
        info = new_object("via.motion.MotionInfo"), keys = new_object("via.timeline.ClipKeyDataSet"),
        game = math.tointeger(game), types = types, track = hash_name(M.ATTACK), prop = hash_name("_RequestSetID") }
end

-- One animation that is there: has it an attack track, and from where to where does it switch
-- which request set on?
local function read_animation(job, bank, id)
    local info = job.info
    local n = number_of(info:call("getTracksCount", job.game)) or 0
    local has = false
    for i = 0, math.min(n, MAX_TRACKS) - 1 do
        if number_of(info:call("getTracksNameHash", job.game, i)) == job.track then
            has = true
            break
        end
    end
    if not has then return end
    if info:call("getSequencePropertyKeyTblByNameHash", job.track, job.prop, job.keys) ~= true then return end
    local set = job.keys
    if set:call("get_IsValid") ~= true then return end
    if not NUMBER_TYPES[job.types[number_of(set:call("get_PropertyType"))] or "?"] then return end
    local keys = {}
    for i = 0, math.min(number_of(set:call("get_KeyCount")) or 0, MAX_KEYS) - 1 do
        keys[#keys + 1] = { f = number_of(set:call("getFrame", i)), w = number_of(set:call("getWidth", i)),
            v = number_of(set:call("getUIntValue", i)) }
    end
    local ranges = ranges_of(keys, number_of(info:call("get_MotionEndFrame")) or math.huge)
    if #ranges > 0 then
        job.anims[bank .. ":" .. id] = ranges
        job.n = job.n + 1
    end
end

-- A few more animations of the job's monster. Returns true when the table is finished.
local function work(job, char)
    local motion = char:get_MotionComponent()
    for _ = 1, M.PER_UPDATE do
        local bank = BANKS[job.bank]
        if bank == nil then return true end
        local id = job.id
        job.asked = job.asked + 1
        if motion:call(INFO_SIG, bank, id, job.info) == true then
            job.listed, job.found, job.miss = job.listed + 1, true, 0
            read_animation(job, bank, id)
        else
            job.miss = job.miss + 1
        end
        job.id = id + 1
        if (not job.found and job.id >= EMPTY) or job.miss >= GAP or job.id >= MAX_ID then
            job.bank, job.id, job.miss, job.found = job.bank + 1, 0, 0, false
        end
    end
    return false
end

-- Once per game update, while tables are wanted: a large monster that is there and has no table
-- gets one made. Returns the name of a monster whose table has just been finished (the move
-- reader is then told to read it), else nil.
function M.step(frame, characters)
    local job = M.job
    if not job then
        if frame % LOOK_EVERY ~= 0 then return nil end
        local ok, list = pcall(characters)
        for _, c in ipairs(ok and list or {}) do
            local enum = c.id_name
            if c.char and not c.dead and type(enum) == "string" and not M.state[enum] then
                if util.load_json("hit_table_" .. enum .. ".json") ~= nil then
                    M.state[enum] = "there"
                else
                    local okj, made = pcall(new_job, enum)
                    if okj then
                        M.job, M.state[enum] = made, "being made"
                        util.log("hit table: making the table of " .. enum .. " from the game's own data")
                    else
                        M.state[enum] = "failed: " .. tostring(made)
                        util.log("hit table: cannot make the table of " .. enum .. " - " .. tostring(made))
                    end
                    break
                end
            end
        end
        return nil
    end
    -- the monster the table is made of has to be there
    if not job.char or frame % LOOK_EVERY == 0 then
        job.char = nil
        local ok, list = pcall(characters)
        for _, c in ipairs(ok and list or {}) do
            if c.id_name == job.enum and c.char and not c.dead then job.char = c.char end
        end
        if not job.char then
            M.job, M.state[job.enum] = nil, nil -- gone: another time
            return nil
        end
    end
    local ok, done = pcall(work, job, job.char)
    if not ok then
        M.job, M.state[job.enum] = nil, "failed: " .. tostring(done)
        util.log("hit table: gave up on " .. job.enum .. " - " .. tostring(done))
        return nil
    end
    if not done then return nil end
    M.job = nil
    if job.listed == 0 then
        M.state[job.enum] = "failed: the game answered for no animation"
        util.log("hit table: " .. job.enum .. " - the game answered for no animation (" .. job.asked .. " asked)")
        return nil
    end
    M.state[job.enum] = "made"
    util.save_json("hit_table_" .. job.enum .. ".json",
        { version = M.VERSION, monster = job.enum, n = job.n, anims = job.anims, listed = job.listed }, true)
    util.log(string.format("hit table: %s - %d animations with attack hitboxes of %d, from the game's own data",
        job.enum, job.n, job.listed))
    return job.enum
end

function M.status_text()
    local job = M.job
    if job then
        return string.format("making the table of %s (bank %d of %d, %d animations so far)", job.enum,
            math.min(job.bank, #BANKS), #BANKS, job.listed)
    end
    local made, failed = 0, nil
    for enum, st in pairs(M.state) do
        if st == "made" then made = made + 1 end
        if st:sub(1, 6) == "failed" then failed = enum .. " " .. st end
    end
    if failed then return "no table for " .. failed end
    return made > 0 and (made .. " table(s) made in this session") or "nothing to do"
end

return M
