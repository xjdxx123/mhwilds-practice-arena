-- Fight recorder.
--
-- While it runs it writes down everything the move reader (moves.lua) reads
-- from the game, update by update: the monster's action, animation and frame,
-- where it stands and which way it faces, its live attack hitboxes, where the
-- hunter stands and what they do, and every hit and protective move the hooks
-- noted. tools/replay feeds such a recording to the same moves.lua outside
-- the game: a change to the timing logic can then be measured against every
-- recorded fight in seconds, without anybody having to fight again.
--
-- Nothing here changes the game. Files go to
-- <game>/reframework/data/PracticeArena/trace/ :
--   <id>_c0000.json ...   the recording, about ten seconds a file
--   <id>_b<n>_<file>      what the reader loaded while recording (moves_...,
--                         hitboxes_..., answers_...), as it was on disk
--   <id>_end.json         the reader's own numbers when the recording ended, and all it has learned
--
-- A recording begins with moves.restart(): the reader starts from what is on
-- disk and from nothing else - the state a playback starts from, too. So the
-- counts of the cue check start over with every recording.
--
-- What a file holds: "frames", a list. A text entry is one game update:
-- records joined by "|", the first letter says which.
--   F<frame>,<clock>                        always first
--   R<id>,<dead>,<angry>,<has object>[,x,y,z];...   the monsters, when the reader listed them
--   H<has character>,<has object>,<weapon type>     the hunter, when that changed (x: no weapon type
--                                           could be read; in recordings of version 1 that was -1,
--                                           which the game also gives in earnest: INVALID)
--   P[x,y,z]                                the hunter's position (bare P: where it was)
--   K<category>/<index>                     the hunter's action, when it changed
--   T<id>;<part>;...                        one watched monster. Parts:
--        x  it is gone        ?  its action could not be read
--        a<category>/<index>  its action, when it changed      e  the game said "action begun"
--        m[<bank>:<id>,]<frame>   its animation (named when it changed) and the frame
--        p[x,y,z,fx,fz]       where it stands and faces (bare p: as before)
--        s<sets>:<shape>/...  its live attack hitboxes, x,y,z,r or x,y,z,r,x2,y2,z2 (world)
--        s!                   it has no attack hitboxes at all
--   S<n>;<sets>:<shape>/...                 a live projectile / beam / cloud (shells.lua): which of
--                                           its request sets were asked for, and its hitboxes (world)
--   Eh,<t|d>,<clock>,<owner>,<attack>,<body>,<result>,<shell>   a touch / damage on the hunter
--                                           (shell: the S number of the projectile that did it)
--   En,<kind>,<clock>,<value>,<value2>,<flag>,<action>    a note on the hunter's own move
-- A table entry (k = "mon" / "mv" / "act" / "cfg" / "ctl" / "book" / "shell") is something that is not
-- numbers - names, settings, a file that was loaded - and belongs before the update after it.
--
-- Numbers: the game's own are 32-bit floats; nine digits bring such a number
-- back exactly, and that is how they are written. A group of numbers that are
-- not all 32-bit floats starts with "d" and has 17 digits each.
--
-- First run in the game (2026-12-23, Gravios, 5 minutes, 15278 updates): 2.4 MB
-- of text in 26 files, the slowest write 2 ms, every number a 32-bit float as
-- expected; played back outside the game it came to the game's own numbers in
-- every file and at the end - except for the weapon type, see the H record.
local util = require("practice_arena.util")
local moves = require("practice_arena.moves")
local hitbox = require("practice_arena.hitbox")
local M = {}

M.VERSION = 3
M.DIR = "trace/"
M.CHUNK_FRAMES = 600          -- game updates per file
M.CHUNK_BYTES = 2000000       -- ... or this much text, whichever comes first
M.MAX_SECONDS = 1200          -- a recording ends after this long; the next one begins right away
M.IDLE_SECONDS = 10           -- ... and when there has been no monster for this long
M.MAX_BYTES = 1500000000      -- no new recording once this much was written (until switched off and on)
M.written = 0                 -- ... counted here
M.active = nil                -- the running recording
M.blocked = nil               -- why no new one starts by itself (until recording is switched off and on)
M.state = "off"
M.last = nil                  -- { id, seconds, bytes, frames, why } of the recording that ended last
M.stats = { recordings = 0, files = 0, frames = 0, bytes = 0, write_ms_max = 0, write_ms_sum = 0, failed = nil }

local ENUMS = { "app.WeaponDef.TYPE", "app.Hit.RESULT", "app.HunterDef.DODGE_TYPE", "app.HunterDef.GUARD_REACTION" }
local used_ids = {}

------------------------------------------------------------------------
-- Numbers as text
------------------------------------------------------------------------

local HAS_PACK = pcall(function()
    assert(string.unpack("<f", string.pack("<f", 1.5)) == 1.5)
end)

local function g1(a)
    if HAS_PACK and string.unpack("<f", string.pack("<f", a)) == a then return string.format("%.9g", a) end
    return string.format("d%.17g", a)
end

local function g3(a, b, c)
    if HAS_PACK then
        local a2, b2, c2 = string.unpack("<fff", string.pack("<fff", a, b, c))
        if a2 == a and b2 == b and c2 == c then return string.format("%.9g,%.9g,%.9g", a, b, c) end
    end
    return string.format("d%.17g,%.17g,%.17g", a, b, c)
end

local function g4(a, b, c, d)
    if HAS_PACK then
        local a2, b2, c2, d2 = string.unpack("<ffff", string.pack("<ffff", a, b, c, d))
        if a2 == a and b2 == b and c2 == c and d2 == d then
            return string.format("%.9g,%.9g,%.9g,%.9g", a, b, c, d)
        end
    end
    return string.format("d%.17g,%.17g,%.17g,%.17g", a, b, c, d)
end

local function g5(a, b, c, d, e)
    if HAS_PACK then
        local a2, b2, c2, d2, e2 = string.unpack("<fffff", string.pack("<fffff", a, b, c, d, e))
        if a2 == a and b2 == b and c2 == c and d2 == d and e2 == e then
            return string.format("%.9g,%.9g,%.9g,%.9g,%.9g", a, b, c, d, e)
        end
    end
    return string.format("d%.17g,%.17g,%.17g,%.17g,%.17g", a, b, c, d, e)
end

local function g7(a, b, c, d, e, f, g)
    if HAS_PACK then
        local a2, b2, c2, d2, e2, f2, h2 = string.unpack("<fffffff", string.pack("<fffffff", a, b, c, d, e, f, g))
        if a2 == a and b2 == b and c2 == c and d2 == d and e2 == e and f2 == f and h2 == g then
            return string.format("%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g", a, b, c, d, e, f, g)
        end
    end
    return string.format("d%.17g,%.17g,%.17g,%.17g,%.17g,%.17g,%.17g", a, b, c, d, e, f, g)
end

-- A clock reading. The clock ticks in milliseconds, so three decimals bring it back exactly;
-- should it ever not, all its digits are written.
local function clock_text(t)
    local s = string.format("%.3f", t)
    if tonumber(s) == t then return s end
    return string.format("%.17g", t)
end

-- A value a hook noted: a whole number stays one, anything else keeps every digit.
local function value_text(v)
    if type(v) ~= "number" then return "-" end
    if math.type(v) == "integer" then return string.format("%d", v) end
    local s = string.format("%.17g", v)
    if not s:find("[%.eEn]") then s = s .. ".0" end
    return s
end

local function flag_text(v)
    return v == true and "1" or v == false and "0" or "-"
end

------------------------------------------------------------------------
-- Writing
------------------------------------------------------------------------

local function counts_of(tbl)
    local out = {}
    for k, v in pairs(tbl) do
        if type(v) == "number" then out[k] = v end
    end
    return out
end

-- The reader's counts right now: a playback must have the same ones at the same update.
local function counters()
    local s = moves.stats
    local out = counts_of(s)
    out.geo, out.cue = counts_of(s.geo), counts_of(s.cue)
    return out
end

local function fail(err)
    local rec = M.active
    moves.tap = nil
    M.active = nil
    M.blocked = "FAILED: " .. tostring(err)
    M.state = M.blocked
    M.stats.failed = tostring(err)
    util.log("ERROR fight recorder" .. (rec and (" (" .. rec.id .. ")") or "") .. ": " .. tostring(err))
end

-- The update that is being put together becomes one entry (after whatever belongs before it).
local function close_frame(rec)
    if not rec.open then return end
    rec.open = false
    local lines = rec.lines
    for i = 1, #rec.pend do
        lines[#lines + 1] = rec.pend[i]
        rec.pend[i] = nil
    end
    local line = table.concat(rec.cur, "|")
    lines[#lines + 1] = line
    rec.count, rec.frames = rec.count + 1, rec.frames + 1
    rec.chunk_bytes, rec.bytes = rec.chunk_bytes + #line, rec.bytes + #line
end

local function write_chunk(rec, last, why)
    local t0 = util.clock()
    local body = {
        v = M.VERSION, id = rec.id, n = rec.chunk, reader = moves.VERSION, frames = rec.lines, count = rec.count,
        check = counters(), clock = rec.t_last, cost = moves.stats.cost, writes = M.stats,
    }
    if rec.chunk == 0 then body.start = rec.start end
    if last then
        -- (what is still waiting belongs after the last update)
        for i = 1, #rec.pend do rec.lines[#rec.lines + 1] = rec.pend[i] end
        rec.pend = {}
        body.last, body.why = true, why
    end
    local name = string.format("%s%s_c%04d.json", M.DIR, rec.id, rec.chunk)
    local ok = util.save_json(name, body, true)
    local ms = (util.clock() - t0) * 1000
    local st = M.stats
    st.files, st.frames, st.bytes = st.files + 1, st.frames + rec.count, st.bytes + rec.chunk_bytes
    M.written = M.written + rec.chunk_bytes
    st.write_ms_sum = st.write_ms_sum + ms
    if ms > st.write_ms_max then st.write_ms_max = ms end
    local first = rec.chunk == 0
    rec.chunk, rec.lines, rec.count, rec.chunk_bytes = rec.chunk + 1, {}, 0, 0
    if not ok then error("cannot write " .. name) end
    if first and not last then
        -- once per recording: can the file be read again where it was written?
        local back = util.load_json(name)
        if type(back) ~= "table" or back.id ~= rec.id then error("cannot read " .. name .. " back") end
    end
end

------------------------------------------------------------------------
-- What the reader tells (moves.tap)
------------------------------------------------------------------------

-- (false when the judging of projectiles is switched off, else nothing: it is on unless somebody
-- says otherwise, and a recording of before it existed says nothing)
local function shells_off()
    if moves.use_shells == false then return false end
    return nil
end

local function settings()
    return { lead = moves.lead, cue = moves.cue, show_single = moves.show_single, auto = moves.auto,
        use_hitbox = moves.use_hitbox, show_check = moves.show_check, hitbox_off = hitbox.disabled or false,
        use_table = moves.use_table or nil, use_shells = shells_off() }
end

local function tap_frame(frame, now)
    local rec = M.active
    close_frame(rec) -- (an update that broke off half-way is kept as far as it got)
    local c = rec.cfg
    if c.lead ~= moves.lead or c.cue ~= moves.cue or c.show_single ~= moves.show_single or c.auto ~= moves.auto
        or c.use_hitbox ~= moves.use_hitbox or c.show_check ~= moves.show_check
        or c.hitbox_off ~= (hitbox.disabled or false) or c.use_table ~= (moves.use_table or nil)
        or c.use_shells ~= shells_off() then
        rec.cfg = settings()
        local t = settings()
        t.k = "cfg"
        rec.pend[#rec.pend + 1] = t
    end
    local cur = rec.cur
    for i = #cur, 2, -1 do cur[i] = nil end
    cur[1] = "F" .. frame .. "," .. clock_text(now)
    rec.open, rec.t_last = true, now
end

local function id_of(rec, addr)
    local id = rec.ids[addr]
    if not id then
        id = rec.next_id
        rec.next_id = id + 1
        rec.ids[addr] = id
    end
    return id
end

local function tap_roster(list)
    local rec = M.active
    local parts = {}
    for _, c in ipairs(list) do
        local ok, addr = pcall(function() return c.char:get_address() end)
        if ok and type(addr) == "number" then
            local id = id_of(rec, addr)
            local sig = tostring(c.id_name) .. "|" .. tostring(c.em_id)
            if rec.mon[id] ~= sig then
                rec.mon[id] = sig
                local label = nil
                if moves.label_of then
                    local okl, s = pcall(moves.label_of, c.em_id)
                    if okl and type(s) == "string" then label = s end
                end
                rec.pend[#rec.pend + 1] = { k = "mon", id = id, enum = c.id_name, em = c.em_id, label = label }
            end
            local has_obj = pcall(function() return c.obj:get_address() end)
            local s = string.format("%d,%d,%d,%d", id, c.dead and 1 or 0, c.angry == true and 1 or 0, has_obj and 1 or 0)
            local okp, x, y, z = pcall(function()
                local p = c.info:get_Pos()
                return p.x, p.y, p.z
            end)
            if okp and type(x) == "number" and type(y) == "number" and type(z) == "number" then
                s = s .. "," .. g3(x, y, z)
            end
            parts[#parts + 1] = s
        end
    end
    rec.cur[#rec.cur + 1] = "R" .. table.concat(parts, ";")
end

local function tap_me(me)
    local rec = M.active
    local cur = rec.cur
    -- (the weapon type can be -1 in earnest - INVALID, seen in the game right after loading
    -- into the world, 2026-12-23 - so "could not be read" has a mark of its own)
    local has_char, has_obj, wt = me.addr ~= nil, me.obj ~= nil, me.wt or "x"
    if has_char ~= rec.h_char or has_obj ~= rec.h_obj or wt ~= rec.h_wt then
        rec.h_char, rec.h_obj, rec.h_wt = has_char, has_obj, wt
        cur[#cur + 1] = string.format("H%d,%d,%s", has_char and 1 or 0, has_obj and 1 or 0,
            wt == "x" and wt or string.format("%d", wt))
    end
    local p = me.pos
    if p then
        local x, y, z = p.x, p.y, p.z
        if x == rec.px and y == rec.py and z == rec.pz then
            cur[#cur + 1] = "P"
        else
            rec.px, rec.py, rec.pz = x, y, z
            cur[#cur + 1] = "P" .. g3(x, y, z)
        end
    else
        rec.px = nil
    end
    if me.key and me.key ~= rec.key then
        rec.key = me.key
        cur[#cur + 1] = "K" .. me.key
        -- what this action is called (the reader looks a name up once and keeps it)
        local ck = tostring(me.weapon) .. ":" .. me.key
        if not rec.acts[ck] then
            rec.acts[ck] = true
            local seen = moves.hero_actions[ck]
            rec.pend[#rec.pend + 1] = { k = "act", weapon = me.weapon, key = me.key, name = me.name,
                class = seen and seen.class or nil }
        end
    end
end

local function tap_shapes(tr, shapes, ids)
    local rec = M.active
    local id = id_of(rec, tr.addr)
    if shapes == nil then
        rec.shapes[id] = "s!"
        return
    end
    local n = #shapes
    if n == 0 then return end
    local sp = rec.sp
    for i = 1, n do
        local sh = shapes[i]
        if sh[5] then
            sp[i] = g7(sh[1], sh[2], sh[3], sh[4], sh[5], sh[6], sh[7])
        else
            sp[i] = g4(sh[1], sh[2], sh[3], sh[4])
        end
    end
    rec.shapes[id] = "s" .. tostring(ids or ""):gsub("[|;:/]", "_") .. ":" .. table.concat(sp, "/", 1, n)
end

local function tap_track(tr, state, flagged)
    local rec = M.active
    local id = id_of(rec, tr.addr)
    local cur = rec.cur
    if state then
        rec.shapes[id] = nil
        cur[#cur + 1] = "T" .. id .. (state == "gone" and ";x" or ";?")
        return
    end
    local st = rec.tracks[id]
    if not st then
        st = {}
        rec.tracks[id] = st
    end
    local tp, n = rec.tp, 1
    tp[1] = "T" .. id
    if tr.key ~= st.a then
        st.a = tr.key
        n = n + 1
        tp[n] = "a" .. tostring(tr.key)
        local nk = tostring(tr.enum) .. "|" .. tostring(tr.key)
        if not rec.mvs[nk] then
            rec.mvs[nk] = true
            rec.pend[#rec.pend + 1] = { k = "mv", enum = tr.enum, key = tr.key, name = tr.move and tr.move.name or nil }
        end
    end
    if flagged then
        n = n + 1
        tp[n] = "e"
    end
    if tr.mkey and tr.frame then
        n = n + 1
        if tr.mkey ~= st.m then
            st.m = tr.mkey
            tp[n] = "m" .. tr.mkey .. "," .. g1(tr.frame)
        else
            tp[n] = "m" .. g1(tr.frame)
        end
    else
        st.m = nil
    end
    if tr.px then
        n = n + 1
        if tr.px == st.x and tr.py == st.y and tr.pz == st.z and tr.ax == st.ax and tr.az == st.az then
            tp[n] = "p"
        else
            st.x, st.y, st.z, st.ax, st.az = tr.px, tr.py, tr.pz, tr.ax, tr.az
            tp[n] = "p" .. g5(tr.px, tr.py, tr.pz, tr.ax, tr.az)
        end
    else
        st.x = nil
    end
    local shapes = rec.shapes[id]
    if shapes then
        rec.shapes[id] = nil
        n = n + 1
        tp[n] = shapes
    end
    cur[#cur + 1] = table.concat(tp, ";", 1, n)
end

local function tap_hit(ev, tr, own)
    local rec = M.active
    local owner = "-"
    if tr then
        owner = "m" .. id_of(rec, tr.addr)
    elseif own then
        owner = "h"
    elseif ev.owner ~= nil then
        owner = "u" -- something else: a projectile's own object, another monster
    end
    local shell = ev.shell and rec.shell_ids[ev.shell] or nil
    rec.cur[#rec.cur + 1] = string.format("Eh,%s,%s,%s,%s,%s,%s,%s", ev.kind == "damage" and "d" or "t", clock_text(ev.t),
        owner, ev.attack or "-", flag_text(ev.body), value_text(ev.result), shell and string.format("%d", shell) or "-")
end

-- The projectiles that are live in this update (see shells.take; tr: the watched monster that
-- shot it, own: it is the hunter's own).
local function tap_shells(list)
    local rec = M.active
    local cur, sp = rec.cur, rec.sp
    for _, sh in ipairs(list) do
        if not sh.own then
            local n = rec.shell_ids[sh.id]
            if not n then
                n = rec.next_shell
                rec.next_shell = n + 1
                rec.shell_ids[sh.id] = n
                rec.pend[#rec.pend + 1] = { k = "shell", id = n, name = sh.name,
                    owner = sh.tr and ("m" .. id_of(rec, sh.tr.addr)) or (sh.owner ~= nil and "u" or "-") }
            end
            local shapes = sh.shapes
            for i = 1, #shapes do
                local s = shapes[i]
                if s[5] then
                    sp[i] = g7(s[1], s[2], s[3], s[4], s[5], s[6], s[7])
                else
                    sp[i] = g4(s[1], s[2], s[3], s[4])
                end
            end
            cur[#cur + 1] = "S" .. n .. ";" .. tostring(sh.sets or ""):gsub("[|;:/]", "_") .. ":"
                .. table.concat(sp, "/", 1, #shapes)
        end
    end
end

local function tap_note(ev)
    local rec = M.active
    rec.cur[#rec.cur + 1] = string.format("En,%s,%s,%s,%s,%s,%s", tostring(ev.kind), clock_text(ev.t),
        value_text(ev.value), value_text(ev.value2), flag_text(ev.flag), ev.key or "-")
end

-- The reader has just read one of its files: a playback has to be given the same.
local function tap_loaded(name, saved)
    local rec = M.active
    local n = (rec.loads[name] or 0) + 1
    rec.loads[name] = n
    local note = { k = "book", name = name, n = n }
    if saved == nil then
        note.none = true
    else
        local file = string.format("%s%s_b%d_%s", M.DIR, rec.id, n, name)
        if not util.save_json(file, saved, true) then error("cannot write " .. file) end
        M.stats.files = M.stats.files + 1
    end
    rec.pend[#rec.pend + 1] = note
end

local function tap_ctl(what)
    local rec = M.active
    rec.pend[#rec.pend + 1] = { k = "ctl", what = what }
end

local function tap_done()
    local rec = M.active
    close_frame(rec)
    if rec.count >= M.CHUNK_FRAMES or rec.chunk_bytes >= M.CHUNK_BYTES then write_chunk(rec, false) end
end

-- (for the tests: numbers must come back from their text exactly)
M._text = { g1 = g1, g3 = g3, g4 = g4, g5 = g5, g7 = g7, clock = clock_text, value = value_text }

-- A mistake in here must not reach the reader: the recording ends, the fight goes on.
local function safe(fn)
    return function(a, b, c)
        if not M.active then return end
        local ok, err = pcall(fn, a, b, c)
        if not ok then fail(err) end
    end
end

local TAP = {
    frame = safe(tap_frame), roster = safe(tap_roster), me = safe(tap_me), shapes = safe(tap_shapes),
    track = safe(tap_track), hit = safe(tap_hit), note = safe(tap_note), loaded = safe(tap_loaded),
    shells = safe(tap_shells),
    ctl = safe(tap_ctl), done = safe(tap_done),
}

------------------------------------------------------------------------
-- Starting and stopping
------------------------------------------------------------------------

local function new_id()
    local ok, id = pcall(function() return os.date("%Y%m%d_%H%M%S") end)
    if not ok or type(id) ~= "string" or not id:find("^%d%d%d%d%d%d%d%d_%d%d%d%d%d%d$") then
        id = "x" .. string.format("%d", math.floor(util.clock() * 1000))
    end
    -- (two recordings begun in the same second: b, c, d ...)
    local base, n = id, 0
    while used_ids[id] and n < 25 do
        n = n + 1
        id = base .. string.char(97 + n)
    end
    used_ids[id] = true
    return id
end

function M.start()
    if M.active then return end
    local ok, err = pcall(function()
        moves.restart()
        local enums = {}
        for _, name in ipairs(ENUMS) do
            enums[name] = util.enum(name) or false
        end
        local now = util.clock()
        local rec = {
            id = new_id(), chunk = 0, lines = {}, count = 0, frames = 0, bytes = 0, chunk_bytes = 0,
            cur = {}, pend = {}, open = false, t_start = now, t_seen = now, t_last = now,
            ids = {}, next_id = 1, mon = {}, tracks = {}, shapes = {}, sp = {}, tp = {},
            acts = {}, mvs = {}, loads = {}, cfg = settings(), shell_ids = {}, next_shell = 1,
        }
        local date = nil
        pcall(function() date = os.date("%Y-%m-%d %H:%M:%S") end)
        rec.start = { trace = M.VERSION, reader = moves.VERSION, date = date, clock = now, enums = enums,
            cfg = settings(), floats = HAS_PACK and "9 digits where exact" or "17 digits" }
        M.active = rec
        M.stats.recordings = M.stats.recordings + 1
        M.state = "recording"
        moves.tap = TAP
        util.log("fight recorder: recording " .. rec.id)
    end)
    if not ok then fail(err) end
end

function M.stop(why)
    local rec = M.active
    if not rec then return end
    moves.tap = nil
    local ok, err = pcall(function()
        close_frame(rec)
        write_chunk(rec, true, why)
        local seconds = rec.t_last - rec.t_start
        util.save_json(M.DIR .. rec.id .. "_end.json", {
            v = M.VERSION, id = rec.id, why = why, frames = rec.frames, files = rec.chunk, seconds = seconds,
            bytes = rec.bytes, reader = moves.VERSION, check = counters(), log = moves.describe(), writes = M.stats,
            books = moves.snapshot(), -- what the reader has learned by now
        }, true)
        M.stats.files = M.stats.files + 1
        M.last = { id = rec.id, seconds = seconds, bytes = rec.bytes, frames = rec.frames, why = why }
        util.log(string.format("fight recorder: %s ended (%s): %d updates, %.0f s, %.1f MB", rec.id, tostring(why),
            rec.frames, seconds, rec.bytes / 1e6))
    end)
    M.active = nil
    M.state = "off"
    if not ok then fail(err) end
end

-- Once per game update, before the reader's own update.
--   want: recording is switched on in the menu
function M.update(want)
    local rec = M.active
    if rec then
        if not want then return M.stop("switched off") end
        if not moves.enabled then return M.stop("the move reader was switched off") end
        local now = util.clock()
        -- long enough for one recording: it ends, and the next one begins with the next update
        if now - rec.t_start >= M.MAX_SECONDS then return M.stop("time limit") end
        if moves.tracking() > 0 then
            rec.t_seen = now
        elseif now - rec.t_seen >= M.IDLE_SECONDS then
            M.stop("no monster")
        end
        return
    end
    if not want then
        M.blocked, M.state, M.written = nil, "off", 0
        return
    end
    if M.blocked then return end
    if M.written >= M.MAX_BYTES then
        M.blocked = string.format("stopped: %.0f MB written - untick and tick to go on", M.written / 1e6)
        M.state = M.blocked
    elseif not moves.enabled then
        M.state = "waiting for the move reader to be switched on"
    elseif moves.tracking() > 0 then
        M.start()
    else
        M.state = "waiting for a monster"
    end
end

local function mmss(seconds)
    seconds = math.max(0, math.floor(seconds))
    return string.format("%d:%02d", seconds // 60, seconds % 60)
end

function M.status_text()
    local rec = M.active
    local st = M.stats
    local s = M.state
    if rec then
        s = string.format("recording %s, %.1f MB so far", mmss(rec.t_last - rec.t_start), rec.bytes / 1e6)
    end
    if st.files > 0 then
        s = s .. string.format("   (slowest write: %.0f ms)", st.write_ms_max)
    end
    return s
end

-- Text lines for the menu.
function M.summary()
    local out = {}
    local l = M.last
    if l then
        out[#out + 1] = string.format("Last recording: %s, %s, %.1f MB (ended: %s)", l.id, mmss(l.seconds), l.bytes / 1e6,
            tostring(l.why))
    end
    if M.stats.recordings > 0 then
        out[#out + 1] = string.format("Since the scripts were loaded: %d recording(s), %.1f MB", M.stats.recordings,
            M.stats.bytes / 1e6)
    end
    out[#out + 1] = "Files: reframework/data/PracticeArena/trace (old ones can be deleted by hand)"
    return out
end

return M
