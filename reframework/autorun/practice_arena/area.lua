-- Measures in the running game where a monster is allowed to be.
--
-- The outline made from the terrain scan only knows "floor that is flat
-- enough"; what really matters is the area the game lets the monster use.
-- app.EnemyUtil has static questions for that (found in the type dump, their
-- exact meaning is NOT yet confirmed in the game):
--   isInIndividualArea(cEnemyContextHolder, via.vec3, Boolean, Single)
--   isInEmSaftyZonePosition(via.vec3)
-- The job asks them for every cell of a grid around the hunter, keeps all
-- answers in area_<tag>.json, and when one of them gives a sensible shape
-- turns it into the outline for this stage.
local util = require("practice_arena.util")
local bounds = require("practice_arena.bounds")
local M = {}

M.last = nil -- short report of the last measurement

local UTIL = "app.EnemyUtil"
local CANDIDATES = {
    { key = "individual", sig = "isInIndividualArea(app.cEnemyContextHolder, via.vec3, System.Boolean, System.Single)",
        args = function(holder, p) return holder, p, false, 0.0 end },
    { key = "individual_flag", sig = "isInIndividualArea(app.cEnemyContextHolder, via.vec3, System.Boolean, System.Single)",
        args = function(holder, p) return holder, p, true, 0.0 end },
    { key = "safety_zone", sig = "isInEmSaftyZonePosition(via.vec3)",
        args = function(_, p) return p end },
}

-- opts: { tag, stage, holder (the monster's context holder), center = {x, y, z},
--         monster = {x, z} (optional), radius, step, on_done = function(outline or nil, report),
--         must_cover = { {x, z}, ... } }
-- must_cover: points that are certainly part of the arena (its flat floor). An
-- answer that leaves most of them outside means something else (a monster's
-- own small territory, say) and is not used.
function M.make_scan_job(opts)
    local radius, step = opts.radius or 150, opts.step or 2
    local n = math.floor(2 * radius / step) + 1
    local x0, z0 = opts.center.x - radius, opts.center.z - radius
    local y = opts.center.y
    local state = { i = 0, total = n * n }
    local PER_FRAME = 300
    local runs = {}
    for _, c in ipairs(CANDIDATES) do
        local okm, m = pcall(util.method, UTIL, c.sig)
        runs[#runs + 1] = { key = c.key, args = c.args, method = okm and m or nil,
            error = (not okm) and tostring(m) or nil, cells = {}, count = 0 }
    end

    local function cell_of(x, z)
        local i = math.floor((x - x0) / step + 0.5)
        local j = math.floor((z - z0) / step + 0.5)
        if i < 0 or i >= n or j < 0 or j >= n then return nil end
        return j * n + i
    end

    local function finish()
        local report = { tag = opts.tag, stage = opts.stage, radius = radius, step = step, size = n,
            origin = { x = x0, z = z0 }, y = y, answers = {} }
        local total = n * n
        local outline, chosen = nil, nil
        local starts = {}
        if opts.monster then starts[#starts + 1] = cell_of(opts.monster.x, opts.monster.z) end
        starts[#starts + 1] = cell_of(opts.center.x, opts.center.z)
        for _, r in ipairs(runs) do
            local rows = {}
            for j = 0, n - 1 do
                local row = {}
                for i = 0, n - 1 do row[i + 1] = r.cells[j * n + i] and "1" or "0" end
                rows[j + 1] = table.concat(row)
            end
            local a = { key = r.key, count = r.count, error = r.error, rows = rows }
            report.answers[#report.answers + 1] = a
            -- sensible: a real area, but neither a speck nor "everywhere"
            if not outline and not r.error and r.count >= 250 and r.count <= 0.8 * total then
                local start = nil
                for _, s in ipairs(starts) do
                    if s and r.cells[s] then start = s break end
                end
                a.start_inside = start ~= nil
                if start then
                    local okp, pts = pcall(bounds.outline_from_cells, r.cells, n, start, function(ci, cj)
                        return x0 + (ci - 0.5) * step, z0 + (cj - 0.5) * step
                    end, 1.2)
                    if okp and pts and #pts >= 4 then
                        local si, sj = start % n, start // n
                        local candidate = { stage = opts.stage, source = "measured in the game with " .. r.key,
                            center = { x = x0 + si * step, z = z0 + sj * step }, points = pts }
                        local cover = 1
                        if opts.must_cover and #opts.must_cover > 0 then
                            local hit = 0
                            for _, q in ipairs(opts.must_cover) do
                                if bounds.inside(candidate, q.x, q.z) then hit = hit + 1 end
                            end
                            cover = hit / #opts.must_cover
                        end
                        a.cover = cover
                        if cover >= 0.85 then
                            outline, chosen = candidate, r.key
                        else
                            a.rejected = "leaves most of the arena's floor outside"
                        end
                    elseif not okp then
                        a.outline_error = tostring(pts)
                    end
                end
            end
        end
        report.chosen = chosen
        report.points = outline and #outline.points or 0
        util.save_json("area_" .. tostring(opts.tag or "last") .. ".json", report, true)
        local counts = {}
        for _, r in ipairs(runs) do counts[#counts + 1] = r.key .. "=" .. (r.error and "error" or r.count) end
        M.last = { chosen = chosen, points = report.points, counts = table.concat(counts, " ") }
        util.log("arena range: " .. (chosen and ("measured with " .. chosen .. ", " .. report.points .. " points")
            or "no usable answer from the game - keeping the outline from the terrain scan")
            .. " (cells inside: " .. M.last.counts .. ")")
        if opts.on_done then pcall(opts.on_done, outline, report) end
        return nil
    end

    return function()
        local last = math.min(state.i + PER_FRAME - 1, state.total - 1)
        for idx = state.i, last do
            local i, j = idx % n, idx // n
            local p = Vector3f.new(x0 + i * step, y, z0 + j * step)
            for _, r in ipairs(runs) do
                if r.method and not r.error then
                    local okc, res = pcall(r.method.call, r.method, nil, r.args(opts.holder, p))
                    if not okc then
                        r.error = tostring(res)
                    elseif res == true then
                        r.cells[idx] = true
                        r.count = r.count + 1
                    end
                end
            end
        end
        state.i = last + 1
        if state.i >= state.total then return finish() end
        return state.i / state.total
    end
end

return M
