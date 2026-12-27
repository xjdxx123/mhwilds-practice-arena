-- "Move reader": shows which move the monster has just started, learns at
-- which moment of that move the attack reaches the hunter, and from then on
-- counts down to the moment to press dodge / guard / counter.
--
-- Nothing here changes the game; it only reads and draws.
--
-- Sources of the calls: the user's installed overlay mod reads a monster's
-- action the same way (get_BaseActionController, _CurrentActionID /
-- _NextActionID with _Category / _Index, the action dictionary for names) and
-- hooks hit events with a HitInfo argument; CatLib reads motion layers
-- (getLayer(0), get_MotionID, get_Frame). Type dumps confirm
-- app.EnemyCharacter.doBaseActionEnter(ace.ACTION_ID) and
-- app.HunterCharacter.evHit_DamagePreProcess / evHit_Damage(app.HitInfo).
-- NOT yet confirmed in the real game as a whole: moves_log.json records what
-- the hooks really saw.
--
-- How a hit is remembered ("hit point"): seconds since the move started,
-- plus the animation (bank:id) and its frame at that moment. While that
-- animation is playing the countdown uses frames, which stays right when the
-- monster is faster (enraged) or the game is paused; before that it uses the
-- seconds. A hitbox that stays on the hunter is one hit point with a length.
--
-- Many attacks are several moves in a row (Rey Dau: "RailgunShortRange" is
-- the one-second charge, "ToRailgunShortRangeTakeOff" the discharge that
-- hits 0.2 s after it starts). So each move also remembers which move came
-- next and after how long; while the charge runs, the hits of the move that
-- usually follows are already on the timeline.
--
-- Second source, hitbox.lua: the monster's attack hitboxes are read every
-- frame while a move runs. A move's "recording" (hb) holds when they were on
-- (bursts) and where (samples: the shapes in the monster's own frame of
-- reference - x to its right, z ahead of it, y up from its feet). That needs
-- no hit on the hunter, and the timeline can ask "when does a hitbox reach
-- the spot where I stand now": a sweep reaches one side earlier than the
-- other. Hitboxes that never reach that spot are shown as a faint mark only.
--
-- Findings of the first test in the game (2026-12-21): app.Hit.RESULT is
-- SUCCESS 0 / FAILURE 1 / PASS 2, and the "touch" hook also fires (PASS)
-- for hits that were evaded; _NextActionID is only filled one frame ahead,
-- so it is no use for looking ahead.
local util = require("practice_arena.util")
local player = require("practice_arena.player")
local enemy = require("practice_arena.enemy")
local hitbox = require("practice_arena.hitbox")
local hit_table = require("practice_arena.hit_table")
local shells = require("practice_arena.shells")
local M = {}

local SPAN = 2.5          -- seconds shown on the timeline
local TABLE_COLOR = 0xF0E040C0 -- purple: what the game's own animation data says (the row of its own)
-- The row of the game's own data (in one table: a Lua function holds 200 local names at most).
-- tab, shots: while a timeline is being built (build_view), the hit table of that monster and what
-- its animations have been seen to shoot (book.shots) - else nil.
local row = {
    SHOT_COLOR = 0xF0E0D040, -- cyan: a projectile
    SHOT_TOL = 5,            -- (frames) a projectile that appears this close to one seen before in that animation is that one
    SHOT_DUR = 0.3,          -- how long a projectile is taken to last until that has been seen (s)
    MAX_SHOTS = 12,          -- projectiles remembered per animation
    TICK_TOL = 8,            -- (frames) the game's "a projectile is made here" this close to one that was watched is that one
    WATCH_KEEP = 4,          -- of how many plays of an animation it is remembered how far they went
    WATCH_MIN = 2,           -- an animation watched this often past a frame, with no projectile there, makes none there
    UNSHOT_TOL = 10,         -- (frames) a learned projectile hit this close to a watched projectile is that one's
    LIVE_TOL = 4,            -- (frames) two watched stretches of live hitboxes this close together are one
    MAX_LIVE = 6,            -- watched stretches remembered per animation
    tab = nil, shots = nil,
    book = nil,              -- while a timeline is being built: what is known of that monster
}
local TOL_FRAMES = 10     -- hits of one move closer than this are one hit point
local TOL_SECONDS = 0.18
local MAX_POINTS = 6
local MAX_EVENTS = 80
local MAX_LANES = 3
local BURST_GAP = 0.25    -- touches closer together than this are one hit that lasts
local EARLY = 0.06        -- a hit this soon after a move began belongs to the move before
local MAX_SAMPLES = 48    -- hitbox samples kept per move
local SAMPLE_GAP = 0.03   -- seconds between two kept samples of one burst
local REC_BUFFER = 240    -- samples held while the move runs (thinned out to MAX_SAMPLES when it ends)
-- 1: made while every hitbox looked "on" all the time. 2: only 10 shapes and 70 frames, and
-- without the monster's own path. Both are worthless and are dropped when they are read.
local RECORDING_VERSION = 3
local MAX_SHAPES = 40
local BURST_JOIN = 0.12   -- hitbox samples closer together than this are one burst
local ROOT_GAP = 0.05     -- seconds between two points of the monster's own path during a move
local MAX_ROOT = 160
local REACH_JOIN = 0.12   -- samples that reach the hunter closer together than this are one hit
local GEO_TOL = 0.2       -- a predicted hit this close (s) to a real one counts as right
local AIM_NEAR = 2.5      -- a recorded attack that came this close (m) to the hunter was aimed at the hunter
local AIM_MAX = math.rad(100) -- the most a monster is taken to turn toward the hunter while it winds up
                              -- (on top of what it turned in the recorded run: a turning bite turns far)
local AIM_SURE = 3        -- comparisons of two runs it takes to believe that a move does NOT turn after the hunter
local AIM_NONE = 0.3      -- ... and the share of the way it then turned at most
local HUNTER_RADIUS = 0.45
-- Of two moments at which a recording has the hitboxes of one attack on me, the hits I took say
-- which is the strike (see add_move_hits): the other one is a brush when the two are GRAZE_GAP (s)
-- or more apart, the hits I took within GRAZE_NEAR (s) of it are fewer than one in GRAZE_SHARE of
-- those around the strike, and those are GRAZE_MIN or more.
local GRAZE_GAP, GRAZE_NEAR, GRAZE_SHARE, GRAZE_MIN = 0.3, 0.25, 8, 5
-- Recordings hold a sample about every 0.05 s. In that time a wing or a head moves metres
-- (measured in the game: 2 to 9 m), right across the hunter: the way in between is tested too.
local SWEEP_STEP = 0.6    -- a shape that moved less than this (m) between two samples needs no look in between
local SWEEP_MAX = 8       -- looks in between two samples at most
local SWEEP_GAP = 0.15    -- samples further apart than this (s) are not joined
-- The cue check: every real hit is compared with what the timeline showed before it.
local AUDIT_JOIN = 0.3    -- a mark whose foretold time moved less than this between two looks is the same mark
local AUDIT_SAME = 1.0    -- ... or this, for a mark of the very same hitbox burst / learned hit
local AUDIT_JUMP = 0.15   -- a foretold time that moves this much (s) from one look to the next has jumped
local AUDIT_NEAR = 0.4    -- a real hit this close (s) to a mark's time is the hit that mark was about
local AUDIT_GOOD = 0.5    -- a cue that was up this long before the hit left time to react
local AUDIT_SLOW = 0.8    -- a hit this late into its move: the move alone gave the time to announce it
local AUDIT_LOG = 300
local AUDIT_FALSE_LOG = 100
local AUDIT_TURN = 30     -- an assumed turn of this many degrees or more is "the monster would have had to turn"
local CHAIN_MIN_PROB = 0.5
local CHAIN_DEPTH = 2     -- look this many moves ahead at most
local CHAIN_MAX_DEV = 0.35 -- a link whose timing varies more than this (s) is not a fixed sequence
local LINK_MOTIONS = 4    -- animations remembered per link (the one that played when the move ended)
local OVERDUE = 0.2       -- a follow-up this late (s) is taken to come "any moment", not at a known time
local MAX_VARIANTS = 3    -- recordings kept per move: one per animation it strikes with (left hand, right hand...)
local STICK = 1.0         -- a cue stays a cue while a hitbox still passes this close (m) to me
local STICK_TIME = 0.3    -- ... and a hitbox was ON me this short a time (s) ago. Measured in the game
                          -- (2026-12-22): kept up for as long as it passed close by, such cues were 29 of
                          -- 43 false alarms and the cue of 2 hits in 150 - so only long enough not to flicker
local GEO_DOUBT = 3       -- real hits a move's recordings got wrong before they stop overruling hits I took
local RATE_SPAN = 0.045   -- how fast an animation plays is measured over stretches this long (s) ...
local RATE_SKIP = 3       -- ... from its third step on (see read_motion)
local RATE_MIN_TIME = 0.1  -- an animation has to play this long (s) for its speed to be remembered
local OFF_MIN_HITS = 5     -- hits I took at one point of a move before they say when that hit "usually" comes
local OFF_MAX = 0.25       -- a recording that has that hit this much (s) earlier or later is of an unusual run
local DOWN_TIME = 2.5     -- after a hit that hurt, attacks pass through me for about this long
local RESULT_SUCCESS, RESULT_PASS = 0, 2 -- app.Hit.RESULT
local ASSUMED_WINDOW = 0.25 -- length of a protection whose end is not known yet
local TABLE_JOIN = 0.25   -- a mark this close (s) to a stretch of the hit table is a mark for that stretch
local TABLE_TOL = 8       -- frames around a stretch of the hit table in which a hit of the body is still that stretch's
local TELE_PLACE = 0.25   -- a hitbox that appears this close (m) to a shell without one was announced by it ...
local TELE_AGE = 3.0      -- ... if that shell appeared no longer ago than this (s)
local TELE_GONE = 0.15    -- a shell not heard from for this long (s) is gone
local TELE_LEAD = 0.5     -- an announcement is one that comes at least this long (s) before its strike
local TELE_DUR = 0.3      -- how long a strike lasts until that has been seen (s)
local SHELL_WINDOW = 0.4  -- a projectile live this close (s) to a learned projectile hit's moment may be that hit
local SHELL_MISS = 2      -- times a learned projectile hit's moment came with no projectile there before it goes
local WOLF_WEIGHT = 4     -- a learned projectile hit that cried wolf more than a quarter as often as it hit goes
local WOLF_LEAD = 0.5     -- a cue that is up this close (s) to its moment has told me to act
local WOLF_NEAR = 1.0     -- a projectile's hitbox this close (m) to me was "at me"
local MAX_TELE_SHAPES = 8
M.TABLE_REACH = 12        -- further than this (m) from the monster, a hit of the table is shown faintly
M.TELE_ON = 2             -- an announced strike is a cue when its hitbox will be on me (2) / within a step of me (1)
-- The window of a counter (Foresight Slash ...) is remembered as its earliest and its latest catch.
-- Up to version 11 an attack that passed through the hunter AFTER the counter had caught one was
-- taken for a catch as well; with a mod that shields the hunter after a catch, that made Foresight
-- Slash look good for 1.4 s instead of 0.5 s. Such a remembered end is taken back: once this many
-- fresh catches are known and all of them came more than this much earlier than the remembered end.
local HEAL_CATCHES, HEAL_GAP = 3, 0.5

-- "lead" = how long before the hit the button has to be pressed. These
-- defaults are estimates, not measured frame data; the menu has a slider.
M.PRESETS = {
    { label = "Dodge roll",           cue = "DODGE",   lead = 0.10 },
    { label = "Perfect guard",        cue = "GUARD",   lead = 0.10 },
    { label = "Foresight slash (LS)", cue = "COUNTER", lead = 0.20 },
    { label = "Offset attack",        cue = "OFFSET",  lead = 0.45 },
    { label = "Custom",               cue = "PRESS",   lead = 0.15 },
}
M.preset_labels = {}
for i, p in ipairs(M.PRESETS) do M.preset_labels[i] = p.label end

M.enabled = false
M.lead = M.PRESETS[1].lead
M.cue = M.PRESETS[1].cue
M.show_single = true
M.label_of = nil          -- optional: function(em_id) -> display name

M.hooks = { installed = false }
local HOOK_KEYS = { "enter", "touch", "shell", "damage", "activate", "dodge", "nohit", "mikiri", "hyper", "super" }
-- research hooks: looking for the signals of guarding and sliding (not needed for the rest to work)
local EXTRA_HOOK_KEYS = { "guard", "guard_stamina", "slide_stamina", "slide", "parry_rate", "apply" }
M.hook_error = nil
-- (a function: the fight recorder starts the counts over, see M.restart)
local function new_stats()
    return { starts = 0, reentries = 0, touches = 0, damages = 0, learned = 0, unattributed = 0, guessed = 0,
    recordings = 0, recordings_kept = 0,
    -- how well the hitbox recordings foretold real hits of the monster's own body (see check_recording)
    geo = { n = 0, ok = 0, early = 0, late = 0, miss = 0, errs = {} },
    -- how long before each real hit the timeline had its cue up (see audit_hit):
    --   early: AUDIT_GOOD or longer   late: shorter, although the move had been running for a while
    --   fast:  shorter, in a move that hits right after it starts   none: no cue was up
    --   faint: of those, shown as "does not reach me"
    --   warned: of the late / fast ones, those with a "comes some time soon" mark up AUDIT_GOOD or longer
    --   false_*: a cue stayed up to its moment and nothing touched me (recording: from hitboxes,
    --            learned: from a hit of the monster's body, shell: from a projectile)
    --            false_table (there only once it is not zero): from the game's own animation data
    --   false_turn: of false_recording, those where the monster was taken to turn far toward me
    --   unsure: nothing touched me, but I had just been hit (attacks pass through a hunter on the ground)
    --   withdrawn: taken back in mid-move
    --   jumped: hits whose cue changed its foretold time by AUDIT_JUMP or more in one step
    --   jump_why: of those, what had just changed (next / start / anim / run, see audit_view)
    cue = { hits = 0, early = 0, late = 0, fast = 0, none = 0, faint = 0, warned = 0, jumped = 0, false_recording = 0,
        false_learned = 0, false_shell = 0, false_turn = 0, unsure = 0, withdrawn = 0, lead_sum = 0, moves = {},
        jump_why = {}, log = {}, false_log = {} },
    cost = {} }
end
M.stats = new_stats()
M.books = {}              -- monster enum name -> { monster, moves = { [key] = move }, dirty }
M.events = {}             -- the last hit events, for bug reports
M.reentries = {}          -- move name -> how often it was started again while running
M.view = nil              -- what the on-screen panel shows
M.summary = {}            -- text lines for the menu
M.auto = true             -- use what was learned about the hunter's own moves
M.use_hitbox = true       -- read the monster's attack hitboxes (hitbox.lua)
M.use_table = false       -- hits the reader has not learned: from the game's own animation data (hit_table.lua)
M.use_shells = true       -- projectiles: judged by where I stand, from the shells that are live (shells.lua)
M.answers = {}            -- weapon name -> { weapon, acts = { [key] = answer }, dirty }
M.hero_events = {}        -- the last notes about the hunter's own protective moves
M.feedback = nil          -- { text, till }: shown for a moment after a counter or a hit
M.show_check = true       -- after each hit: say on screen how long before it the cue was up
M.cue_note = nil          -- { text, till, bad }
-- research: raw material for finding new signals (perfect guard, slides...)
M.hero_actions = {}       -- "weapon:key" -> { name, class, n }: every hunter action seen
M.pass_seen = {}          -- "weapon:key" -> { name, n, min, max }: attacks that did nothing during it
M.probe = {}              -- field-by-field copies of damage data around hits
M.research_types = {}     -- class names worth a type dump (guard / slide / dodge actions)
-- Raised whenever the timing logic changes: a recorded fight says which one made its numbers.
M.VERSION = 13
-- The fight recorder (trace.lua) sets this while it records: functions that are told everything
-- the reader reads from the game, as it reads it. Nothing else changes while it is set.
M.tap = nil

local tracks = {}         -- large monsters being watched
local by_char = {}        -- character address -> track
local by_obj = {}         -- game object address -> track
local entered = {}        -- character address -> true (set by the hook)
local focus = nil
local inbox = {}
local pre_stack = {}
local name_tried = setmetatable({}, { __mode = "k" })
local me = { char = nil, addr = nil, obj = nil, key = nil, t0 = 0, prev = nil, name = nil,
    weapon = nil, seen = {}, counted = false, status = nil, stamina = nil }
local probe_dirty = false
local probe_per_action = {}
local notes = {}          -- filled by the hooks on the hunter's own moves
local hero_names = {}
local save_answers         -- defined with the other "answers" code further down
local geo_hits             -- defined with the timeline code further down
local audit_hit, audit_touch -- defined with the cue check further down
local audit = { tr = nil, eps = {}, loose = {} } -- the marks on the timeline, followed from look to look
local scratch = {}
local stuck = setmetatable({}, { __mode = "k" }) -- burst of a recording -> when it was last shown as a cue
local NONE = {}
local log_dirty = false
local warned = {}
local cost = { view = 0, all = 0, n = 0 }

local function int(v)
    if type(v) == "number" then return math.floor(v) end
    return nil
end

local function round(v, digits)
    if type(v) ~= "number" then return nil end
    local m = 10 ^ (digits or 2)
    return math.floor(v * m + 0.5) / m
end

local function warn_once(key, msg)
    if warned[key] then return end
    warned[key] = true
    util.log("move reader: " .. msg)
end

-- An angle brought into -pi .. pi.
local function wrap(a)
    a = a % (2 * math.pi)
    if a > math.pi then a = a - 2 * math.pi end
    return a
end

-- A number as short text: at most `digits` decimals (1 if not given), no trailing zeros.
local function short(v, digits)
    local s = string.format(digits == 3 and "%.3f" or digits == 2 and "%.2f" or "%.1f", v)
    if s:find(".", 1, true) then
        s = s:gsub("0+$", "")
        s = s:gsub("%.$", "")
    end
    if s == "-0" then s = "0" end
    return s
end

-- Hitbox shapes as text, "x,y,z,r;x,y,z,r,x2,y2,z2;...": as tables of numbers
-- they made the json file many times bigger (2.3 MB for one monster).
local function pack_shapes(shapes)
    local parts = {}
    for i, sh in ipairs(shapes) do
        local c = { short(sh[1]), short(sh[2]), short(sh[3]), short(sh[4], 2) }
        if sh[5] then c[5], c[6], c[7] = short(sh[5]), short(sh[6]), short(sh[7]) end
        parts[i] = table.concat(c, ",")
    end
    return table.concat(parts, ";")
end

-- "a,b,c;d,e,f" -> { {a,b,c}, {d,e,f} }, keeping only the groups whose size is allowed.
local function unpack_numbers(text, sizes)
    local out = {}
    for part in text:gmatch("[^;]+") do
        local nums, good = {}, true
        for item in part:gmatch("[^,]+") do
            local v = tonumber(item)
            if not v or v ~= v then
                good = false
                break
            end
            nums[#nums + 1] = v
        end
        if good and sizes[#nums] then out[#out + 1] = nums end
    end
    return out
end
local SHAPE_SIZES = { [4] = true, [7] = true }
local ROOT_SIZES = { [6] = true }

-- Where the monster is at time t of a recording, seen from where the move
-- began: x, z, the way it faces (hx, hz), and its height.
local function root_at(root, t)
    local n = #root
    local a = root[1]
    if n == 1 or t <= a[1] then return a[2], a[3], a[4], a[5], a[6] end
    local b = root[n]
    if t >= b[1] then return b[2], b[3], b[4], b[5], b[6] end
    local lo, hi = 1, n
    while hi - lo > 1 do
        local mid = (lo + hi) // 2
        if root[mid][1] <= t then lo = mid else hi = mid end
    end
    a, b = root[lo], root[hi]
    local k = (t - a[1]) / (b[1] - a[1])
    local hx, hz = a[4] + (b[4] - a[4]) * k, a[5] + (b[5] - a[5]) * k
    local len = math.sqrt(hx * hx + hz * hz)
    if len < 1e-6 then hx, hz = a[4], a[5] else hx, hz = hx / len, hz / len end
    return a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k, hx, hz, a[6] + (b[6] - a[6]) * k
end

-- "12n 15y" and "12n 15n": the same hitbox sets (the letter is only the flag of the call).
local function same_sets(a, b)
    if a == b then return true end
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    return a:gsub("%a", "") == b:gsub("%a", "")
end

-- Worked out once per recording: a ball around each sample's shapes (to skip
-- samples that are nowhere near the hunter), how far from the monster its
-- hitboxes ever are, how far the monster itself travels, how far it had
-- turned when each burst began, and which samples belong together as one
-- movement of the same shapes (see sweeps_over).
local function prepare_recording(hb)
    local range = 0
    for _, smp in ipairs(hb.samples) do
        local cx, cy, cz, n = 0, 0, 0, 0
        for _, sh in ipairs(smp.shapes) do
            cx, cy, cz, n = cx + sh[1], cy + sh[2], cz + sh[3], n + 1
            if sh[5] then cx, cy, cz, n = cx + sh[5], cy + sh[6], cz + sh[7], n + 1 end
        end
        cx, cy, cz = cx / n, cy / n, cz / n
        local br = 0
        for _, sh in ipairs(smp.shapes) do
            for k = 1, sh[5] and 5 or 1, 4 do
                local x, y, z = sh[k], sh[k + 1], sh[k == 1 and 3 or 7]
                local d = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2) + sh[4]
                if d > br then br = d end
                local flat = math.sqrt(x * x + z * z) + sh[4]
                if flat > range then range = flat end
            end
        end
        smp.bx, smp.by, smp.bz, smp.br = cx, cy, cz, br
        smp.b = nil
        for _, b in ipairs(hb.bursts) do
            if smp.t >= b.t - 0.02 and smp.t <= b.t + b.dur + 0.02 then
                smp.b = b
                break
            end
        end
    end
    local travel = 0
    for _, r in ipairs(hb.root) do
        local d = math.sqrt(r[2] * r[2] + r[3] * r[3])
        if d > travel then travel = d end
    end
    hb.range, hb.travel = range, travel
    -- which animations this recording is of: the ones its hitboxes were on in (keys), and the
    -- ones that played before that (pre). A move can strike with its left or its right, each
    -- with animations of its own: the recording of the one says nothing about the other.
    hb.keys, hb.pre_set = {}, {}
    for _, smp in ipairs(hb.samples) do
        if smp.mkey then hb.keys[smp.mkey] = true end
    end
    hb.pre = hb.pre or {}
    for _, k in ipairs(hb.pre) do hb.pre_set[k] = true end
    -- animation -> where in the recording it began, and how fast it played there
    -- (t1: where in the recording it ended. Files from before that was kept do not have it:
    -- there an animation is taken to end where the next one listed begins)
    hb.mo, hb.mo_list = {}, {}
    local before = nil
    for part in (hb.mo_s or ""):gmatch("[^;]+") do
        local f = {}
        for v in part:gmatch("[^,]+") do f[#f + 1] = v end
        local t0, f0, rate, t1 = tonumber(f[2]), tonumber(f[3]), tonumber(f[4]), tonumber(f[5])
        if (#f == 4 or #f == 5) and t0 and f0 and rate and rate > 5 and rate < 600 then
            local m = { k = f[1], t0 = t0, f0 = f0, rate = rate, t1 = t1 }
            if before and not before.t1 then before.t1 = t0 end
            hb.mo[f[1]] = m
            hb.mo_list[#hb.mo_list + 1] = m
            before = m
        end
    end
    hb.vk = hb.samples[1] and hb.samples[1].mkey or "?"
    hb.on = 0
    hb.turn = {}
    for _, b in ipairs(hb.bursts) do
        hb.on = hb.on + b.dur
        if #hb.root > 0 then
            local _, _, hx, hz = root_at(hb.root, b.t)
            hb.turn[b] = math.abs(math.atan(hx, hz))
        end
    end
    local prev = nil
    for _, smp in ipairs(hb.samples) do
        smp.link, smp.moved, smp.far = nil, nil, nil
        if prev and smp.b and prev.b == smp.b and smp.t - prev.t <= SWEEP_GAP and #prev.shapes == #smp.shapes
            and same_sets(prev.ids, smp.ids) then
            local moved, far = {}, 0
            for i, sh in ipairs(smp.shapes) do
                local p, d = prev.shapes[i], 0
                if (p[5] ~= nil) == (sh[5] ~= nil) then
                    d = math.sqrt((sh[1] - p[1]) ^ 2 + (sh[2] - p[2]) ^ 2 + (sh[3] - p[3]) ^ 2)
                    if sh[5] then
                        d = math.max(d, math.sqrt((sh[5] - p[5]) ^ 2 + (sh[6] - p[6]) ^ 2 + (sh[7] - p[7]) ^ 2))
                    end
                end
                moved[i] = d
                if d > far then far = d end
            end
            if far > SWEEP_STEP then smp.link, smp.moved, smp.far = prev, moved, far end
        end
        prev = smp
    end
end

-- How long into a move moment `t` of its recording comes when every animation plays at the
-- speed it usually has. A recording is one run: its wind-up may have been a slow or a fast one
-- (seen 2026-12-22 on an arch-tempered monster: the same wind-up at 52 and at 84 frames a second,
-- the strike 2.1 s into the move in one recording and 2.7 s in the next).
local function usual_time(hb, t)
    local rates = hb.rates
    if not rates or #hb.mo_list == 0 then return t end
    local out, at = 0, 0 -- at: how far into the recording the sum has got
    for _, m in ipairs(hb.mo_list) do
        if m.t0 >= t then break end
        if m.t0 > at then out, at = out + (m.t0 - at), m.t0 end -- no animation known for this stretch: as recorded
        local stop = math.min(t, m.t1 or t)
        if stop > at then
            local usual = rates[m.k]
            out, at = out + (stop - at) * (usual and math.max(0.6, math.min(1.7, m.rate / usual)) or 1), stop
        end
    end
    return out + math.max(0, t - at)
end

-- By how much (s) a recording, played at the usual speed, has hit `p` (one I took, known by the
-- frame of its animation) later than the hits I took came. nil when it is not of that animation.
local function off_by(hb, p)
    local m = p.mkey and p.mf and hb.mo[p.mkey]
    if not m then return nil end
    return usual_time(hb, m.t0 + (p.mf - m.f0) / m.rate) - p.t
end

-- The same against the hit of this move that I took most often (OFF_MIN_HITS times at least): is
-- the recording of a usual run, or of one whose wind-up was cut short or drawn out? nil: no telling.
local function off_of(mv, hb)
    local most, off = 0, nil
    for _, p in ipairs(mv.pts) do
        if p.src ~= "shell" and p.n >= OFF_MIN_HITS and p.n > most then
            local d = off_by(hb, p)
            if d then most, off = p.n, d end
        end
    end
    return off
end

------------------------------------------------------------------------
-- What was learned, per monster (kept in moves_<monster>.json)
------------------------------------------------------------------------

-- Older files hold one point per frame of a lasting hitbox and points that
-- sit at the very start of a move: fold those.
local function tidy_points(pts)
    table.sort(pts, function(a, b) return a.t < b.t end)
    local out = {}
    for _, p in ipairs(pts) do
        if p.t >= EARLY then
            local host = nil
            for _, q in ipairs(out) do
                local same_motion = q.mkey == nil or p.mkey == nil or q.mkey == p.mkey
                if same_motion and p.t - q.t <= 0.30 + (q.dur or 0) then
                    host = q
                    break
                end
            end
            if host then
                host.dur = math.max(host.dur or 0, p.t - host.t)
                host.n = math.max(host.n, p.n)
            else
                out[#out + 1] = p
            end
        end
    end
    return out
end

-- A saved hitbox recording (one move of hitboxes_<monster>.json), checked value by value.
local function read_recording(raw)
    if type(raw) ~= "table" or type(raw.samples) ~= "table" or type(raw.bursts) ~= "table" then return nil end
    local hb = { v = RECORDING_VERSION, n = tonumber(raw.n) or 1, ok = tonumber(raw.ok) or 0, bad = tonumber(raw.bad) or 0,
        samples = {}, bursts = {}, root = {}, root_s = "" }
    for _, b in ipairs(raw.bursts) do
        if type(b) == "table" and tonumber(b.t) and tonumber(b.dur) then
            local aimed = tonumber(b.ax) and tonumber(b.az)
            hb.bursts[#hb.bursts + 1] = { t = tonumber(b.t), dur = tonumber(b.dur),
                ax = aimed and tonumber(b.ax) or nil, az = aimed and tonumber(b.az) or nil }
        end
    end
    if type(raw.root) == "string" then
        local root, rising = unpack_numbers(raw.root, ROOT_SIZES), true
        for i = 2, #root do
            if root[i][1] <= root[i - 1][1] then rising = false end
        end
        if rising then hb.root, hb.root_s = root, raw.root end
    end
    for _, smp in ipairs(raw.samples) do
        if type(smp) == "table" and tonumber(smp.t) and type(smp.s) == "string" then
            local shapes = unpack_numbers(smp.s, SHAPE_SIZES)
            local mkey = type(smp.mkey) == "string" and type(smp.mf) == "number" and smp.mkey or nil
            if #shapes > 0 then
                hb.samples[#hb.samples + 1] = { t = tonumber(smp.t), mkey = mkey, mf = mkey and smp.mf or nil,
                    ids = type(smp.ids) == "string" and smp.ids or nil, shapes = shapes, s = pack_shapes(shapes) }
            end
        end
    end
    if #hb.samples == 0 or #hb.bursts == 0 then return nil end
    if type(raw.mo) == "string" then hb.mo_s = raw.mo end
    if type(raw.pre) == "string" then
        hb.pre = {}
        for k in raw.pre:gmatch("[^,]+") do
            if #hb.pre < 8 then hb.pre[#hb.pre + 1] = k end
        end
    end
    prepare_recording(hb)
    return hb
end

-- The recordings of a move that can be of the run in progress, and how sure
-- that is (2: the animation playing now is one their hitboxes were on in;
-- 1: it played before those; 0: nothing known - then all of them).
--   tr: the monster's track when the move is the one running now, else nil
local function fitting(mv, tr)
    local list = mv.hbs
    if not list then return NONE, 0 end
    if not tr or not tr.mkey then return list, 0 end
    local k, best = tr.mkey, 0
    for _, hb in ipairs(list) do
        local lv = hb.keys[k] and 2 or ((hb.pre_set[k] or #hb.pre == 0) and 1 or 0)
        hb.fit = lv
        if lv > best then best = lv end
    end
    if best < 2 then
        -- the monster's own body has hit me in this very animation, and no recording has it: it
        -- strikes with an animation that was never recorded (its other hand) - the recordings of
        -- the other ones say nothing about this run
        for _, p in ipairs(mv.pts) do
            if p.mkey == k and p.src == "body" and p.n >= 2 then return NONE, 3 end
        end
    end
    if best == 0 or #list < 2 then return list, best end
    local out = {}
    for _, hb in ipairs(list) do
        if hb.fit == best then out[#out + 1] = hb end
    end
    return out, best
end

local function book_for(enum)
    local b = M.books[enum]
    if b then return b end
    -- rates: animation ("bank:id") -> the frames a second it usually plays at on this monster
    -- tele: kind of shell without a hitbox -> the strike it announces (see watch_shells)
    -- shots: animation -> the projectiles it has been seen to make (see note_shot)
    -- watched: animation -> how far (frame) its last plays went while projectiles were followed
    -- live: animation -> the stretches (frames) in which its attack hitboxes were seen live (row.watch_live)
    b = { monster = enum, moves = {}, rates = {}, tele = {}, shots = {}, watched = {}, live = {}, dirty = false,
        hb_dirty = false }
    local saved = util.load_json("moves_" .. enum .. ".json")
    if M.tap then M.tap.loaded("moves_" .. enum .. ".json", saved) end
    if type(saved) == "table" and type(saved.shots) == "table" then
        for key, list in pairs(saved.shots) do
            if type(key) == "string" and type(list) == "table" then
                local out = {}
                for _, sh in ipairs(list) do
                    if type(sh) == "table" and tonumber(sh.f) and type(sh.k) == "string" and #out < row.MAX_SHOTS then
                        out[#out + 1] = { f = tonumber(sh.f), k = sh.k, n = tonumber(sh.n) or 1, d = tonumber(sh.d),
                            p = sh.p == true or nil }
                    end
                end
                if #out > 0 then b.shots[key] = out end
            end
        end
    end
    if type(saved) == "table" and type(saved.live) == "table" then
        for key, list in pairs(saved.live) do
            if type(key) == "string" and type(list) == "table" then
                local out = {}
                for _, st in ipairs(list) do
                    local f1, f2 = type(st) == "table" and tonumber(st[1]) or nil, type(st) == "table" and tonumber(st[2]) or nil
                    if f1 and f2 and f2 >= f1 and #out < row.MAX_LIVE then out[#out + 1] = { f1, f2 } end
                end
                if #out > 0 then b.live[key] = out end
            end
        end
    end
    if type(saved) == "table" and type(saved.watched) == "table" then
        for key, list in pairs(saved.watched) do
            if type(key) == "string" and type(list) == "table" then
                local out = {}
                for _, f in ipairs(list) do
                    if tonumber(f) and #out < row.WATCH_KEEP then out[#out + 1] = tonumber(f) end
                end
                if #out > 0 then b.watched[key] = out end
            end
        end
    end
    if type(saved) == "table" and type(saved.tele) == "table" then
        for name, t in pairs(saved.tele) do
            if type(name) == "string" and type(t) == "table" and tonumber(t.d) and type(t.shapes) == "table" then
                local shapes = {}
                for _, sh in ipairs(t.shapes) do
                    if type(sh) == "table" and #sh == 4 and #shapes < MAX_TELE_SHAPES then
                        local copy = {}
                        for i = 1, #sh do copy[i] = tonumber(sh[i]) or 0 end
                        shapes[#shapes + 1] = copy
                    end
                end
                if #shapes > 0 then
                    b.tele[name] = { to = tostring(t.to), d = tonumber(t.d), dev = tonumber(t.dev) or 0,
                        n = tonumber(t.n) or 1, dur = tonumber(t.dur) or TELE_DUR, shapes = shapes }
                end
            end
        end
    end
    if type(saved) == "table" and type(saved.rates) == "table" then
        for k, v in pairs(saved.rates) do
            v = tonumber(v)
            if type(k) == "string" and v and v > 5 and v < 600 then b.rates[k] = v end
        end
    end
    if type(saved) == "table" and type(saved.moves) == "table" then
        local old = (tonumber(saved.version) or 1) < 2
        for key, mv in pairs(saved.moves) do
            if type(mv) == "table" then
                local pts = {}
                if type(mv.pts) == "table" then
                    for _, p in ipairs(mv.pts) do
                        if type(p) == "table" and type(p.t) == "number" then
                            local mkey = type(p.mkey) == "string" and type(p.mf) == "number" and p.mkey or nil
                            pts[#pts + 1] = { t = p.t, mkey = mkey, mf = mkey and p.mf or nil,
                                n = tonumber(p.n) or 1, dur = tonumber(p.dur),
                                src = (p.src == "body" or p.src == "shell") and p.src or nil,
                                kind = type(p.kind) == "string" and p.kind or nil,
                                seen = tonumber(p.seen), miss = tonumber(p.miss), fa = tonumber(p.fa),
                                unseen = p.unseen == true or nil }
                        end
                    end
                end
                if old then
                    pts = tidy_points(pts)
                    b.dirty = true
                end
                local nxt, ends = nil, 0
                if type(mv.next) == "table" then
                    nxt = {}
                    for k, e in pairs(mv.next) do
                        if type(e) == "table" and tonumber(e.n) and tonumber(e.d) then
                            local m = nil
                            if type(e.m) == "table" then
                                for mk, v in pairs(e.m) do
                                    if type(mk) == "string" and type(v) == "table" and tonumber(v.f) and tonumber(v.n) then
                                        m = m or {}
                                        m[mk] = { f = tonumber(v.f), n = tonumber(v.n), dev = tonumber(v.dev) or 0 }
                                    end
                                end
                            end
                            nxt[tostring(k)] = { n = tonumber(e.n), d = tonumber(e.d), dev = tonumber(e.dev), m = m }
                            ends = ends + tonumber(e.n)
                        end
                    end
                end
                -- recordings used to be kept in this file (in a form that is no use any more):
                -- write it anew without them
                if mv.hb ~= nil then b.dirty = true end
                local aim = nil
                if type(mv.aim) == "table" and tonumber(mv.aim.g) and tonumber(mv.aim.n) then
                    aim = { g = tonumber(mv.aim.g), n = tonumber(mv.aim.n) }
                end
                b.moves[tostring(key)] = {
                    name = type(mv.name) == "string" and mv.name or nil,
                    starts = tonumber(mv.starts) or 0,
                    pts = pts, next = nxt, ends = ends, aim = aim,
                    gk = tonumber(mv.gk), gb = tonumber(mv.gb),
                }
            end
        end
    end
    local boxes = util.load_json("hitboxes_" .. enum .. ".json")
    if M.tap then M.tap.loaded("hitboxes_" .. enum .. ".json", boxes) end
    if type(boxes) == "table" and tonumber(boxes.version) == RECORDING_VERSION and type(boxes.moves) == "table" then
        -- "2/14" and "2/14~2": two recordings of one move (it strikes with different animations).
        -- In the order of their names, which is the order they were saved in: pairs() goes through a
        -- table in an order that differs from one start of the game to the next, and which recording
        -- of a move comes first must not depend on that.
        local keys = {}
        for key in pairs(boxes.moves) do keys[#keys + 1] = tostring(key) end
        table.sort(keys)
        for _, key in ipairs(keys) do
            local raw = boxes.moves[key]
            local base = key:match("^(.-)~%d+$") or key
            local mv = b.moves[base]
            local hb = mv and read_recording(raw)
            if hb and #(mv.hbs or NONE) < MAX_VARIANTS then
                hb.rates = b.rates -- what each animation usually runs at on this monster
                mv.hbs = mv.hbs or {}
                mv.hbs[#mv.hbs + 1] = hb
                mv.hb = mv.hbs[1]
                -- (for files from before the count was kept per move: what the recordings say)
                mv.seed_k, mv.seed_b = (mv.seed_k or 0) + hb.ok, (mv.seed_b or 0) + hb.bad
            else
                b.hb_dirty = true
            end
        end
    end
    for _, mv in pairs(b.moves) do
        if mv.gk == nil and mv.gb == nil and mv.seed_k then mv.gk, mv.gb = mv.seed_k, mv.seed_b end
        mv.seed_k, mv.seed_b = nil, nil
    end
    -- what the recordings have of when hitboxes were live in which animation (see row.watch_live)
    for _, mv in pairs(b.moves) do
        for _, hb in ipairs(mv.hbs or NONE) do
            local run = nil
            for _, smp in ipairs(hb.samples) do
                if run and (smp.b ~= run.b or smp.mkey ~= run.key or not smp.mf or smp.mf < run.f2) then
                    row.note_live(b, run)
                    run = nil
                end
                if smp.mkey and smp.mf then
                    if run then
                        run.f2 = smp.mf
                    else
                        run = { key = smp.mkey, f1 = smp.mf, f2 = smp.mf, b = smp.b }
                    end
                end
            end
            if run then row.note_live(b, run) end
        end
    end
    M.books[enum] = b
    return b
end

-- Two files per monster: moves_<monster>.json (small, changes all the time)
-- and hitboxes_<monster>.json (big, written only when a recording changed).
local function moves_file(b)
    local out = {}
    for key, mv in pairs(b.moves) do
        out[key] = { name = mv.name, starts = mv.starts, pts = mv.pts, next = mv.next, ends = mv.ends,
            aim = mv.aim, gk = mv.gk, gb = mv.gb }
    end
    return { version = 2, monster = b.monster, moves = out, rates = next(b.rates) and b.rates or nil,
        tele = next(b.tele) and b.tele or nil, shots = next(b.shots) and b.shots or nil,
        watched = next(b.watched) and b.watched or nil, live = next(b.live) and b.live or nil }
end

local function hitboxes_file(b)
    local boxes = {}
    for key, mv in pairs(b.moves) do
        for v, hb in ipairs(mv.hbs or NONE) do
            local samples = {}
            for i, smp in ipairs(hb.samples) do
                samples[i] = { t = smp.t, mkey = smp.mkey, mf = smp.mf, ids = smp.ids, s = smp.s }
            end
            local bursts = {}
            for i, bu in ipairs(hb.bursts) do bursts[i] = { t = bu.t, dur = bu.dur, ax = bu.ax, az = bu.az } end
            boxes[v == 1 and key or (key .. "~" .. v)] = { n = hb.n, ok = hb.ok, bad = hb.bad, bursts = bursts,
                root = hb.root_s, samples = samples, pre = #hb.pre > 0 and table.concat(hb.pre, ",") or nil,
                mo = hb.mo_s }
        end
    end
    return { version = RECORDING_VERSION, monster = b.monster, moves = boxes }
end

local function save_book(b)
    if b.dirty then
        b.dirty = false
        util.save_json("moves_" .. b.monster .. ".json", moves_file(b), true)
    end
    if b.hb_dirty then
        b.hb_dirty = false
        util.save_json("hitboxes_" .. b.monster .. ".json", hitboxes_file(b), true)
    end
end

-- Everything the reader has learned so far, file by file, as it would be saved right now (the
-- fight recorder keeps it with a recording: a playback must have learned the very same).
function M.snapshot()
    local out = {}
    for _, b in pairs(M.books) do
        out["moves_" .. b.monster .. ".json"] = moves_file(b)
        out["hitboxes_" .. b.monster .. ".json"] = hitboxes_file(b)
    end
    for _, b in pairs(M.answers) do
        out["answers_" .. b.weapon .. ".json"] = { version = 1, weapon = b.weapon, acts = b.acts }
    end
    return out
end

function M.describe()
    local results = util.enum("app.Hit.RESULT")
    return {
        hooks = M.hooks,
        hook_error = M.hook_error,
        stats = M.stats,
        hit_results = results or "<enum not found>",
        reentries = M.reentries,
        events = M.events,
        hitbox = { disabled = hitbox.disabled, stats = hitbox.stats, recordings = M.stats.recordings },
        weapon = me.weapon,
        dodge_types = util.enum("app.HunterDef.DODGE_TYPE") or "<enum not found>",
        guard_reactions = util.enum("app.HunterDef.GUARD_REACTION") or "<enum not found>",
        hero_events = M.hero_events,
        hero_actions = M.hero_actions,
        pass_seen = M.pass_seen,
    }
end

function M.save_all()
    for _, b in pairs(M.books) do
        if b.dirty or b.hb_dirty then save_book(b) end
    end
    for _, b in pairs(M.answers) do
        if b.dirty then save_answers(b) end
    end
    if log_dirty then
        log_dirty = false
        util.save_json("moves_log.json", M.describe(), true)
    end
    if probe_dirty then
        probe_dirty = false
        util.save_json("probe_hits.json", M.probe, true)
    end
end

-- Forgets everything learned for the monster in focus (or all monsters).
function M.forget()
    if M.tap then M.tap.ctl("forget") end
    local enum = focus and focus.enum
    for name, b in pairs(M.books) do
        if enum == nil or name == enum then
            b.moves, b.tele, b.told, b.shots, b.watched, b.live, b.merged = {}, {}, nil, {}, {}, {}, nil
            b.dirty, b.hb_dirty = true, true
            save_book(b)
        end
    end
    for _, tr in ipairs(tracks) do
        if enum == nil or tr.enum == enum then tr.key, tr.move = nil, nil end
    end
    util.log("move reader: forgot the moves of " .. tostring(enum or "all monsters"))
end

------------------------------------------------------------------------
-- The hunter's own protective moves ("answers"), per weapon
-- (kept in answers_<weapon>.json)
--
-- An answer is one hunter action (a roll, Foresight Slash, the Iai counter
-- ...) for which the game was seen to start a no-hit time or to catch a hit:
--   from      which actions it was started from, with counts
--   begin_at  seconds after its start at which the no-hit time began
--   len       length of that no-hit time, when the game told us
--   ok_min / ok_max  earliest / latest moment at which it caught a hit
------------------------------------------------------------------------

local function answer_book(weapon)
    local b = M.answers[weapon]
    if b then return b end
    b = { weapon = weapon, acts = {}, dirty = false }
    local saved = util.load_json("answers_" .. weapon .. ".json")
    if M.tap then M.tap.loaded("answers_" .. weapon .. ".json", saved) end
    if type(saved) == "table" and type(saved.acts) == "table" then
        for key, a in pairs(saved.acts) do
            if type(a) == "table" then
                local from = {}
                if type(a.from) == "table" then
                    for k, n in pairs(a.from) do from[tostring(k)] = tonumber(n) or 1 end
                end
                b.acts[tostring(key)] = {
                    name = type(a.name) == "string" and a.name or nil,
                    kind = type(a.kind) == "string" and a.kind or nil,
                    uses = tonumber(a.uses) or 0, from = from,
                    begin_n = tonumber(a.begin_n) or 0, begin_at = tonumber(a.begin_at), len = tonumber(a.len),
                    ok_n = tonumber(a.ok_n) or 0, ok_min = tonumber(a.ok_min), ok_max = tonumber(a.ok_max),
                    -- catches the game itself announced (ok_* has the evaded hits of a roll in it, too)
                    catch_n = tonumber(a.catch_n) or 0, catch_max = tonumber(a.catch_max),
                }
            end
        end
    end
    M.answers[weapon] = b
    return b
end

function save_answers(b)
    b.dirty = false
    util.save_json("answers_" .. b.weapon .. ".json", { version = 1, weapon = b.weapon, acts = b.acts }, true)
end

-- From when to when (seconds after the move starts) the move protects.
-- Returns nil while nothing is known about it.
local function window_of(a)
    local s, e
    if a.begin_at then
        s = a.begin_at
        e = s + (a.len or ASSUMED_WINDOW)
    end
    if a.ok_n > 0 and a.ok_min and a.ok_max then
        local lo, hi = a.ok_min - 0.03, a.ok_max + 0.03
        if s and (a.len or a.ok_n < 5) then
            s, e = math.min(s, lo), math.max(e, hi)
        elseif s then -- no length from the game, but enough catches seen: they show it
            s, e = math.min(s, lo), hi
        else
            s, e = lo, math.max(hi, lo + 0.12)
        end
    end
    if not s then return nil end
    if s < 0 then s = 0 end
    if e < s + 0.05 then e = s + 0.05 end
    return s, e
end

-- Forgets what was learned about the hunter's own moves with this weapon.
function M.forget_answers()
    if M.tap then M.tap.ctl("forget_answers") end
    local weapon = me.weapon or "ANY"
    local b = answer_book(weapon)
    b.acts = {}
    save_answers(b)
    util.log("move reader: forgot my own moves with " .. weapon)
end

------------------------------------------------------------------------
-- Reading the game
------------------------------------------------------------------------

-- Field of a game object or of a struct value; nil when it cannot be read.
local function field(obj, name)
    if obj == nil then return nil end
    local ok, v = pcall(function() return obj:get_field(name) end)
    if ok and v ~= nil then return v end
    ok, v = pcall(function() return obj[name] end)
    if ok and type(v) ~= "function" then return v end
    return nil
end

-- Returns category, index of the current action and of the queued one.
local function read_ids(char)
    local ctrl = char:get_BaseActionController()
    if not ctrl then return nil end
    local cur = field(ctrl, "_CurrentActionID")
    local cat, idx = int(field(cur, "_Category")), int(field(cur, "_Index"))
    if not cat or not idx then return nil end
    local nxt = field(ctrl, "_NextActionID")
    return cat, idx, int(field(nxt, "_Category")), int(field(nxt, "_Index"))
end

-- "app.cEm0005_00ActTailSwing" -> "TailSwing"
local function tidy(name)
    local s = name:match("([^%.]+)$") or name
    s = s:gsub("^c(%u)", "%1")
    local t = s:gsub("^Em%d+[%d_]*", ""):gsub("^Wp%d+_?", "")
    if t ~= "" then s = t end
    t = s:gsub("^Action_?(%u)", "%1"):gsub("^Act_?(%u)", "%1")
    if t ~= "" then s = t end
    if #s > 36 then s = s:sub(1, 36) end
    return s
end

local function lookup_name(char, cat, idx)
    local ok, name = pcall(function()
        local holder = char:get_CharaParamHolder()
        local dict = field(holder:get_ActionDictionary(), "_ActionIDHolder")
        if dict:getActionCategory() ~= cat then return nil end
        local ids = field(field(dict, "_ActionID"), "_ActionIDArray"):get_DataArray()
        local ok_item, data = pcall(function() return ids:get_Item(idx) end)
        if not ok_item or data == nil then data = ids:get_element(idx) end
        return field(data, "_Class")
    end)
    if not ok or type(name) ~= "string" or name == "" then return nil end
    return tidy(name)
end

local function move_for(tr, key, cat, idx)
    local book = book_for(tr.enum)
    local mv = book.moves[key]
    if not mv then
        mv = { starts = 0, pts = {} }
        book.moves[key] = mv
    end
    if mv.name == nil and not name_tried[mv] then
        name_tried[mv] = true
        mv.name = lookup_name(tr.char, cat, idx)
    end
    return mv, book
end

-- Does the monster turn toward the hunter while it winds this move up? Two
-- runs are compared: the kept recording and the run that has just ended. If
-- the hunter stood somewhere else this time, how much of that difference did
-- the monster make up by turning? All of it: mv.aim.g = 1 (it tracks me).
-- None: g = 0 (it strikes where it strikes; where I stand decides the timing).
local function learn_aim(mv, old, rec, book)
    local ob, first = old.bursts[1], rec.samples[1]
    if not ob.ax or not first.h or #old.root == 0 or #rec.root == 0 then return end
    local hx, hz = first.h[1], first.h[3]
    if hx * hx + hz * hz < 2.25 then return end -- on top of the monster: no direction to speak of
    local _, _, ohx, ohz = root_at(old.root, ob.t)
    local _, _, nhx, nhz = root_at(rec.root, rec.bursts[1].t)
    local turn_old, turn_new = math.atan(ohx, ohz), math.atan(nhx, nhz)
    -- where the hunter was when the hitbox came on, against the way the monster faced when the move began
    local differ = wrap((math.atan(hx, hz) + turn_new) - (math.atan(ob.ax, ob.az) + turn_old))
    if math.abs(differ) < math.rad(20) then return end -- much the same as last time: nothing to learn
    local g = wrap(turn_new - turn_old) / differ
    if g < 0 then g = 0 elseif g > 1 then g = 1 end
    local aim = mv.aim
    if not aim then
        aim = { g = g, n = 0 }
        mv.aim = aim
    end
    aim.n = aim.n + 1
    aim.g = round(aim.g + (g - aim.g) / math.min(aim.n, 4), 3)
    book.dirty = true
end

-- How much of the way the monster is taken to turn toward the hunter while it
-- winds this move up: all of it, until comparing runs has shown often enough
-- that it does not. The values measured for moves that plainly follow the
-- hunter lie between 0.5 and 1 (the hunter moves while the monster turns):
-- taking those at their word aims the foretold attack past the hunter. A cue
-- for a hit that then goes past is the smaller harm than a cue that comes at
-- the last moment.
local function aim_gain(mv)
    local a = mv.aim
    if a and a.n >= AIM_SURE and a.g < AIM_NONE then return 0 end
    return 1
end

-- Keeps the hitbox recording of a move that has just ended - unless the one
-- we have is as good: a run that was cut short (the monster flinched) must
-- not replace a whole one. A recording that real hits have shown wrong goes.
local function store_recording(mv, rec, book)
    if #rec.samples == 0 or #rec.bursts == 0 then return end
    local on = 0
    for _, b in ipairs(rec.bursts) do on = on + b.dur end
    if on > 6 then return end -- not an attack: something that is simply on
    M.stats.recordings = M.stats.recordings + 1
    -- the recording of the same animation, if there is one: only that one can be compared with this run
    local vk = rec.samples[1].mkey or "?"
    local list = mv.hbs or {}
    local old, slot = nil, nil
    for i, h in ipairs(list) do
        if h.vk == vk then old, slot = h, i end
    end
    if old then learn_aim(mv, old, rec, book) end
    -- each animation of the run: when it began (s into the move), at which frame, frames per second
    -- ... and when it ended (where the next one began)
    local mo = {}
    local run = { mo = {}, mo_list = {}, rates = book.rates } -- this run, as far as off_of needs it
    for i, m in ipairs(rec.mo) do
        local rate = m.t1 - m.t0 >= 0.1 and (m.f1 - m.f0) / (m.t1 - m.t0) or 0
        if not m.loops and rate > 5 and rate < 600 then
            local after = rec.mo[i + 1]
            local e = { k = m.k, t0 = m.t0, f0 = m.f0, rate = rate, t1 = after and after.t0 or m.t1 }
            run.mo[m.k], run.mo_list[#run.mo_list + 1] = e, e
            mo[#mo + 1] = table.concat({ m.k, short(m.t0, 3), short(m.f0, 2), short(rate, 2), short(e.t1, 3) }, ",")
        end
    end
    local mo_s = #mo > 0 and table.concat(mo, ";") or nil
    -- Was this a usual run? The hits I took say when the strike usually comes; a run whose wind-up
    -- was cut short or drawn out has it elsewhere (seen 2026-12-22: a head attack recorded with a
    -- wind-up of 83 frames where 63 is usual - and because a longer run "shows more", it took the
    -- place of the recording that had foretold 50 hits).
    local off = off_of(mv, run)
    local unusual = off ~= nil and math.abs(off) > OFF_MAX
    if old and not (old.bad >= 2 and old.bad > old.ok) then
        local old_off = off_of(mv, old)
        local old_unusual = old_off ~= nil and math.abs(old_off) > OFF_MAX
        if unusual and not old_unusual then return end   -- an unusual run does not replace a usual one
        local more = on >= old.on + 0.05                 -- shows clearly more of the attack
        local again = old.n < 2 and on >= 0.8 * old.on   -- a second look, once
        -- a recording from before the animations of a run were kept cannot follow the wind-up by
        -- its animation (measured 2026-12-22: 51 of 64 were such, and the foretold time of every
        -- fourth hit jumped): the next whole run takes its place
        local upgrade = old.mo_s == nil and mo_s ~= nil and on >= 0.8 * old.on
        -- the recording of an unusual run goes as soon as a usual one comes along
        local repair = old_unusual and off ~= nil and not unusual and on >= 0.8 * old.on
        if not more and not again and not upgrade and not repair then return end
    end
    -- was the attack aimed at the hunter? If its hitboxes came close to where the hunter stood,
    -- where the hunter was for the monster at that moment is "where this move wants its victim"
    for _, b in ipairs(rec.bursts) do
        local near, at = nil, nil
        for _, smp in ipairs(rec.samples) do
            if smp.h and smp.t >= b.t - 0.02 and smp.t <= b.t + b.dur + 0.02 then
                at = at or smp.h
                for _, sh in ipairs(smp.shapes) do
                    local d = hitbox.distance(sh, smp.h[1], smp.h[2] + 0.9, smp.h[3])
                    if near == nil or d < near then near = d end
                end
            end
        end
        if near and near <= AIM_NEAR and at[1] * at[1] + at[3] * at[3] >= 2.25 then
            b.ax, b.az = round(at[1], 2), round(at[3], 2)
        end
    end
    -- this run was not aimed at me (I stood elsewhere), the recording it replaces was: where the
    -- move wants its victim is the same as before
    if old and #old.bursts == #rec.bursts then
        for i, b in ipairs(rec.bursts) do
            local ob = old.bursts[i]
            if not b.ax and ob.ax and math.abs(ob.t - b.t) < 0.3 then b.ax, b.az = ob.ax, ob.az end
        end
    end
    local samples = rec.samples
    if #samples > MAX_SAMPLES then -- thin out evenly
        local kept = {}
        for i = 1, MAX_SAMPLES do
            kept[i] = samples[1 + math.floor((i - 1) * (#samples - 1) / (MAX_SAMPLES - 1) + 0.5)]
        end
        samples = kept
    end
    for _, b in ipairs(rec.bursts) do
        b.t, b.dur = round(b.t, 3), round(b.dur, 3)
    end
    for _, smp in ipairs(samples) do
        smp.t, smp.mf = round(smp.t, 3), round(smp.mf, 2)
        smp.s = pack_shapes(smp.shapes)
        smp.shapes = unpack_numbers(smp.s, SHAPE_SIZES) -- exactly what a later session reads back
        smp.h = nil
    end
    local parts = {}
    for i, r in ipairs(rec.root) do
        parts[i] = table.concat({ short(r[1], 2), short(r[2], 2), short(r[3], 2), short(r[4], 3), short(r[5], 3),
            short(r[6]) }, ",")
    end
    local root_s = table.concat(parts, ";")
    local hb = { v = RECORDING_VERSION, n = (old and old.n or 0) + 1, ok = 0, bad = 0, bursts = rec.bursts,
        samples = samples, root = unpack_numbers(root_s, ROOT_SIZES), root_s = root_s, pre = {} }
    for i = 1, math.min(rec.pre_n or 0, #rec.motions) do
        if rec.motions[i] ~= vk then hb.pre[#hb.pre + 1] = rec.motions[i] end
    end
    hb.mo_s, hb.rates = mo_s, book.rates
    prepare_recording(hb)
    if not slot then
        slot = #list + 1
        if slot > MAX_VARIANTS then -- full: the one that real hits have borne out least goes
            slot = 1
            for i, h in ipairs(list) do
                if h.ok - h.bad < list[slot].ok - list[slot].bad then slot = i end
            end
        end
    end
    list[slot] = hb
    mv.hbs, mv.hb = list, hb
    book.hb_dirty = true
    M.stats.recordings_kept = M.stats.recordings_kept + 1
end

local function begin_action(tr, key, cat, idx, now)
    local mv, book = move_for(tr, key, cat, idx)
    local old = tr.move
    if old and tr.rec then store_recording(old, tr.rec, book) end
    tr.rec = { samples = {}, bursts = {}, root = {}, motions = {}, mo = {} }
    if old and tr.key then
        -- what followed the move that just ended, and after how long
        local dur = now - tr.t0
        old.next = old.next or {}
        local e = old.next[key]
        if not e then
            e = { n = 0, d = dur }
            old.next[key] = e
            old.nkeys = nil -- (see followers)
        end
        e.n = e.n + 1
        e.dev = (e.dev or 0) + (math.abs(dur - e.d) - (e.dev or 0)) / math.min(e.n, 8)
        e.d = e.d + (dur - e.d) / math.min(e.n, 8)
        old.ends = (old.ends or 0) + 1
        -- the same by the animation: which one was playing when the move ended, and at which frame.
        -- Seconds vary (an enraged monster is faster; a charge has a short and a long version, each
        -- with its own animation) where the frame of the animation does not.
        if tr.mkey and tr.frame then
            e.m = e.m or {}
            local m = e.m[tr.mkey]
            if not m then
                local count, weakest = 0, nil
                for mk, v in pairs(e.m) do
                    count = count + 1
                    -- (of two that are as weak, the one whose name comes first: not whichever pairs() gives first)
                    if weakest == nil or v.n < e.m[weakest].n or (v.n == e.m[weakest].n and mk < weakest) then
                        weakest = mk
                    end
                end
                if count >= LINK_MOTIONS then e.m[weakest] = nil end
                m = { f = tr.frame, n = 0, dev = 0 }
                e.m[tr.mkey] = m
            end
            m.n = m.n + 1
            local k = math.min(m.n, 8)
            m.dev = round(m.dev + (math.abs(tr.frame - m.f) - m.dev) / k, 2)
            m.f = round(m.f + (tr.frame - m.f) / k, 2)
        end
        tr.prev = { move = old, t0 = tr.t0 }
    end
    mv.starts = mv.starts + 1
    book.dirty = true
    tr.key, tr.move, tr.t0 = key, mv, now
    tr.bumped, tr.checked = {}, {}
    tr.prev_shells, tr.run_shells = tr.run_shells, nil -- (see ruled_out)
    M.stats.starts = M.stats.starts + 1
end

local function read_motion(tr, now)
    local ok, bank, mot, f = pcall(function()
        local motion = tr.char:get_MotionComponent()
        local layer = motion and motion:getLayer(0)
        if not layer then return nil end
        return layer:get_MotionBankID(), layer:get_MotionID(), layer:get_Frame()
    end)
    if not ok or type(f) ~= "number" or type(mot) ~= "number" then
        tr.mkey, tr.frame = nil, nil
        return
    end
    local mkey = tostring(int(bank) or 0) .. ":" .. tostring(int(mot))
    if tr.mkey == mkey then
        tr.mframes = (tr.mframes or 0) + 1
        if tr.frame and tr.last_t then
            local df, dt = f - tr.frame, now - tr.last_t
            if df > 0 and dt > 0 then
                -- How fast it plays: frames over time, summed over RATE_SPAN - not step by step, and
                -- not in its first steps. An animation that begins skips frames (4.8 frames in 0.011 s,
                -- then 2.7 in 0.02, 2026-12-27: 432 and 135 a second in a roar that runs at 71), and
                -- two updates may come a hundredth of a second apart. Taken step by step that made the
                -- speed 160 for a moment, and the roar's hit - a second away - half a second away:
                -- "NOW", for two updates, half a second early. (And no stretch counts for more than
                -- twice or less than half the speed so far.)
                if tr.mframes >= RATE_SKIP then
                    tr.r_df, tr.r_dt = (tr.r_df or 0) + df, (tr.r_dt or 0) + dt
                    if tr.r_dt >= RATE_SPAN then
                        local r = tr.r_df / tr.r_dt
                        if r > 5 and r < 600 then
                            r = math.max(tr.rate / 2, math.min(tr.rate * 2, r))
                            tr.rate = tr.rate + (r - tr.rate) * 0.5
                        end
                        tr.r_df, tr.r_dt = nil, nil
                    end
                end
            elseif df < 0 then
                tr.m_loop = true -- it started over: its frames say nothing about its speed
                tr.r_df, tr.r_dt = nil, nil
                row.note_play(tr, mkey, tr.frame)
            end
        end
    else
        -- Another animation. How fast one plays differs from animation to animation (54 to 87
        -- frames a second on one monster, measured 2026-12-22), so the speed measured in the one
        -- that just ended says nothing about this one: what it ran at is remembered per animation,
        -- and the new one starts from what it usually runs at.
        local book = book_for(tr.enum)
        row.note_play(tr, tr.mkey, tr.frame)
        if tr.mkey and tr.frame and tr.m_t0 and tr.last_t and not tr.m_loop then
            local dt, df = tr.last_t - tr.m_t0, tr.frame - tr.m_f0
            local r = (dt >= RATE_MIN_TIME and df > 0) and df / dt or 0
            if r > 5 and r < 600 then
                local old = book.rates[tr.mkey]
                book.rates[tr.mkey] = round(old and old + (r - old) * 0.3 or r, 2)
                book.dirty = true
            end
        end
        tr.mframes = 0
        tr.m_t0, tr.m_f0, tr.m_loop = now, f, nil
        tr.r_df, tr.r_dt = nil, nil
        if book.rates[mkey] then tr.rate = book.rates[mkey] end
    end
    tr.mkey, tr.frame, tr.last_t = mkey, f, now
end

-- In which frames of which animation attack hitboxes are live, by watching (book.live). The hit
-- table does not have it all: of two attack tracks in one animation the game's data hands out
-- the first (Uth Duna and Arkveld, 2026-12-27: one live update in twenty was in a stretch the
-- table did not have - and a learned hit there was ruled out for it); for the animations of some
-- banks there is nothing to ask for. What was seen live is as good: a stretch of the table and a
-- watched one are one list (row.ranges). run: { key = animation, f1, f2 = first and last frame }.
function row.note_live(book, run)
    local f1, f2 = math.floor(run.f1), math.ceil(run.f2)
    local list = book.live[run.key]
    if not list then
        list = {}
        book.live[run.key] = list
    end
    local hit = nil
    for _, st in ipairs(list) do
        if f1 <= st[2] + row.LIVE_TOL and f2 >= st[1] - row.LIVE_TOL then
            hit = st
            break
        end
    end
    if hit then
        if f1 >= hit[1] and f2 <= hit[2] then return end -- (known)
        hit[1], hit[2] = math.min(hit[1], f1), math.max(hit[2], f2)
        -- (grown into its neighbour: one stretch)
        table.sort(list, function(a, b) return a[1] < b[1] end)
        for i = #list, 2, -1 do
            if list[i][1] <= list[i - 1][2] + row.LIVE_TOL then
                list[i - 1][2] = math.max(list[i - 1][2], list[i][2])
                table.remove(list, i)
            end
        end
    elseif #list < row.MAX_LIVE then
        list[#list + 1] = { f1, f2 }
    else
        return
    end
    book.dirty, book.merged = true, nil
end

-- Once per game update per monster: are any of its attack hitboxes live right now?
function row.watch_live(tr, live)
    local run = tr.live_run
    if run and (not live or run.key ~= tr.mkey or not tr.frame or tr.frame < run.f2) then
        local book = M.books[tr.enum]
        if book then row.note_live(book, run) end
        run, tr.live_run = nil, nil
    end
    if live and tr.mkey and tr.frame then
        if run then
            run.f2 = tr.frame
        else
            tr.live_run = { key = tr.mkey, f1 = tr.frame, f2 = tr.frame }
        end
    end
end

-- The stretches in which animation `key` has attack hitboxes on ({ first frame, last frame }
-- each, in order): those of the hit table and those that were watched, as one list - or nil.
-- (While a timeline is being built: row.tab, row.book.)
function row.ranges(key)
    local tab, book = row.tab, row.book
    local a = tab and tab.anims[key] or nil
    local b = book and book.live[key] or nil
    if not b then return a end
    local c = book.merged
    if not c or c.tab ~= tab then
        c = { tab = tab, map = {} }
        book.merged = c
    end
    local m = c.map[key]
    if not m then
        local all = {}
        for _, r in ipairs(a or NONE) do all[#all + 1] = { r[1], r[2], r[3] } end
        for _, r in ipairs(b) do all[#all + 1] = { r[1], r[2] } end
        table.sort(all, function(x, y) return x[1] < y[1] end)
        m = {}
        for _, r in ipairs(all) do
            local last = m[#m]
            if last and r[1] <= last[2] then
                last[2] = math.max(last[2], r[2])
            else
                m[#m + 1] = r
            end
        end
        c.map[key] = m
    end
    return m
end

-- An animation of the monster has played as far as `frame` while its projectiles were being
-- followed (tr.shells: one of them has been seen in this fight): noted, for the last few plays
-- (book.watched). A learned projectile hit at a frame the animation has gone past twice and more
-- without ever making a projectile there was chance (see row.unshot).
function row.note_play(tr, key, frame)
    if not (M.use_shells and tr.shells and key and frame) then return end
    local book = M.books[tr.enum]
    if not book then return end
    local list = book.watched[key]
    if not list then
        list = {}
        book.watched[key] = list
    end
    list[#list + 1] = math.floor(frame + 0.5)
    if #list > row.WATCH_KEEP then table.remove(list, 1) end
    book.dirty = true
end

-- Has the animation of learned projectile hit `p` been watched past its frame often enough, and
-- does it make no projectile there? (The projectiles of an animation: book.shots. One that was
-- there a single time is the very lightning that happened to land in it - what an animation
-- makes, it makes every time.) Not said of a hit that came from something the watching does not
-- see (p.unseen: see learn).
function row.unshot(book, p)
    local plays = not p.unseen and book.watched[p.mkey] or nil
    if not plays then return false end
    local n = 0
    for _, f in ipairs(plays) do
        if f >= p.mf + row.SHOT_TOL then n = n + 1 end
    end
    if n < row.WATCH_MIN then return false end
    local rate = book.rates[p.mkey] or 60
    for _, sh in ipairs(book.shots[p.mkey] or NONE) do
        if not sh.p and sh.n >= 2 and p.mf >= sh.f - row.UNSHOT_TOL
            and p.mf <= sh.f + (sh.d or row.SHOT_DUR) * rate + row.UNSHOT_TOL then
            return false
        end
    end
    return true
end

-- Where the monster stands and which way it faces (for its own frame of reference).
local function read_frame(tr)
    local ok = pcall(function()
        local p, f = tr.char:get_Pos(), tr.char:get_AxisZ()
        local len = math.sqrt(f.x * f.x + f.z * f.z)
        if len < 1e-4 then error("no facing") end
        tr.px, tr.py, tr.pz, tr.fx, tr.fz = p.x, p.y, p.z, f.x / len, f.z / len
        tr.ax, tr.az = f.x, f.z -- the facing as the game gave it (for the fight recorder)
    end)
    if not ok then tr.px = nil end
end

-- World point -> the monster's frame: x to its right, y up from its feet, z ahead.
local function to_local(tr, x, y, z)
    local dx, dz = x - tr.px, z - tr.pz
    return dx * tr.fz - dz * tr.fx, y - tr.py, dx * tr.fx + dz * tr.fz
end

-- Adds to the recording of the running move: where the monster is (seen from
-- where the move began - attacks carry the monster forward and turn it), and
-- the hitboxes that are on in this frame.
local function watch_hitboxes(tr, now)
    if not M.use_hitbox or hitbox.disabled or not tr.px or not tr.rec then return end
    local rec, t = tr.rec, now - tr.t0
    if tr.mkey and tr.frame then
        local mo = rec.mo[#rec.mo]
        if rec.motions[#rec.motions] ~= tr.mkey then
            if #rec.motions < 8 then
                rec.motions[#rec.motions + 1] = tr.mkey -- the animations of this run, in order
                rec.mo[#rec.mo + 1] = { k = tr.mkey, t0 = t, f0 = tr.frame, t1 = t, f1 = tr.frame }
            end
        elseif mo and mo.k == tr.mkey then
            if tr.frame < mo.f1 then mo.loops = true end -- it started over: its frames say nothing
            mo.t1, mo.f1 = t, tr.frame
        end
    end
    if not rec.x0 then rec.x0, rec.y0, rec.z0, rec.fx0, rec.fz0 = tr.px, tr.py, tr.pz, tr.fx, tr.fz end
    local lastr = rec.root[#rec.root]
    if (not lastr or t - lastr[1] >= ROOT_GAP) and #rec.root < MAX_ROOT then
        local dx, dz = tr.px - rec.x0, tr.pz - rec.z0
        rec.root[#rec.root + 1] = { t, dx * rec.fz0 - dz * rec.fx0, dx * rec.fx0 + dz * rec.fz0,
            tr.fx * rec.fz0 - tr.fz * rec.fx0, tr.fx * rec.fx0 + tr.fz * rec.fz0, tr.py - rec.y0 }
    end
    if not tr.hb_list or now - tr.hb_list.at > 30 then tr.hb_list = hitbox.collect(tr.char) end
    if #tr.hb_list.sets == 0 then
        if M.tap then M.tap.shapes(tr, nil) end
        row.watch_live(tr, false)
        return
    end
    local shapes, ids = hitbox.active(tr.hb_list)
    if M.tap then M.tap.shapes(tr, shapes, ids) end
    row.watch_live(tr, #shapes > 0)
    if #shapes == 0 then return end
    local last, fresh = rec.bursts[#rec.bursts], true
    if last and t - (last.t + last.dur) <= BURST_JOIN then
        last.dur = t - last.t
        fresh = false
    else
        rec.bursts[#rec.bursts + 1] = { t = t, dur = 0 }
    end
    local prev = rec.samples[#rec.samples]
    if #rec.samples >= REC_BUFFER or (not fresh and prev and t - prev.t < SAMPLE_GAP) then return end
    local loc = {}
    for k = 1, math.min(#shapes, MAX_SHAPES) do
        local sh = shapes[k]
        local x, y, z = to_local(tr, sh[1], sh[2], sh[3])
        if sh[5] then
            local x2, y2, z2 = to_local(tr, sh[5], sh[6], sh[7])
            loc[k] = { x, y, z, sh[4], x2, y2, z2 }
        else
            loc[k] = { x, y, z, sh[4] }
        end
    end
    local h = nil
    if me.pos then
        local x, y, z = to_local(tr, me.pos.x, me.pos.y, me.pos.z)
        h = { x, y, z }
    end
    rec.pre_n = rec.pre_n or #rec.motions
    rec.samples[#rec.samples + 1] = { t = t, mkey = tr.mkey, mf = tr.frame, ids = ids, shapes = loc, h = h }
end

-- One watched monster, once per game update. Returns false when it is gone.
local function step_track(tr, now)
    local valid = tr.char:get_Valid()
    if valid == false then
        if M.tap then M.tap.track(tr, "gone") end
        return false
    end
    local cat, idx = read_ids(tr.char)
    if not cat then
        if M.tap then M.tap.track(tr, "blind") end
        warn_once("ids", "cannot read the monster's action id - tell Claude")
        return true
    end
    local key = cat .. "/" .. idx
    local flagged = entered[tr.addr]
    entered[tr.addr] = nil
    if key ~= tr.key then
        begin_action(tr, key, cat, idx, now)
    elseif flagged and now - tr.t0 > 0.25 then
        M.stats.reentries = M.stats.reentries + 1
        local name = tr.move and tr.move.name or key
        M.reentries[name] = (M.reentries[name] or 0) + 1
        begin_action(tr, key, cat, idx, now) -- the same move again
    end
    read_motion(tr, now)
    read_frame(tr)
    watch_hitboxes(tr, now)
    if M.tap then M.tap.track(tr, nil, flagged) end
    return true
end

local function refresh_roster(now)
    local list = enemy.characters()
    if M.tap then M.tap.roster(list) end
    local ppos = player.position()
    local seen = {}
    local new_tracks, best, best_d = {}, nil, nil
    by_obj = {}
    for _, c in ipairs(list) do
        local ok, addr = pcall(function() return c.char:get_address() end)
        if ok and type(addr) == "number" and not c.dead then
            local tr = by_char[addr]
            if not tr then
                tr = { addr = addr, char = c.char, enum = c.id_name, rate = 60, t0 = now, bumped = {} }
                local label = nil
                if M.label_of then
                    local okl, s = pcall(M.label_of, c.em_id)
                    if okl and type(s) == "string" then label = s end
                end
                tr.label = label or c.id_name
                by_char[addr] = tr
            end
            tr.angry = c.angry == true
            seen[addr] = true
            new_tracks[#new_tracks + 1] = tr
            pcall(function() by_obj[c.obj:get_address()] = tr end)
            local d = 0
            pcall(function()
                local p = c.info:get_Pos()
                d = (p.x - ppos.x) ^ 2 + (p.y - ppos.y) ^ 2 + (p.z - ppos.z) ^ 2
            end)
            if best == nil or d < best_d then best, best_d = tr, d end
        end
    end
    for addr in pairs(by_char) do
        if not seen[addr] then
            by_char[addr] = nil
            entered[addr] = nil
        end
    end
    tracks = new_tracks
    focus = best
end

local function hero_name(char, cat, idx)
    local ok, name = pcall(function()
        local act = char:get_BaseActionController():get_CurrentAction()
        return act:get_type_definition():get_name()
    end)
    if ok and type(name) == "string" and name ~= "" then return tidy(name) end
    return lookup_name(char, cat, idx)
end

local function track_player(now, frame)
    if frame % 30 == 0 or not me.addr then
        me.char, me.addr, me.obj = nil, nil, nil
        pcall(function()
            local ch = player.character()
            if ch then
                me.addr = ch:get_address()
                me.char = ch
            end
            local obj = player.game_object()
            if obj then me.obj = obj:get_address() end
        end)
        me.status, me.stamina, me.wt = nil, nil, nil
        pcall(function()
            local st = me.char:get_HunterStatus()
            me.status = st:get_address()
            me.stamina = st:get_field("_Stamina"):get_address()
        end)
        pcall(function()
            local wt = int(me.char:get_WeaponType())
            me.wt = wt
            if wt then
                local _, names = util.enum("app.WeaponDef.TYPE")
                me.weapon = (names and names[wt]) or ("WP" .. wt)
            end
        end)
    end
    if me.char then
        local ok, cat, idx = pcall(read_ids, me.char)
        if ok and cat then
            local key = cat .. "/" .. idx
            if key ~= me.key then
                me.prev, me.key, me.t0 = me.key, key, now
                me.seen, me.counted = {}, false
                local ck = tostring(me.weapon) .. ":" .. key
                if hero_names[ck] == nil then hero_names[ck] = hero_name(me.char, cat, idx) or false end
                me.name = hero_names[ck] or ("move " .. key)
                local seen = M.hero_actions[ck]
                if not seen then
                    seen = { name = me.name, n = 0 }
                    pcall(function()
                        local act = me.char:get_BaseActionController():get_CurrentAction()
                        seen.class = act:get_type_definition():get_full_name()
                    end)
                    M.hero_actions[ck] = seen
                    local class = seen.class
                    if type(class) == "string" and #M.research_types < 24 then
                        local low = class:lower()
                        for _, word in ipairs({ "guard", "slid", "just", "parry", "dodge", "step", "counter" }) do
                            if low:find(word, 1, true) then
                                M.research_types[#M.research_types + 1] = class
                                break
                            end
                        end
                    end
                    log_dirty = true
                end
                seen.n = seen.n + 1
            end
        end
    end
end

------------------------------------------------------------------------
-- Learning from hits on the hunter
------------------------------------------------------------------------

local function learn(tr, ev)
    local mv = tr.move
    if not mv then return false end
    -- a hitbox that stays on the hunter reports every frame: one hit that lasts
    local b = tr.burst
    if b and ev.t - b.last <= BURST_GAP then
        b.last = ev.t
        local d = ev.t - b.first
        if d > (b.p.dur or 0) and d < 4 then
            b.p.dur = d
            b.book.dirty = true
        end
        return false
    end
    local t_rel = ev.t - tr.t0
    local mkey, frame = tr.mkey, tr.frame
    if t_rel < EARLY and tr.prev and tr.prev.move then
        -- landed right at the change of moves: it belongs to the move before
        mv = tr.prev.move
        t_rel = ev.t - tr.prev.t0
        mkey, frame = nil, nil
    end
    if t_rel < 0 then t_rel = 0 end
    local found
    for _, p in ipairs(mv.pts) do
        local same
        if p.mkey and mkey then
            same = p.mkey == mkey and math.abs(p.mf - frame) <= TOL_FRAMES
        else
            same = math.abs(p.t - t_rel) <= TOL_SECONDS
        end
        if same then
            found = p
            break
        end
    end
    local book = book_for(tr.enum)
    local counted = false
    if found then
        if found.src == nil and ev.body ~= nil then -- a point from before hits were told apart
            found.src = ev.body and "body" or "shell"
            book.dirty = true
        end
        if not tr.bumped[found] then -- once per run of the move
            local k = math.min(found.n, 6)
            found.t = found.t + (t_rel - found.t) / (k + 1)
            if found.mkey and found.mkey == mkey then
                found.mf = found.mf + (frame - found.mf) / (k + 1)
            end
            found.n = found.n + 1
            counted = true
        end
    else
        found = { t = t_rel, mkey = mkey, mf = mkey and frame or nil, n = 1 }
        if ev.body ~= nil then found.src = ev.body and "body" or "shell" end
        if #mv.pts >= MAX_POINTS then
            local weakest = 1
            for i, q in ipairs(mv.pts) do
                if q.n < mv.pts[weakest].n then weakest = i end
            end
            mv.pts[weakest] = found
        else
            mv.pts[#mv.pts + 1] = found
        end
        counted = true
    end
    -- which kind of projectile it was, when the shell that hit is one that is being followed
    local hit_by = ev.shell and tr.shells and tr.shells.by[ev.shell] or nil
    if hit_by and found.kind ~= hit_by.name then
        found.kind = hit_by.name
        book.dirty = true
    end
    -- hit by a projectile while this monster's projectiles are followed, and it was none of
    -- those: there are projectiles the watching does not see - this hit is not judged by it
    if ev.body == false and tr.shells then found.unseen = (hit_by == nil) or nil end
    if found.miss then found.miss = nil end -- (it does come: see add_move_hits)
    if found.fa then found.fa = nil end
    tr.bumped[found] = true
    tr.burst = { p = found, first = ev.t, last = ev.t, book = book }
    if counted then
        book.dirty = true
        M.stats.learned = M.stats.learned + 1
    end
    return counted
end

local function set_feedback(text)
    M.feedback = { text = text, till = util.clock() + 2.5 }
end

-- The answer entry of the hunter's current action. With `create` it is made
-- when missing and this run of the action is counted (once).
local function current_answer(create)
    if not me.key then return nil end
    local book = answer_book(me.weapon or "ANY")
    local a = book.acts[me.key]
    if not a then
        if not create then return nil end
        a = { name = me.name, uses = 0, from = {}, begin_n = 0, ok_n = 0, catch_n = 0 }
        book.acts[me.key] = a
    end
    if create and not me.counted then
        me.counted = true
        a.uses = a.uses + 1
        if me.prev then a.from[me.prev] = (a.from[me.prev] or 0) + 1 end
        if a.name == nil then a.name = me.name end
        book.dirty = true
    end
    return a, book
end

-- Notes from the hooks on the hunter's own moves: a no-hit time began
-- ("dodge" / "nohit"), a hit was caught ("mikiri"), armour timers.
local function process_notes()
    if #notes == 0 then return end
    local list = notes
    notes = {}
    for _, ev in ipairs(list) do
        if M.tap then M.tap.note(ev) end
        local age = ev.t - me.t0
        if age < 0 then age = 0 end
        if ev.key == nil or ev.key == me.key then
            if ev.kind == "dodge" or ev.kind == "nohit" then
                local a, book = current_answer(true)
                if a and not me.seen.begin then
                    me.seen.begin = true
                    a.begin_n = a.begin_n + 1
                    local k = math.min(a.begin_n, 8)
                    a.begin_at = a.begin_at and (a.begin_at + (age - a.begin_at) / k) or age
                    a.kind = a.kind or "evade"
                    book.dirty = true
                end
                local v = ev.value
                if a and ev.kind == "nohit" and not me.seen.len and type(v) == "number" and v > 0.01 and v < 5 then
                    me.seen.len = true
                    a.len = a.len and (a.len + (v - a.len) / math.min(a.begin_n, 8)) or v
                    book.dirty = true
                end
            elseif ev.kind == "guard" then
                -- The game calls this for every hit, with the kind of guard that met it. Read in
                -- the user's game (2026-12-21): NONE 0, S 1, M 2, L 3, TECHNICAL 4, TECHNICAL_M 5,
                -- BLOCK 6, LASER 7, GUARD_POINT_S/M/L 8-10, WP06_POWER_GUARD_S/M/L 11-13.
                -- NONE / NONE = not guarded at all. TECHNICAL is taken to be the perfect guard
                -- (my reading of the name, to be confirmed with a guarding weapon).
                ev.none = (ev.value or 0) == 0 and (ev.value2 or 0) == 0
                local _, names = util.enum("app.HunterDef.GUARD_REACTION")
                local n1, n2 = names and names[ev.value], names and names[ev.value2]
                ev.label = tostring(n1 or ev.value) .. " / " .. tostring(n2 or ev.value2)
                local function perfect(name)
                    if type(name) ~= "string" then return false end
                    local up = name:upper()
                    return up:find("TECHNICAL", 1, true) or up:find("JUST", 1, true)
                        or up:find("PERFECT", 1, true) or up:find("PARRY", 1, true)
                end
                if (perfect(n1) or perfect(n2)) and not me.seen.guard_ok then
                    me.seen.guard_ok = true
                    local a, book = current_answer(true)
                    if a then
                        a.ok_n = a.ok_n + 1
                        a.ok_min = a.ok_min and math.min(a.ok_min, age) or age
                        a.ok_max = a.ok_max and math.max(a.ok_max, age) or age
                        a.kind = "guard"
                        book.dirty = true
                        set_feedback(string.format("OK   perfect guard, %.2f s after %s started", age, a.name or me.key))
                    end
                end
            elseif ev.kind == "mikiri" and not me.seen.mikiri then
                local a, book = current_answer(true)
                if a then
                    a.ok_n = a.ok_n + 1
                    a.ok_min = a.ok_min and math.min(a.ok_min, age) or age
                    a.ok_max = a.ok_max and math.max(a.ok_max, age) or age
                    a.catch_n = (a.catch_n or 0) + 1
                    a.catch_max = a.catch_max and math.max(a.catch_max, age) or age
                    if a.catch_n >= HEAL_CATCHES and a.ok_max > a.catch_max + HEAL_GAP then
                        util.log(string.format("move reader: %s was remembered to protect until %.2f s after its start, "
                            .. "but none of its last %d catches came later than %.2f s: taken back to that",
                            a.name or me.key, a.ok_max, a.catch_n, a.catch_max))
                        a.ok_max = a.catch_max
                    end
                    a.kind = "counter"
                    book.dirty = true
                    set_feedback(string.format("OK   %s caught the hit %.2f s after it started", a.name or me.key, age))
                end
            end
            if (ev.kind == "guard" and not ev.none) or (ev.kind ~= "guard" and not me.seen[ev.kind]) then
                me.seen[ev.kind] = true
                M.hero_events[#M.hero_events + 1] = {
                    kind = ev.kind, value = round(ev.value, 3), value2 = ev.value2, flag = ev.flag, label = ev.label,
                    weapon = me.weapon, action = me.key, name = me.name, prev = me.prev, age = round(age, 3),
                }
                if #M.hero_events > 120 then table.remove(M.hero_events, 1) end
                log_dirty = true
            end
        end
    end
end

-- A hit that did damage while one of the known answers was running:
-- tell whether that answer was started too late or too early.
local function judge_damage(ev)
    local a = current_answer(false)
    if not a then return end
    local s, e = window_of(a)
    if not s then return end
    local age = ev.t - me.t0
    local name = a.name or me.key
    if age < s then
        set_feedback(string.format("TOO LATE   %s: the hit came %.2f s before it protects", name, s - age))
    elseif age > e then
        set_feedback(string.format("TOO EARLY   %s: its protection ended %.2f s before the hit", name, age - e))
    end
end

-- The monster's own body has just hit (or touched) the hunter: did the
-- recording of the running move - made in an earlier run - say so for where
-- the hunter stands? Counted per recording (ok / bad: decides whether it is
-- trusted, and whether the next run replaces it) and in M.stats.geo.
local function check_recording(tr, ev, rec)
    local mv = tr.move
    local use = mv and fitting(mv, tr) or NONE
    if #use == 0 or not tr.px or not me.pos or ev.t - tr.t0 < EARLY then return end
    local x, y, z = to_local(tr, me.pos.x, me.pos.y, me.pos.z)
    local best, best_hb = nil, nil -- seconds from now to the nearest foretold hit (0: inside one)
    for _, hb in ipairs(use) do
        local found = geo_hits(hb, tr, ev.t - tr.t0, 0, { x, y, z }, ev.t, false, {}, 0.6, aim_gain(mv))
        for _, h in ipairs(found) do
            if not h.near then -- "passes close by" foretells nothing
                local off = (h.first <= 0.05 and h.last >= -0.1) and 0 or (h.first > 0 and h.first or h.last)
                if best == nil or math.abs(off) < math.abs(best) then best, best_hb = off, hb end
            end
        end
    end
    local g = M.stats.geo
    g.n = g.n + 1
    local right = best ~= nil and math.abs(best) <= GEO_TOL
    if right then
        g.ok, best_hb.ok, mv.gk = g.ok + 1, best_hb.ok + 1, (mv.gk or 0) + 1
    else
        mv.gb = (mv.gb or 0) + 1
        for _, hb in ipairs(use) do hb.bad = hb.bad + 1 end
        if best == nil then
            g.miss = g.miss + 1
        elseif best > 0 then
            g.late = g.late + 1 -- the recording has the hit later than it came
        else
            g.early = g.early + 1
        end
    end
    rec.geo = best and round(best, 2) or "miss"
    g.errs[#g.errs + 1] = string.format("%s %s", mv.name or tr.key, tostring(rec.geo))
    if #g.errs > 40 then table.remove(g.errs, 1) end
    local book = book_for(tr.enum)
    book.hb_dirty, book.dirty = true, true
end

local function process_hits()
    if #inbox == 0 then return end
    local list = inbox
    inbox = {}
    for _, ev in ipairs(list) do
        if ev.kind == "damage" then
            M.stats.damages = M.stats.damages + 1
        else
            M.stats.touches = M.stats.touches + 1
        end
        local tr = ev.owner and by_obj[ev.owner] or nil
        local guessed = false
        local own = ev.owner ~= nil and ev.owner == me.obj
        if M.tap then M.tap.hit(ev, tr, own) end
        if not tr and not own and #tracks == 1 then
            tr, guessed = tracks[1], true
            M.stats.guessed = M.stats.guessed + 1
        end
        local rec = {
            kind = ev.kind, result = ev.result, attack = ev.attack, guessed = guessed, own = own or nil,
            player = me.key, player_age = round(ev.t - me.t0, 3),
        }
        if ev.kind == "damage" or ev.result == RESULT_SUCCESS then me.hit_t = ev.t end
        if ev.kind == "touch" and ev.result == RESULT_PASS and tr and not own and me.key
            and ev.t - (me.hit_t or -10) > 1.0 then
            -- research: which of my moves let attacks pass at all, and when (slides, special steps...)
            local ck = tostring(me.weapon) .. ":" .. me.key
            local ps = M.pass_seen[ck]
            local age = ev.t - me.t0
            if not ps then
                ps = { name = me.name, n = 0, min = age, max = age }
                M.pass_seen[ck] = ps
            end
            if not me.seen.pass then
                me.seen.pass = true
                ps.n = ps.n + 1
            end
            if age < ps.min then ps.min = age end
            if age > ps.max then ps.max = age end
        end
        if ev.kind == "touch" and ev.result == RESULT_PASS and tr and not own and me.seen.begin
            and not me.seen.mikiri and not me.seen.guard_ok
            and ev.t - (me.hit_t or -10) > 1.0 then
            -- the attack reached the hunter during an evasive move and did nothing:
            -- that is how long the move protects. (Not once the move has caught or guarded an attack:
            -- what passes after that is no sign of the move's own timing.)
            local a, abook = current_answer(false)
            local age = ev.t - me.t0
            if a and age >= 0 and age < 2 then
                if not me.seen.evaded then
                    me.seen.evaded = true
                    a.ok_n = a.ok_n + 1
                end
                a.ok_min = a.ok_min and math.min(a.ok_min, age) or age
                a.ok_max = a.ok_max and math.max(a.ok_max, age) or age
                abook.dirty = true
            end
        end
        if tr and tr.key then
            rec.monster, rec.key = tr.enum, tr.key
            rec.name = tr.move and tr.move.name or nil
            rec.t = round(ev.t - tr.t0, 3)
            rec.motion, rec.frame = tr.mkey, round(tr.frame, 1)
            rec.rate = round(tr.rate, 1)
            -- once per hit, not once per frame of it
            local fresh = not (tr.burst and ev.t - tr.burst.last <= BURST_GAP)
            if fresh and ev.body and M.use_hitbox and not hitbox.disabled then check_recording(tr, ev, rec) end
            if ev.kind == "touch" then
                local ok_audit, err_audit = pcall(audit_touch, tr, ev.t)
                if ok_audit and fresh then ok_audit, err_audit = pcall(audit_hit, tr, ev, rec) end
                if not ok_audit then warn_once("audit hit", "the cue check failed: " .. tostring(err_audit)) end
            end
            rec.new = learn(tr, ev)
            if ev.kind == "damage" then judge_damage(ev) end
        else
            M.stats.unattributed = M.stats.unattributed + 1
        end
        local last = M.events[#M.events]
        if last and last.kind == rec.kind and last.result == rec.result and last.key == rec.key
            and last.attack == rec.attack and last.player == rec.player then
            last.times = (last.times or 1) + 1 -- the same hitbox, frame after frame
            last.t_last, last.player_age_last = rec.t, rec.player_age
        else
            M.events[#M.events + 1] = rec
            if #M.events > MAX_EVENTS then table.remove(M.events, 1) end
        end
        log_dirty = true
    end
end

------------------------------------------------------------------------
-- Hooks (installed the first time the reader is switched on)
------------------------------------------------------------------------

local function note_hit(kind, args)
    local ev = { kind = kind, t = util.clock() }
    local hit = sdk.to_managed_object(args[3])
    if hit then
        pcall(function()
            local owner = hit:call("getActualAttackOwner")
            if owner then ev.owner = owner:get_address() end
        end)
        pcall(function()
            local ai = hit:call("get_AttackIndex")
            local res, idx = int(field(ai, "_Resource")), int(field(ai, "_Index"))
            if res and idx then ev.attack = res .. "/" .. idx end
        end)
        -- was it one of the monster's own hitboxes (true) or something else, a projectile (false)?
        -- A touch also lets the hitbox reader check itself against a real hit.
        if M.use_hitbox then
            local okb, body = pcall(hitbox.note_touch, hit, kind == "touch")
            if okb then ev.body = body end
        end
        -- which projectile it was, if it was one that is being watched (ev.shell)
        pcall(shells.note_hit, hit, ev)
    end
    if #inbox < 64 then inbox[#inbox + 1] = ev end
    return ev
end

local function mine(args)
    return M.enabled and me.addr ~= nil and sdk.to_int64(args[2]) == me.addr
end

local function on_action_enter(args)
    if M.enabled then
        local a = sdk.to_int64(args[2])
        if by_char[a] then entered[a] = true end
    end
    return sdk.PreHookResult.CALL_ORIGINAL
end

local function on_touch(args)
    local ev = false
    local ok, err = pcall(function()
        if mine(args) then ev = note_hit("touch", args) end
    end)
    if not ok and not M.hook_error then M.hook_error = tostring(err) end
    if #pre_stack > 32 then pre_stack = {} end
    pre_stack[#pre_stack + 1] = ev
    return sdk.PreHookResult.CALL_ORIGINAL
end

local function on_touch_done(ret)
    local ev = table.remove(pre_stack)
    if ev then pcall(function() ev.result = sdk.to_int64(ret) & 0xFFFFFFFF end) end
    return ret
end

local function on_damage(args)
    local ok, err = pcall(function()
        if mine(args) then
            note_hit("damage", args)
            local hit = sdk.to_managed_object(args[3])
            if hit then
                pcall(function() probe("hit_damage_data", hit:call("get_DamageData"), 1) end)
                pcall(function() probe("hit_attack_data", hit:call("get_AttackData"), 1) end)
            end
        end
    end)
    if not ok and not M.hook_error then M.hook_error = tostring(err) end
    return sdk.PreHookResult.CALL_ORIGINAL
end

-- Is this call about the local hunter? owner: which object the method belongs to.
local function owned(args, owner)
    if not M.enabled then return false end
    local a = sdk.to_int64(args[2])
    if owner == "stamina" then return me.stamina ~= nil and a == me.stamina end
    if owner == "status" then return me.status ~= nil and a == me.status end
    return me.addr ~= nil and a == me.addr
end

-- Research: keeps a field-by-field copy of a damage object, a few per hunter action.
local function probe(kind, obj, depth)
    if obj == nil or #M.probe >= 60 or not me.key then return end
    local ck = kind .. ":" .. tostring(me.weapon) .. ":" .. me.key
    if (probe_per_action[ck] or 0) >= 3 then return end
    probe_per_action[ck] = (probe_per_action[ck] or 0) + 1
    M.probe[#M.probe + 1] = {
        kind = kind, weapon = me.weapon, action = me.key, name = me.name,
        age = round(util.clock() - me.t0, 3), data = util.describe(obj, depth),
    }
    probe_dirty = true
end

local function on_apply_damage(args)
    pcall(function()
        if owned(args, "status") then probe("damage_info", sdk.to_managed_object(args[3]), 2) end
    end)
    return sdk.PreHookResult.CALL_ORIGINAL
end

-- Hooks on the hunter's own moves. argtype tells how to read the arguments.
local function on_note(kind, argtype, owner)
    return function(args)
        local ok, err = pcall(function()
            if not owned(args, owner) then return end
            local ev = { kind = kind, t = util.clock() }
            if argtype == "float" then
                local okf, v = pcall(sdk.to_float, args[3])
                if okf and type(v) == "number" and v == v then ev.value = v end
            elseif argtype == "int" then
                ev.value = sdk.to_int64(args[3]) & 0xFFFFFFFF
            elseif argtype == "guard" then -- two reaction levels and a flag
                ev.value = sdk.to_int64(args[3]) & 0xFFFFFFFF
                ev.value2 = sdk.to_int64(args[4]) & 0xFFFFFFFF
                ev.flag = (sdk.to_int64(args[5]) & 1) == 1
            end
            local okk, cat, idx = pcall(read_ids, me.char)
            if okk and cat then ev.key = cat .. "/" .. idx end
            if #notes < 64 then notes[#notes + 1] = ev end
        end)
        if not ok and not M.hook_error then M.hook_error = tostring(err) end
        return sdk.PreHookResult.CALL_ORIGINAL
    end
end

local function hook(type_name, sig, pre, post)
    local ok, err = pcall(function()
        local td = sdk.find_type_definition(type_name)
        if not td then error("type not found: " .. type_name) end
        local m = td:get_method(sig)
        if not m then error("method not found: " .. sig) end
        sdk.hook(m, pre, post or function(ret) return ret end)
    end)
    return ok and "watching" or ("FAILED: " .. tostring(err))
end

function M.install_hooks()
    if M.hooks.installed then return end
    M.hooks.installed = true
    M.hooks.enter = hook("app.EnemyCharacter", "doBaseActionEnter(ace.ACTION_ID)", on_action_enter)
    M.hooks.touch = hook("app.HunterCharacter", "evHit_DamagePreProcess(app.HitInfo)", on_touch, on_touch_done)
    M.hooks.shell = hook("app.HunterCharacter", "evHit_ShellDamagePreProcess(app.HitInfo)", on_touch, on_touch_done)
    M.hooks.damage = hook("app.HunterCharacter", "evHit_Damage(app.HitInfo)", on_damage)
    -- the monster switching its attack hitboxes on (hitbox.lua)
    M.hooks.activate = hitbox.install_hooks()
    -- the hunter's own protective moves
    M.hooks.dodge = hook("app.HunterCharacter", "beginDodgeNoHit", on_note("dodge", "int"))
    M.hooks.nohit = hook("app.HunterCharacter", "startNoHitTimer", on_note("nohit", "float"))
    M.hooks.mikiri = hook("app.HunterCharacter", "doHitMikiri", on_note("mikiri"))
    M.hooks.hyper = hook("app.HunterCharacter", "startHyperArmorTimer", on_note("hyper", "float"))
    M.hooks.super = hook("app.HunterCharacter", "startSuperArmorTimer", on_note("super", "float"))
    -- research: guarding and sliding
    M.hooks.guard = hook("app.cHunterStamina", "useGuardStamina", on_note("guard", "guard", "stamina"))
    M.hooks.guard_stamina = hook("app.cHunterStamina", "requestUseStaminaGuard", on_note("guard_stamina", "float", "stamina"))
    M.hooks.slide_stamina = hook("app.cHunterStamina", "requestUseSlidingStamina", on_note("slide_stamina", nil, "stamina"))
    M.hooks.slide = hook("app.HunterCharacter", "activateSlidingControl", on_note("slide"))
    M.hooks.parry_rate = hook("app.cHunterStatus", "set_ParryDamageReduceRate", on_note("parry_rate", nil, "status"))
    M.hooks.apply = hook("app.cHunterStatus", "applyDamage", on_apply_damage)
    local parts = {}
    for _, k in ipairs(HOOK_KEYS) do parts[#parts + 1] = k .. "=" .. tostring(M.hooks[k]) end
    util.log("move reader hooks: " .. table.concat(parts, " "))
    parts = {}
    for _, k in ipairs(EXTRA_HOOK_KEYS) do parts[#parts + 1] = k .. "=" .. tostring(M.hooks[k]) end
    util.log("move reader research hooks: " .. table.concat(parts, " "))
    log_dirty = true
end

------------------------------------------------------------------------
-- Per game update
------------------------------------------------------------------------

function M.set_preset(index, lead_seconds)
    local p = M.PRESETS[index] or M.PRESETS[1]
    M.cue = p.cue
    M.lead = type(lead_seconds) == "number" and lead_seconds or p.lead
end

-- The rows of the timeline: the answers that fit the hunter's current state
-- first. Each row says from when to when (before the hit) to start the move.
local function build_lanes()
    local lanes = {}
    if M.auto and me.key then
        local book = answer_book(me.weapon or "ANY")
        local list = {}
        for key, a in pairs(book.acts) do
            local s, e = window_of(a)
            if s then
                list[#list + 1] = {
                    label = a.name or ("move " .. key), s = s, e = e, ok = a.ok_n, uses = a.uses,
                    here = key == me.key or (a.from[me.key] or 0) > 0, key = key,
                }
            end
        end
        table.sort(list, function(x, y)
            if x.here ~= y.here then return x.here end
            if (x.ok > 0) ~= (y.ok > 0) then return x.ok > 0 end
            if x.uses ~= y.uses then return x.uses > y.uses end
            if x.label ~= y.label then return x.label < y.label end
            return x.key < y.key
        end)
        for i = 1, math.min(#list, MAX_LANES) do
            local c = list[i]
            lanes[i] = { label = c.label, s = c.s, e = c.e, bright = c.here }
        end
    end
    if #lanes == 0 then -- nothing learned yet: the answer picked in the menu
        lanes[1] = { label = M.cue, s = math.max(0, M.lead - 0.05), e = M.lead + 0.05, bright = true }
    end
    return lanes
end

-- For one row: is "now" inside a moment to start the move, and if not, how
-- long until the next one begins.
function M.lane_state(lane, hits, now)
    local active, wait = false, nil
    for _, hit in ipairs(hits) do
        if not hit.info and not hit.loose and (hit.n >= 2 or M.show_single) then
            local hit_in = hit.at - now
            local a_in, b_in = hit_in - lane.e, hit_in - lane.s
            if a_in <= 0 and b_in >= 0 then
                active = true
            elseif a_in > 0 and (wait == nil or a_in < wait) then
                wait = a_in
            end
        end
    end
    return active, wait
end

-- The table of when this monster's animations can hit (hit_table.lua), or nil. Read once per
-- monster, when it is first asked for.
local function table_of(tr)
    local book = book_for(tr.enum)
    if book.table == nil then
        local ok, got = pcall(hit_table.load, tr.enum, M.tap)
        if not ok then warn_once("table", "cannot read the hit table: " .. tostring(got)) end
        book.table = ok and got or false
    end
    return book.table or nil
end

-- Has the reader itself seen what this animation of the move does: hitboxes recorded in it, or
-- a hit of the monster's body taken in it?
local function animation_known(mv, mkey)
    for _, hb in ipairs(mv.hbs or NONE) do
        if hb.keys[mkey] then return true end
    end
    for _, p in ipairs(mv.pts) do
        if p.mkey == mkey and p.src ~= "shell" then return true end
    end
    return false
end

-- What the game's own data says cannot be (hit_table.lua), for a mark `h` of the move that is
-- running on track `tr`. The monster's body hits only inside one of the stretches of the
-- animation that is playing: a mark of the body for a moment of this animation that is in none
-- of them is ruled out - in an animation without any, a monster that lies on the ground or
-- flinches, every one. A projectile that hits was made before it hit: a mark of a projectile for
-- a moment of this animation is ruled out when neither this run of the move nor the move before
-- it has had an animation that makes one. Nothing is said about a moment after the playing
-- animation (what follows is not known), or in an animation whose length is not known (a blend).
local function ruled_out(tr, tab, h, now)
    local len = tab.len[tr.mkey]
    if not len or h.any then return false end
    local frame = tr.frame + (h.at - now) * tr.rate -- the frame of the playing animation at that moment
    if frame > len then return false end
    if h.shell then
        if tr.run_shells or tr.prev_shells then return false end
        local first = tab.shells[tr.mkey]
        return not (first and first <= frame + TABLE_TOL)
    end
    for _, r in ipairs(row.ranges(tr.mkey) or NONE) do
        if frame <= r[2] + TABLE_TOL and frame + (h.dur or 0) * tr.rate >= r[1] - TABLE_TOL then return false end
    end
    return true
end

-- The kinds of shell with a hitbox that some shell without one announces (kind -> true;
-- see watch_shells).
local function told_kinds(book)
    local told = book.told
    if not told then
        told = {}
        for _, t in pairs(book.tele) do told[t.to] = true end
        book.told = told
    end
    return told
end

-- A hit point seen once in a move that ran many times is most likely chance.
local function worth_showing(mv, p)
    return p.n >= 2 or mv.starts <= 5
end

-- Do these hitbox shapes reach the hunter standing at (x, y, z) in the monster's frame?
-- 2: one is on the hunter; 1: one passes close by (within STICK); 0: neither.
local function reach_of(shapes, x, y, z)
    local near = false
    for _, sh in ipairs(shapes) do
        local d = math.min(hitbox.distance(sh, x, y + 0.5, z), hitbox.distance(sh, x, y + 1.3, z))
        if d <= HUNTER_RADIUS then return 2 end
        if d <= HUNTER_RADIUS + STICK then near = true end
    end
    return near and 1 or 0
end

-- A point given in the monster's frame at time t_from of a recording, as seen
-- from the monster's frame at time t_to (the monster moves and turns in between).
local function carry(root, t_from, t_to, x, y, z)
    if #root == 0 then return x, y, z end
    local ax, az, ahx, ahz, ay = root_at(root, t_from)
    local bx, bz, bhx, bhz, by = root_at(root, t_to)
    local wx = ax + x * ahz + z * ahx - bx
    local wz = az - x * ahx + z * ahz - bz
    return wx * bhz - wz * bhx, y - (by - ay), wx * bhx + wz * bhz
end

-- How much further the monster is taken to turn toward the hunter before the
-- hitboxes of burst b come on. While a monster winds an attack up it keeps
-- turning toward its victim; replaying the recorded turn from where the
-- monster faces now would aim the attack at where the hunter stood in the
-- RECORDED run. So: turn it (now, on the spot) until the hunter is, when the
-- burst begins, where the recorded hunter was. gain: how much of that this
-- move was seen to do (mv.aim.g; 1 while nothing is known).
--   started: the move is running (false: it is one that is expected to follow)
local function aim_turn(hb, b, e_rec, hl, gain, started)
    if not b.ax or gain < 0.15 or hl[1] * hl[1] + hl[3] * hl[3] < 2.25 then return 0 end
    if started and e_rec >= b.t - 0.05 then return 0 end -- it strikes already: it is where it is
    local want, c = math.atan(b.ax, b.az), 0
    for _ = 1, 2 do
        local cs, sn = math.cos(c), math.sin(c)
        local x, _, z = carry(hb.root, e_rec, b.t, hl[1] * cs - hl[3] * sn, 0, hl[1] * sn + hl[3] * cs)
        if x * x + z * z < 1 then break end
        c = c + wrap(math.atan(x, z) - want)
    end
    c = c * gain
    local lim = AIM_MAX + (hb.turn[b] or 0) -- a move that turned far in the recording can turn far
    if c > lim then c = lim elseif c < -lim then c = -lim end
    return c
end

-- Between two samples of a recording a hitbox can move metres: does it pass
-- over the hunter on the way?
--   a, b  : the shapes of the earlier and of the later sample (the same shapes, in the same order)
--   moved : how far each of them went
--   (x0, y0, z0) / (x1, y1, z1): where the hunter is for the monster at the two moments
-- Returns how far along the way (0 .. 1) a shape first is on the hunter, or nil.
local function sweeps_over(a, b, moved, x0, y0, z0, x1, y1, z1)
    local hd = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2 + (z1 - z0) ^ 2)
    local s, best = scratch, nil
    for i = 1, #b do
        local m = moved[i]
        local q = b[i]
        -- everywhere on its way the shape is within m of where it ends: too far from that, never mind
        if m > SWEEP_STEP and hitbox.distance(q, x1, y1 + 0.9, z1) <= m + hd + HUNTER_RADIUS + 0.4 then
            local p = a[i]
            local n = math.min(SWEEP_MAX, math.ceil(m / SWEEP_STEP))
            for j = 1, n - 1 do
                local k = j / n
                if best and k >= best then break end
                s[1], s[2], s[3] = p[1] + (q[1] - p[1]) * k, p[2] + (q[2] - p[2]) * k, p[3] + (q[3] - p[3]) * k
                s[4] = p[4] + (q[4] - p[4]) * k
                if q[5] then
                    s[5], s[6], s[7] = p[5] + (q[5] - p[5]) * k, p[6] + (q[6] - p[6]) * k, p[7] + (q[7] - p[7]) * k
                else
                    s[5] = nil
                end
                local x, y, z = x0 + (x1 - x0) * k, y0 + (y1 - y0) * k, z0 + (z1 - z0) * k
                if hitbox.distance(s, x, y + 0.5, z) <= HUNTER_RADIUS or hitbox.distance(s, x, y + 1.3, z) <= HUNTER_RADIUS then
                    best = k
                    break
                end
            end
        end
    end
    return best
end

-- Seconds from now until moment `t` of a recording, when "now" is its moment e_rec, the animation
-- that is playing runs `speed` times as fast as it did there, and it ended there at moment `cut`.
-- parts: the animations that came after it in the recording, each { t0 = when it began there,
-- k = how much longer (or shorter) it usually takes than it did in that run }.
local function ahead(t, e_rec, speed, cut, parts)
    if not cut or t <= cut then return (t - e_rec) / speed end
    local eta, at, k = math.max(0, cut - e_rec) / speed, cut, 1
    for _, p in ipairs(parts) do
        if p.t0 >= t then break end
        if p.t0 > at then eta, at = eta + (p.t0 - at) * k, p.t0 end
        k = p.k
    end
    return eta + (t - at) * k
end

-- When do the recorded hitboxes of a move come to where the hunter stands
-- (hl, in the monster's frame of right now)? The monster is taken to go on
-- from where it is the way it did in the recording (and to keep turning
-- toward the hunter until it strikes, see aim_turn). Adds one hit per stretch
-- of time in which a hitbox is on the hunter, and returns those it added.
--   back: how far into the past to look (s)
function geo_hits(hb, tr, elapsed, start_in, hl, now, chained, hits, back, gain)
    local root = hb.root
    local has_root = #root > 0
    -- which moment of the recording is "now", and how fast this run goes against the recorded one.
    -- By the animation where it is known (when it began in the recording, how fast it played):
    -- an enraged monster winds up faster, and going by the clock foretells its hit too late.
    -- The speed holds for the animation that is playing, not for the rest of the move: the first
    -- animation of a wind-up ran at 68 to 87 frames a second from run to run while the ones after
    -- it ran the same every time (measured 2026-12-22; carried over to the rest of the move it made
    -- the foretold time of every fourth hit jump). What comes after this animation (cut: where it
    -- ended in the recording) is taken to go at the speed each of those animations usually has.
    local e_rec, speed, mapped, cut, parts = elapsed - start_in, 1, false, nil, NONE
    if tr and tr.mkey and tr.frame then
        local m = hb.mo[tr.mkey]
        if m then
            e_rec, mapped, cut = m.t0 + (tr.frame - m.f0) / m.rate, true, m.t1
            speed = math.max(0.6, math.min(1.7, tr.rate / m.rate))
            if cut then
                if e_rec > cut then e_rec = cut end -- it runs on past where the recorded one ended
                local rates = book_for(tr.enum).rates
                parts = {}
                for _, o in ipairs(hb.mo_list) do
                    if o ~= m and o.t0 >= cut - 0.001 then
                        local usual = rates[o.k]
                        parts[#parts + 1] = { t0 = o.t0, k = usual and math.max(0.6, math.min(1.7, o.rate / usual)) or 1 }
                    end
                end
            end
        else
            for _, smp in ipairs(hb.samples) do
                if smp.mkey == tr.mkey then
                    e_rec, mapped = smp.t - (smp.mf - tr.frame) / tr.rate, true
                    break
                end
            end
        end
    end
    if e_rec < 0 then e_rec = 0 end
    local ax, az, ahx, ahz, ay = 0, 0, 0, 1, 0
    if has_root then ax, az, ahx, ahz, ay = root_at(root, e_rec) end
    local added, open = {}, nil
    local burst, qx, qz, turned = false, 0, 0, 0 -- the hunter seen from where the recorded move began, per burst
    local close = nil -- burst -> { first, last, t0, t1 }: a hitbox passes close by the hunter, none is on them
    -- a hitbox is on the hunter `eta` seconds from now, at time t of the recording
    local function mark(eta, t)
        if open and eta - open.last <= REACH_JOIN then
            open.dur, open.last, open.t1 = eta - open.first, eta, t
        else
            open = { at = now + eta, n = 2, dur = 0, chained = chained, reach = true,
                first = eta, last = eta, t0 = t, t1 = t, b = burst, turn = turned }
            hits[#hits + 1] = open
            added[#added + 1] = open
        end
    end
    local before, lx, ly, lz, leta = nil, 0, 0, 0, 0 -- the sample looked at last, and the hunter as it had them
    for _, smp in ipairs(hb.samples) do
        local eta
        if tr and smp.mkey and smp.mkey == tr.mkey and tr.frame then
            eta = (smp.mf - tr.frame) / tr.rate
        elseif mapped then
            eta = ahead(smp.t, e_rec, speed, cut, parts)
        else
            eta = start_in + usual_time(hb, smp.t) - elapsed
        end
        if eta > -back and eta < 10 then
            if smp.b ~= burst then
                burst = smp.b
                local x, z = hl[1], hl[3]
                local c = (burst and has_root) and aim_turn(hb, burst, e_rec, hl, gain, start_in <= 0) or 0
                turned = c
                if c ~= 0 then
                    local cs, sn = math.cos(c), math.sin(c)
                    x, z = hl[1] * cs - hl[3] * sn, hl[1] * sn + hl[3] * cs
                end
                qx, qz = ax + x * ahz + z * ahx, az - x * ahx + z * ahz
                before = nil
            end
            local x, y, z = qx, hl[2], qz
            if has_root then
                local bx, bz, bhx, bhz, by = root_at(root, smp.t)
                local wx, wz = qx - bx, qz - bz
                x, y, z = wx * bhz - wz * bhx, hl[2] - (by - ay), wx * bhx + wz * bhz
            end
            local dx, dy, dz = x - smp.bx, y + 0.9 - smp.by, z - smp.bz
            local d2 = dx * dx + dy * dy + dz * dz
            if smp.link and smp.link == before and eta > leta then -- on the way from the sample before
                local lim = smp.br + smp.far + 1.4 + math.abs(x - lx) + math.abs(z - lz)
                if d2 <= lim * lim then
                    local k = sweeps_over(before.shapes, smp.shapes, smp.moved, lx, ly, lz, x, y, z)
                    if k then mark(leta + (eta - leta) * k, before.t + (smp.t - before.t) * k) end
                end
            end
            local lim = smp.br + 1.4 + STICK
            if d2 <= lim * lim then
                local r = reach_of(smp.shapes, x, y, z)
                if r == 2 then
                    mark(eta, smp.t)
                elseif r == 1 and burst then
                    close = close or {}
                    local cl = close[burst]
                    if cl then
                        cl.last, cl.t1 = eta, smp.t
                    else
                        close[burst] = { first = eta, last = eta, t0 = smp.t, t1 = smp.t, turn = turned }
                    end
                end
            end
            before, lx, ly, lz, leta = smp, x, y, z, eta
        else
            before = nil
        end
    end
    if close then
        -- bursts in which no hitbox comes to the hunter, but one passes close by: "near" hits.
        -- Whoever asked decides what they are (see add_move_hits: a cue that is up stays up).
        for _, h in ipairs(added) do
            if h.b then close[h.b] = nil end
        end
        -- (in the order of the bursts, not in the order pairs() happens to give: see followers)
        for _, b in ipairs(hb.bursts) do
            local cl = close[b]
            if cl then
                local h = { at = now + cl.first, n = 2, dur = cl.last - cl.first, chained = chained, reach = true,
                    near = true, first = cl.first, last = cl.last, t0 = cl.t0, t1 = cl.t1, b = b, turn = cl.turn }
                hits[#hits + 1] = h
                added[#added + 1] = h
            end
        end
    end
    -- (the last value: seconds from now until a moment of the recording, for whoever asked)
    return added, e_rec, mapped and speed or nil, mapped and function(t) return ahead(t, e_rec, speed, cut, parts) end or nil
end

-- The projectiles animation `key` makes, as marks for the row of the game's data: those it has
-- been seen to make (book.shots: a bar as long as it lasted; one without a hitbox - it only
-- announces a strike - is no mark), and where nothing was seen yet, the frame at which the game's
-- own data has it make one (a thin line). Frame f of it is eta0 + (f - f0) / rate seconds away.
--   from: only what it makes from this frame on (nil: all of it)
function row.shot_marks(key, f0, rate, eta0, from, chained, hits, now)
    local shots = row.shots and row.shots[key] or NONE
    for _, sh in ipairs(shots) do
        if not sh.p and (not from or sh.f >= from) then
            local first, dur = eta0 + (sh.f - f0) / rate, sh.d or row.SHOT_DUR
            if first + dur > -0.15 and first < 10 then
                hits[#hits + 1] = { at = now + first, n = 2, dur = dur, shot = true, band = true, info = true,
                    chained = chained, id = sh }
            end
        end
    end
    local made = row.tab and row.tab.shells[key] or nil
    if made and made > 0 and (not from or made >= from) then
        for _, sh in ipairs(shots) do
            if math.abs(sh.f - made) <= row.TICK_TOL then return end -- (watched: that one)
        end
        local first = eta0 + (made - f0) / rate
        if first > -0.15 and first < 10 then
            hits[#hits + 1] = { at = now + first, n = 2, dur = 0, shot = true, tick = true, band = true, info = true,
                chained = chained }
        end
    end
end

-- The game's data for the animations of a move that are still to come. The recording of a move
-- has its animations in the order they played, with when each began and at which frame (the
-- reader's own table of the monster's moves): so the stretches in which an animation has attack
-- hitboxes on (the hit table), and the projectiles it makes, are known before it plays. They come
-- along the timeline like everything else and are drawn in the row of the game's data - nothing
-- more: no cue comes of them (the monster may do something else). The animation that is playing
-- has its own marks (add_table_hits). Asked for 2026-12-27: the row showed a stretch 0.16 s
-- before it began (it often begins with its animation), where the move had begun a second ago.
--   eta_of: seconds from now until a moment of the recording (see geo_hits), or nil
--   seen: the animations done already in this call of add_move_hits (two recordings of one move
--   share some). Returns it.
function row.marks_ahead(hb, tr, chained, elapsed, start_in, eta_of, hits, now, seen)
    local playing = (tr and not chained) and tr.mkey or nil
    local over = playing ~= nil and hb.mo[playing] ~= nil -- the animations before the one that plays are over
    for _, o in ipairs(hb.mo_list) do
        if o.k == playing then
            over = false
        elseif not over and not (seen and seen[o.k]) then
            local ranges = row.tab and row.ranges(o.k) or nil
            if ranges or (row.shots and row.shots[o.k]) or (row.tab and row.tab.shells[o.k]) then
                seen = seen or {}
                seen[o.k] = true
                -- when it begins, and how fast it usually plays
                local eta0 = eta_of and eta_of(o.t0) or (start_in + usual_time(hb, o.t0) - elapsed)
                local rate = hb.rates and hb.rates[o.k] or o.rate
                if eta0 > -0.05 then
                    for _, r in ipairs(ranges or NONE) do
                        if r[2] > o.f0 then
                            local first, last = eta0 + math.max(0, r[1] - o.f0) / rate, eta0 + (r[2] - o.f0) / rate
                            if first < 10 then
                                hits[#hits + 1] = { at = now + first, n = 2, dur = last - first, tab = true, band = true,
                                    info = true, ahead = true, chained = chained, id = r }
                            end
                        end
                    end
                    row.shot_marks(o.k, o.f0, rate, eta0, o.f0, chained, hits, now)
                end
            end
        end
    end
    return seen
end

-- The hits of one move, from its recording and from hits on the hunter.
--   tr       : the monster's track when the move is the one running now, else nil
--   elapsed  : seconds the move has been running (0 for a move still to come)
--   start_in : seconds until the move starts (0 for the running one)
--   hl       : where the hunter stands, in the monster's frame, or nil
--   weight   : how often the link to this move was seen (caps how sure a hit can be)
--
-- Who decides what: where the recording says a hitbox comes to the hunter,
-- that moment is the hit (it depends on where I stand). Where it says the
-- hitboxes do not reach me, a hit learned by being hit is still shown for as
-- long as the attack has not begun: a recording is one run of the move, and
-- until the monster strikes it may still turn toward me.
local function add_move_hits(mv, tr, elapsed, start_in, hl, weight, chained, hits, now, loose)
    local first_new = #hits + 1
    local use, level = NONE, 0
    if M.use_hitbox and not hitbox.disabled then use, level = fitting(mv, tr) end
    if level == 3 then
        for _, hb in ipairs(mv.hbs) do hb.fit = 0 end
    end
    local covered, begun, close, far = {}, {}, {}, #use > 0
    local gain = aim_gain(mv)
    local ahead_seen = nil
    for _, hb in ipairs(use) do
        local reach, e_rec, speed, eta_of = NONE, elapsed - start_in, nil, nil
        if hl then reach, e_rec, speed, eta_of = geo_hits(hb, tr, elapsed, start_in, hl, now, chained, hits, 0.15, gain) end
        if (row.tab or row.shots) and #hb.mo_list > 0 then
            ahead_seen = row.marks_ahead(hb, tr, chained, elapsed, start_in, eta_of, hits, now, ahead_seen)
        end
        -- A monster that rears up before it slams its body down has its hitboxes on from the
        -- rearing. Where I stand next to it the recording has them brush me then, a second before
        -- the slam - and as I move, deeper or not at all from one look to the next. In two fights
        -- (Uth Duna, 2026-12-26) nine such cues came, each a second early, none followed by a hit.
        -- What tells the brush from the strike is where I was hit: there, in all the fights, three
        -- times; at the slam, forty times. Such a mark is shown faintly.
        if #reach >= 2 then
            local function taken(h) -- how often I was hit by the monster's body around the moment of this mark
                local n = 0
                for _, p in ipairs(mv.pts) do
                    if p.src ~= "shell" then
                        local m = p.mkey and p.mf and hb.mo[p.mkey]
                        local pt = m and (m.t0 + (p.mf - m.f0) / m.rate) or p.t
                        if pt >= h.t0 - GRAZE_NEAR and pt <= h.t1 + GRAZE_NEAR then n = n + p.n end
                    end
                end
                return n
            end
            for i, h in ipairs(reach) do
                if h.b and not h.near then
                    local mine = nil
                    for j, o in ipairs(reach) do
                        if j ~= i and o.b == h.b and not o.near
                            and (o.first - h.last >= GRAZE_GAP or h.first - o.last >= GRAZE_GAP) then
                            mine = mine or taken(h)
                            local theirs = taken(o)
                            if theirs >= GRAZE_MIN and mine * GRAZE_SHARE < theirs then
                                h.graze = true
                                break
                            end
                        end
                    end
                end
            end
        end
        for _, h in ipairs(reach) do
            h.id, h.sp = h.b, speed
            if h.near and h.b then close[h.b] = true end
            if h.graze then
                h.info, h.n, h.reach = true, 1, nil -- it brushes me, the strike is another moment: a faint mark
            elseif not h.near then
                if h.b then stuck[h.b] = now end
            elseif not (stuck[h.b] and now - stuck[h.b] <= STICK_TIME) then
                h.info, h.n, h.reach = true, 1, nil -- passes close by: a faint mark
            end
            -- (else: a hitbox was on me a moment ago and one still passes close by - the cue stays
            -- for that moment, so that it does not come and go with every step I take)
        end
        for _, b in ipairs(hb.bursts) do
            local mine = false
            for _, h in ipairs(reach) do
                if h.b == b or (h.t1 >= b.t - 0.05 and h.t0 <= b.t + b.dur + 0.05) then
                    mine = true
                    if h.reach then covered[b] = true end
                end
            end
            begun[b] = start_in <= 0 and e_rec >= b.t - 0.05
            -- hitboxes that are on but do not come to where I stand: shown faintly, nothing more
            local eta = eta_of and eta_of(b.t) or (start_in + usual_time(hb, b.t) - elapsed)
            if not mine and eta + b.dur > -0.15 and eta < 10 then
                hits[#hits + 1] = { at = now + eta, n = 1, dur = b.dur, chained = chained, info = true, id = b }
            end
        end
        -- nowhere near anything the move ever did
        far = far and hl ~= nil and math.sqrt(hl[1] * hl[1] + hl[3] * hl[3]) > hb.range + hb.travel + 3
    end
    local others = level > 0 and #mv.hbs > #use -- the move has animations that are not the one playing
    -- recordings that real hits have shown wrong again and again (an arm that reaches for wherever
    -- I stand, a leap that lands on me at any distance) do not overrule the hits I took
    local doubt = (mv.gb or 0) >= GEO_DOUBT and (mv.gb or 0) * 2 > (mv.gk or 0)
    -- the kinds of projectile that are announced before they strike - once projectiles are
    -- being followed in this fight (else nothing would announce them)
    local told = (M.use_shells and focus and focus.shells) and told_kinds(book_for(focus.enum)) or NONE
    for _, p in ipairs(mv.pts) do
        local hide = not worth_showing(mv, p)
        if p.src == "shell" and M.use_shells then
            -- a projectile hit of a kind that is announced: the announcement is the mark (see watch_shells)
            if p.kind and told[p.kind] then hide = true end
            local ws = tr and not chained and tr.shells or nil
            if ws and not tr.checked[p] then
                -- its moment has passed in this run: was a projectile there?
                local eta0
                if p.mkey and p.mkey == tr.mkey and tr.frame then
                    eta0 = (p.mf - tr.frame) / tr.rate
                else
                    eta0 = start_in + p.t - elapsed
                end
                if eta0 <= -SHELL_WINDOW then
                    tr.checked[p] = true
                    if (ws.loose_t or -math.huge) >= now + eta0 - SHELL_WINDOW then
                        p.seen = (p.seen or 0) + 1
                    else
                        p.miss = (p.miss or 0) + 1
                    end
                    book_for(tr.enum).dirty = true
                end
            end
            -- no projectile was there when its moment came, again and again: it was chance
            if (p.miss or 0) >= SHELL_MISS and (p.miss or 0) > (p.seen or 0) then hide = true end
            -- it was up as a cue, its moment came and nothing touched me (see audit_close) - too
            -- often for the few times it has hit: once for a hit taken two or three times
            if (p.fa or 0) * WOLF_WEIGHT > p.n then hide = true end
            -- its animation was watched past that frame, twice and more, and never made a
            -- projectile there: the lightning that hit me then had been called by another move
            if not hide and p.mkey and row.book and row.unshot(row.book, p) then hide = true end
        end
        if not hide and others and p.mkey then
            -- a hit learned in the OTHER animation of this move (its left hand, say): not in this run
            local here, there = false, false
            for _, hb in ipairs(mv.hbs) do
                if hb.keys[p.mkey] or hb.pre_set[p.mkey] then
                    if hb.fit == level then here = true else there = true end
                end
            end
            hide = there and not here
        end
        if not hide then
            local body = p.src ~= "shell" -- a projectile is not in the recording
            if body and not doubt then
                for _, hb in ipairs(use) do
                    -- Where this hit is in the recording: by the frame of its animation. A recording
                    -- is one run, and the wind-up before the strike takes a different time on every
                    -- run (seen 2026-12-22: a head attack recorded with its strike 1.5 s in, where
                    -- the hits I took say 1.0 s - by the clock that hit was "not in the recording",
                    -- and its cue stayed up wherever I stood).
                    local m = p.mkey and p.mf and hb.mo[p.mkey]
                    local pt = m and (m.t0 + (p.mf - m.f0) / m.rate) or p.t
                    -- Does the recording, at the usual speed, have it when the hits I took came? If it
                    -- is of a run whose wind-up was drawn out, its own mark comes too late until the
                    -- strike begins: then the hit I took stays on the timeline beside it.
                    local agrees = not m or p.n < OFF_MIN_HITS or math.abs(usual_time(hb, pt) - p.t) <= OFF_MAX
                    for _, b in ipairs(hb.bursts) do
                        -- the recording has this hit: at its own time for where I stand (covered), or
                        -- - once the attack is under way - as one that does not come to me (begun).
                        -- Not when it says that a hitbox passes close by me: a recording is one run, and
                        -- at the edge of what it shows the next run reaches a little further (measured
                        -- 2026-12-22: three cues taken back 0.1 to 0.3 s before the whip's tip hit me,
                        -- where I stood within 0.6 m of the recorded hitboxes)
                        if pt >= b.t - 0.25 and pt <= b.t + b.dur + 0.25
                            and ((covered[b] and agrees) or (begun[b] and not close[b])) then
                            hide = true
                            break
                        end
                    end
                    if hide then break end
                end
            end
            if not hide then
                local eta
                if tr and p.mkey and p.mkey == tr.mkey and tr.frame then
                    eta = (p.mf - tr.frame) / tr.rate
                else
                    eta = start_in + p.t - elapsed
                end
                if eta > -0.3 - (p.dur or 0) and eta < 10 then
                    -- (any: a hit from before the body's hits and the projectiles' were told apart)
                    hits[#hits + 1] = { at = now + eta, n = math.min(p.n, weight), dur = p.dur, chained = chained,
                        info = (far and body) or nil, shell = (not body) or nil, id = p, any = (p.src == nil) or nil }
                end
            end
        end
    end
    for i = first_new, #hits do
        local h = hits[i]
        h.mv, h.loose = mv, loose
    end
    -- the running move, against the game's own data: what cannot be goes
    local tab = (tr and M.use_table and tr.mkey and tr.frame) and table_of(tr) or nil
    if tab then
        if tab.shells[tr.mkey] then tr.run_shells = true end
        for i = #hits, first_new, -1 do
            -- (what the game's data itself says is not ruled on)
            if not hits[i].tab and not hits[i].shot and ruled_out(tr, tab, hits[i], now) then
                table.remove(hits, i)
                M.stats.ruled_out = (M.stats.ruled_out or 0) + 1
            end
        end
    end
end

-- When does the move behind link `e` start? Returns the seconds until then
-- (0 when it is due), how much that varies from run to run (s), and by how
-- much it is overdue (s, negative while it is not).
--   tr: the monster's track when the move before the link is the one running now
local function link_wait(e, elapsed, tr)
    local left, spread = e.d - elapsed, e.n >= 3 and (e.dev or 0) or 0
    local m = tr and tr.mkey and tr.frame and e.m and e.m[tr.mkey]
    if m and m.n >= 2 then
        -- by the animation that is playing: right at any speed of the monster - where that is the
        -- steadier of the two (an animation that loops says nothing)
        local f_spread = m.dev / tr.rate
        if f_spread <= spread or f_spread <= 0.1 then left, spread = (m.f - tr.frame) / tr.rate, f_spread end
    end
    return math.max(0, left), spread, -left
end

-- The moves that were seen to follow `mv`, always in the same order. pairs() goes through a table
-- in an order that differs from one start of the game to the next; marks for the same moment are
-- looked at in the order they were made, so with pairs() the same fight could give another
-- timeline - and a recorded fight could not be played back to the same numbers.
local function followers(mv)
    local keys = mv.nkeys
    if not keys then
        keys = {}
        for k in pairs(mv.next) do keys[#keys + 1] = k end
        table.sort(keys)
        mv.nkeys = keys
    end
    return keys
end

-- Adds the hits of the moves that usually follow `mv`.
-- elapsed: how long `mv` has been running; start_in: seconds until it starts.
-- A follow-up whose start cannot be foretold (a charge that is held for a
-- different time on every run, or one that is overdue) is still put on the
-- timeline, as a "loose" mark: it says that the hit is coming, not when.
local function add_chain(book, mv, elapsed, start_in, prob, depth, hits, now, hl, on_path, tr, loose)
    if depth > CHAIN_DEPTH or not mv.next or (mv.ends or 0) < 1 then return nil end
    on_path = on_path or {}
    on_path[mv] = true -- a move never follows itself in one chain
    local best, best_p, best_loose = nil, 0, nil
    for _, nkey in ipairs(followers(mv)) do
        local e = mv.next[nkey]
        local p = prob * e.n / mv.ends
        local nmv = book.moves[nkey]
        if nmv and not on_path[nmv] and p >= CHAIN_MIN_PROB then
            local wait, spread, over = link_wait(e, elapsed, tr)
            local l = loose
            if spread > CHAIN_MAX_DEV or over > math.max(OVERDUE, 2 * spread) then
                l = math.max(l or 0, spread, 0.1)
            end
            local t_start = start_in + wait
            add_move_hits(nmv, nil, 0, t_start, hl, math.max(e.n, 1), true, hits, now, l)
            add_chain(book, nmv, 0, t_start, p, depth + 1, hits, now, hl, on_path, nil, l)
            if p > best_p then best, best_p, best_loose = nmv.name or ("move " .. nkey), p, l end
        end
    end
    on_path[mv] = nil
    return best, best_p, best_loose
end

------------------------------------------------------------------------
-- Projectiles, by where I stand
--
-- A projectile is a "shell": a game object of its own (shells.lua). What a
-- fight against Rey Dau showed (2026-12-26, 431 shells): none of them flies.
-- A bolt of lightning is a shell with a hitbox - a ball of 2 m that lasts
-- 0.3 s - and it is announced: about a second before it, a shell WITHOUT a
-- hitbox appears at the very place it will strike (155 of 200 strikes; the
-- place was the same to the centimetre, the delay 1.0 to 1.3 s depending on
-- the kind of announcing shell and steady within 0.1 s). And whether a
-- strike hits is a matter of where the hunter stands: of 156 bolts 3 hit,
-- with the hunter within 0.4 m of the ball, and none of those further away.
--
-- So: which kind of shell announces which strike, after how long and with
-- which hitboxes, is learned by watching (book.tele, kept with the moves).
-- A shell of such a kind that is live is a mark on the timeline - a cue when
-- its strike will be on the hunter, a faint one when it will not. And a
-- projectile hit that was learned by being hit (which says when, not where)
-- gives way: once it is known to be of a kind that is announced (the hit
-- notes which shell it was), it is not shown any more - the announcement
-- comes a second ahead and knows the place. A learned hit of a kind that is
-- not announced, or of a kind nobody knows, is shown as before.
--
-- The other thing that fight showed: of 75 cues for projectiles that stayed
-- up and nothing came, 68 were for a moment at which no projectile of the
-- monster was anywhere. A hit by a projectile is noted for the move that is
-- running when it lands - but lightning that was called a moment ago lands
-- during whatever comes next, a roar or the monster's own flinch. Such a
-- learned hit is chance. So every learned projectile hit is checked, once
-- per run of its move: when its moment has passed, was a projectile with a
-- hitbox live around it - one that nothing announced (an announced one has
-- its own mark)? If not, twice and more often than it was, the hit is not
-- shown any more (being hit there again brings it back).
--
-- A beam is not announced, or only a moment before; where it goes is not
-- known before it is there. Its learned hits stay cues as before.
------------------------------------------------------------------------

-- What an animation of the monster shoots, by watching: shell `e` has just appeared while the
-- monster's animation tr.mkey was at tr.frame. Kept per animation (book.shots: frame, kind, how
-- often, how long it lasts, p: it has no hitbox) for the row of the game's data.
function row.note_shot(book, tr, e)
    if not tr.mkey or not tr.frame then return nil end
    local list = book.shots[tr.mkey]
    if not list then
        list = {}
        book.shots[tr.mkey] = list
    end
    local found = nil
    for _, sh in ipairs(list) do
        if sh.k == e.name and math.abs(sh.f - tr.frame) <= row.SHOT_TOL then
            found = sh
            break
        end
    end
    if found then
        found.f = round(found.f + (tr.frame - found.f) / (math.min(found.n, 8) + 1), 1)
        found.n = found.n + 1
    else
        found = { f = round(tr.frame, 1), k = e.name, n = 1, p = e.marker or nil }
        if #list < row.MAX_SHOTS then
            list[#list + 1] = found
        else
            local weakest = 1 -- (of those seen as rarely, the one noted first)
            for i, sh in ipairs(list) do
                if sh.n < list[weakest].n then weakest = i end
            end
            list[weakest] = found
        end
    end
    book.dirty = true
    return found
end

-- Once per game update: the shells of the watched monsters that are live now (shells.take).
local function watch_shells(live, now)
    for _, sh in ipairs(live) do
        local tr, first = sh.tr, sh.shapes[1]
        if tr and not sh.own and first then
            local ws = tr.shells
            if not ws then
                ws = { by = {}, list = {}, kind_t = {} }
                tr.shells = ws
            end
            local e = ws.by[sh.id]
            -- (when a projectile of this kind was last live with a hitbox, and when one was last at me)
            if sh.sets ~= "p" then
                ws.kind_t[tostring(sh.name)] = now
                local pos = me.pos
                for _, s in ipairs(pos and sh.shapes or NONE) do
                    if math.min(hitbox.distance(s, pos.x, pos.y + 0.5, pos.z), hitbox.distance(s, pos.x, pos.y + 1.3, pos.z))
                        <= HUNTER_RADIUS + WOLF_NEAR then
                        ws.near_t = now
                        break
                    end
                end
            end
            if e then
                e.last = now
                -- A projectile that outlives the animation that made it is live in the next one, from
                -- its start: noted for that one too (a beam fired at the end of one animation hits
                -- me in the first frames of the next).
                if e.shot and not e.marker and tr.mkey and e.anim ~= tr.mkey then
                    e.anim, e.shot2, e.shot2_t = tr.mkey, row.note_shot(book_for(tr.enum), tr, e), now
                end
            else
                -- (where it is: of a shell without a hitbox the place itself, else its first hitbox)
                e = { id = sh.id, name = tostring(sh.name), first = now, last = now, marker = sh.sets == "p",
                    x = first[1], y = first[2], z = first[3] }
                ws.by[sh.id] = e
                ws.list[#ws.list + 1] = e
                e.shot, e.anim = row.note_shot(book_for(tr.enum), tr, e), tr.mkey
                if not e.marker then
                    -- a hitbox. Was it announced: by a shell without one that appeared a moment ago
                    -- at this very place?
                    local best, near = nil, TELE_PLACE
                    for _, m in ipairs(ws.list) do
                        if m.marker and not m.struck and now - m.first <= TELE_AGE then
                            local d = math.sqrt((m.x - e.x) ^ 2 + (m.y - e.y) ^ 2 + (m.z - e.z) ^ 2)
                            if d <= near then best, near = m, d end
                        end
                    end
                    -- (a beam - a capsule - starts at such a place too, but points another way and grows
                    -- as it goes: where it will be is not known from the place. And a shell that comes
                    -- with its strike announces nothing.)
                    local ball = true
                    for _, s in ipairs(sh.shapes) do
                        if s[5] then ball = false end
                    end
                    if best and ball and now - best.first >= TELE_LEAD then
                        best.struck, e.by = true, best
                        local book = book_for(tr.enum)
                        local t, delay = book.tele[best.name], now - best.first
                        if not t or t.to ~= e.name then -- (another strike than before: the newer one counts)
                            t = { to = e.name, d = delay, dev = 0, n = 0, dur = TELE_DUR }
                            book.tele[best.name] = t
                        end
                        t.n = t.n + 1
                        local k = math.min(t.n, 8)
                        t.dev = round(t.dev + (math.abs(delay - t.d) - t.dev) / k, 3)
                        t.d = round(t.d + (delay - t.d) / k, 3)
                        -- its hitboxes, seen from the place that announced it
                        local shapes = {}
                        for i = 1, math.min(#sh.shapes, MAX_TELE_SHAPES) do
                            local s = sh.shapes[i]
                            shapes[i] = { round(s[1] - best.x, 2), round(s[2] - best.y, 2), round(s[3] - best.z, 2), round(s[4], 2) }
                        end
                        t.shapes = shapes
                        book.dirty, book.told = true, nil
                    end
                end
            end
        end
    end
    -- those that are gone. A shell without a hitbox is kept for a while after it has gone: its
    -- strike may come a little later than it goes.
    for _, tr in ipairs(tracks) do
        local ws = tr.shells
        if ws then
            for i = #ws.list, 1, -1 do
                local e = ws.list[i]
                -- (when a projectile with a hitbox that nothing announced was last live)
                if not e.marker and not e.by and e.last == now then ws.loose_t = now end
                local gone
                if e.marker then gone = now - e.first > TELE_AGE else gone = now - e.last > TELE_GONE end
                if gone then
                    if e.shot and not e.marker then -- how long a projectile of this animation lasts
                        local sh, d = e.shot, e.last - e.first
                        sh.d = round(sh.d and (sh.d + (d - sh.d) / math.min(sh.n, 8)) or d, 2)
                        sh = e.shot2 -- (and how long it goes on in the animation after that one)
                        if sh then
                            d = e.last - e.shot2_t
                            sh.d = round(sh.d and (sh.d + (d - sh.d) / math.min(sh.n, 8)) or d, 2)
                        end
                    end
                    if e.by then -- an announced strike has ended: how long it lasted
                        local t = book_for(tr.enum).tele[e.by.name]
                        if t and t.to == e.name then
                            t.dur = round(t.dur + ((e.last - e.first) - t.dur) / math.min(t.n, 8), 3)
                        end
                    end
                    ws.by[e.id] = nil
                    table.remove(ws.list, i)
                end
            end
        end
    end
end

-- The strikes that are announced right now for the monster of track `tr`: for each when it
-- comes (eta, seconds from now), how long it lasts, and whether it will be on the hunter (on).
local function announced(tr, now)
    local ws = tr and tr.shells
    if not M.use_shells or not ws or not me.pos then return NONE end
    local tele, out = book_for(tr.enum).tele, nil
    local hx, hy, hz = me.pos.x, me.pos.y, me.pos.z
    for _, e in ipairs(ws.list) do
        local t = e.marker and not e.struck and tele[e.name] or nil
        if t then
            local eta = e.first + t.d - now
            if eta > -0.3 - t.dur and eta < 10 then
                -- its hitboxes (balls), where they will be: around the place that announces it
                local shapes = {}
                for i, s in ipairs(t.shapes) do shapes[i] = { s[1] + e.x, s[2] + e.y, s[3] + e.z, s[4] } end
                out = out or {}
                out[#out + 1] = { eta = eta, dur = t.dur, on = reach_of(shapes, hx, hy, hz) >= M.TELE_ON, e = e }
            end
        end
    end
    return out or NONE
end

-- The table of monster `enum` has just been made (hit_table.step): it is read again when it is
-- next needed.
function M.table_ready(enum)
    if M.tap then M.tap.ctl("table " .. tostring(enum)) end
    local book = M.books[enum]
    if book then book.table = nil end
end

-- Hits the game itself tells of: the animation that is playing switches attack hitboxes on from
-- one of its frames to another, and that is known from its first frame on - for an animation
-- the reader has never seen as well as for one it has.
--
-- The table does not know where the hitbox goes. So it only fills gaps. In an animation the
-- reader has seen for itself (a recording knows where the hitboxes go, a hit that was taken
-- where it lands) it is no cue: its stretch is only drawn, as a band over the timeline, to be
-- compared with what was learned. It is no cue either for a stretch of time the timeline already
-- has a cue for. Far away from the monster its mark is a faint one.
local function add_table_hits(tr, mv, hl, hits, now)
    if not M.use_table or not tr.mkey or not tr.frame then return false end
    local tab = table_of(tr)
    local ranges = tab and row.ranges(tr.mkey)
    if not ranges then return false end
    local seen = animation_known(mv, tr.mkey)
    local known, added = #hits, false
    local far = hl ~= nil and math.sqrt(hl[1] * hl[1] + hl[3] * hl[3]) > M.TABLE_REACH
    for _, r in ipairs(ranges) do
        local first, last = (r[1] - tr.frame) / tr.rate, (r[2] - tr.frame) / tr.rate
        if seen then
            if last > -0.15 and first < 10 then
                hits[#hits + 1] = { at = now + first, n = 2, dur = last - first, tab = true, band = true, info = true,
                    id = r, mv = mv }
            end
        elseif last > -0.15 and first < 10 then
            local covered = false
            for i = 1, known do
                local h = hits[i]
                local t = h.at - now
                if not h.loose and not h.info and (h.n >= 2 or M.show_single)
                    and t <= last + TABLE_JOIN and t + (h.dur or 0) >= first - TABLE_JOIN then
                    covered = true
                    break
                end
            end
            if not covered then
                hits[#hits + 1] = { at = now + first, n = 2, dur = last - first, tab = true, id = r, mv = mv,
                    info = far or nil }
                added = true
            end
        end
    end
    return added
end

local function build_view(now)
    local tr = focus
    if not tr or not tr.key or not tr.move then
        M.view = nil
        return
    end
    local mv = tr.move
    local elapsed = now - tr.t0
    local hl = nil
    if tr.px and me.pos then
        local x, y, z = to_local(tr, me.pos.x, me.pos.y, me.pos.z)
        hl = { x, y, z }
    end
    local hits = {}
    local strikes = announced(tr, now)
    row.book = book_for(tr.enum)
    row.tab = (M.use_table and tr.mkey) and table_of(tr) or nil
    row.shots = row.tab and row.book.shots or nil
    add_move_hits(mv, tr, elapsed, 0, hl, 99, false, hits, now)
    for _, a in ipairs(strikes) do
        hits[#hits + 1] = { at = now + a.eta, n = 2, dur = a.dur, shell = true, id = a.e, mv = mv, info = (not a.on) or nil }
    end
    -- for the moves that follow: where I will be for the monster once the running move has carried it along
    local hl_next = hl
    local hb = M.use_hitbox and not hitbox.disabled and fitting(mv, tr)[1] or nil
    if hl and hb and #hb.root > 0 then
        local x, y, z = carry(hb.root, elapsed, hb.root[#hb.root][1], hl[1], hl[2], hl[3])
        hl_next = { x, y, z }
    end
    local next_name, next_p, next_loose = add_chain(book_for(tr.enum), mv, elapsed, 0, 1, 1, hits, now, hl_next, nil, tr)
    local from_table = add_table_hits(tr, mv, hl, hits, now)
    -- (the projectiles of the animation that plays, in the row of the game's data)
    if row.tab and tr.mkey and tr.frame then
        local n0 = #hits
        row.shot_marks(tr.mkey, tr.frame, tr.rate, 0, nil, false, hits, now)
        for i = n0 + 1, #hits do hits[i].mv = mv end
    end
    -- the row of the game's own data on the screen (see draw): what is known about the animation
    -- that plays - "on": it switches attack hitboxes on; "none": it does not; "unknown"
    local tab = row.tab
    local table_row = tab and ((row.ranges(tr.mkey) and "on") or (tab.len[tr.mkey] and "none") or "unknown") or nil
    row.tab, row.shots, row.book = nil, nil, nil
    table.sort(hits, function(a, b) return a.at < b.at end)
    M.view = {
        monster = tr.label, name = mv.name or ("move " .. tr.key), key = tr.key,
        known = #hits > 0 or #mv.pts > 0, starts = mv.starts, hits = hits,
        next_name = next_name and string.format("%s (%d%%%s)", next_name, math.floor(next_p * 100 + 0.5),
            next_loose and ", when varies" or "") or nil,
        angry = tr.angry,
        from_table = from_table or nil,
        table_row = table_row,
        lanes = build_lanes(),
    }
end

------------------------------------------------------------------------
-- The cue check
--
-- Whether a cue comes early enough cannot be judged by feel once the monster
-- is known by heart, so the reader measures it. Every mark on the timeline
-- is followed from look to look (matched by the moment it foretells): since
-- when it has been up as a cue (and not as a faint "does not reach me"
-- mark). When the hunter is really touched, the mark for that moment says
-- how long before the hit the cue was there to see. A cue that stays up to
-- its moment while nothing comes is a false alarm.
------------------------------------------------------------------------

local function audit_log(c, entry, list, max)
    list = list or c.log
    list[#list + 1] = entry
    if #list > (max or AUDIT_LOG) then table.remove(list, 1) end
    log_dirty = true
end

local function audit_move(c, name)
    local m = c.moves[name]
    if not m then
        m = { n = 0, early = 0, late = 0, fast = 0, none = 0, false_alarm = 0, lead = 0 }
        c.moves[name] = m
    end
    return m
end

-- A learned projectile hit told me to act (its cue was up within WOLF_LEAD of its moment - whether
-- it stayed up to the end or was taken back with the move), and nothing touched me: it cried
-- wolf, and loses trust (see add_move_hits). Not when a hitbox of one of the monster's
-- projectiles was at me at that moment (it may have gone through me: after a hit that hurt
-- nothing can touch me for a while), and not when a projectile of its kind was there, wherever:
-- then it was real, and passed me by.
local function audit_wolf(e, down)
    local p = e.shell and type(e.id) == "table" and e.id.src == "shell" and e.id or nil
    if not p or not audit.tr then return end
    local ws = audit.tr.shells
    if ws then
        if ws.near_t and ws.near_t >= e.at - SHELL_WINDOW then return end
        local there = p.kind and ws.kind_t[p.kind] or nil
        if there and there >= e.at - SHELL_WINDOW then return end
    elseif down then
        return -- (projectiles are not being followed, and nothing could touch me: nothing is known)
    end
    p.fa = (p.fa or 0) + 1
    M.stats.wolf = (M.stats.wolf or 0) + 1
    book_for(audit.tr.enum).dirty = true
end

-- A mark has left the timeline, or its moment has passed.
local function audit_close(e)
    if e.hit or not e.first then return end
    local c = M.stats.cue
    local shown = e.glast - e.first
    local down = me.hit_t and e.at - me.hit_t > -0.2 and e.at - me.hit_t < DOWN_TIME -- I had just been hit
    if e.prompted and not e.touched then audit_wolf(e, down) end
    if e.glast >= e.at - 0.1 and shown >= 0.2 then
        if e.touched then return end -- the second mark of a hit that lasted: it did come
        if me.hit_t and e.at - me.hit_t > -0.2 and e.at - me.hit_t < DOWN_TIME then
            c.unsure = c.unsure + 1 -- I had just been hit: nothing could touch me
            return
        end
        local key = e.src == "recording" and "false_recording" or (e.shell and "false_shell" or "false_learned")
        if e.src == "table" then key = "false_table" end -- (counted only once there is one: see new_stats)
        c[key] = (c[key] or 0) + 1
        local turn = math.floor(math.deg(e.turn or 0) + 0.5)
        if e.src == "recording" and turn >= AUDIT_TURN then c.false_turn = c.false_turn + 1 end
        local m = audit_move(c, e.name)
        m.false_alarm = m.false_alarm + 1
        audit_log(c, { name = e.name, what = "false alarm", src = e.shell and "shell" or e.src, chained = e.chained or nil,
            shown = round(shown, 2), at = e.where, turn = turn ~= 0 and turn or nil, stuck = e.stuck or nil,
            t = e.t0 and round(e.at - e.t0, 2) or nil, clock = round(e.at, 2) }, c.false_log, AUDIT_FALSE_LOG)

    elseif e.gone and shown >= 0.3 then
        c.withdrawn = c.withdrawn + 1
    end
end

-- Once per game update, after the view was built.
local function audit_view(now)
    local tr, v = focus, M.view
    if audit.tr ~= tr then audit.tr, audit.eps, audit.loose = tr, {}, {} end
    local eps = audit.eps
    if tr and v then
        local where = nil
        for _, hit in ipairs(v.hits) do
            -- only what is on the visible stretch of the timeline counts as shown
            -- (a band of the hit table is only drawn: it is no mark of its own)
            local on = not hit.band and hit.at - now <= SPAN and hit.at + (hit.dur or 0) > now - 0.3
            local cue = on and not hit.info and not hit.loose and (hit.n >= 2 or M.show_single)
            if on and (cue or hit.info or hit.loose) then
                local e, near = nil, AUDIT_SAME
                if hit.id then
                    for _, o in ipairs(eps) do
                        local d = math.abs(o.at - hit.at)
                        if o.id == hit.id and d < near then e, near = o, d end
                    end
                end
                if e then
                    if near >= AUDIT_JUMP and e.mark ~= now and near > (e.jump or 0) then
                        -- its foretold time moved in one step: by how much and which way (+ = later),
                        -- how far into the running move, and what had just changed - still a forecast
                        -- for the move after this one (next), that move has just begun (start), another
                        -- animation has just begun (anim), or neither (run)
                        e.jump, e.jump_d, e.jump_el = near, round(hit.at - e.at, 2), round(now - tr.t0, 2)
                        e.jump_why = (hit.chained and "next") or (e.chained and "start")
                            or ((tr.mframes or 9) <= 1 and "anim") or "run"
                    end
                else
                    -- (a mark of the hit table and a mark of the reader's own for about the same
                    -- moment are two marks: neither takes the other's place)
                    near = AUDIT_JOIN
                    for _, o in ipairs(eps) do
                        local d = math.abs(o.at - hit.at)
                        if d < near and (o.tab or false) == (hit.tab or false) then e, near = o, d end
                    end
                end
                if not e then
                    e = { at = hit.at, dur = hit.dur or 0, born = now, name = hit.mv and hit.mv.name or v.name, id = hit.id,
                        tab = hit.tab }
                    eps[#eps + 1] = e
                end
                if cue then
                    if e.gmark ~= now then -- the first cue of this look for that moment decides
                        e.at, e.dur = hit.at, hit.dur or 0
                        e.src, e.chained = hit.reach and "recording" or (hit.tab and "table" or "learned"), hit.chained or false
                        e.shell, e.stuck = hit.shell, hit.near
                        if hit.sp then e.sp = hit.sp end
                        e.name = hit.mv and hit.mv.name or e.name
                        e.id = hit.id or e.id
                        if not where and tr.px and me.pos then
                            local x, _, z = to_local(tr, me.pos.x, me.pos.y, me.pos.z)
                            where = string.format("%.1f,%.1f", x, z)
                        end
                        e.where = where -- where I stand for the monster (right, ahead), for the log
                    end
                    -- the most the monster was taken to turn toward me for this cue
                    if hit.turn and math.abs(hit.turn) > (e.turn or 0) then e.turn = math.abs(hit.turn) end
                    -- (ahead of its moment: a mark that is only there once the hit has come told me nothing)
                    if hit.at - now <= WOLF_LEAD and hit.at - now >= 0.05 and not hit.chained then e.prompted = true end
                    e.gmark = now
                elseif e.gmark ~= now and e.mark ~= now then
                    e.at, e.dur = hit.at, hit.dur or 0
                    e.id = e.id or hit.id
                end
                if hit.loose and not hit.info and hit.mv then
                    -- since when a "comes some time soon" mark for this move has been up
                    local w = audit.loose[hit.mv]
                    if not w or now - w.last > 0.6 then
                        w = { first = now, last = now }
                        audit.loose[hit.mv] = w
                    end
                    w.last = now
                end
                e.mark = now
            end
        end
    end
    for i = #eps, 1, -1 do
        local e = eps[i]
        if e.gmark == now then
            if not e.since or now - e.glast > 0.1 then
                if e.first then e.flips = (e.flips or 0) + 1 end
                e.since = now -- up without a break since this moment
            end
            e.first = e.first or now
            e.glast, e.t0, e.gone = now, tr.t0, nil
        elseif e.first and e.gone == nil then
            e.gone = tr ~= nil and tr.t0 == e.t0 -- taken back while the same move went on
        end
        if now > e.at + e.dur + AUDIT_NEAR + 0.1 or now - e.mark > 0.6 then
            audit_close(e)
            table.remove(eps, i)
        end
    end
end

-- Something of the monster in focus is on the hunter right now (every frame of
-- a hit, not only its first): the marks for this moment did come true.
audit_touch = function(tr, t)
    if tr ~= focus or audit.tr ~= tr then return end
    for _, e in ipairs(audit.eps) do
        if t >= e.at - AUDIT_NEAR and t <= e.at + e.dur + AUDIT_NEAR then e.touched = true end
    end
end

-- The hunter has just been touched by an attack of the monster in focus (once per hit).
audit_hit = function(tr, ev, rec)
    if tr ~= focus or audit.tr ~= tr then return end
    local best, near = nil, AUDIT_NEAR
    for _, e in ipairs(audit.eps) do
        local d = 0
        if ev.t < e.at then d = e.at - ev.t elseif ev.t > e.at + e.dur then d = ev.t - e.at - e.dur end
        if not (e.since and ev.t - e.glast <= 0.1) then d = d + 0.1 end -- a cue that is up goes before a faint mark
        if d < near then best, near = e, d end
    end
    if best and best.hit then return end -- the same hitbox again within a moment: one hit
    local c = M.stats.cue
    local up = best ~= nil and best.since ~= nil and ev.t - best.glast <= 0.1
    local lead = up and ev.t - best.since or 0
    local mv, t = tr.move, ev.t - tr.t0
    if t < EARLY and tr.prev and tr.prev.move then mv, t = tr.prev.move, ev.t - tr.prev.t0 end
    local name = mv and mv.name or tr.key
    local what = "none"
    if lead >= AUDIT_GOOD then
        what = "early"
    elseif lead > 0 then
        what = t >= AUDIT_SLOW and "late" or "fast"
    end
    local faint = what == "none" and best ~= nil and not best.first
    -- a "comes some time soon" mark is no cue, but it is a warning (if it was up until the move began)
    local w = mv and audit.loose[mv]
    local warned = (w and w.last >= ev.t - t - 0.3) and ev.t - w.first or 0
    if best then best.hit = true end
    c.hits, c[what], c.lead_sum = c.hits + 1, c[what] + 1, round(c.lead_sum + lead, 3)
    if faint then c.faint = c.faint + 1 end
    if what ~= "early" and warned >= AUDIT_GOOD then c.warned = c.warned + 1 end
    if best and (best.jump or 0) >= AUDIT_JUMP then
        c.jumped = c.jumped + 1
        local why = best.jump_why or "run"
        c.jump_why[why] = (c.jump_why[why] or 0) + 1
    end
    local m = audit_move(c, name)
    m.n, m[what], m.lead = m.n + 1, m[what] + 1, round(m.lead + lead, 3)
    local entry = { name = name, what = what, lead = round(lead, 2), t = round(t, 2), result = ev.result,
        body = ev.body, faint = faint or nil, gain = mv and mv.aim and mv.aim.g or nil,
        motion = tr.mkey, warned = warned > 0 and round(warned, 2) or nil, clock = round(ev.t, 2) }
    if best then
        entry.src, entry.chained = best.shell and "shell" or best.src, best.chained or nil
        entry.seen = round(ev.t - best.born, 2)   -- how long any mark for this moment was on the timeline
        entry.err = round(best.at - ev.t, 2)      -- foretold moment minus the real one
        entry.flips, entry.stuck = best.flips, best.stuck or nil
        entry.jump = best.jump and round(best.jump, 2) or nil
        entry.jump_d, entry.jump_el, entry.jump_why = best.jump_d, best.jump_el, best.jump_why
        entry.sp = best.sp and round(best.sp, 2) or nil -- followed by its animation, at this speed
        if best.turn then entry.turn = math.floor(math.deg(best.turn) + 0.5) end
        if best.first and not up then entry.taken_back = round(ev.t - best.glast, 2) end
    end
    if tr.px and me.pos then
        local x, _, z = to_local(tr, me.pos.x, me.pos.y, me.pos.z)
        entry.at = string.format("%.1f,%.1f", x, z)
    end
    audit_log(c, entry)
    rec.lead = entry.lead
    local text
    if what == "early" then
        text = string.format("cue check: the cue was up %.1f s before this hit", lead)
    elseif what == "late" then
        text = string.format("cue check: LATE - the cue came only %.2f s before this hit", lead)
    elseif what == "fast" then
        text = string.format("cue check: the cue came %.2f s before this hit (the move began %.2f s before it)", lead, t)
    elseif faint then
        text = "cue check: NO CUE - this hit was marked as not reaching me"
    else
        text = "cue check: NO CUE for this hit"
    end
    if what ~= "early" and warned >= AUDIT_GOOD then
        text = text .. string.format(" - warned %.1f s before", warned)
    end
    M.cue_note = { text = text, till = ev.t + 3, bad = what ~= "early" }
end

local function build_summary()
    local out = {}
    local tr = focus
    if tr then
        local book = book_for(tr.enum)
        local rows, total = {}, 0
        for key, mv in pairs(book.moves) do
            total = total + 1
            if #mv.pts > 0 then
                local parts = {}
                for _, p in ipairs(mv.pts) do parts[#parts + 1] = string.format("%.1fs x%d", p.t, p.n) end
                rows[#rows + 1] = { n = mv.starts,
                    text = string.format("%s: hits at %s", mv.name or ("move " .. key), table.concat(parts, ", ")) }
            end
        end
        table.sort(rows, function(a, b) return a.n > b.n end)
        out[#out + 1] = string.format("%s: %d moves seen, %d of them learned", tr.label, total, #rows)
        for i = 1, math.min(#rows, 12) do out[#out + 1] = "  " .. rows[i].text end
    end
    local ab = M.answers[me.weapon or "ANY"]
    if ab then
        local rows = {}
        for key, a in pairs(ab.acts) do
            local s, e = window_of(a)
            if s then
                rows[#rows + 1] = { n = a.uses, text = string.format(
                    "%s: protects from %.2f to %.2f s after it starts%s (used %d x, caught %d hits)",
                    a.name or ("move " .. key), s, e, a.len and "" or " (end estimated)", a.uses, a.ok_n) }
            end
        end
        table.sort(rows, function(a, b) return a.n > b.n end)
        out[#out + 1] = string.format("My own moves with %s: %d learned", ab.weapon, #rows)
        for i = 1, math.min(#rows, 8) do out[#out + 1] = "  " .. rows[i].text end
    end
    local c = M.stats.cue
    if c.hits > 0 then
        out[#out + 1] = string.format("Cue check (since the scripts were loaded): %d attacks reached me", c.hits)
        out[#out + 1] = string.format("  cue up %.1f s or more before the hit: %d      later than that: %d      no cue: %d",
            AUDIT_GOOD, c.early, c.late, c.none)
        out[#out + 1] = string.format("  in moves that hit right after they start (cue under %.1f s): %d", AUDIT_GOOD, c.fast)
        out[#out + 1] = string.format("  of the late ones, with a 'comes soon' mark up in time: %d      cues whose time jumped: %d",
            c.warned, c.jumped)
        out[#out + 1] = string.format("  cues that stayed up and nothing came: %d from hitboxes (%d: it did not turn to me), %d from hits taken, %d projectiles",
            c.false_recording, c.false_turn, c.false_learned, c.false_shell)
        if c.false_table then out[#out + 1] = string.format("  ... and %d from the game's animation data", c.false_table) end
    end
    if M.use_table and tr then
        local tab, n = table_of(tr), 0
        for _ in pairs(tab and tab.anims or NONE) do n = n + 1 end
        out[#out + 1] = tab and string.format("Game data: %d animations of %s are known to switch attack hitboxes on", n, tr.label)
            or string.format("Game data: nothing for %s yet (it is read from the game while the monster is there)", tr.label)
    end
    M.summary = out
end

function M.status_text()
    if not M.enabled then return "off" end
    local h = M.hooks
    if not h.installed then return "starting..." end
    local bad = {}
    for _, k in ipairs(HOOK_KEYS) do
        if h[k] ~= "watching" then bad[#bad + 1] = k end
    end
    local s = #bad == 0 and "watching" or ("partly working (failed: " .. table.concat(bad, ", ") .. ")")
    s = s .. string.format("   moves started: %d   hits seen: %d   learned: %d   hitbox recordings: %d",
        M.stats.starts, M.stats.touches + M.stats.damages, M.stats.learned, M.stats.recordings)
    if M.use_hitbox and hitbox.disabled then s = s .. "   (hitboxes not used: " .. hitbox.disabled .. ")" end
    if M.hook_error then s = s .. "   hook error - tell Claude" end
    return s
end

------------------------------------------------------------------------
-- For the fight recorder (trace.lua) and for playing a recording back
-- outside the game (tools/replay)
------------------------------------------------------------------------

-- How many large monsters are being watched right now.
function M.tracking()
    return #tracks
end

-- Starts over as after a fresh start of the script: what was learned is saved and read anew from
-- the files when it is next needed, and nothing of the fight so far is carried on (the running
-- move, the marks on the timeline, the counts of the cue check). The recorder calls this when a
-- recording begins: played back outside the game, the recording then starts from the same state.
function M.restart()
    M.save_all()
    M.books, M.answers = {}, {}
    tracks, by_char, by_obj, entered, focus = {}, {}, {}, {}, nil
    inbox, notes = {}, {}
    for k in pairs(me) do me[k] = nil end
    me.t0, me.seen, me.counted = 0, {}, false
    audit.tr, audit.eps, audit.loose = nil, {}, {}
    stuck = setmetatable({}, { __mode = "k" })
    M.stats = new_stats()
    M.events, M.reentries = {}, {}
    M.view, M.feedback, M.cue_note = nil, nil, nil
    cost.view, cost.all, cost.n = 0, 0, 0
    log_dirty = true
end

-- What the hooks note down, handed in from outside: a recorded fight is played back through these.
M.feed = {
    hit = function(ev) inbox[#inbox + 1] = ev end,     -- { kind, t, owner, attack, body, result, shell }
    note = function(ev) notes[#notes + 1] = ev end,    -- { kind, t, value, value2, flag, key }
    enter = function(addr) entered[addr] = true end,   -- the monster at this address began an action
}

function M.update(frame)
    if not M.enabled then
        if M.view then M.view = nil end
        return
    end
    if not M.hooks.installed then M.install_hooks() end
    local now = util.clock()
    if M.tap then M.tap.frame(frame, now) end
    if frame % 10 == 0 or #tracks == 0 and frame % 3 == 0 then
        local ok, err = pcall(refresh_roster, now)
        if not ok then warn_once("roster", "cannot list the monsters: " .. tostring(err)) end
    end
    pcall(track_player, now, frame)
    me.pos = player.position()
    if M.tap then M.tap.me(me) end
    for i = #tracks, 1, -1 do
        local tr = tracks[i]
        local ok, alive = pcall(step_track, tr, now)
        if not ok then warn_once("step", "cannot read the monster: " .. tostring(alive)) end
        if not ok or alive == false then
            by_char[tr.addr] = nil
            if focus == tr then focus = nil end
            table.remove(tracks, i)
        end
    end
    -- The projectiles and beams that are live right now (shells.lua): for the fight recorder, and
    -- for the strikes they announce (watch_shells).
    local live = shells.take()
    for _, sh in ipairs(live) do
        sh.tr = sh.owner and by_obj[sh.owner] or nil
        sh.own = sh.owner ~= nil and sh.owner == me.obj
    end
    if M.tap and #live > 0 then M.tap.shells(live) end
    local ok_shells, err_shells = pcall(watch_shells, live, now)
    if not ok_shells then warn_once("shells", "cannot follow the projectiles: " .. tostring(err_shells)) end
    process_notes()
    process_hits()
    local t_view = util.clock()
    build_view(now)
    local ok_audit, err_audit = pcall(audit_view, now)
    if not ok_audit then warn_once("audit", "the cue check failed: " .. tostring(err_audit)) end
    -- what the reader costs per game update (os.clock ticks are coarse: only the average means anything)
    local t_end = util.clock()
    cost.view, cost.all, cost.n = cost.view + (t_end - t_view), cost.all + (t_end - now), cost.n + 1
    if cost.n >= 600 then
        M.stats.cost = { view_ms = round(cost.view / cost.n * 1000, 3), update_ms = round(cost.all / cost.n * 1000, 3) }
        cost.view, cost.all, cost.n = 0, 0, 0
    end
    if M.tap then M.tap.done() end
    if frame % 60 == 0 then build_summary() end
    if frame % 900 == 0 then M.save_all() end
end

------------------------------------------------------------------------
-- On-screen panel (called every rendered frame)
------------------------------------------------------------------------

local screen = { w = 1920, h = 1080, age = 0 }

function M.draw()
    local v = M.view
    if not M.enabled or not v then return end
    screen.age = screen.age - 1
    if screen.age <= 0 then
        screen.age = 120
        pcall(function()
            local s = imgui.get_display_size()
            screen.w, screen.h = s.x, s.y
        end)
    end
    local now = util.clock()
    local lanes = v.lanes
    local label_w = 190
    local lane_h = 18
    local w = math.floor(screen.w * 0.30)
    local bar_h = #lanes * lane_h + (#lanes - 1) * 2
    local left = math.floor((screen.w - w - label_w) / 2)
    local x0 = left + label_w
    local y0 = math.floor(screen.h * 0.74)
    local line_x = x0 + 60
    local px_per_s = (w - 60) / SPAN

    local title = v.monster .. ":  " .. v.name
    if v.angry then title = title .. "  [enraged]" end
    if v.next_name then title = title .. "   -> then: " .. v.next_name end
    if not v.known then title = title .. "   (not learned yet - let it hit you once)" end
    if v.from_table then title = title .. "   [game data]" end
    local note = M.show_check and M.cue_note or nil
    if note and note.till <= now then note = nil end
    -- A row of its own for what the game's animation data says, above the rows of my moves: from
    -- when to when the animation that plays has the monster's attack hitboxes switched on.
    local row_h = v.table_row and (lane_h + 4) or 0
    draw.filled_rect(left - 8, y0 - 28 - row_h, label_w + w + 16, bar_h + row_h + (note and 116 or 96), 0x90000000)
    draw.text(title, left, y0 - 22 - row_h, 0xFFFFFFFF)
    if v.table_row then
        local ry = y0 - row_h
        local live = false
        draw.filled_rect(x0, ry, w, lane_h, 0xC0202020)
        -- (the projectiles first, in cyan: where a hitbox of the body is on at the same time, that shows)
        for _, hit in ipairs(v.hits) do
            if hit.shot then
                local a = line_x + (hit.at - now) * px_per_s
                local b = math.min(x0 + w, a + (hit.dur or 0) * px_per_s)
                if hit.tick then
                    if a >= x0 and a <= x0 + w then draw.filled_rect(a - 1, ry + 2, 3, lane_h - 4, row.SHOT_COLOR) end
                else
                    a = math.max(x0, a)
                    if b > a then draw.filled_rect(a, ry + 2, math.max(3, b - a), lane_h - 4, row.SHOT_COLOR) end
                end
            end
        end
        for _, hit in ipairs(v.hits) do
            if hit.tab then
                local a = math.max(x0, line_x + (hit.at - now) * px_per_s)
                local b = math.min(x0 + w, line_x + (hit.at - now + (hit.dur or 0)) * px_per_s)
                if b > a then draw.filled_rect(a, ry + 2, math.max(3, b - a), lane_h - 4, TABLE_COLOR) end
                if hit.at <= now and now <= hit.at + (hit.dur or 0) then live = true end
            end
        end
        if live then draw.filled_rect(left - 4, ry, label_w, lane_h, TABLE_COLOR) end
        draw.text(live and "Hitbox ON (game data)" or "Hitbox on (game data)", left, ry + 2, live and 0xFF000000 or 0xFFF0A0E0)
        if v.table_row == "unknown" then draw.text("no data for this animation", x0 + 70, ry + 2, 0xFF909090) end
    end

    local due, wait = false, nil
    for i, lane in ipairs(lanes) do
        local ly = y0 + (i - 1) * (lane_h + 2)
        draw.filled_rect(x0, ly, w, lane_h, 0xC0202020)
        for _, hit in ipairs(v.hits) do
            local solid = hit.n >= 2
            if not hit.info and not hit.loose and (solid or M.show_single) then
                local hit_in = hit.at - now
                if hit_in > -0.25 then
                    -- the stretch of time in which this move has to be started
                    local x1 = math.max(x0, line_x + (hit_in - lane.e) * px_per_s)
                    local x2 = math.min(x0 + w, line_x + (hit_in - lane.s) * px_per_s)
                    if x2 > x1 then
                        draw.filled_rect(x1, ly + 2, math.max(3, x2 - x1), lane_h - 4,
                            (solid and lane.bright) and 0xFF40E060 or 0x7040E060)
                    end
                end
            end
        end
        local active, lane_wait = M.lane_state(lane, v.hits, now)
        local color = lane.bright and 0xFFFFFFFF or 0xFF909090
        if active then
            draw.filled_rect(left - 4, ly, label_w, lane_h, 0xF020C0FF)
            color = 0xFF000000
        end
        draw.text(lane.label, left, ly + 2, color)
        if i == 1 then due, wait = active, lane_wait end
    end
    for _, hit in ipairs(v.hits) do -- the hits themselves, across all rows
        if hit.loose and not hit.info then
            -- a hit that is coming, but nobody can say when (a charge that is held for a different
            -- time on every run): a wide amber band around the usual moment, no green, no "NOW"
            local a = math.max(x0, line_x + (hit.at - now - hit.loose) * px_per_s)
            local b = math.min(x0 + w, line_x + (hit.at - now + (hit.dur or 0) + hit.loose) * px_per_s)
            if b > a then
                draw.filled_rect(a, y0, b - a, bar_h, 0x5020C0FF)
                draw.filled_rect(a, y0, b - a, 3, 0xE020C0FF)
                draw.filled_rect(a, y0 + bar_h - 3, b - a, 3, 0xE020C0FF)
            end
        elseif hit.tab or hit.shot then
            -- (what the game's animation data says has a row of its own, above)
        elseif hit.n >= 2 or M.show_single or hit.info then
            local hx = line_x + (hit.at - now) * px_per_s
            local hx2 = math.min(x0 + w, hx + math.max(3, (hit.dur or 0) * px_per_s))
            if hx < x0 then hx = x0 end
            if hx2 > hx then
                -- solid: will reach me; faint: seen once, or a hitbox that does not come to where I stand
                local solid = hit.n >= 2 and not hit.info
                draw.filled_rect(hx, y0, hx2 - hx, bar_h, solid and 0xD03030FF or 0x703030FF)
            end
        end
    end
    draw.filled_rect(line_x - 2, y0 - 3 - row_h, 4, bar_h + 6 + row_h, 0xFFFFFFFF) -- "now"

    local ty = y0 + bar_h + 8
    if due then
        draw.filled_rect(x0, ty, w, 26, 0xF020C0FF)
        draw.text(">>>  " .. lanes[1].label .. " NOW  <<<", x0 + w / 2 - 90, ty + 6, 0xFF000000)
    elseif wait then
        draw.text(string.format("%s in %.1f s", lanes[1].label, wait), x0, ty + 6, 0xFFFFFFFF)
    end
    local fb = M.feedback
    if fb and fb.till > now then draw.text(fb.text, left, ty + 36, 0xFF40E0FF) end
    if note then draw.text(note.text, left, ty + 56, note.bad and 0xFF3070FF or 0xFFC0C0C0) end
end

return M
