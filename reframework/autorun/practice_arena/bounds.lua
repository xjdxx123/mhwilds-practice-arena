-- The edge of an arena's real floor.
--
-- The practice floor is far bigger than the arena it is built on, but the
-- monsters only work properly inside the arena's own area. Two sources for
-- that area's outline, per stage:
--   1. measured in the running game (area.lua asks the game point by point
--      whether a monster may be there) and kept in bounds_<stage>.json;
--   2. bounds_data.lua, made by tools/make_bounds.py from a scan of the
--      terrain (floor and slopes up to about 39 degrees inside the map's
--      enemy zone): the fallback until a measurement exists.
-- This module answers "is this point inside" and "bring it inside", and turns
-- a grid of inside / outside cells into an outline.
local util = require("practice_arena.util")
local M = {}

local ok, data = pcall(require, "practice_arena.bounds_data")
M.data = ok and type(data) == "table" and data or {}
M.measured = {} -- stage -> outline measured in the game, or false when there is none

local function valid(b)
    if type(b) ~= "table" or type(b.points) ~= "table" or #b.points < 3 then return false end
    if type(b.center) ~= "table" or type(b.center.x) ~= "number" or type(b.center.z) ~= "number" then return false end
    for _, p in ipairs(b.points) do
        if type(p) ~= "table" or type(p.x) ~= "number" or type(p.z) ~= "number" then return false end
    end
    return true
end

local function measured(stage_name)
    local m = M.measured[stage_name]
    if m == nil then
        m = false
        local saved = util.load_json("bounds_" .. stage_name .. ".json")
        if valid(saved) then m = saved end
        M.measured[stage_name] = m
    end
    return m or nil
end

-- Returns { center = {x, z}, points = { {x, z}, ... } } or nil for a stage
-- without an outline.
function M.get(stage_name)
    if type(stage_name) ~= "string" then return nil end
    local m = measured(stage_name)
    if m then return m end
    local b = M.data[stage_name]
    if not valid(b) then return nil end
    return b
end

-- Points that are certainly part of the arena: the outline from the terrain
-- scan, pulled in towards its middle. Used to check a measurement.
function M.core_points(stage_name)
    local b = type(stage_name) == "string" and M.data[stage_name] or nil
    if not valid(b) then return nil end
    local out = { { x = b.center.x, z = b.center.z } }
    for i = 1, #b.points, 3 do
        local p = b.points[i]
        out[#out + 1] = { x = b.center.x + (p.x - b.center.x) * 0.6, z = b.center.z + (p.z - b.center.z) * 0.6 }
    end
    return out
end

function M.is_measured(stage_name)
    return type(stage_name) == "string" and measured(stage_name) ~= nil
end

-- Keeps an outline measured in the game (also for later sessions).
function M.set_measured(stage_name, outline)
    if not valid(outline) then return false end
    M.measured[stage_name] = outline
    util.save_json("bounds_" .. stage_name .. ".json", outline, true)
    return true
end

-- Back to the built-in outline.
function M.forget_measured(stage_name)
    M.measured[stage_name] = false
    util.save_json("bounds_" .. stage_name .. ".json", { stage = stage_name, points = {} }, true)
end

function M.inside(b, x, z)
    local pts, inside = b.points, false
    local j = #pts
    for i = 1, #pts do
        local a, c = pts[i], pts[j]
        if (a.z > z) ~= (c.z > z) and x < (c.x - a.x) * (z - a.z) / (c.z - a.z) + a.x then
            inside = not inside
        end
        j = i
    end
    return inside
end

-- Distance from (x, z) to the nearest piece of the outline.
function M.edge_distance(b, x, z)
    local pts, best = b.points, math.huge
    local j = #pts
    for i = 1, #pts do
        local a, c = pts[j], pts[i]
        local dx, dz = c.x - a.x, c.z - a.z
        local len2 = dx * dx + dz * dz
        local t = len2 > 0 and ((x - a.x) * dx + (z - a.z) * dz) / len2 or 0
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        local px, pz = a.x + t * dx - x, a.z + t * dz - z
        local d = math.sqrt(px * px + pz * pz)
        if d < best then best = d end
        j = i
    end
    return best
end

-- Returns a point that is inside the outline and at least `margin` metres
-- away from it: (x, z) itself when it already is, otherwise the nearest such
-- point on the way towards the middle of the arena. Third result: moved?
function M.clamp(b, x, z, margin)
    margin = margin or 0
    local function good(px, pz)
        return M.inside(b, px, pz) and M.edge_distance(b, px, pz) >= margin
    end
    if good(x, z) then return x, z, false end
    local cx, cz = b.center.x, b.center.z
    local lo, hi = 0.0, 1.0 -- share of the way from the middle to the point
    if not good(cx, cz) then return cx, cz, true end
    for _ = 1, 24 do
        local mid = (lo + hi) / 2
        if good(cx + (x - cx) * mid, cz + (z - cz) * mid) then lo = mid else hi = mid end
    end
    return cx + (x - cx) * lo, cz + (z - cz) * lo, true
end

------------------------------------------------------------------------
-- From a grid of cells to an outline
------------------------------------------------------------------------

local DIRS = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }

-- Douglas-Peucker on a closed loop of { x, z } points.
local function simplify(points, tol)
    local function dist(p, a, b)
        local dx, dz = b.x - a.x, b.z - a.z
        local len = math.sqrt(dx * dx + dz * dz)
        if len < 1e-9 then return math.sqrt((p.x - a.x) ^ 2 + (p.z - a.z) ^ 2) end
        return math.abs(dx * (p.z - a.z) - dz * (p.x - a.x)) / len
    end
    local out = {}
    local function rec(first, last) -- keeps points[first], decides what lies between
        out[#out + 1] = points[first]
        local worst, at = 0, nil
        for k = first + 1, last - 1 do
            local d = dist(points[k], points[first], points[last])
            if d > worst then worst, at = d, k end
        end
        if at and worst > tol then
            out[#out] = nil
            rec(first, at)
            rec(at, last)
        end
    end
    -- split the loop at the point farthest from the first one
    local far, far_d = 1, -1
    for k = 1, #points do
        local d = (points[k].x - points[1].x) ^ 2 + (points[k].z - points[1].z) ^ 2
        if d > far_d then far, far_d = k, d end
    end
    local n = #points
    points[n + 1] = points[1]
    rec(1, far)
    rec(far, n + 1)
    points[n + 1] = nil
    -- the two points the loop was split at may sit in the middle of a straight piece
    local k = 1
    while #out > 3 and k <= #out do
        local prev, nxt = out[(k - 2) % #out + 1], out[k % #out + 1]
        if dist(out[k], prev, nxt) <= tol * 0.5 then
            table.remove(out, k)
        else
            k = k + 1
        end
    end
    return out
end

-- cells: set of the inside cells, keyed by j * n + i (0 <= i, j < n).
-- start: key of a cell that is inside (only the piece connected to it counts).
-- corner_xz(ci, cj): world x, z of a cell corner (corner (i, j) is the low
-- corner of cell (i, j)). Returns a list of { x, z } points, or nil.
function M.outline_from_cells(cells, n, start, corner_xz, tol)
    if not cells[start] then return nil end
    -- the connected piece around the start cell
    local piece, queue, head = { [start] = true }, { start }, 1
    while head <= #queue do
        local key = queue[head]
        head = head + 1
        local i, j = key % n, key // n
        for _, d in ipairs(DIRS) do
            local a, b = i + d[1], j + d[2]
            if a >= 0 and a < n and b >= 0 and b < n then
                local k = b * n + a
                if cells[k] and not piece[k] then
                    piece[k] = true
                    queue[#queue + 1] = k
                end
            end
        end
    end
    -- holes inside the piece are closed: everything the outside cannot reach belongs to it
    local w = n + 2 -- grid with a one-cell rim; rim cell (0, 0) is outside
    local outside, q2, h2 = { [0] = true }, { 0 }, 1
    while h2 <= #q2 do
        local key = q2[h2]
        h2 = h2 + 1
        local i, j = key % w, key // w
        for _, d in ipairs(DIRS) do
            local a, b = i + d[1], j + d[2]
            if a >= 0 and a < w and b >= 0 and b < w then
                local k = b * w + a
                local inner = a >= 1 and a <= n and b >= 1 and b <= n and piece[(b - 1) * n + (a - 1)]
                if not inner and not outside[k] then
                    outside[k] = true
                    q2[#q2 + 1] = k
                end
            end
        end
    end
    local function solid(i, j)
        if i < 0 or i >= n or j < 0 or j >= n then return false end
        return not outside[(j + 1) * w + (i + 1)]
    end
    -- boundary edges between corners, the inside on the left
    local cw = n + 1
    local edges, count = {}, 0
    local function add(ci, cj, di, dj)
        local from = cj * cw + ci
        local list = edges[from]
        if not list then
            list = {}
            edges[from] = list
        end
        list[#list + 1] = (cj + dj) * cw + (ci + di)
        count = count + 1
    end
    for j = 0, n - 1 do
        for i = 0, n - 1 do
            if solid(i, j) then
                if not solid(i, j - 1) then add(i, j, 1, 0) end
                if not solid(i + 1, j) then add(i + 1, j, 0, 1) end
                if not solid(i, j + 1) then add(i + 1, j + 1, -1, 0) end
                if not solid(i - 1, j) then add(i, j + 1, 0, -1) end
            end
        end
    end
    if count < 4 then return nil end
    -- follow the edges into loops; the longest one is the outline
    local best = nil
    for first in pairs(edges) do
        if edges[first] and #edges[first] > 0 then
            local loop, cur, pdx, pdz = { first }, first, nil, nil
            for _ = 1, count + 1 do
                local outs = edges[cur]
                if not outs or #outs == 0 then break end
                local pick = 1
                if pdx and #outs > 1 then -- two pieces touch at a corner: turn left to stay on this one
                    local best_turn = -math.huge
                    for k, to in ipairs(outs) do
                        local dx, dz = to % cw - cur % cw, to // cw - cur // cw
                        local turn = pdx * dz - pdz * dx
                        if turn > best_turn then best_turn, pick = turn, k end
                    end
                end
                local nxt = table.remove(outs, pick)
                pdx, pdz = nxt % cw - cur % cw, nxt // cw - cur // cw
                cur = nxt
                if cur == first then break end
                loop[#loop + 1] = cur
            end
            if not best or #loop > #best then best = loop end
        end
    end
    if not best or #best < 4 then return nil end
    local points = {}
    for k, corner in ipairs(best) do
        local x, z = corner_xz(corner % cw, corner // cw)
        points[k] = { x = x, z = z }
    end
    return simplify(points, tol or 1.2)
end

return M
