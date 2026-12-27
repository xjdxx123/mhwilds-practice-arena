-- Practice Arena - flat floor, any monster, quick reset (development build).
-- Open the REFramework menu (Insert) -> "Script Generated UI" -> "Practice Arena (dev)".
-- Everything this script writes goes to <game>/reframework/data/PracticeArena/.
--
-- Threading rule used here: the UI only reads cached snapshots and queues
-- actions; everything that touches the game runs in the UpdateBehavior step.
local TITLE = "Practice Arena (dev)"

local util, player, enemy, scan, scene, typedump, collide, flatten, visual, spawn, revive, moves, bounds, area, trace, shells
local tracks, hit_table
local load_error

do
    local ok, err = pcall(function()
        util = require("practice_arena.util")
        player = require("practice_arena.player")
        enemy = require("practice_arena.enemy")
        scan = require("practice_arena.scan")
        scene = require("practice_arena.scene")
        typedump = require("practice_arena.typedump")
        collide = require("practice_arena.collide")
        flatten = require("practice_arena.flatten")
        visual = require("practice_arena.visual")
        spawn = require("practice_arena.spawn")
        revive = require("practice_arena.revive")
        moves = require("practice_arena.moves")
        bounds = require("practice_arena.bounds")
        area = require("practice_arena.area")
        trace = require("practice_arena.trace")
        shells = require("practice_arena.shells")
        tracks = require("practice_arena.tracks")
        hit_table = require("practice_arena.hit_table")
    end)
    if not ok then
        load_error = tostring(err)
        pcall(function() log.error("[PracticeArena] failed to load: " .. load_error) end)
    end
end

------------------------------------------------------------------------
-- Config
------------------------------------------------------------------------

local VK_F6 = 0x75
local VK_F7 = 0x76
local VK_F8 = 0x77

local cfg = {}
local cfg_dirty = false
local function load_config()
    local saved = util.load_json("config.json") or {}
    cfg.buffs = saved.buffs or {
        KIJIN_DRINK_G = true, KOUKA_G = true, KAIRIKI = true, NINTAI = true,
        KIJIN_POWDER = true, KOUKA_POWDER = true, DASH_JUICE = true,
    }
    cfg.prep_key = saved.prep_key or VK_F6
    cfg.grid_radius = saved.grid_radius or 80
    cfg.grid_step = saved.grid_step or 2
    cfg.scene_radius = saved.scene_radius or 150
    cfg.height_mode = saved.height_mode or 1 -- 1 at the hunter's feet, 2 above the highest ground nearby
    cfg.flat_half = saved.flat_half or 300
    cfg.floor_half = saved.floor_half or 150
    cfg.plane_lift = saved.plane_lift or 0 -- metres above the highest floor nearby
    local function flag(v, default) if v == nil then return default end return v == true end
    cfg.scenery_mode = saved.scenery_mode or 2 -- 1 hidden, 2 pushed down, 3 unchanged
    cfg.scenery_drop = saved.scenery_drop or 300
    cfg.show_floor = flag(saved.show_floor, true)
    cfg.diagnose = flag(saved.diagnose, false)
    cfg.auto_enter = flag(saved.auto_enter, false)
    cfg.reset_key = saved.reset_key or VK_F7
    cfg.monster = saved.monster -- enum name, e.g. "EM0005_00_0"
    cfg.spawn_distance = saved.spawn_distance or 18
    cfg.spawn_tier = spawn.tier_index(saved.spawn_tier) and saved.spawn_tier or "same" -- a key of spawn.TIERS
    -- strength: the Guid (as text) of a row of the game's difficulty table; nil = as the quest's monster
    cfg.spawn_row_id = type(saved.spawn_row_id) == "string" and saved.spawn_row_id or nil
    cfg.spawn_health = math.max(1, math.min(4, tonumber(saved.spawn_health) or 1)) -- health multiplier on top
    -- how far the game lets the strength float from spawn to spawn: 0 (not at all) .. 3
    cfg.spawn_float = math.max(0, math.min(#spawn.FLOATS - 1, math.tointeger(tonumber(saved.spawn_float) or 0) or 0))
    cfg.keep_alive = flag(saved.keep_alive, false)
    cfg.prep_on_reset = flag(saved.prep_on_reset, true)
    cfg.spawn_bare = flag(saved.spawn_bare, false)
    cfg.no_faint = flag(saved.no_faint, true)
    -- ... also without practice mode: in any quest, with the map left as it is. For monsters the game
    -- does not bring to the arena (Zoh Shia, Jin Dahaad): they are practised on their own maps.
    cfg.no_faint_anywhere = flag(saved.no_faint_anywhere, false)
    cfg.move_reader = flag(saved.move_reader, true)
    cfg.move_show_single = flag(saved.move_show_single, true)
    cfg.move_auto = flag(saved.move_auto, true)
    cfg.move_hitbox = flag(saved.move_hitbox, true)
    -- projectiles that are announced (lightning): a cue only when the strike will be where I stand
    cfg.move_shell_place = flag(saved.move_shell_place, true)
    -- the game's own animation data (hit_table.lua): the row for hitboxes and projectiles, hits the
    -- reader has not learned, and what cannot be. On unless switched off since 0.1.2.
    cfg.move_table = flag(saved.move_table, true)
    cfg.move_check = flag(saved.move_check, true)
    -- write every fight down for playing it back outside the game (trace.lua). Off unless asked for:
    -- it is of use to whoever works on the timing logic, and costs about half a megabyte a minute
    cfg.record = flag(saved.record, false)
    -- look for projectiles and beams and read their hitboxes (shells.lua; nothing uses them yet)
    cfg.move_shells = flag(saved.move_shells, true)
    -- research: read what the game keeps about a monster's animations (tracks.lua; nothing uses it yet)
    cfg.track_probe = flag(saved.track_probe, false)
    cfg.show_bounds = flag(saved.show_bounds, true)
    -- out of the arena for a moment too long: back to its middle (see back.check)
    cfg.auto_return = flag(saved.auto_return, true)
    cfg.enter_key = saved.enter_key or VK_F8
    cfg.auto_spawn = flag(saved.auto_spawn, false)
    cfg.spawn_build = flag(saved.spawn_build, true)
    cfg.measure_bounds = flag(saved.measure_bounds, true)
    cfg.move_preset = saved.move_preset or 1
    if not moves.PRESETS[cfg.move_preset] then cfg.move_preset = 1 end
    cfg.move_leads = {} -- milliseconds before the hit, one per preset
    for i, p in ipairs(moves.PRESETS) do
        local v = type(saved.move_leads) == "table" and tonumber(saved.move_leads[i]) or nil
        cfg.move_leads[i] = v or math.floor(p.lead * 1000 + 0.5)
    end
end

local function save_config()
    util.save_json("config.json", cfg, true)
end

-- UI helper: stores a changed setting and marks the config for saving.
local function set_cfg(key, changed, value)
    if changed and cfg[key] ~= value then
        cfg[key] = value
        cfg_dirty = true
    end
end

------------------------------------------------------------------------
-- Deferred actions and the job queue
------------------------------------------------------------------------

-- UI button handlers call defer(fn); fn runs on the next game update.
local pending = {}
local function defer(label, fn)
    pending[#pending + 1] = { label = label, fn = fn }
end

-- Long tasks run a slice per game update so the game never freezes.
-- A step function returns a progress number (0..1), or nil when finished.
local jobs = {}
local job_progress = 0

local function add_job(name, step, ctl)
    jobs[#jobs + 1] = { name = name, step = step, ctl = ctl }
end

local function run_jobs()
    local job = jobs[1]
    if not job then return end
    local ok, res = pcall(job.step)
    if not ok then
        util.log("ERROR job '" .. job.name .. "': " .. tostring(res))
        table.remove(jobs, 1)
        job_progress = 0
    elseif res == nil then
        util.log("finished: " .. job.name)
        table.remove(jobs, 1)
        job_progress = 0
    else
        job_progress = res
    end
end

local run_counter = 0
local function make_tag()
    run_counter = run_counter + 1
    local ctx = scan.context()
    local stage = ctx.stage_name or ("stage" .. tostring(ctx.stage))
    local ok, t = pcall(function() return os.date("%H%M%S") end)
    return tostring(stage) .. "_" .. ((ok and t) or tostring(run_counter))
end

------------------------------------------------------------------------
-- Actions (run inside the game update)
------------------------------------------------------------------------

local function prep()
    local healed = player.heal()
    local sharp = player.sharpen()
    local n = player.apply_buffs(cfg.buffs)
    util.log(string.format("prep: heal=%s sharpen=%s buffs=%s",
        tostring(healed), tostring(sharp), tostring(n)))
end

local function collect_all()
    local tag = make_tag()
    util.log("=== COLLECT ALL: " .. tag .. " ===")
    add_job("grid scan", scan.make_grid_job(tag, cfg.grid_radius, cfg.grid_step))
    add_job("scene dump", scene.make_dump_job(tag, cfg.scene_radius))
    add_job("type dump", typedump.make_preset_job())
    add_job("monster list", function()
        local list = {}
        for _, b in ipairs(enemy.bosses()) do
            list[#list + 1] = {
                id = b.em_id, id_name = b.id_name, name = b.name,
                hp = b.hp, max_hp = b.max_hp, pos = util.v3(b.pos), dead = b.dead,
            }
        end
        util.save_json("monsters_" .. tag .. ".json", list)
        return nil
    end)
    add_job("all done", function()
        util.log("=== COLLECT ALL finished: " .. tag .. " ===")
        return nil
    end)
end

local spawn_monster, selected_monster -- defined further down

-- Leaving the arena. Outside the orange line the monster's AI does not work, and the practice
-- floor goes on for hundreds of metres. When the hunter has been more than DIST metres outside
-- the line for AFTER seconds they are put back in the middle of the arena, facing as they did -
-- CLEAR metres from the monster when that is where it stands. (Not at once and not at the line:
-- a roll or a counter at the edge carries the hunter out and in again.)
local back = { DIST = 5, AFTER = 1.5, CLEAR = 8, since = nil, note_till = 0, count = 0 }

function back.check(now, stage)
    if not (cfg.auto_return and flatten.active) then
        back.since = nil
        return
    end
    local pos = player.position()
    local b = pos and bounds.get(stage)
    local out = b and not bounds.inside(b, pos.x, pos.z) and bounds.edge_distance(b, pos.x, pos.z) or 0
    if out <= back.DIST then
        back.since = nil
        return
    end
    back.since = back.since or now
    if now - back.since < back.AFTER then return end
    back.since = nil
    local x, z = b.center.x, b.center.z
    for _, boss in ipairs(enemy.bosses()) do
        local p = not boss.dead and boss.pos
        if p then
            local dx, dz = x - p.x, z - p.z
            local d = math.sqrt(dx * dx + dz * dz)
            if d < back.CLEAR then
                if d < 0.1 then dx, dz, d = 1, 0, 1 end
                x, z = bounds.clamp(b, p.x + dx / d * back.CLEAR, p.z + dz / d * back.CLEAR, 2)
            end
        end
    end
    util.log(string.format("auto return: %.0f m outside the arena - back to its middle (%.0f, %.0f)", out, x, z))
    if util.try("auto return", spawn.place_hunter, { x = x, y = flatten.top_y + 0.05, z = z }) ~= nil then
        back.note_till, back.count = now + 3, back.count + 1
    end
end

-- (Re)draws the orange line for the stage's current outline.
local function draw_edge_line()
    visual.remove_bounds()
    local b = bounds.get(scan.context().stage_name)
    if flatten.active and cfg.show_bounds and b then
        util.try("edge line", visual.spawn_bounds, b.points, flatten.top_y + 0.03, 0.6)
    end
end

-- Asks the game where the monster on the map is allowed to be and, if the
-- answer is usable, makes that the outline of this stage.
local function measure_bounds()
    local stage = scan.context().stage_name
    local pos = player.position()
    local boss = nil
    for _, b in ipairs(enemy.bosses()) do
        if not b.dead then boss = b break end
    end
    if type(stage) ~= "string" or not pos or not boss then
        util.log("arena range: needs a living monster on the map")
        return false
    end
    for _, j in ipairs(jobs) do
        if j.name == "measure arena range" then return false end
    end
    local holder = boss.info:get_Context()
    local mpos = boss.pos
    add_job("measure arena range", area.make_scan_job({
        tag = make_tag(), stage = stage, holder = holder,
        center = { x = pos.x, y = mpos and mpos.y or pos.y, z = pos.z },
        monster = mpos and { x = mpos.x, z = mpos.z } or nil,
        must_cover = bounds.core_points(stage),
        on_done = function(outline)
            if outline and bounds.set_measured(stage, outline) then draw_edge_line() end
        end,
    }))
    return true
end

local function enter_practice()
    if flatten.active then
        util.log("already in practice mode - press EXIT first")
        return
    end
    local tag = make_tag()
    util.log("=== ENTER PRACTICE MODE: " .. tag .. " ===")
    if cfg.show_floor and visual.use_custom then pcall(visual.load_custom) end -- start loading early
    -- Research (see scan.make_edge_probe_job): before the ground is made flat, a look at where this
    -- map really ends. A few times per map, from wherever practice mode is entered; about two seconds.
    do
        local stage = scan.context().stage_name
        local pos = player.position()
        local seen = type(stage) == "string" and util.load_json("edge_probes_" .. stage .. ".json") or nil
        local count = type(seen) == "table" and tonumber(seen.count) or 0
        if cfg.measure_bounds and type(stage) == "string" and pos and count < 4 then
            local origins = { { x = pos.x, y = pos.y, z = pos.z } }
            local b = bounds.data[stage]
            if b and b.center and ((b.center.x - pos.x) ^ 2 + (b.center.z - pos.z) ^ 2) > 100 then
                origins[2] = { x = b.center.x, y = pos.y, z = b.center.z }
            end
            util.log("looking for the edge of this map (research, about two seconds)")
            add_job("edge probe", scan.make_edge_probe_job(tag, origins))
            add_job("edge probe marker", function()
                util.save_json("edge_probes_" .. stage .. ".json", { count = count + 1 }, true)
                return nil
            end)
        end
    end
    add_job("flatten ground", flatten.make_job(tag, {
        auto_height = cfg.height_mode == 2, sky_height = cfg.plane_lift, half_xz = cfg.flat_half,
        diagnose = cfg.diagnose == true,
    }))
    add_job("floor", function()
        if not flatten.active then return nil end
        visual.collect_candidates()
        if cfg.show_floor then
            util.try("spawn floor", visual.spawn_floor, flatten.top_y, flatten.center, cfg.floor_half)
        end
        return nil
    end)
    add_job("edge line", function()
        draw_edge_line()
        return nil
    end)
    local scenery_step
    add_job("scenery", function()
        if cfg.scenery_mode == 3 or not flatten.active then return nil end
        scenery_step = scenery_step or visual.make_scenery_job(cfg.scenery_mode == 2 and cfg.scenery_drop or 0)
        return scenery_step()
    end)
    add_job("plane check", function()
        -- moving scenery must not have moved the collision plane
        local y = flatten.plane_height()
        if flatten.active and y and math.abs(y - flatten.top_y) > 0.2 then
            util.log(string.format("WARNING plane moved to %.2f (wanted %.2f): hiding scenery instead", y, flatten.top_y))
            visual.show_scenery()
            add_job("scenery (hide)", visual.make_scenery_job(0))
        end
        return nil
    end)
    add_job("practice mode ready", function()
        if flatten.active then
            util.save_json("visual_" .. tag .. ".json", visual.describe_floor(), true)
            spawn.save_state()
            util.log("=== PRACTICE MODE READY ===")
            -- (No automatic "measure the arena's range": in the game the two questions tried so far
            -- gave nothing usable - isInIndividualArea is false everywhere, isInEmSaftyZonePosition
            -- is the camp's safe area. The button in the menu still runs it.)
            if cfg.auto_spawn then
                local item = selected_monster()
                if item then
                    util.log("auto-spawn: bringing in the chosen monster")
                    spawn_monster(item.id)
                end
            end
        end
        return nil
    end)
end

local function exit_practice()
    jobs = {} -- anything still queued (e.g. EXIT pressed while entering) is dropped
    job_progress = 0
    visual.remove_floor()
    visual.remove_bounds()
    visual.show_scenery()
    flatten.restore()
    util.log("=== PRACTICE MODE OFF ===")
end

-- Replaces whatever monsters are on the map by one `em_id`.
local last_spawned = nil

-- how: nil for a request from the menu (variant and strength as picked there), or
--      { restore = true, tier = <key>, row = <row> } to bring a monster back as it was.
function spawn_monster(em_id, how)
    if not em_id then
        util.log("spawn: pick a monster first")
        return
    end
    -- A request that is waiting for its monster to appear is given up for a new one (a monster the
    -- game does not bring to this map never appears); one that is doing anything else is let finish.
    for i = #jobs, 1, -1 do
        local j = jobs[i]
        if j.name == "spawn monster" then
            if i > 1 then
                table.remove(jobs, i) -- asked for, not begun: the new request takes its place
            elseif j.ctl and j.ctl.waiting() then
                j.ctl.cancel("another monster was asked for")
            elseif not (j.ctl and j.ctl.given_up()) then
                util.log("spawn: still working on the previous request")
                return
            end
        end
    end
    local tier = spawn.TIERS[spawn.tier_index(how and (how.tier or "same") or cfg.spawn_tier) or 1]
    local row = spawn.row_by_id(cfg.spawn_row_id)
    local row_n = row and row.row or nil
    local float = cfg.spawn_float
    if how then row_n, float = how.row, 0 end
    local label = tostring(spawn.label_of(em_id))
    local stage = scan.context().stage_name
    util.log(string.format("=== SPAWN %s (variant: %s; strength: %s%s; health x%.2f)%s ===", label,
        tier.label, row_n and (how and ("row " .. row_n) or string.format("rank %s grade %s, row %d", tostring(row.rank),
            tostring(row.grade), row.row)) or "as the quest's monster", float > 0 and (", floats " .. float) or "",
        cfg.spawn_health, how and how.restore and " - brought back" or ""))
    local step, ctl = spawn.make_replace_job(em_id, {
        tag = make_tag(),
        stage = stage,
        label = label,
        tier = tier.key,
        row = row_n,
        float = float,
        health = cfg.spawn_health,
        on_done = function(ok, out)
            if ok then
                last_spawned = em_id
            elseif out and not out.cancelled and out.restore and not (how and how.restore) and #enemy.bosses() == 0 then
                -- the monster that was there made room for one that did not come: back with it
                local back = out.restore
                util.log("spawn: bringing " .. tostring(back.em) .. " back")
                defer("bring the monster back", function()
                    spawn_monster(back.em_id, { restore = true, tier = back.tier, row = back.row })
                end)
            end
        end,
        distance = cfg.spawn_distance,
        bare = cfg.spawn_bare == true,
        ground_y = function() return flatten.active and flatten.top_y or nil end,
        -- monsters only work on the arena's real floor: never put one outside of it
        clamp = function(pos)
            local b = bounds.get(scan.context().stage_name)
            if not b then return false end
            local x, z, moved = bounds.clamp(b, pos.x, pos.z, 8)
            pos.x, pos.z = x, z
            if moved then util.log("spawn: that spot is outside the arena's floor - using the nearest spot inside") end
            return moved
        end,
    })
    add_job("spawn monster", step, ctl)
end

function selected_monster()
    if not spawn.list then return nil end
    return spawn.list[spawn.index_of(cfg.monster) or 1]
end

-- Quick restart: the same monster again, fresh, and the hunter refilled.
local function reset_fight(snapshot)
    local em_id = nil
    local first = snapshot and snapshot.bosses and snapshot.bosses[1]
    if first then em_id = first.em_id end
    em_id = em_id or last_spawned
    if not em_id then
        local item = selected_monster()
        em_id = item and item.id
    end
    if not em_id then
        util.log("reset: there is no monster to bring back")
        return
    end
    if cfg.prep_on_reset then prep() end
    spawn_monster(em_id)
end

local function collect_round2()
    local tag = make_tag()
    util.log("=== ROUND 2: " .. tag .. " ===")
    add_job("collision inspect", collide.make_job(tag))
    add_job("type dump (round 2)", typedump.make_list_job(typedump.PRESET2, "round2"))
    add_job("type dump (seen)", typedump.make_list_job(function()
        local names = {}
        for name in pairs(collide.seen_types) do names[#names + 1] = name end
        table.sort(names)
        return names
    end, "seen"))
    add_job("subtype lists", function()
        for _, root in ipairs(typedump.SUBTYPE_ROOTS) do typedump.dump_subtypes(root) end
        return nil
    end)
    add_job("all done", function()
        util.log("=== ROUND 2 finished: " .. tag .. " ===")
        return nil
    end)
end

------------------------------------------------------------------------
-- Snapshot shown by the UI (refreshed a few times per second)
------------------------------------------------------------------------

local snap = { ctx = {}, pos = nil, bosses = {} }
local frame = 0

local auto = { seen = 0, done = false, tries = 0 }

-- "Quick entry": turns practice mode on by itself a few seconds after the
-- hunter and a monster are in the arena map.
local function auto_enter_check()
    local in_arena = snap.pos ~= nil and snap.ctx.stage_name == "ST401" and #snap.bosses > 0
    if not in_arena then
        auto.seen, auto.done, auto.tries = 0, false, 0
        return
    end
    if flatten.active then
        auto.done = true
        return
    end
    if not cfg.auto_enter or auto.done or #jobs > 0 or auto.tries >= 3 then return end
    auto.seen = auto.seen + 1
    if auto.seen >= 9 then -- about 3 seconds of "everything is there"
        auto.seen = 0
        auto.tries = auto.tries + 1
        util.log("auto-enter: arena detected (try " .. auto.tries .. ")")
        enter_practice()
    end
end

local function refresh_snapshot()
    snap.ctx = scan.context()
    snap.pos = player.position()
    snap.bosses = enemy.bosses()
    for _, b in ipairs(snap.bosses) do b.about = enemy.about(b) end
    if #snap.bosses > 0 then spawn.update_strength() end
    -- for the menu: the strength the quest's monster has, and about how much health the chosen
    -- monster would have at each strength of the chosen rank
    snap.quest_row = spawn.template_row()
    if not snap.quest_row and snap.bosses[1] and snap.bosses[1].about then
        snap.quest_row = spawn.row_by_id(snap.bosses[1].about.rank_id)
    end
    snap.row_labels, snap.quest_hp = nil, nil
    local item, row = selected_monster(), spawn.row_by_id(cfg.spawn_row_id)
    if item then
        local tier = spawn.tier_for(cfg.spawn_tier)
        if row then
            local gi = spawn.place_of(row)
            snap.row_labels = gi and { group = gi, list = spawn.labels_for(gi, item.id, tier, cfg.spawn_health) } or nil
        end
        local hp = snap.quest_row and spawn.estimate_hp(item.id, tier, snap.quest_row.health)
        snap.quest_hp = hp and hp * cfg.spawn_health or nil
    end
    snap.outside = false
    if flatten.active and snap.pos then
        local b = bounds.get(snap.ctx.stage_name)
        snap.outside = b ~= nil and not bounds.inside(b, snap.pos.x, snap.pos.z)
    end
    if cfg.keep_alive then
        for _, b in ipairs(snap.bosses) do
            if not b.dead and b.hp and b.max_hp and b.max_hp > 0 and b.hp < 0.25 * b.max_hp then
                enemy.refill(b)
            end
        end
    end
    auto_enter_check()
end

local round3_checked = false
local round4_checked = false
local round5_checked = false
local round6_checked = false
local round7_checked = false
local research_dumped = 0
local round8_checked = false
local shell_types_dumped = 0
local track_guesses_checked = false
local track_types_dumped, track_roots_dumped = 0, 0

local function game_update()
    frame = frame + 1
    if #pending > 0 then
        local list = pending
        pending = {}
        for _, item in ipairs(list) do
            local ok, err = pcall(item.fn)
            if not ok then util.log("ERROR action '" .. item.label .. "': " .. tostring(err)) end
        end
    end
    if util.key_pressed(cfg.prep_key) then prep() end
    if util.key_pressed(cfg.reset_key) then
        util.log("=== RESET FIGHT (hotkey) ===")
        reset_fight(snap)
    end
    if util.key_pressed(cfg.enter_key) then
        if flatten.active then
            exit_practice()
        elseif #jobs == 0 then
            enter_practice()
        end
    end
    spawn.allow_build = cfg.spawn_build == true
    spawn.update()
    -- a killing hit only leaves 1 HP while practice mode is on - or in any quest, when that was asked for
    revive.enabled = cfg.no_faint == true and (flatten.active == true or cfg.no_faint_anywhere == true)
    revive.off_reason = cfg.no_faint ~= true and "switched off" or "practice mode is off"
    revive.update(frame)
    moves.enabled = cfg.move_reader == true
    moves.show_single = cfg.move_show_single == true
    moves.auto = cfg.move_auto == true
    moves.use_hitbox = cfg.move_hitbox == true
    moves.use_table = cfg.move_table == true
    moves.use_shells = cfg.move_shell_place == true
    -- a large monster without a hit table gets one made, a few animations per update
    if cfg.move_table == true and cfg.move_reader == true then
        local ok, made = pcall(hit_table.step, frame, enemy.characters)
        if ok and made then moves.table_ready(made) end
    end
    moves.show_check = cfg.move_check == true
    moves.set_preset(cfg.move_preset, (cfg.move_leads[cfg.move_preset] or 100) / 1000)
    shells.enabled = cfg.move_shells == true and cfg.move_reader == true
    shells.update(frame, moves.tracking() > 0)
    tracks.enabled = cfg.track_probe == true
    tracks.update(frame)
    trace.update(cfg.record == true)
    moves.update(frame)
    run_jobs()
    if frame % 6 == 0 then
        local ok, err = pcall(back.check, util.clock(), snap.ctx and snap.ctx.stage_name)
        if not ok then util.log("ERROR auto return: " .. tostring(err)) end
    end
    scan.trail_update()
    if flatten.active and frame % 30 == 0 then
        pcall(flatten.sweep)
        pcall(visual.check_floor)
    end
    -- quest retry / back to camp reloads the map: our remembered objects are gone
    if flatten.active and frame % 120 == 60 then
        local ok, there = pcall(flatten.still_there)
        if ok and there == false then
            jobs = {}
            job_progress = 0
            flatten.forget()
            visual.forget()
            util.log("the map was reloaded: practice mode is off (nothing left to restore)")
        end
    end
    if cfg_dirty and frame % 120 == 0 then
        cfg_dirty = false
        save_config()
    end
    if not spawn.list and snap.pos and frame % 60 == 0 then pcall(spawn.build_list) end
    if not round3_checked and frame > 900 and snap.pos and #jobs == 0 then
        round3_checked = true
        if util.load_json("types/_round3_done.json") == nil then
            add_job("type dump (round 3)", typedump.make_list_job(typedump.PRESET3, "round3"))
            add_job("type dump marker", function()
                util.save_json("types/_round3_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    if not round4_checked and frame > 1500 and snap.pos and #jobs == 0 then
        round4_checked = true
        if util.load_json("types/_round4_done.json") == nil then
            add_job("type dump (round 4)", typedump.make_list_job(typedump.PRESET4, "round4"))
            add_job("type dump marker", function()
                util.save_json("types/_round4_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    if not round5_checked and frame > 2100 and snap.pos and #jobs == 0 then
        round5_checked = true
        if util.load_json("types/_round5_done.json") == nil then
            add_job("type dump (round 5)", typedump.make_list_job(typedump.PRESET5, "round5"))
            add_job("type dump marker", function()
                util.save_json("types/_round5_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    if not round6_checked and frame > 2700 and snap.pos and #jobs == 0 then
        round6_checked = true
        if util.load_json("types/_round6_done.json") == nil then
            add_job("type dump (round 6)", typedump.make_list_job(typedump.PRESET6, "round6"))
            add_job("type dump marker", function()
                util.save_json("types/_round6_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    if not round7_checked and frame > 3300 and snap.pos and #jobs == 0 then
        round7_checked = true
        if util.load_json("types/_round7_done.json") == nil then
            add_job("type dump (round 7)", typedump.make_list_job(typedump.PRESET7, "round7"))
            add_job("type dump marker", function()
                util.save_json("types/_round7_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    if not round8_checked and frame > 3900 and snap.pos and #jobs == 0 then
        round8_checked = true
        if util.load_json("types/_round8_done.json") == nil then
            add_job("type dump (round 8)", typedump.make_list_job(typedump.PRESET8, "round8"))
            add_job("type dump marker", function()
                for _, root in ipairs(typedump.SUBTYPE_ROOTS8) do
                    if sdk.find_type_definition(root) then typedump.dump_subtypes(root) end
                end
                util.save_json("types/_round8_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    -- the types of what shells are made of, as they turn up
    if frame % 600 == 450 and #jobs == 0 and #shells.types > shell_types_dumped then
        local list = {}
        for i = shell_types_dumped + 1, #shells.types do list[#list + 1] = shells.types[i] end
        shell_types_dumped = #shells.types
        add_job("type dump (shells)", typedump.make_list_job(list, "shells"))
    end
    -- research on motion tracks: the types the tracks are made of (once), then what the probe meets
    if cfg.track_probe and not track_guesses_checked and frame > 600 and snap.pos and #jobs == 0 then
        track_guesses_checked = true
        if util.load_json("types/_tracks1_done.json") == nil then
            add_job("type dump (tracks, round 2)", typedump.make_list_job(tracks.type_list, "tracks1"))
            add_job("subtype lists (tracks, round 2)", function()
                for _, root in ipairs(tracks.SUBTYPE_ROOTS) do
                    if sdk.find_type_definition(root) then typedump.dump_subtypes(root) end
                end
                util.save_json("types/_tracks1_done.json", { done = true }, true)
                return nil
            end)
        end
    end
    if frame % 600 == 150 and #jobs == 0
        and (#tracks.types > track_types_dumped or #tracks.roots > track_roots_dumped) then
        local list, roots = {}, {}
        for i = track_types_dumped + 1, #tracks.types do list[#list + 1] = tracks.types[i] end
        for i = track_roots_dumped + 1, #tracks.roots do roots[#roots + 1] = tracks.roots[i] end
        track_types_dumped, track_roots_dumped = #tracks.types, #tracks.roots
        add_job("type dump (tracks)", typedump.make_list_job(list, "tracks"))
        add_job("subtype lists (tracks)", function()
            for _, root in ipairs(roots) do
                if sdk.find_type_definition(root) then typedump.dump_subtypes(root) end
            end
            return nil
        end)
    end
    -- the classes of my own guard / slide / dodge moves, as they turn up
    if frame % 600 == 300 and #jobs == 0 and #moves.research_types > research_dumped then
        local list = {}
        for i = research_dumped + 1, #moves.research_types do list[#list + 1] = moves.research_types[i] end
        research_dumped = #moves.research_types
        add_job("type dump (my moves)", typedump.make_list_job(list, "hero"))
    end
    if frame % 20 == 0 then
        local ok, err = pcall(refresh_snapshot)
        if not ok and frame % 600 == 0 then util.log("snapshot error: " .. tostring(err)) end
    end
end

------------------------------------------------------------------------
-- UI
------------------------------------------------------------------------

local type_input = "app.HunterCharacter"

local function draw_status()
    local ctx = snap.ctx
    imgui.text(string.format("Stage: %s (%s)   quest active: %s",
        tostring(ctx.stage_name), tostring(ctx.stage), tostring(ctx.quest_active)))
    imgui.text("Position: " .. util.fmt_v3(snap.pos))
    if #jobs > 0 then
        imgui.text(string.format("WORKING: %s  %d%%   (%d job(s) queued)",
            jobs[1].name, math.floor(job_progress * 100), #jobs))
    else
        imgui.text("Idle.")
    end
end

local function draw_practice()
    if flatten.active then
        imgui.text(string.format("PRACTICE MODE: ON   (flat plane at height %.2f)", flatten.top_y or 0))
    else
        imgui.text("PRACTICE MODE: off")
    end
    if imgui.button("ENTER PRACTICE MODE  [F8]") then defer("enter practice", enter_practice) end
    imgui.same_line()
    if imgui.button("EXIT  [F8]") then defer("exit practice", exit_practice) end

    local changed, v = imgui.checkbox("Quick entry: turn on automatically in the arena", cfg.auto_enter == true)
    set_cfg("auto_enter", changed, v)
    changed, v = imgui.checkbox("After entering, swap the quest's monsters for my chosen monster", cfg.auto_spawn == true)
    set_cfg("auto_spawn", changed, v)
    changed, v = imgui.checkbox("No fainting: a killing hit leaves 1 HP, then full health", cfg.no_faint == true)
    set_cfg("no_faint", changed, v)
    changed, v = imgui.checkbox("... also without practice mode: in any quest, the map stays as it is (single-player only)",
        cfg.no_faint_anywhere == true)
    set_cfg("no_faint_anywhere", changed, v)
    imgui.text("Faint guard: " .. revive.status_text())
    changed, v = imgui.combo("Scenery", cfg.scenery_mode,
        { "Hidden (empty sky)", "Pushed down (sky platform)", "Unchanged" })
    set_cfg("scenery_mode", changed, v)
    if cfg.scenery_mode == 2 then
        changed, v = imgui.slider_int("Scenery pushed down by (m)", cfg.scenery_drop, 20, 300)
        set_cfg("scenery_drop", changed, v)
    end
    changed, v = imgui.checkbox("Show floor", cfg.show_floor == true)
    set_cfg("show_floor", changed, v)
    changed, v = imgui.checkbox("Orange line: edge of the arena's real floor (monsters only work inside)",
        cfg.show_bounds == true)
    if changed and v ~= cfg.show_bounds then
        set_cfg("show_bounds", true, v)
        defer("edge line", draw_edge_line)
    end
    imgui.text("Edge line from: " .. (bounds.is_measured(snap.ctx.stage_name) and "a measurement in the game"
        or "the terrain scan (flat floor and slopes)")
        .. (area.last and ("   last measurement: " .. tostring(area.last.chosen or "no usable answer")) or ""))
    if imgui.button("Measure the arena's range now (needs a monster)") then defer("measure range", measure_bounds) end
    imgui.same_line()
    if imgui.button("Use the terrain scan again") then
        defer("forget range", function()
            bounds.forget_measured(scan.context().stage_name)
            draw_edge_line()
        end)
    end
    if snap.outside then imgui.text("YOU ARE OUTSIDE the arena's floor - the monster's AI does not work out here.") end
    changed, v = imgui.checkbox("Bring me back to the middle when I leave the arena (5 m outside the orange line for 1.5 s)",
        cfg.auto_return == true)
    set_cfg("auto_return", changed, v)
    if back.count > 0 then imgui.text("Brought back " .. back.count .. " time(s) in this session.") end
    if imgui.button("Use custom grid floor") then
        defer("custom floor", function()
            visual.use_custom = true
            local f = visual.floor
            if f then util.try("floor respawn", visual.spawn_floor, f.top_y, f.center, f.half) end
        end)
    end

    imgui.text("Floor look: " .. visual.candidate_label())
    if imgui.button("< Previous floor") then defer("floor prev", function() visual.cycle(-1) end) end
    imgui.same_line()
    if imgui.button("Next floor >") then defer("floor next", function() visual.cycle(1) end) end

    if imgui.tree_node("Plane options") then
        changed, v = imgui.combo("Plane height", cfg.height_mode,
            { "At my feet (no lift)", "Above the highest ground nearby" })
        set_cfg("height_mode", changed, v)
        changed, v = imgui.slider_int("Raise the fight itself (m) - monster AI breaks when high", cfg.plane_lift, 0, 60)
        set_cfg("plane_lift", changed, v)
        changed, v = imgui.slider_int("Collision plane half size (m)", cfg.flat_half, 50, 1000)
        set_cfg("flat_half", changed, v)
        changed, v = imgui.slider_int("Visible floor half size (m)", cfg.floor_half, 30, 500)
        set_cfg("floor_half", changed, v)
        changed, v = imgui.checkbox("Measure the ground when entering (slow, for bug reports)", cfg.diagnose == true)
        set_cfg("diagnose", changed, v)
        imgui.tree_pop()
    end
end

local function draw_player()
    if not imgui.tree_node("Player") then return end
    if imgui.button("Heal + stamina") then defer("heal", player.heal) end
    imgui.same_line()
    if imgui.button("Sharpen") then defer("sharpen", player.sharpen) end
    imgui.same_line()
    if imgui.button("Restock from box") then defer("restock", player.restock) end
    imgui.text("Buff preset:")
    for _, b in ipairs(player.BUFFS) do
        local changed, value = imgui.checkbox(b.label, cfg.buffs[b.key] == true)
        if changed then
            cfg.buffs[b.key] = value
            cfg_dirty = true
        end
    end
    if imgui.button("Apply buffs") then
        defer("buffs", function()
            util.log("buffs applied: " .. tostring(player.apply_buffs(cfg.buffs)))
        end)
    end
    imgui.same_line()
    if imgui.button("PREP = heal + sharpen + buffs  [F6]") then defer("prep", prep) end
    imgui.tree_pop()
end

local function draw_spawn()
    imgui.text("Spawn: " .. spawn.status_text())
    if not spawn.labels then
        imgui.text("Monster list: not built yet (it is built once you are on a map).")
        return
    end
    if #spawn.labels == 0 then
        imgui.text("Monster list: empty - see the log.")
        return
    end
    local idx = spawn.index_of(cfg.monster) or 1
    if spawn.last_result then imgui.text("Last request: " .. spawn.last_result.text) end
    local changed, v = imgui.combo("Monster", idx, spawn.list_labels(snap.ctx and snap.ctx.stage_name))
    if changed and spawn.list[v] then
        cfg.monster = spawn.list[v].enum
        cfg_dirty = true
    end
    changed, v = imgui.combo("Variant", spawn.tier_index(cfg.spawn_tier) or 1, spawn.tier_labels)
    if changed and spawn.TIERS[v] then
        cfg.spawn_tier = spawn.TIERS[v].key
        cfg_dirty = true
    end
    -- strength: a row of the game's own table, picked by rank and grade
    local st = spawn.strength
    if st and #st.ranks > 0 then
        local row = spawn.row_by_id(cfg.spawn_row_id)
        local gi, ri = nil, nil
        if row then gi, ri = spawn.place_of(row) end
        local quest = snap.quest_row
        changed, v = imgui.combo("Strength: rank", gi and gi + 1 or 1, spawn.rank_labels)
        if changed then
            local group = st.ranks[v - 1]
            if not group then
                cfg.spawn_row_id = nil
            else
                -- start from the choice nearest in health to what was chosen (or to the quest's monster)
                local from = row or quest
                local pick = spawn.nearest_in(v - 1, from and from.health or nil)
                cfg.spawn_row_id = pick and pick.id or nil
            end
            cfg_dirty = true
        elseif gi then
            local group = st.ranks[gi]
            local labels = snap.row_labels and snap.row_labels.group == gi and snap.row_labels.list or group.labels
            changed, v = imgui.combo("Strength: health / attack", ri, labels)
            if changed and group.rows[v] then
                cfg.spawn_row_id = group.rows[v].id
                cfg_dirty = true
            end
            imgui.text("  The numbers are rates. The HP shown is for the chosen monster and variant, where one of")
            imgui.text("  its kind was spawned before (else: spawn it once and look at its HP below).")
        else
            if quest and quest.health then
                imgui.text(string.format("  Now: rank %s, health %.2f, attack %.2f (the quest's monster)%s", tostring(quest.rank),
                    quest.health, quest.attack or 0,
                    snap.quest_hp and string.format(" -> about %.0f HP", snap.quest_hp) or ""))
            end
            imgui.text("  Pick a rank above to choose another strength; a list of its strengths then shows here.")
        end
        if st.note then imgui.text("  Note: " .. st.note) end
    elseif st and st.error then
        imgui.text("Strength: the game's table could not be read (" .. st.error .. ")")
    else
        imgui.text("Strength: the game's table is read once a monster is on the map.")
    end
    changed, v = imgui.combo("Strength floats", cfg.spawn_float + 1, spawn.FLOATS)
    if changed and spawn.FLOATS[v] then set_cfg("spawn_float", true, v - 1) end
    if cfg.spawn_float > 0 then
        imgui.text(string.format("  The game draws the health anew for every spawn: up to %d%% up or down, in steps of 2%%.",
            cfg.spawn_float * 2))
    end
    changed, v = imgui.slider_float("Health multiplier (on top of the strength)", cfg.spawn_health, 1.0, 4.0)
    if changed and type(v) == "number" then
        v = math.floor(math.max(1, math.min(4, v)) * 20 + 0.5) / 20 -- steps of 0.05
        set_cfg("spawn_health", true, v)
    end
    if imgui.button("SPAWN (replaces the current monster)") then
        local item = selected_monster()
        if item then defer("spawn", function() spawn_monster(item.id) end) end
    end
    imgui.same_line()
    if imgui.button("RESET FIGHT  [F7]") then
        defer("reset fight", function()
            util.log("=== RESET FIGHT ===")
            reset_fight(snap)
        end)
    end
    changed, v = imgui.slider_int("Appears this far in front of me (m)", cfg.spawn_distance, 5, 60)
    set_cfg("spawn_distance", changed, v)
    changed, v = imgui.checkbox("Reset also heals, sharpens and buffs me", cfg.prep_on_reset == true)
    set_cfg("prep_on_reset", changed, v)
    changed, v = imgui.checkbox("Monster cannot die (health refills below 25%)", cfg.keep_alive == true)
    set_cfg("keep_alive", changed, v)
    changed, v = imgui.checkbox("Plain spawn: leave out the quest's own callback (try if spawning misbehaves)",
        cfg.spawn_bare == true)
    set_cfg("spawn_bare", changed, v)
    changed, v = imgui.checkbox("Spawn without waiting for the game to spawn a monster first (experimental)",
        cfg.spawn_build == true)
    set_cfg("spawn_build", changed, v)
end

local function draw_monsters()
    if not imgui.tree_node("Monsters") then return end
    draw_spawn()
    local list = snap.bosses
    if #list == 0 then imgui.text("No large monsters found.") end
    for i, b in ipairs(list) do
        imgui.text(string.format("%d. %s  HP %s / %s  %s", i, tostring(b.id_name),
            b.hp and string.format("%.0f", b.hp) or "?",
            b.max_hp and string.format("%.0f", b.max_hp) or "?",
            b.dead and "(dead)" or ""))
        imgui.same_line()
        if imgui.button("Remove##" .. i) then
            defer("remove monster", function()
                util.log("remove " .. tostring(b.id_name) .. ": " .. tostring(enemy.remove(b)))
            end)
        end
        imgui.same_line()
        if imgui.button("Refill HP##" .. i) then
            defer("refill monster", function()
                util.log("refill " .. tostring(b.id_name) .. ": " .. tostring(enemy.refill(b)))
            end)
        end
        imgui.same_line()
        if imgui.button("Kill##" .. i) then
            defer("kill monster", function()
                util.log("kill " .. tostring(b.id_name) .. ": " .. tostring(enemy.kill(b)))
            end)
        end
        -- the monster's own word on what it is (not what was asked for)
        imgui.text("     " .. enemy.about_text(b.about))
    end
    imgui.tree_pop()
end

local function draw_moves()
    if not imgui.tree_node("Move reader (attack timing)") then return end
    local changed, v = imgui.checkbox("Show the monster's move and when to react", cfg.move_reader == true)
    set_cfg("move_reader", changed, v)
    imgui.text("Move reader: " .. moves.status_text())
    changed, v = imgui.checkbox("Read the monster's hitboxes: learn by watching, timing for where I stand",
        cfg.move_hitbox == true)
    set_cfg("move_hitbox", changed, v)
    changed, v = imgui.checkbox(
        "The game's own animation data: a row for when attack hitboxes are on (purple) and projectiles come (cyan)",
        cfg.move_table == true)
    set_cfg("move_table", changed, v)
    if cfg.move_table == true then imgui.text("Game data: " .. hit_table.status_text()) end
    changed, v = imgui.checkbox("Learn my own evasive moves and time each of them (per weapon)", cfg.move_auto == true)
    set_cfg("move_auto", changed, v)
    imgui.text("Until one of my moves is learned, this answer is used:")
    changed, v = imgui.combo("My answer to an attack", cfg.move_preset, moves.preset_labels)
    if changed and moves.PRESETS[v] then set_cfg("move_preset", true, v) end
    local lead = cfg.move_leads[cfg.move_preset] or 100
    changed, v = imgui.slider_int("Press this long before the hit (ms)", lead, 0, 900)
    if changed and v ~= lead then
        cfg.move_leads[cfg.move_preset] = v
        cfg_dirty = true
    end
    changed, v = imgui.checkbox("Also show hits that were seen only once (faint mark)", cfg.move_show_single == true)
    set_cfg("move_show_single", changed, v)
    changed, v = imgui.checkbox("After each hit, say how long before it the cue was up (cue check)", cfg.move_check == true)
    set_cfg("move_check", changed, v)
    for _, line in ipairs(moves.summary) do imgui.text(line) end
    changed, v = imgui.checkbox("Look for projectiles and beams and read where they are", cfg.move_shells == true)
    set_cfg("move_shells", changed, v)
    changed, v = imgui.checkbox("Lightning and the like that is announced on the ground: a cue only when it will be where I stand",
        cfg.move_shell_place == true)
    set_cfg("move_shell_place", changed, v)
    imgui.text("Projectiles: " .. shells.status_text())
    changed, v = imgui.checkbox(
        "Research: read what the game keeps about a monster's animations (writes tracks_probe.json, tracks_trail.json)",
        cfg.track_probe == true)
    set_cfg("track_probe", changed, v)
    imgui.text("Motion tracks: " .. tracks.status_text())
    changed, v = imgui.checkbox("Record my fights (to try changes to the timing on them outside the game)",
        cfg.record == true)
    set_cfg("record", changed, v)
    imgui.text("Recorder: " .. trace.status_text())
    for _, line in ipairs(trace.summary()) do imgui.text(line) end
    if imgui.button("Forget the moves learned for this monster") then defer("forget moves", moves.forget) end
    imgui.same_line()
    if imgui.button("Forget my own moves (this weapon)") then defer("forget answers", moves.forget_answers) end
    imgui.tree_pop()
end

local function draw_scan()
    if not imgui.tree_node("Scan (advanced)") then return end
    local changed, v = imgui.slider_int("Grid radius (m)", cfg.grid_radius, 20, 200)
    if changed then cfg.grid_radius = v end
    changed, v = imgui.slider_int("Grid step (m)", cfg.grid_step, 1, 5)
    if changed then cfg.grid_step = v end
    if imgui.button("Grid scan only") then
        defer("grid scan", function()
            add_job("grid scan", scan.make_grid_job(make_tag(), cfg.grid_radius, cfg.grid_step))
        end)
    end
    imgui.same_line()
    if imgui.button("Probe raw layers only") then
        defer("probe layers", function()
            local res = scan.probe_layers()
            util.save_json("probe_" .. make_tag() .. ".json", res)
        end)
    end
    imgui.text("Walk recorder: " .. scan.trail_summary())
    if imgui.button(scan.trail.recording and "Stop recording" or "Start recording my walk") then
        scan.trail.recording = not scan.trail.recording
        if scan.trail.recording then scan.trail_reset() end
    end
    imgui.same_line()
    if imgui.button("Save walk") then
        defer("save walk", function() scan.trail_save(make_tag()) end)
    end
    imgui.tree_pop()
end

local function draw_scene()
    if not imgui.tree_node("Scene (advanced)") then return end
    local changed, v = imgui.slider_int("Dump radius (m)", cfg.scene_radius, 30, 500)
    if changed then cfg.scene_radius = v end
    if imgui.button("Scene dump only") then
        defer("scene dump", function()
            add_job("scene dump", scene.make_dump_job(make_tag(), cfg.scene_radius))
        end)
    end
    imgui.text("Hidden meshes: " .. #scene.hidden)
    if imgui.button("HIDE static scenery (experiment)") then
        defer("hide scenery", function()
            add_job("hide static scenery", scene.make_hide_static_job())
        end)
    end
    imgui.same_line()
    if imgui.button("Restore scenery") then defer("restore scenery", scene.restore_hidden) end
    imgui.tree_pop()
end

local function draw_types()
    if not imgui.tree_node("Types (advanced)") then return end
    local changed, value = imgui.input_text("Type name", type_input)
    if changed then type_input = value end
    if imgui.button("Dump this type") then
        local name = type_input
        defer("dump type", function() typedump.dump(name) end)
    end
    imgui.same_line()
    if imgui.button("Dump preset list") then
        defer("dump types", function() add_job("type dump", typedump.make_preset_job()) end)
    end
    imgui.tree_pop()
end

local function draw_log()
    if not imgui.tree_node("Log") then return end
    local lines = util.log_lines
    for i = math.max(1, #lines - 14), #lines do
        imgui.text(lines[i])
    end
    imgui.tree_pop()
end

re.on_draw_ui(function()
    if not imgui.tree_node(TITLE) then return end
    if load_error then
        imgui.text("LOAD ERROR - tell Claude:")
        imgui.text(load_error)
        imgui.tree_pop()
        return
    end
    local ok, err = pcall(function()
        draw_status()
        draw_practice()
        draw_player()
        draw_monsters()
        draw_moves()
        if imgui.tree_node("Data collection (advanced)") then
            if imgui.button("COLLECT ALL") then defer("collect all", collect_all) end
            imgui.same_line()
            if imgui.button("ROUND 2: inspect collision") then defer("round 2", collect_round2) end
            imgui.tree_pop()
        end
        draw_scan()
        draw_scene()
        draw_types()
        draw_log()
    end)
    if not ok then
        imgui.text("UI error: " .. tostring(err))
        util.log("ERROR ui: " .. tostring(err))
    end
    imgui.tree_pop()
end)

-- Shown while the hunter stands outside the arena's real floor.
local function draw_outside_note()
    if not snap.outside then return end
    local w = 1920
    pcall(function() w = imgui.get_display_size().x end)
    local x, y = w / 2 - 230, 70
    draw.filled_rect(x - 14, y - 8, 490, 36, 0xD0000000)
    draw.text("OUTSIDE THE ARENA FLOOR  -  the monster's AI does not work here", x, y, 0xFF2060FF)
end

-- Shown for a few seconds after the hunter was brought back into the arena.
local function draw_back_note()
    if util.clock() >= back.note_till then return end
    local w = 1920
    pcall(function() w = imgui.get_display_size().x end)
    local x, y = w / 2 - 150, 150
    draw.filled_rect(x - 14, y - 8, 330, 36, 0xD0000000)
    draw.text("RETURNED TO THE ARENA", x, y, 0xFF40C8FF)
end

-- Shown on screen for a few seconds after a killing hit was caught, so that
-- a "death" is noticed even though the fight goes on.
local function draw_faint_note()
    if revive.flash <= 0 then return end
    revive.flash = revive.flash - 1
    local w = 1920
    pcall(function() w = imgui.get_display_size().x end)
    local x, y = w / 2 - 200, 110
    draw.filled_rect(x - 14, y - 8, 430, 36, 0xD0000000)
    draw.text(string.format("KILLING HIT #%d  -  no faint, health refilled", revive.count), x, y, 0xFF40C8FF)
end

------------------------------------------------------------------------
-- Hooks into the game loop
------------------------------------------------------------------------

if not load_error then
    load_config()
    util.log("loaded " .. TITLE)
    spawn.install_hooks()
    revive.install_hooks()
    moves.label_of = spawn.label_of -- its own hooks are installed when it is first switched on

    re.on_pre_application_entry("UpdateBehavior", function()
        local ok, err = pcall(game_update)
        if not ok then util.log("ERROR update: " .. tostring(err)) end
    end)

    re.on_frame(function()
        util.flush_log(false)
        pcall(draw_faint_note)
        pcall(draw_outside_note)
        pcall(draw_back_note)
        pcall(moves.draw)
    end)

    re.on_script_reset(function()
        pcall(visual.remove_floor)
        pcall(visual.remove_bounds)
        pcall(visual.show_scenery)
        pcall(flatten.restore)
        pcall(scene.restore_hidden)
        pcall(trace.stop, "the scripts were reset")
        pcall(shells.save)
        pcall(tracks.save)
        pcall(moves.save_all)
        util.flush_log(true)
    end)

    re.on_config_save(function() pcall(save_config) end)
end
