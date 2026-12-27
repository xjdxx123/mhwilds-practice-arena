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
--
-- The table also says what cannot be (version 2): how long every animation
-- is, and from which frame on an animation makes a projectile (a track of
-- one of the classes in M.SHELLS). The monster's body can only hit inside
-- one of the ranges of the animation that is playing - in an animation
-- without one, a monster that lies on the ground or flinches, it cannot.
--
-- Blends (version 3). What a monster plays is often not one animation but a
-- blend of two to four ("em0156_tree_170", bank 50): a tackle to the left,
-- straight on and to the right, mixed by where the hunter stands. A blend has
-- no tracks and no length of its own, and so had nothing in the table - on
-- Lagiacrus a fifth of the time its attack hitboxes were live (its tackles
-- and its tail cleave, 2026-12-26). MotionInfo names the animations a blend
-- is made of (get_ChildMotionCount, getChildMotionBankID, getChildMotionID):
-- the table lists them (trees), and when it is read a blend stands for them -
-- every range of theirs, the first projectile any of them makes, and the
-- length of the shortest. (The frames of a blend run along with those of its
-- animations where these are equally long; where they are not, the blend's
-- frame is theirs scaled, a few frames off at most for animations that are
-- variants of one move.)
local util = require("practice_arena.util")
local M = {}

M.VERSION = 4             -- what is made from the game
M.OLDEST = 2              -- what can still be read (no blends), until a new one has been made
M.ATTACK = "app.motion_track.AttackCollision_Em"
M.SHELL = "app.motion_track.ShellCreate"
-- The tracks that make a projectile (all the track classes named like a shell, 2026-12-26).
M.SHELLS = { M.SHELL, "app.motion_track.Em0160_00MotionTrack.CallEnergyBulletShell",
    "app.motion_track.Em0160_00MotionTrack.CallEnergyLightShell",
    "app.motion_track.Em0164_50MotionTrack.CallEnergyBulletShell",
    "app.motion_track.Em0164_50MotionTrack.CallEnergyLightShell",
    "app.motion_track.Em0164_50MotionTrack.CallWingArmSweepShell",
    "app.motion_track.Em0164_50MotionTrack.CallWingSlashShell" }
M.PER_UPDATE = 16         -- animations asked for per game update while a table is being made
M.state = {}              -- monster -> "there" / "made" / "failed: ..." (in this session)
M.job = nil               -- the table that is being made: { enum, bank, id, ... }

local INFO_SIG = "getMotionInfo(System.UInt32, System.UInt32, via.motion.MotionInfo)"
-- The animation banks that are tried, and how far: a bank is left once nothing was found in
-- its first EMPTY numbers, or for GAP numbers in a row (Rey Dau: banks 0 to 6, 9 and 50, the
-- highest number 368). Banks 0 to 39, 50 and 51 - and every bank that a blend names an animation
-- of (version 4: Arkveld and Nu Udra strike with animations of bank 20, which was not tried:
-- Arkveld's hitboxes were live in animations the table did not have for six updates in ten).
local BANKS = { 50, 51 }
for b = 39, 0, -1 do table.insert(BANKS, 1, b) end
local EMPTY, GAP, MAX_ID = 150, 300, 3000
local MAX_TRACKS, MAX_KEYS, MAX_KIDS = 64, 32, 16
local GUARD = "hit_table_blends.json" -- (see blends_allowed)
M.blends = nil            -- asking for the animations of a blend: nil not looked yet / "first" / "ok" / "off"
local NONE = {}
local LOOK_EVERY = 60     -- game updates between two looks for a monster that has no table
local NUMBER_TYPES = { U8 = true, U16 = true, U32 = true, S8 = true, S16 = true, S32 = true }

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

-- The hashes of the names of the tracks that make a projectile (hash -> true).
local function shell_hashes()
    local out = {}
    for _, name in ipairs(M.SHELLS) do out[hash_name(name)] = true end
    return out
end

-- The first frame of a list of keys ({ f = frame }), or 0 when there is none.
local function first_frame(keys)
    local first = nil
    for _, k in ipairs(keys) do
        if type(k.f) == "number" and (first == nil or k.f < first) then first = k.f end
    end
    return first or 0
end

-- What the research probe listed -> the table as it is written:
--   anims  = { ["bank:id"] = { { first, last, set }, ... } }   the ranges of attack hitboxes
--   shells = { ["bank:id"] = frame }                           from when on it makes a projectile
--   len    = { ["bank:id"] = frames }                          how long the animation is
-- or nil when the list is not there or was not finished.
function M.convert(listed)
    if type(listed) ~= "table" or listed.done ~= true or type(listed.motions) ~= "table" then return nil end
    local anims, shells, len, n, listed_n = {}, {}, {}, 0, 0
    local makes_shell = shell_hashes()
    for _, m in ipairs(listed.motions) do
        if type(m.b) == "number" and type(m.m) == "number" then
            local key = math.tointeger(m.b) .. ":" .. math.tointeger(m.m)
            local keys = type(m.keys) == "table" and m.keys or {}
            local length = tonumber(m["end"])
            listed_n = listed_n + 1
            if length and length > 0 then len[key] = length end
            local sets = type(keys[M.ATTACK]) == "table" and keys[M.ATTACK]._RequestSetID or nil
            if type(sets) == "table" and sets.valid == true and type(sets.keys) == "table" then
                local ranges = ranges_of(sets.keys, length or math.huge)
                if #ranges > 0 then
                    anims[key] = ranges
                    n = n + 1
                end
            end
            for _, h in ipairs(type(m.game) == "table" and m.game or {}) do
                if makes_shell[h] then
                    local made = type(keys[M.SHELL]) == "table" and keys[M.SHELL]._RequestSetID or nil
                    shells[key] = (type(made) == "table" and made.valid == true and type(made.keys) == "table")
                        and first_frame(made.keys) or 0
                    break
                end
            end
        end
    end
    -- (the list says nothing about blends: a table of the older kind)
    return { version = M.OLDEST, monster = listed.monster, n = n, listed = listed_n, anims = anims, shells = shells, len = len }
end

-- The animations a blend is made of, blends among them replaced by theirs.
local function leaves(trees, key, into, seen, depth)
    for _, kid in ipairs(trees[key] or NONE) do
        if not seen[kid] then
            seen[kid] = true
            if trees[kid] and depth < 4 then
                leaves(trees, kid, into, seen, depth + 1)
            else
                into[#into + 1] = kid
            end
        end
    end
    return into
end

-- A blend stands for the animations it is made of: all their ranges (those that overlap as
-- one), the first projectile any of them makes, and - when the length of every one is known -
-- the length of the shortest (past that, the blend may be over: nothing is said).
local function resolve(tab)
    local found = {}
    for key in pairs(tab.trees) do
        local kids = leaves(tab.trees, key, {}, { [key] = true }, 1)
        local ranges, shell, shortest, whole = {}, nil, nil, #kids > 0
        for _, kid in ipairs(kids) do
            for _, r in ipairs(tab.anims[kid] or NONE) do ranges[#ranges + 1] = { r[1], r[2], r[3] } end
            local s, l = tab.shells[kid], tab.len[kid]
            if s and (shell == nil or s < shell) then shell = s end
            if l then
                shortest = math.min(shortest or l, l)
            else
                whole = false
            end
        end
        table.sort(ranges, function(a, b) return a[1] < b[1] end)
        local merged = {}
        for _, r in ipairs(ranges) do
            local last = merged[#merged]
            if last and r[1] <= last[2] then
                last[2] = math.max(last[2], r[2])
            else
                merged[#merged + 1] = r
            end
        end
        found[key] = { ranges = merged, shell = shell, len = whole and shortest or nil }
    end
    for key, f in pairs(found) do
        if #f.ranges > 0 and not tab.anims[key] then tab.anims[key] = f.ranges end
        if f.shell and not tab.shells[key] then tab.shells[key] = f.shell end
        if f.len and not tab.len[key] then tab.len[key] = f.len end
    end
end

-- hit_table_<monster>.json as read from the file -> { anims, shells, len, trees } (see convert;
-- trees = { ["bank:id" of a blend] = { "bank:id", ... } }, and the blends are in anims, shells
-- and len with what their animations have there), or nil when it is not a table that can be
-- read.
function M.parse(saved)
    local version = type(saved) == "table" and tonumber(saved.version) or nil
    if not version or version < M.OLDEST or version > M.VERSION or type(saved.anims) ~= "table" then return nil end
    local out = { anims = {}, shells = {}, len = {}, trees = {} }
    for key, ranges in pairs(saved.anims) do
        if type(key) == "string" and type(ranges) == "table" then
            local list = {}
            for _, r in ipairs(ranges) do
                local first, last = type(r) == "table" and tonumber(r[1]) or nil, type(r) == "table" and tonumber(r[2]) or nil
                if first and last and last >= first then
                    list[#list + 1] = { first, last, tonumber(r[3]) or -1 }
                end
            end
            if #list > 0 then out.anims[key] = list end
        end
    end
    for _, name in ipairs({ "shells", "len" }) do
        for key, v in pairs(type(saved[name]) == "table" and saved[name] or {}) do
            if type(key) == "string" and tonumber(v) then out[name][key] = tonumber(v) end
        end
    end
    for key, kids in pairs(type(saved.trees) == "table" and saved.trees or NONE) do
        if type(key) == "string" and type(kids) == "table" then
            local list = {}
            for _, kid in ipairs(kids) do
                if type(kid) == "string" then list[#list + 1] = kid end
            end
            if #list > 0 then out.trees[key] = list end
        end
    end
    resolve(out)
    return out
end

-- The table of a monster, or nil when there is none: hit_table_<monster>.json, made - once - from
-- the list the research probe wrote, when that is there. tap: the fight recorder's hook (every
-- file that is read here is told to it, so that a playback is given the same).
function M.load(enum, tap)
    local name = "hit_table_" .. enum .. ".json"
    local saved = util.load_json(name)
    if tap then tap.loaded(name, saved) end
    local tab = M.parse(saved)
    if not tab then -- none, or one that cannot be read any more
        local listed_name = "tracks_table_" .. enum .. ".json"
        local listed = util.load_json(listed_name)
        if tap then tap.loaded(listed_name, listed) end
        local made = M.convert(listed)
        if made then
            util.save_json(name, made, true)
            util.log(string.format("hit table: %s - %d animations with attack hitboxes, from the game's own data",
                enum, made.n))
            tab = M.parse(made)
        end
    end
    return tab
end

------------------------------------------------------------------------
-- Making a table from the game
------------------------------------------------------------------------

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
    local banks, tried = {}, {}
    for i, b in ipairs(BANKS) do banks[i], tried[b] = b, true end
    return { enum = enum, bank = 1, id = 0, miss = 0, found = false, asked = 0, listed = 0, anims = {}, n = 0,
        banks = banks, tried = tried,
        shells = {}, len = {}, trees = {}, blends = 0, makes_shell = shell_hashes(), create = hash_name(M.SHELL),
        info = new_object("via.motion.MotionInfo"), keys = new_object("via.timeline.ClipKeyDataSet"),
        game = math.tointeger(game), types = types, track = hash_name(M.ATTACK), prop = hash_name("_RequestSetID") }
end

-- The keys of the request set of a track of the animation in job.info, by the track's name hash:
-- { f, w, v } each, or nil when the game has none that are numbers.
local function request_keys(job, track)
    if job.info:call("getSequencePropertyKeyTblByNameHash", track, job.prop, job.keys) ~= true then return nil end
    local set = job.keys
    if set:call("get_IsValid") ~= true then return nil end
    if not NUMBER_TYPES[job.types[number_of(set:call("get_PropertyType"))] or "?"] then return nil end
    local keys = {}
    for i = 0, math.min(number_of(set:call("get_KeyCount")) or 0, MAX_KEYS) - 1 do
        keys[#keys + 1] = { f = number_of(set:call("getFrame", i)), w = number_of(set:call("getWidth", i)),
            v = number_of(set:call("getUIntValue", i)) }
    end
    return keys
end

-- May the game be asked which animations a blend is made of? The two calls for that
-- (MotionInfo.getChildMotionBankID and getChildMotionID) had never been made in a game when this
-- was written. So before the first of them a note goes to a file, and the log says what is
-- about to happen; the note is taken back once the game has answered. A note that is still
-- there the next time means the game stopped at that point: they are not made again.
local function blends_allowed()
    if M.blends == nil then
        local saved = util.load_json(GUARD)
        if type(saved) == "table" and saved.state == "asking" then
            M.blends = "off"
            util.log("hit table: the animations of a blend are not asked for - the game stopped the last time they were")
        else
            M.blends = (type(saved) == "table" and saved.state == "ok") and "ok" or "first"
        end
    end
    return M.blends ~= "off"
end

local function whole(v)
    return v and math.floor(v) or nil
end

-- The animations the blend in job.info is made of: { "bank:id", ... }, and the banks they are of.
local function children(info, n)
    local list, banks = {}, {}
    for i = 0, math.min(n, MAX_KIDS) - 1 do
        local bank, id = whole(number_of(info:call("getChildMotionBankID", i))), whole(number_of(info:call("getChildMotionID", i)))
        if bank and id then
            list[#list + 1] = bank .. ":" .. id
            banks[#banks + 1] = bank
        end
    end
    return list, banks
end

local function read_blend(job, key, kids)
    if not blends_allowed() then return end
    local first = M.blends == "first"
    if first then
        util.save_json(GUARD, { state = "asking", monster = job.enum, blend = key }, true)
        util.log("hit table: asking the game which animations a blend is made of "
            .. "(MotionInfo.getChildMotionBankID, getChildMotionID) - " .. job.enum .. " " .. key)
        util.flush_log(true)
    end
    local ok, list, banks = pcall(children, job.info, kids)
    if first then
        M.blends = "ok"
        util.save_json(GUARD, { state = "ok" }, true)
    end
    if not ok then
        M.blends = "off" -- (for this session)
        util.log("hit table: the animations of a blend cannot be read - " .. tostring(list))
        return
    end
    if #list > 0 then
        job.trees[key] = list
        job.blends = job.blends + 1
    end
    -- a bank that is not being tried: it is, after the others
    for _, b in ipairs(banks) do
        if not job.tried[b] and b >= 0 and b < 100000 then
            job.tried[b] = true
            job.banks[#job.banks + 1] = b
        end
    end
end

-- One animation that is there: how long it is, from where to where it switches which request
-- set of attack hitboxes on, and from when on it makes a projectile - or, of a blend, which
-- animations it is made of.
local function read_animation(job, bank, id)
    local info, key = job.info, bank .. ":" .. id
    local length = number_of(info:call("get_MotionEndFrame"))
    if length and length > 0 then job.len[key] = length end
    local kids = number_of(info:call("get_ChildMotionCount")) or 0
    if kids > 0 then read_blend(job, key, kids) end
    local n = number_of(info:call("getTracksCount", job.game)) or 0
    local attack, shell, create = false, false, false
    for i = 0, math.min(n, MAX_TRACKS) - 1 do
        local h = number_of(info:call("getTracksNameHash", job.game, i))
        if h == job.track then attack = true end
        if h and job.makes_shell[h] then shell = true end
        if h == job.create then create = true end
    end
    if shell then
        local keys = create and request_keys(job, job.create) or nil
        job.shells[key] = keys and first_frame(keys) or 0
    end
    if not attack then return end
    local keys = request_keys(job, job.track)
    if not keys then return end
    local ranges = ranges_of(keys, length or math.huge)
    if #ranges > 0 then
        job.anims[key] = ranges
        job.n = job.n + 1
    end
end

-- The animation component of a monster, or nil when it has none: one that is being put away
-- (the arena swaps a monster for another of its kind a few seconds after it has come) is still
-- listed, and has none.
local function motion_of(char)
    local ok, motion = pcall(function() return char:get_MotionComponent() end)
    return ok and motion or nil
end

-- A few more animations of the job's monster. Returns true when the table is finished, false
-- when there is more to do, and nil when this monster cannot be asked any more.
local function work(job, char)
    local motion = motion_of(char)
    if not motion then return nil end
    for _ = 1, M.PER_UPDATE do
        local bank = job.banks[job.bank]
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
            if c.char and not c.dead and type(enum) == "string" and not M.state[enum] and motion_of(c.char) then
                local saved = util.load_json("hit_table_" .. enum .. ".json")
                if type(saved) == "table" and tonumber(saved.version) == M.VERSION then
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
    -- the monster the table is made of has to be there: any one of its kind that can be asked
    if not job.char or frame % LOOK_EVERY == 0 then
        job.char = nil
        local ok, list = pcall(characters)
        for _, c in ipairs(ok and list or {}) do
            if c.id_name == job.enum and c.char and not c.dead and motion_of(c.char) then job.char = c.char end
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
    if done == nil then -- it cannot be asked any more: with another of its kind, from the next update on
        job.char = nil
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
        { version = M.VERSION, monster = job.enum, n = job.n, listed = job.listed, anims = job.anims,
            shells = job.shells, len = job.len, trees = job.trees, blends = job.blends }, true)
    util.log(string.format("hit table: %s - %d animations with attack hitboxes of %d, and %d blends, from the game's own data",
        job.enum, job.n, job.listed, job.blends))
    return job.enum
end

function M.status_text()
    local job = M.job
    if job then
        return string.format("making the table of %s (bank %d of %d, %d animations so far)", job.enum,
            math.min(job.bank, #job.banks), #job.banks, job.listed)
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
