-- Monsters on demand: pick any large monster and (re)spawn it.
--
-- How it works. The game creates every monster through
--   app.EnemyManager.requestCreate(sub category, context id, create arg,
--                                  sync type, parent object, callback)
-- This script WATCHES that call (a hook that only reads). When the quest
-- spawns its monster, a copy of the argument object is kept as a template.
-- Spawning a monster of our own = a copy of that template with another
-- monster id, handed to the same function. So every value we cannot know
-- (difficulty rank, stage / area numbers, layout tags...) is the game's own.
--
-- Nothing here touches the save data. Everything is recorded in
-- spawn_captures.json / spawn_<tag>.json so it can be checked afterwards.
local util = require("practice_arena.util")
local enemy = require("practice_arena.enemy")
local player = require("practice_arena.player")
local scene = require("practice_arena.scene")
local M = {}

local MGR = "app.EnemyManager"
local ARG = "app.cContextCreateArg_Enemy"
local ARG_BASE = "app.cContextCreateArg"

-- English names (the in-game font of the REFramework menu has no CJK
-- glyphs). Used when the game cannot give an English name itself.
local NAMES = {
    EM0001_00_0 = "Rathian", EM0002_00_0 = "Rathalos", EM0002_50_0 = "Guardian Rathalos",
    EM0005_00_0 = "Gravios", EM0008_00_0 = "Yian Kut-Ku", EM0009_00_0 = "Gypceros",
    EM0021_00_0 = "Congalala", EM0022_00_0 = "Blangonga", EM0070_00_0 = "Nerscylla",
    EM0071_00_0 = "Gore Magala", EM0100_51_0 = "Guardian Fulgur Anjanath",
    EM0113_51_0 = "Guardian Ebony Odogaron", EM0150_00_0 = "Doshaguma",
    EM0150_50_0 = "Guardian Doshaguma", EM0151_00_0 = "Balahara", EM0152_00_0 = "Chatacabra",
    EM0153_00_0 = "Quematrice", EM0154_00_0 = "Lala Barina", EM0155_00_0 = "Rompopolo",
    EM0156_00_0 = "Rey Dau", EM0157_00_0 = "Uth Duna", EM0158_00_0 = "Nu Udra",
    EM0159_00_0 = "Ajarakan", EM0160_00_0 = "Arkveld", EM0160_50_0 = "Guardian Arkveld",
    EM0161_00_0 = "Hirabami", EM0162_00_0 = "Jin Dahaad", EM0163_00_0 = "Xu Wu",
    EM0164_50_0 = "Zoh Shia",
}

local function v3(x, y, z) return Vector3f.new(x, y, z) end

local function manager()
    return sdk.get_managed_singleton(MGR)
end

local function addr(obj)
    local ok, a = pcall(function() return obj:get_address() end)
    return ok and a or nil
end

------------------------------------------------------------------------
-- Reading game objects into plain tables (for the JSON reports)
------------------------------------------------------------------------

local function describe(v, depth)
    local t = type(v)
    if t == "nil" or t == "boolean" or t == "number" or t == "string" then return v end
    -- vectors and quaternions
    local okv, vec = pcall(function()
        if type(v.x) == "number" and type(v.y) == "number" and type(v.z) == "number" then
            return { x = v.x, y = v.y, z = v.z, w = type(v.w) == "number" and v.w or nil }
        end
        return nil
    end)
    if okv and vec then return vec end
    local okt, td = pcall(function() return v:get_type_definition() end)
    if not okt or not td then return tostring(v) end
    local out = { ["$type"] = tostring(td:get_full_name()) }
    if depth <= 0 then return out end
    local cur, guard = td, 0
    while cur and guard < 8 do
        local name = cur:get_full_name()
        if name == "System.Object" or name == "System.ValueType" then break end
        local okf, fields = pcall(cur.get_fields, cur)
        for _, f in ipairs(okf and fields or {}) do
            local oks, static = pcall(f.is_static, f)
            if not (oks and static) then
                local fname = f:get_name()
                local okr, fv = pcall(function() return v:get_field(fname) end)
                if okr then
                    local okd, d = pcall(describe, fv, depth - 1)
                    out[fname] = okd and d or "<error>"
                else
                    out[fname] = "<unreadable>"
                end
            end
        end
        local okp, parent = pcall(cur.get_parent_type, cur)
        cur = okp and parent or nil
        guard = guard + 1
    end
    return out
end

-- A copy of a plain managed object. Returns the copy and how it was made.
local function clone_object(obj)
    local ok, copy = pcall(function() return obj:call("MemberwiseClone") end)
    if ok and copy ~= nil then return copy:add_ref(), "MemberwiseClone" end
    -- fall back to: new instance + copy every field
    local ok2, inst = pcall(function()
        local td = obj:get_type_definition()
        local fresh = sdk.create_instance(td:get_full_name())
        if not fresh then error("create_instance failed") end
        fresh = fresh:add_ref()
        pcall(function() fresh:call(".ctor()") end)
        local cur, guard = td, 0
        while cur and guard < 8 do
            local name = cur:get_full_name()
            if name == "System.Object" then break end
            for _, f in ipairs(cur:get_fields()) do
                if not f:is_static() then
                    local fname = f:get_name()
                    pcall(function() fresh:set_field(fname, obj:get_field(fname)) end)
                end
            end
            cur = cur:get_parent_type()
            guard = guard + 1
        end
        return fresh
    end)
    if ok2 and inst then return inst, "field copy" end
    return nil, "failed: " .. tostring(inst)
end

------------------------------------------------------------------------
-- Watching the game's own spawn requests
------------------------------------------------------------------------

M.hook_status = "not installed"
M.captures = {}        -- plain tables, newest last (saved to spawn_captures.json)
M.boss_template = nil  -- { arg, sub, ctx_id, sync, em_id, enum }
M.in_own_call = false
M.last_request = nil
M.hook_calls = 0       -- how often the game (or we) asked for an enemy
M.hook_error = nil     -- first error inside the hook, if any

local inbox = {}       -- filled by the hook, emptied by M.update()
local events = {}      -- short text notes from the lighter hooks
local frame = 0
local captures_dirty_at = nil
local logged_captures = 0

local function i32(ptr)
    local v = sdk.to_int64(ptr) & 0xFFFFFFFF
    if v >= 0x80000000 then v = v - 0x100000000 end
    return v
end

local function enum_name(type_name, value)
    local _, by_value = util.enum(type_name)
    return by_value and value ~= nil and by_value[value] or nil
end

local function is_large(em)
    return type(em) == "string" and em:match("^EM0") ~= nil
end

local small_seen = 0

-- Pre-hook of requestCreate. Hook argument layout (REFramework):
--   args[2] = this, args[3..8] = the six parameters.
-- Small monsters, fish, insects... also come through here; for those only
-- the first few are noted, and nothing is copied.
local function on_request_create(args)
    M.hook_calls = M.hook_calls + 1
    local ok_hook, hook_err = pcall(function()
        local mgr = manager()
        if not mgr or sdk.to_int64(args[2]) ~= mgr:get_address() then
            if not M.layout_warned then
                M.layout_warned = true
                events[#events + 1] = "requestCreate: unexpected argument layout - not reading it"
            end
            return
        end
        local arg = sdk.to_managed_object(args[5])
        if not arg then return end
        local em_id = arg:call("get_EmID")
        local em = enum_name("app.EnemyDef.ID", em_id) or tostring(em_id)
        local large = is_large(em)
        if not large then
            small_seen = small_seen + 1
            if small_seen > 8 then return end
        end
        if #inbox >= 100 then return end
        local rec = {
            em_id = em_id, em = em, large = large,
            sub = i32(args[3]),
            ctx_id = i32(args[4]),
            sync = i32(args[6]),
            has_parent = sdk.to_int64(args[7]) ~= 0,
            has_callback = sdk.to_int64(args[8]) ~= 0,
            ours = M.in_own_call == true,
            frame = frame,
        }
        if large and not rec.ours then
            -- the game may reuse its argument object, so keep a copy made now
            local copy, how = clone_object(arg)
            rec.arg, rec.clone = copy, how
            if copy then
                pcall(function()
                    local tr = copy:call("get_Transform")
                    local tr_copy = tr and clone_object(tr)
                    if tr_copy then
                        util.method(ARG_BASE, "set_Transform(app.cContextTransform)"):call(copy, tr_copy)
                    end
                end)
            end
            -- what else the game handed over, to be able to repeat the call as it was
            if rec.has_parent then
                pcall(function() rec.parent = sdk.to_managed_object(args[7]):add_ref() end)
            end
            if rec.has_callback then
                pcall(function() rec.callback = sdk.to_managed_object(args[8]):add_ref() end)
            end
        end
        inbox[#inbox + 1] = rec
    end)
    if not ok_hook and not M.hook_error then
        M.hook_error = tostring(hook_err)
        events[#events + 1] = "error while reading a spawn request: " .. M.hook_error
    end
    return sdk.PreHookResult.CALL_ORIGINAL
end

-- Lighter hooks: only note that the call happened and its first numbers.
local function watch(td, name, nargs)
    local m = td:get_method(name)
    if not m then return false end
    local count = 0
    sdk.hook(m, function(args)
        if count < 12 then
            count = count + 1
            pcall(function()
                local vals = {}
                for i = 1, nargs do vals[i] = tostring(i32(args[2 + i])) end
                events[#events + 1] = "game called " .. name .. "(" .. table.concat(vals, ", ") .. ")"
            end)
        end
        return sdk.PreHookResult.CALL_ORIGINAL
    end, function(ret) return ret end)
    return true
end

function M.install_hooks()
    if M.hook_status ~= "not installed" then return end
    local ok, err = pcall(function()
        local td = sdk.find_type_definition(MGR)
        if not td then error("type not found: " .. MGR) end
        local m = td:get_method("requestCreate")
        if not m then error("method not found: requestCreate") end
        local okn, n = pcall(m.get_num_params, m)
        if okn and type(n) == "number" and n ~= 6 then
            error("requestCreate takes " .. tostring(n) .. " parameters, expected 6")
        end
        sdk.hook(m, on_request_create, function(ret) return ret end)
        pcall(watch, td, "createMainTargetContext", 2)
        pcall(watch, td, "requestChangeLayout", 3)
        pcall(watch, td, "requestBossInitPosition", 4)
    end)
    M.hook_status = ok and "watching" or ("FAILED: " .. tostring(err))
    util.log("spawn watcher: " .. M.hook_status)
end

local function current_stage()
    local stage
    pcall(function()
        local mfm = sdk.get_managed_singleton("app.MasterFieldManager")
        stage = enum_name("app.FieldDef.STAGE", mfm:get_CurrentStage())
    end)
    return stage
end

local function process_capture(rec)
    local arg = rec.arg
    local em_id, em = rec.em_id, rec.em
    local stage = current_stage() -- may still be the previous map while loading
    local entry = {
        frame = rec.frame, ours = rec.ours, em_id = em_id, em = em, stage = stage,
        sub = rec.sub, sub_name = enum_name("app.EnemyDef.CONTEXT_SUB_CATEGORY", rec.sub),
        ctx_id = rec.ctx_id,
        sync = rec.sync, sync_name = enum_name("app.EnemyDef.SYNC_TYPE", rec.sync),
        has_parent = rec.has_parent, has_callback = rec.has_callback, clone = rec.clone,
    }
    if arg then
        local okd, d = pcall(describe, arg, 3)
        entry.arg = okd and d or ("<describe failed: " .. tostring(d) .. ">")
    end
    M.captures[#M.captures + 1] = entry
    if #M.captures > 80 then table.remove(M.captures, 1) end
    captures_dirty_at = frame

    if arg and rec.large and not rec.ours then
        M.boss_template = { arg = arg, sub = rec.sub, ctx_id = rec.ctx_id, sync = rec.sync,
            parent = rec.parent, callback = rec.callback,
            em_id = em_id, enum = em, stage = nil, entry = entry }
        pcall(M.save_seed, entry)
        util.log(string.format("spawn watcher: learned from the game's spawn of %s (sub %s, id %s, sync %s, callback %s)",
            em, tostring(entry.sub_name or rec.sub), tostring(rec.ctx_id), tostring(entry.sync_name or rec.sync),
            tostring(rec.has_callback)))
    elseif logged_captures < 6 then
        logged_captures = logged_captures + 1
        util.log(string.format("spawn watcher: %s spawn request for %s (sub %s, id %s)",
            rec.ours and "our" or "game", em, tostring(entry.sub_name or rec.sub), tostring(rec.ctx_id)))
    end
end

local ENUMS = { "app.EnemyDef.CONTEXT_SUB_CATEGORY", "app.EnemyDef.SYNC_TYPE", "app.EnemyDef.ROLE_ID",
    "app.EnemyDef.LEGENDARY_ID", "app.EnemyDef.CREATE_OPTION_BIT", "app.EnemyDef.CATEGORY",
    "app.EnemyUtil.CREATE_TYPE", "app.ContextLayouter.ENEMY_LAYOUT_TYPE", "app.NAV_SAFE_POS",
    "app.EnemyDef.LAYOUT_CHANGE_TYPE", "app.EnemyDef.ID", "via.Language",
    "app.QuestDef.EM_REWARD_RANK", "app.QuestDef.EM_REWARD_RANK_Fixed", "app.QuestDef.RANK" }

-- The template's map is only known for sure once that monster is seen
-- alive next to the hunter. Spawning on another map is then refused: the
-- parent object / callback kept with the template belong to that map.
local function confirm_template_stage()
    local t = M.boss_template
    if not t or t.stage then return end
    for _, b in ipairs(enemy.bosses()) do
        if b.em_id == t.em_id then
            t.stage = current_stage()
            if t.entry then t.entry.confirmed_stage = t.stage end
            return
        end
    end
end

local function save_captures()
    local enums = {}
    for _, name in ipairs(ENUMS) do
        local by_name = util.enum(name)
        enums[name] = by_name or "<not found>"
    end
    util.save_json("spawn_captures.json", {
        hook_status = M.hook_status,
        hook_calls = M.hook_calls,
        hook_error = M.hook_error,
        template = M.boss_template and M.boss_template.entry or nil,
        captures = M.captures,
        enums = enums,
    }, true)
end

-- Writes spawn_captures.json now (also when nothing was captured, so that
-- "the game never called requestCreate" can be told from the outside).
function M.save_state()
    captures_dirty_at = nil
    return pcall(save_captures)
end

-- Called every game update.
function M.update()
    frame = frame + 1
    if frame % 60 == 0 then pcall(confirm_template_stage) end
    if #events > 0 then
        local list = events
        events = {}
        for _, s in ipairs(list) do util.log("spawn watcher: " .. s) end
    end
    if #inbox > 0 then
        local list = inbox
        inbox = {}
        for _, rec in ipairs(list) do
            local ok, err = pcall(process_capture, rec)
            if not ok then util.log("ERROR spawn capture: " .. tostring(err)) end
        end
    end
    if captures_dirty_at and frame - captures_dirty_at > 180 then
        captures_dirty_at = nil
        pcall(save_captures)
    end
end

function M.status_text()
    if M.hook_status ~= "watching" then return "spawn watcher " .. M.hook_status end
    local t = M.boss_template
    if not t then
        local can, why = M.can_build()
        if can then return "Ready (will put the spawn request together itself - experimental)." end
        return "Not ready: " .. tostring(why) .. ". Requests of the game seen: " .. tostring(M.hook_calls)
    end
    if t.built then return "Ready (spawn request put together from " .. tostring(t.entry.source) .. " - experimental)." end
    return "Ready (learned from the game's spawn of " .. tostring(t.enum)
        .. (t.stage and (" on " .. tostring(t.stage)) or "") .. ")."
end

------------------------------------------------------------------------
-- Monster list
------------------------------------------------------------------------

local function ascii_name(s)
    if type(s) ~= "string" or s == "" then return nil end
    if s:find("[\128-\255]") or s:find("<", 1, true) or s:find("#", 1, true) then return nil end
    return s
end

-- Returns the game's name for a monster: English if possible, else the
-- current language (which may not be drawable in the menu font).
local function game_name(em_id)
    local guid
    if not pcall(function() guid = util.static("app.EnemyDef", "EnemyName(app.EnemyDef.ID)", em_id) end) then
        return nil, nil
    end
    local english, native
    pcall(function()
        local langs = util.enum("via.Language")
        local en = langs and langs.English
        if en == nil then return end
        english = util.static("via.gui.message", "get(System.Guid, via.Language)", guid, en)
    end)
    pcall(function() native = util.static("via.gui.message", "get(System.Guid)", guid) end)
    if type(english) ~= "string" then english = nil end
    if type(native) ~= "string" then native = nil end
    return english, native
end

M.list = nil     -- { { id, enum, label } ... } sorted by label
M.labels = nil   -- the labels alone, for the combo box

-- Builds the list of large monsters this game version knows.
function M.build_list()
    local by_name = util.enum("app.EnemyDef.ID")
    local list = {}
    for name, value in pairs(by_name or {}) do
        if type(name) == "string" and name:match("^EM0%d%d%d_%d%d_%d$") then
            local english, native = game_name(value)
            local has_name = (english and english ~= "") or (native and native ~= "")
            local nice = ascii_name(english) or NAMES[name] or ascii_name(native)
            if nice then
                list[#list + 1] = { id = value, enum = name, label = nice .. "  [" .. name:sub(1, 9) .. "]" }
            elseif has_name and not (native or ""):find("#", 1, true) then
                -- a real monster whose name cannot be drawn: show its code
                list[#list + 1] = { id = value, enum = name, label = name }
            end
        end
    end
    if #list == 0 then util.log("monster list: nothing found (enum app.EnemyDef.ID missing?)") end
    table.sort(list, function(a, b) return a.label < b.label end)
    local labels = {}
    for i, item in ipairs(list) do labels[i] = item.label end
    M.list, M.labels = list, labels
    util.log("monster list: " .. #list .. " large monsters")
    return list
end

-- Monsters that were asked for on a map and never appeared there ("ST401:EM0164_50_0" = true).
-- The game does not bring every monster to every map: Zoh Shia never came to the arena
-- (2026-12-23, three requests the game took and did nothing with). Kept in spawn_failed.json.
M.unavailable = nil
M.WAIT_SECONDS = 12       -- a monster that is going to appear is there within a second (38 spawns: 20 updates at most)
M.last_result = nil       -- { ok, text }: how the last request ended, for the menu

local function unavailable()
    if not M.unavailable then
        local saved = util.load_json("spawn_failed.json")
        M.unavailable = type(saved) == "table" and saved or {}
    end
    return M.unavailable
end

local function set_unavailable(stage, enum, value)
    local t = unavailable()
    local key = tostring(stage) .. ":" .. tostring(enum)
    if (t[key] == true) == (value == true) then return end
    t[key] = value and true or nil
    M.labels_stage = nil
    util.save_json("spawn_failed.json", t, true)
end

-- The labels for the combo box on this map: a monster that did not appear here says so.
function M.list_labels(stage)
    if not M.list then return M.labels end
    if M.labels_stage ~= stage or not M.stage_labels then
        local t, out = unavailable(), {}
        for i, item in ipairs(M.list) do
            out[i] = item.label .. (t[tostring(stage) .. ":" .. item.enum] and "   (did not appear on this map)" or "")
        end
        M.stage_labels, M.labels_stage = out, stage
    end
    return M.stage_labels
end

function M.index_of(enum)
    for i, item in ipairs(M.list or {}) do
        if item.enum == enum then return i end
    end
    return nil
end

function M.label_of(em_id)
    for _, item in ipairs(M.list or {}) do
        if item.id == em_id then return item.label end
    end
    return enum_name("app.EnemyDef.ID", em_id) or tostring(em_id)
end

------------------------------------------------------------------------
-- Spawning
------------------------------------------------------------------------

-- Writes `pos` into (a private copy of) the transform of a create arg.
-- Only members that are clearly a position are touched.
local function set_arg_position(arg, pos)
    local tr = arg:call("get_Transform")
    if not tr then error("spawn data has no transform") end
    local copy = clone_object(tr)
    if not copy then error("transform could not be copied") end
    local td = copy:get_type_definition()
    local target = v3(pos.x, pos.y, pos.z)
    local done
    for _, sig in ipairs({ "set_Position(via.vec3)", "set_Pos(via.vec3)" }) do
        local m = td:get_method(sig)
        if m then
            m:call(copy, target)
            done = sig
            break
        end
    end
    if not done then
        local cur, guard = td, 0
        while cur and guard < 6 and not done do
            for _, f in ipairs(cur:get_fields()) do
                local fname = f:get_name()
                local ft = f:get_type()
                if not f:is_static() and ft and ft:get_full_name() == "via.vec3"
                    and fname:lower():find("pos", 1, true) then
                    copy:set_field(fname, target)
                    done = "field " .. fname
                    break
                end
            end
            cur = cur:get_parent_type()
            guard = guard + 1
        end
    end
    if not done then error("no position member on " .. tostring(td:get_full_name())) end
    util.method(ARG_BASE, "set_Transform(app.cContextTransform)"):call(arg, copy)
    return done
end

------------------------------------------------------------------------
-- Spawn data put together from scratch
--
-- The game only calls requestCreate itself for monsters that ARRIVE during a
-- quest; the first monster of an arena quest is made another way
-- (createMainTargetContext). Waiting for a request to copy can therefore
-- take minutes, or never happen in a quest with one monster. So when there
-- is nothing to copy, the request data is built here: a new
-- app.cContextCreateArg_Enemy filled through its own setters with the
-- values of a request that is known to work, plus what the monster that is
-- on the map right now says about itself (difficulty, role, crown).
------------------------------------------------------------------------

M.allow_build = true

-- The game's own request captured in the user's game on 2026-12-21 (arena,
-- second monster of a quest). Replaying it worked for four different monsters.
local BUILTIN_SEED = {
    ST401 = {
        source = "built-in values", sub = 1, sync = 1, ctx_id = 1572865,
        fields = {
            AreaMoveRouteID = 980622933, AreaNo = 255, CocoonWaitTime = 180.0, DifficultyAdjustRange = 0,
            EventTargetID = -1, ExSpawnUniqueIndex = -1, GroupConfigHash = 0, GroupID = 0, ID = -1,
            IsMainTarget = true, LayoutKeepID = -1, LayoutTagValue = 0, LayoutType = 0, LegendaryID = 2,
            ModelRandomWidth = 100, NpcGroupAIType = -1, OptionTag = 1, RoleID = 0, StageNo = 9,
            StoryTargetID = 103,
        },
        guid = { mData1 = 221187596, mData2 = 52075, mData3 = 17077, bytes = { 177, 216, 95, 81, 229, 169, 119, 103 } },
    },
}
local FLOAT_FIELDS = { CocoonWaitTime = true }

-- Turns a captured request (as written to spawn_captures.json) into a seed.
local function seed_from_entry(entry)
    if type(entry) ~= "table" or type(entry.arg) ~= "table" then return nil end
    local fields = {}
    for k, v in pairs(entry.arg) do
        local name = type(k) == "string" and k:match("^<(%w+)>k__BackingField$")
        if name and name ~= "EmID" and (type(v) == "number" or type(v) == "boolean") then fields[name] = v end
    end
    local guid = nil
    local g = entry.arg["<DifficultyRankId>k__BackingField"]
    if type(g) == "table" and type(g.mData1) == "number" then
        guid = { mData1 = g.mData1, mData2 = g.mData2, mData3 = g.mData3, bytes = {} }
        for i = 0, 7 do guid.bytes[i + 1] = g["mData4_" .. i] end
    end
    local stage = entry.confirmed_stage or entry.stage
    if type(stage) ~= "string" or type(entry.sub) ~= "number" or type(entry.ctx_id) ~= "number" then return nil end
    return { stage = stage, source = "the request saved from an earlier session", sub = entry.sub,
        sync = entry.sync, ctx_id = entry.ctx_id, fields = fields, guid = guid }
end

function M.save_seed(entry)
    local seed = seed_from_entry(entry)
    if seed then util.save_json("spawn_seed.json", seed, true) end
end

local file_seed_read, file_seed = false, nil

-- The values to build from on this map: saved from the user's own game if
-- there are any, otherwise the built-in ones.
local function seed_for(stage)
    if not file_seed_read then
        file_seed_read = true
        local saved = util.load_json("spawn_seed.json")
        if type(saved) == "table" and type(saved.fields) == "table" and type(saved.stage) == "string" then
            file_seed = saved
        end
    end
    if file_seed and file_seed.stage == stage then return file_seed end
    return stage and BUILTIN_SEED[stage] or nil
end

function M.can_build()
    if not M.allow_build then return false, "the game has not spawned a monster yet in this session" end
    local stage = current_stage()
    if not seed_for(stage) then return false, "no spawn values known for this map (" .. tostring(stage) .. ")" end
    return true
end

local function number_for(name, v)
    if type(v) ~= "number" then return v end
    if FLOAT_FIELDS[name] then return v + 0.0 end
    return math.tointeger(v) or v
end

-- Builds the spawn data and makes it the template. Returns true, or false
-- and the reason. Call it while the quest's monster is still on the map.
function M.build_template()
    local can, why = M.can_build()
    if not can then return false, why end
    local stage = current_stage()
    local seed = seed_for(stage)
    local note = { built = true, stage = stage, confirmed_stage = stage, source = seed.source or "saved values",
        sub = seed.sub, sync = seed.sync, ctx_id = seed.ctx_id, set = {}, skipped = {} }
    local ok, err = pcall(function()
        local arg = sdk.create_instance(ARG)
        if not arg then error("could not create " .. ARG) end
        arg = arg:add_ref()
        pcall(function() arg:call(".ctor()") end)
        local td = arg:get_type_definition()
        for name, value in pairs(seed.fields) do
            local m = td:get_method("set_" .. name)
            if m then
                m:call(arg, number_for(name, value))
                note.set[#note.set + 1] = name
            else
                note.skipped[#note.skipped + 1] = name
            end
        end
        table.sort(note.set)
        -- what the monster on the map says about itself beats the saved values
        local live = nil
        for _, b in ipairs(enemy.bosses()) do
            if not b.dead then live = b break end
        end
        local guid_from = nil
        if live then
            note.live = live.id_name
            pcall(function()
                local ctx = live.info:get_Context():get_Em()
                local g = ctx:get_DifficultyRankId()
                if g ~= nil then
                    util.method(ARG, "set_DifficultyRankId(System.Guid)"):call(arg, g)
                    guid_from = "the monster on the map"
                end
                local role, legend = ctx:get_RoleID(), ctx:get_LegendaryID()
                if type(role) == "number" then td:get_method("set_RoleID"):call(arg, role) end
                if type(legend) == "number" then td:get_method("set_LegendaryID"):call(arg, legend) end
                note.role = type(role) == "number" and role or nil
                note.legendary = type(legend) == "number" and legend or nil
            end)
        end
        if not guid_from and seed.guid then
            local g = ValueType.new(sdk.find_type_definition("System.Guid"))
            g:set_field("mData1", math.tointeger(seed.guid.mData1) or seed.guid.mData1)
            g:set_field("mData2", math.tointeger(seed.guid.mData2) or seed.guid.mData2)
            g:set_field("mData3", math.tointeger(seed.guid.mData3) or seed.guid.mData3)
            for i = 0, 7 do
                local byte = seed.guid.bytes and seed.guid.bytes[i + 1]
                if type(byte) == "number" then g:set_field("mData4_" .. i, math.tointeger(byte) or byte) end
            end
            util.method(ARG, "set_DifficultyRankId(System.Guid)"):call(arg, g)
            guid_from = "saved values"
        end
        note.difficulty_from = guid_from or "nothing (left empty)"
        -- a transform of its own: the position is set per request
        local tr = nil
        if live then
            pcall(function()
                local src = live.info:get_Context():get_Transform()
                if src then tr = clone_object(src) end
            end)
        end
        if tr then
            note.transform_from = "the monster on the map"
        else
            tr = sdk.create_instance("app.cContextTransform")
            if not tr then error("could not create app.cContextTransform") end
            tr = tr:add_ref()
            pcall(function() tr:call(".ctor()") end)
            pcall(function() tr:call("set_LocalScale(via.vec3)", v3(1, 1, 1)) end)
            pcall(function() tr:call("set_Rotation(via.Quaternion)", Quaternion.new(1, 0, 0, 0)) end)
            note.transform_from = "new"
        end
        util.method(ARG_BASE, "set_Transform(app.cContextTransform)"):call(arg, tr)
        pcall(function() note.arg = describe(arg, 2) end)
        M.boss_template = { arg = arg, sub = seed.sub, ctx_id = seed.ctx_id, sync = seed.sync,
            parent = nil, callback = nil, em_id = nil, enum = "built", stage = stage, entry = note, built = true }
    end)
    if not ok then
        note.error = tostring(err)
        M.last_build = note
        return false, "could not put the spawn request together: " .. tostring(err)
    end
    M.last_build = note
    captures_dirty_at = frame
    util.log(string.format("spawn: put the spawn request together myself (from %s; difficulty from %s; %d values set)",
        tostring(note.source), tostring(note.difficulty_from), #note.set))
    return true
end

------------------------------------------------------------------------
-- Strength: the rows of the game's difficulty table
--
-- How strong a monster is (health, attack, part health...) is a row of
-- app.user_data.EmParamDifficulty2, named by a Guid; a quest names it by a
-- "reward rank" (1..10) and a "grade". A spawn request carries that Guid.
-- The request made here takes it from the quest's own monster, so every
-- monster is as strong as that one (measured 2026-12-22: an arch-tempered
-- Arkveld got 48019 health from the row of an arena quest's Rey Dau - rank 10,
-- grade 5, health rate 7.3) unless another row is asked for.
--
-- The rows are read once. Their Guids come from app.EnemyUtil (row number ->
-- Guid, checked against the game's own Guid -> row number); their numbers
-- from the table itself, which is looked for by its type among the enemy
-- manager's data (the name of the field that holds it is not known).
------------------------------------------------------------------------

M.strength = nil     -- { rows, ranks, table_at, partial, note } once read, or { error = "..." }
M.rank_labels = nil  -- for the menu: "As the quest's monster", then one label per rank
M.unit_hp = {}       -- "monster id:variant" -> health a monster of that kind has per 1.0 of health rate
local strength_tries = 0

-- (kept from session to session: the menu can say what a strength means for a monster
-- without that monster having to be spawned first each time)
do
    local seen = util.load_json("strength_seen.json")
    for k, v in pairs(type(seen) == "table" and seen or {}) do
        if type(k) == "string" and type(v) == "number" and v > 0 then M.unit_hp[k] = v end
    end
end

local PARAM = "app.user_data.EmParamDifficulty2"

local function row_guid(i)
    return util.static("app.EnemyUtil", "getDifficultyRankID(System.Int32)", i)
end

local function row_of(guid)
    local v = util.static("app.EnemyUtil", "getDifficultyRate2Index(System.Guid)", guid)
    return type(v) == "number" and v or nil
end

-- Looks for an object of type `want` among the fields of `obj` and - `depth`
-- levels down - of the user data it holds. Returns the object and the way to it.
local function find_by_type(obj, want, depth, path)
    local ok, td = pcall(function() return obj:get_type_definition() end)
    if not ok or not td then return nil end
    local later = {}
    local cur, guard = td, 0
    while cur and guard < 6 do
        local okn, name = pcall(cur.get_full_name, cur)
        if not okn or name == "System.Object" or name == "via.UserData" or name == "via.Behavior"
            or name == "via.Component" then
            break
        end
        local okf, fields = pcall(cur.get_fields, cur)
        for _, f in ipairs(okf and fields or {}) do
            local oks, static = pcall(f.is_static, f)
            local okt, ftn = pcall(function() return f:get_type():get_full_name() end)
            if not (oks and static) and okt and type(ftn) == "string" then
                local fname = f:get_name()
                if ftn == want then
                    local okv, v = pcall(function() return obj:get_field(fname) end)
                    if okv and v ~= nil then return v, path .. "." .. fname end
                elseif depth > 0 and ftn:find("^app%.user_data%.") and not ftn:find("[%[<]") then
                    later[#later + 1] = fname
                end
            end
        end
        local okp, parent = pcall(cur.get_parent_type, cur)
        cur = okp and parent or nil
        guard = guard + 1
    end
    for _, fname in ipairs(later) do
        local okv, v = pcall(function() return obj:get_field(fname) end)
        if okv and v ~= nil then
            local found, p = find_by_type(v, want, depth - 1, path .. "." .. fname)
            if found then return found, p end
        end
    end
    return nil
end

local function whole(v)
    return type(v) == "number" and (math.tointeger(v) or math.floor(v)) or nil
end

-- What the menu says for a row; with about how much health the chosen monster would have, if known.
local function row_label(r, hp)
    local parts = {}
    if r.health then parts[#parts + 1] = string.format("health %.2f", r.health) end
    if r.attack then parts[#parts + 1] = string.format("attack %.2f", r.attack) end
    parts[#parts + 1] = "grade " .. tostring(r.grade or "?")
    local text = table.concat(parts, "   ")
    if hp then text = text .. string.format("   -> about %.0f HP", hp) end
    return text .. "   (row " .. r.row .. ")"
end

-- A plain list of the numbers in the fields `prefix` .. M3 / M2 / M1 / 0 / P1 / P2 / P3 of the
-- objects in an array of the table (how a monster's strength "floats" from run to run).
local function steps_of(param, field, prefix)
    local list = {}
    for _, e in ipairs(param:get_field(field):get_elements()) do
        local row, any = {}, false
        for i, step in ipairs({ "M3", "M2", "M1", "0", "P1", "P2", "P3" }) do
            local ok, v = pcall(function() return e:get_field(prefix .. step) end)
            row[i] = ok and type(v) == "number" and v or 0
            any = any or (ok and type(v) == "number")
        end
        if any and #list < 64 then list[#list + 1] = row end
    end
    return #list > 0 and list or nil
end

local function read_strength()
    local out = { rows = {}, ranks = {} }
    -- a row number must mean the same both ways, or no row is ever asked for by number
    out.check = {}
    for i = 0, 1 do
        local g = row_guid(i)
        local id, back = enemy.guid_text(g), g ~= nil and row_of(g) or nil
        out.check[#out.check + 1] = { row = i, id = id, back = back }
        if not id or back ~= i then error("row " .. i .. " of the table does not read back as itself") end
    end
    local param, path = find_by_type(manager(), PARAM, 2, "EnemyManager")
    out.table_at = path
    local count = nil
    if param then
        pcall(function()
            count = whole(param:get_field("_DifficultyRateDict"):call("get_Count"))
            if count and (count < 2 or count > 2000) then count = nil end
        end)
    end
    if not count then
        -- how long the table is is not known: only rows that are known to exist are asked for
        for _, b in ipairs(enemy.bosses()) do
            local a = enemy.about(b)
            local r = whole(a and a.strength and a.strength.row)
            if r and r >= 1 and (not count or r + 1 > count) then count = r + 1 end
        end
        if not count then error("the table's length is not known and no monster is on the map") end
        out.partial = true
        out.note = "the table's length is not known: rows above " .. (count - 1) .. " were not read"
    end
    local groups = {}
    for i = 0, count - 1 do
        local g = row_guid(i)
        local id = enemy.guid_text(g)
        if not id or row_of(g) ~= i then
            out.note = (out.note and (out.note .. "; ") or "") .. "stopped at row " .. i
            break
        end
        local r = { row = i, id = id }
        pcall(function() r.rank = whole(util.static("app.EnemyUtil", "getRewardRankFromDifficulty(System.Guid)", g)) end)
        pcall(function() r.grade = whole(util.static("app.EnemyUtil", "getRewardGradeFromDifficulty(System.Guid)", g)) end)
        if param then
            pcall(function()
                local rate = param:call("getDifficultyRate(System.Guid)", g)
                local function num(getter)
                    local v = rate:call(getter)
                    return type(v) == "number" and v or nil
                end
                r.health, r.attack, r.parts = num("get_Health"), num("get_Attack"), num("get_PartsVital")
            end)
        end
        out.rows[#out.rows + 1] = r
        local rank = r.rank or 0
        if not groups[rank] then
            groups[rank] = { rank = rank, label = rank > 0 and ("Rank " .. rank) or "No rank", rows = {}, labels = {} }
            out.ranks[#out.ranks + 1] = groups[rank]
        end
        local list = groups[rank].rows
        list[#list + 1] = r
    end
    if #out.rows == 0 then error("no row could be read") end
    table.sort(out.ranks, function(a, b) return a.rank < b.rank end)
    for _, group in ipairs(out.ranks) do
        -- Rows that are alike in what shows are one choice, the first of them (read 2026-12-22:
        -- 190 rows, in rank 10 three with health 7.30 / attack 7.00 and two with 12.15 / 7.00 -
        -- quests have rows of their own). The choices go by health, the weakest first.
        local options, first = {}, {}
        for _, r in ipairs(group.rows) do
            local key = table.concat({ tostring(r.grade), tostring(r.health), tostring(r.attack), tostring(r.parts) }, "|")
            if r.health and first[key] then
                r.rep = first[key]
            else
                if r.health then first[key] = r end
                options[#options + 1] = r
            end
        end
        table.sort(options, function(a, b)
            if (a.health or 0) ~= (b.health or 0) then return (a.health or 0) < (b.health or 0) end
            if (a.attack or 0) ~= (b.attack or 0) then return (a.attack or 0) < (b.attack or 0) end
            if (a.grade or 0) ~= (b.grade or 0) then return (a.grade or 0) < (b.grade or 0) end
            return a.row < b.row
        end)
        group.rows = options
        for i, r in ipairs(options) do group.labels[i] = row_label(r) end
    end
    if param then
        pcall(function() out.random_rates = steps_of(param, "_RandomRateTblArray", "_Value") end)
        pcall(function() out.random_probs = steps_of(param, "_RandomProbabilityTblArray", "_Prob") end)
    end
    return out
end

-- Reads the table (once; a few tries, the game may not be ready). Call it
-- from the game's update while a monster is on the map.
function M.update_strength()
    if M.strength or strength_tries >= 4 then return end
    strength_tries = strength_tries + 1
    local ok, res = pcall(read_strength)
    if ok then
        M.strength = res
        M.rank_labels = { "As the quest's monster" }
        for _, group in ipairs(res.ranks) do M.rank_labels[#M.rank_labels + 1] = group.label end
        util.log(string.format("strength: %d rows of the game's difficulty table read (%s)%s", #res.rows,
            res.table_at and ("table at " .. res.table_at) or "the table itself was not found: no health / attack numbers",
            res.note and (" - " .. res.note) or ""))
        -- (the same row objects are in rows and in ranks, and point at each other: the file gets a plain list)
        local plain = {}
        for i, r in ipairs(res.rows) do
            plain[i] = { row = r.row, id = r.id, rank = r.rank, grade = r.grade, health = r.health, attack = r.attack,
                parts = r.parts, same_as = r.rep and r.rep.row or nil }
        end
        util.save_json("difficulty_table.json", { rows = plain, table_at = res.table_at, partial = res.partial,
            note = res.note, check = res.check, random_rates = res.random_rates, random_probs = res.random_probs }, true)
    elseif strength_tries >= 4 then
        M.strength = { error = tostring(res), rows = {}, ranks = {} }
        util.log("strength: the game's difficulty table could not be read - " .. tostring(res))
        util.save_json("difficulty_table.json", { error = tostring(res) }, true)
    end
end

-- Forgets the table, so that it is read again.
function M.forget_strength()
    M.strength, M.rank_labels, strength_tries = nil, nil, 0
end

-- The row with this Guid (as text), or nil.
function M.row_by_id(id)
    if not id or not M.strength then return nil end
    for _, r in ipairs(M.strength.rows) do
        if r.id == id then return r end
    end
    return nil
end

-- Where a row is in the menu: the number of its rank's group and its place in it (for a row
-- that is like another one: the place of that one).
function M.place_of(row)
    row = row and row.rep or row
    for gi, group in ipairs(M.strength and M.strength.ranks or {}) do
        for ri, r in ipairs(group.rows) do
            if r == row then return gi, ri end
        end
    end
    return nil
end

-- The row the spawn data asks for when no other is chosen (that of the quest's monster), or nil.
function M.template_row()
    local t = M.boss_template
    if not t or not t.arg or not M.strength then return nil end
    local row = nil
    pcall(function() row = M.row_by_id(enemy.guid_text(t.arg:call("get_DifficultyRankId"))) end)
    return row
end

-- The menu's labels for the rows of rank group `gi`, each with about how much health monster
-- `em_id` would have as variant `tier` (times `k`) where one of its kind was seen before.
function M.labels_for(gi, em_id, tier, k)
    local group = M.strength and M.strength.ranks[gi]
    if not group then return nil end
    local list = {}
    for i, r in ipairs(group.rows) do
        local hp = M.estimate_hp(em_id, tier, r.health)
        list[i] = row_label(r, hp and hp * (k or 1) or nil)
    end
    return list
end

-- The choice of rank group `gi` that is nearest in health to `health` (the first one when that
-- is not known).
function M.nearest_in(gi, health)
    local group = M.strength and M.strength.ranks[gi]
    if not group then return nil end
    local best, gap = group.rows[1], nil
    for _, r in ipairs(group.rows) do
        local d = health and r.health and math.abs(r.health - health) or nil
        if d and (gap == nil or d < gap) then best, gap = r, d end
    end
    return best
end

-- About how much health monster `em_id` has as variant `tier` (a value of
-- LEGENDARY_ID) at health rate `health`, from a monster of that kind seen
-- before. nil when none was.
function M.estimate_hp(em_id, tier, health)
    local unit = M.unit_hp[tostring(em_id) .. ":" .. tostring(tier)]
    return unit and health and unit * health or nil
end

-- The value of LEGENDARY_ID a spawn with variant `key` (of M.TIERS) asks for:
-- for "same" what the spawn data says. nil when that is not known yet.
function M.tier_for(key)
    if key ~= nil and key ~= "same" then return enemy.tier_value(key) end
    local e = M.boss_template and M.boss_template.entry
    if type(e) ~= "table" then return nil end
    if type(e.legendary) == "number" then return e.legendary end
    local v = type(e.arg) == "table" and e.arg["<LegendaryID>k__BackingField"] or nil
    return type(v) == "number" and v or nil
end

-- How much the game lets a monster's strength "float" from one spawn to the next. Its table
-- has four draws (read 2026-12-22, chances in percent for the steps -3 .. +3): none
-- (0 0 0 100 0 0 0), 0 0 25 50 25 0 0, 0 10 20 40 20 10 0 and 2 10 20 36 20 10 2; a step is
-- worth 2% in one of its two rate tables and 1.5% in the other. A spawn request carries a
-- "difficulty adjust range" (0 in the requests seen so far, and those monsters never floated):
-- taken here to be the number of that draw. Seen in the game 2026-12-22: with range 1 / 3 / 2 an
-- arch-tempered Arkveld got 1.00 / 1.04 / 0.98 of its usual health - steps of the 2% table, each
-- within its draw - and with range 0 always exactly the usual. Health goes by the 2% table.
M.FLOATS = { "No: the same every time", "A little (1 step each way)", "More (2 steps)", "Most (3 steps)" }

-- The variants a monster can be asked for. "same" leaves the request as it
-- is: the variant of the quest's own monster. The others are names of
-- app.EnemyDef.LEGENDARY_ID (see enemy.lua). The variant alone does not
-- change the strength row (but the game gives a tempered monster more health
-- on the same row: Arkveld x1.15, arch-tempered x1.265).
M.TIERS = {
    { key = "same", label = "As the quest's monster" },
    { key = "NONE", label = "Normal" },
    { key = "NORMAL", label = "Tempered" },
    { key = "KING", label = "Arch-tempered" },
}
M.tier_labels = {}
for i, t in ipairs(M.TIERS) do M.tier_labels[i] = t.label end

function M.tier_index(key)
    for i, t in ipairs(M.TIERS) do
        if t.key == key then return i end
    end
    return nil
end

-- Asks the game to create monster `em_id`.
--   opts.pos  : where (optional)
--   opts.tier : variant, a key of M.TIERS (optional; "same" = leave as it is)
--   opts.row  : strength, a row number of M.strength.rows (optional; nil = leave as it is)
--   opts.float: how far the strength may float, 0..3 (optional; 0 = leave as it is, see M.FLOATS)
--   opts.bare : do not pass on the parent object / callback the game used
-- Returns a report table; report.ok says whether the request went through
-- (not yet whether a monster appeared).
function M.request(em_id, opts)
    opts = opts or {}
    local rep = { em_id = em_id, em = enum_name("app.EnemyDef.ID", em_id), steps = {}, ok = false }
    local function step(name, fn)
        local ok, res = pcall(fn)
        rep.steps[#rep.steps + 1] = { name = name, ok = ok,
            note = (not ok) and tostring(res) or (type(res) == "string" and res or nil) }
        return ok
    end
    M.last_request = rep
    if not M.boss_template then
        local built, why = M.build_template()
        if not built then
            rep.refused = why
            return rep
        end
    end
    local tpl = M.boss_template
    rep.built = tpl.built == true
    local em = manager()
    if not em then
        rep.refused = "enemy manager not available"
        return rep
    end
    local here = current_stage()
    rep.stage, rep.template_stage = here, tpl.stage
    if tpl.stage and here and tpl.stage ~= here then
        rep.refused = "the spawn data is from another map (" .. tostring(tpl.stage)
            .. ") - retry or restart the quest here once"
        return rep
    end
    local arg, how = clone_object(tpl.arg)
    rep.clone, rep.template = how, tpl.enum
    if not arg then
        rep.refused = "could not copy the spawn data"
        return rep
    end
    local id_ok = step("set monster id", function()
        util.method(ARG, "set_EmID(app.EnemyDef.ID)"):call(arg, em_id)
        local back = arg:call("get_EmID")
        if back ~= em_id then error("id reads back as " .. tostring(back)) end
    end)
    if not id_ok then
        rep.refused = "could not set the monster id"
        return rep
    end
    -- makes the game load this monster's files before it is created
    step("load condition", function()
        util.method(ARG, "setupInstantiateCondition(app.EnemyDef.ID)"):call(arg, em_id)
    end)
    if opts.pos then
        step("position", function() return set_arg_position(arg, opts.pos) end)
    end
    if opts.tier ~= nil and opts.tier ~= "same" then
        rep.tier_asked = opts.tier
        local tier_ok = step("variant", function()
            local want = enemy.tier_value(opts.tier)
            if want == nil then error("the game knows no variant called " .. tostring(opts.tier)) end
            arg:get_type_definition():get_method("set_LegendaryID"):call(arg, want)
            local back = arg:call("get_LegendaryID")
            if back ~= want then error("variant reads back as " .. tostring(back)) end
        end)
        if not tier_ok then
            -- better no monster than another one than was asked for
            rep.refused = "could not set the variant (" .. tostring(opts.tier) .. ")"
            return rep
        end
    end
    pcall(function()
        local tier = arg:call("get_LegendaryID")
        if type(tier) == "number" then
            rep.tier = tier
            rep.tier_key = enemy.tier_name(tier)
        end
    end)
    if opts.row ~= nil then
        rep.row_asked = opts.row
        local row_ok = step("strength", function()
            -- only a row that was read from the game's table is ever asked for
            local known = nil
            for _, r in ipairs(M.strength and M.strength.rows or {}) do
                if r.row == opts.row then known = r end
            end
            if not known then error("row " .. tostring(opts.row) .. " is not in the table that was read") end
            local g = row_guid(known.row)
            if enemy.guid_text(g) ~= known.id then error("the table changed since it was read") end
            util.method(ARG, "set_DifficultyRankId(System.Guid)"):call(arg, g)
            local back = enemy.guid_text(arg:call("get_DifficultyRankId"))
            if back ~= known.id then error("strength reads back as " .. tostring(back)) end
            rep.row_id = known.id
        end)
        if not row_ok then
            rep.refused = "could not set the strength (row " .. tostring(opts.row) .. ")"
            return rep
        end
    end
    local float = math.max(0, math.min(#M.FLOATS - 1, math.tointeger(tonumber(opts.float) or 0) or 0))
    if float > 0 then
        local float_ok = step("float", function()
            arg:get_type_definition():get_method("set_DifficultyAdjustRange"):call(arg, float)
            local back = arg:call("get_DifficultyAdjustRange")
            if back ~= float then error("the range reads back as " .. tostring(back)) end
        end)
        if not float_ok then
            rep.refused = "could not set how far the strength floats"
            return rep
        end
        rep.float = float
    end
    rep.sub, rep.ctx_id, rep.sync = tpl.sub, tpl.ctx_id, tpl.sync
    local parent, callback = nil, nil
    if not opts.bare then parent, callback = tpl.parent, tpl.callback end
    rep.with_parent, rep.with_callback = parent ~= nil, callback ~= nil
    pcall(function() rep.arg = describe(arg, 3) end)

    M.in_own_call = true
    local ok, err = pcall(function()
        util.method(MGR, "requestCreate"):call(em, tpl.sub, tpl.ctx_id, arg, tpl.sync, parent, callback)
    end)
    M.in_own_call = false
    rep.ok = ok
    if not ok then rep.error = tostring(err) end
    return rep
end

-- Moves a character that already exists (same technique as lifting
-- characters onto the plane: transform + character controller warp).
local function place_object(go, pos)
    local cc = go:call("getComponent(System.Type)", sdk.typeof("via.physics.CharacterController"))
    local tr = go:call("get_Transform")
    if not cc then
        -- the controller may sit on another object: take the one at the monster's place
        local here = tr:call("get_Position")
        for _, c in ipairs(scene.find_components("via.physics.CharacterController")) do
            local ok, near = pcall(function()
                local p = c:call("get_GameObject"):call("get_Transform"):call("get_Position")
                local dx, dy, dz = p.x - here.x, p.y - here.y, p.z - here.z
                return dx * dx + dy * dy + dz * dz < 1.0
            end)
            if ok and near then
                cc = c
                tr = c:call("get_GameObject"):call("get_Transform")
                break
            end
        end
    end
    util.method("via.Transform", "set_Position(via.vec3)"):call(tr, v3(pos.x, pos.y, pos.z))
    if cc then cc:call("warp") end
    return cc ~= nil
end

local function place_boss(boss, pos)
    local go = boss.info:get_Object()
    if not go then error("monster has no game object") end
    return place_object(go, pos)
end

-- Puts the hunter somewhere else. Which way they face stays as it is.
function M.place_hunter(pos)
    local go = player.game_object()
    if not go then error("no hunter") end
    return place_object(go, pos)
end

-- A point `dist` metres in front of the hunter, at height `y` (or the
-- hunter's own height).
function M.point_in_front(dist, y)
    local p = player.position()
    if not p then return nil end
    local fx, fz = 0, 1
    pcall(function()
        local f = player.transform():call("get_AxisZ")
        local len = math.sqrt(f.x * f.x + f.z * f.z)
        if len > 0.01 then fx, fz = f.x / len, f.z / len end
    end)
    return { x = p.x + fx * dist, y = y or p.y, z = p.z + fz * dist }
end

-- Job: replace the monsters on the map by one `em_id`.
-- opts: { tag, distance, bare, ground_y = function() -> number|nil, on_done = function(ok),
--         clamp = function(pos) -> moved }   clamp may change pos.x / pos.z (keeps it inside the arena)
--
-- The game creates a monster at that monster's own start point, wherever it
-- is on the map, and ignores the position in the request. So the job moves
-- the monster once it exists, then watches it for a few seconds and moves it
-- again should the game put it back.
--
-- Second result: { waiting = function() -> is it waiting for the monster to appear,
--                  cancel = function(reason) -> give that waiting up,
--                  given_up = function() -> was it given up }.
-- opts.on_done(ok, out): out.restore = { em_id, tier, row } is the monster that was removed to
-- make room (so that it can be brought back when the new one does not come), out.cancelled is
-- set when the waiting was given up from outside.
function M.make_replace_job(em_id, opts)
    opts = opts or {}
    local phase, n, before, rep = "start", 0, {}, nil
    local settle = nil
    local asked_at, cancelled = nil, nil
    local out = { em_id = em_id, em = enum_name("app.EnemyDef.ID", em_id) }

    local function finish(ok, msg)
        out.ok, out.message = ok, msg
        util.log((ok and "spawn: " or "spawn FAILED: ") .. msg)
        M.last_result = { ok = ok, text = (ok and "" or "FAILED - ") .. msg }
        out.request = rep
        out.template = M.boss_template and M.boss_template.entry or nil
        util.save_json("spawn_" .. tostring(opts.tag or "last") .. ".json", out)
        if opts.on_done then pcall(opts.on_done, ok, out) end
        return nil
    end

    local function target_pos()
        local y = opts.ground_y and opts.ground_y() or nil
        local pos = M.point_in_front(opts.distance or 18, y and (y + 0.05) or nil)
        if pos and opts.clamp then
            local okc, moved = pcall(opts.clamp, pos)
            if okc and moved then out.clamped = true end
        end
        return pos
    end

    return function()
        n = n + 1
        if phase == "start" then
            if not M.boss_template then
                -- needs the monster that is still on the map: build before removing it
                local built, why = M.build_template()
                if not built then return finish(false, tostring(why)) end
            end
            out.removed = {}
            for _, b in ipairs(enemy.bosses()) do
                out.removed[#out.removed + 1] = b.id_name
                if not out.restore and not b.dead and b.em_id ~= nil then
                    -- what it was, should it have to be brought back
                    local about = enemy.about(b)
                    out.restore = { em_id = b.em_id, em = b.id_name, tier = about and about.tier_key or nil,
                        row = about and about.strength and about.strength.row or nil }
                end
                enemy.remove(b)
            end
            phase, n = "wait_gone", 0
            return 0.05
        elseif phase == "wait_gone" then
            if n % 10 ~= 0 then return 0.1 end
            local left = #enemy.bosses()
            if left > 0 and n < 300 then return 0.1 end
            if left > 0 then util.log("spawn: " .. left .. " old monster(s) still there after waiting - going on") end
            phase, n = "pause", 0
            return 0.15
        elseif phase == "pause" then
            -- a short breath so the game finishes dropping the old monster
            if n < 30 then return 0.15 end
            before = {}
            for _, b in ipairs(enemy.bosses()) do
                local a = addr(b.info)
                if a then before[a] = true end
            end
            rep = M.request(em_id, { pos = target_pos(), bare = opts.bare == true, tier = opts.tier, row = opts.row,
                float = opts.float })
            if rep.refused then return finish(false, rep.refused) end
            if not rep.ok then return finish(false, "the game rejected the request: " .. tostring(rep.error)) end
            util.log("spawn: asked the game for " .. tostring(out.em) .. " - waiting for it to load")
            phase, n, asked_at = "wait_new", 0, util.clock()
            return 0.2
        elseif phase == "settle" then
            if n % 20 ~= 0 then return 0.97 end
            local found = nil
            for _, b in ipairs(enemy.bosses()) do
                if addr(b.info) == settle.addr then found = b end
            end
            local p = found and found.pos
            if p and settle.pos then
                local dx, dz = p.x - settle.pos.x, p.z - settle.pos.z
                local far = dx * dx + dz * dz > 35 * 35
                local below = p.y < settle.pos.y - 1.0
                if (far or below) and #out.corrections < 4 then
                    out.corrections[#out.corrections + 1] = { frame = n, pos = util.v3(p), far = far, below = below }
                    pcall(place_boss, found, settle.pos)
                end
            end
            -- should the game give the monster its own health again while it settles in: once more
            if settle.hp and found and found.max_hp and math.abs(found.max_hp - settle.hp) > 1
                and out.appeared.scaled.again < 3 then
                out.appeared.scaled.again = out.appeared.scaled.again + 1
                enemy.set_max_health(found, settle.hp)
            end
            if n >= 160 or not found then
                out.settled = p and util.v3(p) or nil
                if #out.corrections > 0 then
                    util.log("spawn: the game moved the monster away " .. #out.corrections .. " time(s) - put back")
                end
                return finish(true, settle.message)
            end
            return 0.97
        end
        -- wait_new. A monster that is going to come is there within a second; one the game does not
        -- bring to this map never comes (it takes the request and does nothing with it).
        local waited = util.clock() - asked_at
        if cancelled then
            out.cancelled = true
            return finish(false, tostring(out.em) .. " had not appeared yet - given up: " .. tostring(cancelled))
        end
        if n % 10 ~= 0 then return 0.2 + 0.75 * math.min(1, waited / M.WAIT_SECONDS) end
        for _, b in ipairs(enemy.bosses()) do
            local a = addr(b.info)
            if a and not before[a] and b.em_id ~= em_id then
                -- something else came: the quest putting its own monster back, most likely
                out.other = b.id_name
                return finish(false, string.format("asked for %s, but the game brought %s instead", tostring(out.em),
                    tostring(b.id_name)))
            end
            if a and not before[a] then
                out.waited_frames = n
                set_unavailable(opts.stage, out.em, false)
                out.appeared = { id = b.id_name, pos = util.v3(b.pos), hp = b.hp, max_hp = b.max_hp }
                -- what came out: the monster's own word on its variant and strength
                local about = enemy.about(b)
                out.appeared.about = about
                local says = about and (about.tier_word or about.tier_key) or nil
                if about and rep and type(about.tier) == "number" and type(rep.tier) == "number"
                    and about.tier ~= rep.tier then
                    out.tier_mismatch = true
                    util.log(string.format("spawn: WARNING - asked for the %s variant, but the monster says it is %s",
                        tostring(rep.tier_key or rep.tier), tostring(about.tier_key or about.tier)))
                end
                util.log("spawn: " .. tostring(b.id_name) .. " says about itself - " .. enemy.about_text(about))
                local str = about and about.strength or nil
                if rep and rep.row_asked and str and str.row and str.row ~= rep.row_asked then
                    out.row_mismatch = true
                    util.log(string.format("spawn: WARNING - asked for strength row %s, but the monster has row %s",
                        tostring(rep.row_asked), tostring(str.row)))
                end
                -- how much health a monster of this kind has per 1.0 of health rate (the menu's estimate)
                if b.max_hp and str and str.health and str.health > 0 and about.tier ~= nil then
                    local key, unit = tostring(em_id) .. ":" .. tostring(about.tier), b.max_hp / str.health
                    if rep and rep.float then
                        -- its health was drawn: not what one of its kind "has", but it shows the draw
                        local usual = M.unit_hp[key] and M.unit_hp[key] * str.health or nil
                        out.appeared.float = { range = rep.float, usual = usual, ratio = usual and b.max_hp / usual or nil }
                        util.log(string.format("spawn: strength floats (range %d) - health %.0f%s", rep.float, b.max_hp,
                            usual and string.format(", that is %.3f of the usual %.0f", b.max_hp / usual, usual) or ""))
                    elseif M.unit_hp[key] ~= unit then
                        M.unit_hp[key] = unit
                        util.save_json("strength_seen.json", M.unit_hp, true)
                    end
                end
                -- more health on top of what the game gave it, if asked for
                local hp, hp_goal = b.max_hp, nil
                local k = tonumber(opts.health) or 1
                if k > 1.001 and b.max_hp then
                    local got = enemy.set_max_health(b, b.max_hp * k)
                    out.appeared.scaled = { k = k, from = b.max_hp, to = got, again = 0 }
                    if got then
                        hp, hp_goal = got, b.max_hp * k
                    else
                        util.log("spawn: WARNING - the health multiplier could not be applied")
                    end
                end
                local pos = target_pos()
                if pos then
                    local okp, res = pcall(place_boss, b, pos)
                    out.placed = okp and (res and "moved" or "moved without controller") or tostring(res)
                    out.target = util.v3(pos)
                end
                out.corrections = {}
                settle = { addr = a, pos = pos, hp = hp_goal, message = string.format("%s is here (HP %s%s)",
                    tostring(b.id_name), hp and string.format("%.0f", hp) or "?", says and (", " .. says) or "") }
                phase, n = "settle", 0
                return 0.95
            end
        end
        if waited >= M.WAIT_SECONDS then
            out.no_show = true
            if opts.stage then set_unavailable(opts.stage, out.em, true) end
            return finish(false, string.format("%s did not appear within %d s: the game does not bring it to this map",
                tostring(opts.label or out.em), math.floor(M.WAIT_SECONDS + 0.5)))
        end
        return 0.2 + 0.75 * math.min(1, waited / M.WAIT_SECONDS)
    end, {
        waiting = function() return phase == "wait_new" and not cancelled end,
        given_up = function() return cancelled ~= nil end,
        cancel = function(reason) cancelled = reason or "asked to" end,
    }
end

return M
