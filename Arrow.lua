-- Earthmother's Guide: built-in waypoint arrow (no TomTom needed).
-- Copyright (C) 2026 Vard Ruun. Licensed under GPL-3.0-only; see LICENSE and NOTICE.md.
-- Works out the direction and distance from the player to the current step's coordinates;
-- the guide panel draws it as an arrowhead. Works across zones on the same continent.

local ADDON, ns = ...
ns = ns or _G.EarthmothersGuide

local TEXTURE = "Interface\\AddOns\\EarthmothersGuide\\Media\\Arrow"
local ARRIVE_YARDS = 8
local TWO_PI = math.pi * 2

local target         -- { m, x, y, title, step }

----------------------------------------------------------------------------------------------
-- Math (pure, tested offline)
----------------------------------------------------------------------------------------------
-- WoW world coordinates: x grows north, y grows west. Facing is radians counter-clockwise from
-- north. Returns distance in yards and the angle to draw the arrow at (0 = straight ahead,
-- counter-clockwise positive), or nil when the angle is unknown.
function ns.ArrowMath(px, py, tx, ty, facing)
  local dNorth, dWest = tx - px, ty - py
  local dist = math.sqrt(dNorth * dNorth + dWest * dWest)
  if not facing then return dist, nil end
  local bearing = math.atan2(dWest, dNorth)        -- counter-clockwise from north
  local rel = (bearing - facing) % TWO_PI          -- 0..2pi
  return dist, rel
end

-- Green when ahead, yellow to the side, red behind.
function ns.ArrowColor(rel)
  if not rel then return 0.7, 0.7, 0.7 end
  local off = rel > math.pi and (TWO_PI - rel) or rel   -- 0 (ahead) .. pi (behind)
  local t = off / math.pi
  if t < 0.5 then
    local k = t / 0.5
    return 0.56 + 0.44 * k, 0.75 + 0.15 * k, 0.35 - 0.15 * k   -- plains green -> wheat yellow
  end
  local k = (t - 0.5) / 0.5
  return 1.0, 0.9 - 0.55 * k, 0.2 - 0.05 * k                   -- wheat yellow -> clay red
end

----------------------------------------------------------------------------------------------
-- Positions
----------------------------------------------------------------------------------------------
-- Map position -> world position. Uses each map's world rectangle, measured once per map from
-- two corners, so the 20-times-a-second arrow update does plain maths without creating tables.
local rects = {}
local function mapRect(mapID)
  local r = rects[mapID]
  if r then return r end
  -- a failed lookup (e.g. while loading) is retried after a few seconds, not cached for good
  if r == false and (GetTime and GetTime() or 0) < (rects["retry" .. mapID] or 0) then return nil end
  r = false
  if C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D then
    -- measured from the top-left corner and the centre: the far corner (1,1) is translated
    -- inaccurately on some maps
    local ok1, c1, p1 = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(0, 0))
    local ok2, c2, p2 = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(0.5, 0.5))
    if ok1 and ok2 and p1 and p2 and c1 == c2 then
      r = { c = c1, x0 = p1.x, y0 = p1.y, dx = 2 * (p2.x - p1.x), dy = 2 * (p2.y - p1.y) }
    end
  end
  rects[mapID] = r
  if not r then rects["retry" .. mapID] = (GetTime and GetTime() or 0) + 5 end
  return r or nil
end

local function worldPos(mapID, x, y)
  local r = mapRect(mapID)
  if not r then return nil end
  -- map x runs west->east, map y north->south; both map linearly onto world coordinates
  return r.c, r.x0 + r.dx * y, r.y0 + r.dy * x
end
ns.WorldPos = worldPos

local function playerWorldPos()
  local mapID, x, y = ns.PlayerMapPosition()
  if not mapID or not x then return nil end
  return worldPos(mapID, x, y)
end

local function facing()
  if not GetPlayerFacing then return nil end
  local ok, f = pcall(GetPlayerFacing)
  if ok and type(f) == "number" and not ns.IsSecret(f) then return f end
  return nil
end

local function formatDistance(yards)
  if yards >= 1000 then return ("%.1f km"):format(yards * 0.9144 / 1000) end
  return ("%d yd"):format(math.floor(yards + 0.5))
end

----------------------------------------------------------------------------------------------
-- Target and reading (drawn by the guide panel in UI.lua)
----------------------------------------------------------------------------------------------
ns.ARROW_TEXTURE = TEXTURE

-- What the panel should draw right now:
--   state "point": rel (radians), r, g, b, text (distance)
--   state "here":  you are at the target
--   state "far":   target on another continent / position unknown; text names the zone
--   nil            no target
-- Candidate points for the current target. A batch step has one point per quest; only quests
-- in your log that are not finished yet count. Falls back to the step's own point.
-- Cached until the guide state changes (quest accepted/finished), not rebuilt every frame.
--
-- A finished quest of the batch also gets a point at the NPC who takes it ("handin"), when its
-- hand-in step is still ahead and going there now finishes that step completely (nothing else
-- there you would have to come back for). ArrowReading sends you there first when it is closer
-- than everything you still have to do.
local cache, handins, cacheValid = {}, {}, false

local function handinPoint(q)
  local ti = ns.turninIndex and ns.turninIndex[q]
  local st = ti and ns.steps[ti]
  if not (st and st.m and st.x and ti > (ns.index or 1)) then return nil end
  -- another quest you carry that this NPC takes, on this hand-in step or a later one, and that
  -- you still have to finish: you would come back anyway
  for j = (ns.index or 1) + 1, math.min(ti + 40, #ns.steps) do
    local sj = ns.steps[j]
    if sj.t == "turnin" and sj.npc == st.npc then
      for _, o in ipairs(sj.q or {}) do
        if o ~= q and ns.IsQuestInLog(o) and not ns.IsQuestReady(o) then return nil end
      end
    end
  end
  return { m = st.m, x = st.x, y = st.y, q = q, handin = true, npc = st.npc, zone = st.zone,
           name = (st.qn and st.qn[q]) or ("Quest " .. q) }
end

local function candidates()
  if cacheValid then return cache, handins end
  for k in pairs(cache) do cache[k] = nil end
  for k in pairs(handins) do handins[k] = nil end
  local st = target.step
  if st and st.t == "complete" and st.pts then
    for _, q in ipairs(st.q or {}) do
      local p = st.pts[q]
      if p and ns.IsQuestInLog(q) and not ns.IsQuestReady(q) then
        cache[#cache + 1] = { m = p.m, x = p.x, y = p.y, q = q, zone = st.zone }
      elseif ns.IsQuestReady(q) and not ns.QuestHidden(st, q) then
        handins[#handins + 1] = handinPoint(q)
      end
    end
  end
  if #cache == 0 and target.m then cache[1] = { m = target.m, x = target.x, y = target.y, zone = target.zone } end
  cacheValid = true
  return cache, handins
end
ns.OnChange(function() cacheValid = false end)

-- Picks the nearest candidate to the player (same continent). Returns point, distance.
function ns.NearestPoint(points, pc, px, py)
  local best, bestDist
  for _, p in ipairs(points) do
    local tc, tx, ty = worldPos(p.m, p.x / 100, p.y / 100)
    if tc and tc == pc then
      local d = math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2)
      if not bestDist or d < bestDist then best, bestDist = p, d end
    end
  end
  return best, bestDist
end

-- Only switch to another quest when it is clearly closer, so the arrow and map pin do not
-- flip back and forth between two objectives at about the same distance.
local SWITCH_YARDS = 25
local current        -- the point the arrow is on
local reading = {}   -- reused every frame

local function distanceTo(p, pc, px, py)
  local tc, tx, ty = worldPos(p.m, p.x / 100, p.y / 100)
  if not tc or tc ~= pc then return nil end
  return math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2)
end

function ns.ArrowReading()
  if not target then return nil end
  local points, near = candidates()
  if #points == 0 then return nil end
  local pc, px, py = playerWorldPos()
  local best, bestDist = nil, nil
  if pc then best, bestDist = ns.NearestPoint(points, pc, px, py) end
  -- a finished quest whose hand-in is closer than everything still to do: hand it in first
  -- (kept while it stays about as close, so the arrow does not flip back and forth)
  local h, hDist
  if pc and #near > 0 then h, hDist = ns.NearestPoint(near, pc, px, py) end
  if h and (not bestDist or hDist < bestDist - SWITCH_YARDS
            or (current and current.handin and current.q == h.q and hDist < bestDist + SWITCH_YARDS)) then
    best, bestDist = h, hDist
  elseif best and current and current.q ~= best.q and not current.handin then
    -- the candidate list is rebuilt on quest updates, so find the current target by quest
    local still
    for _, p in ipairs(points) do if p.q == current.q then still = p break end end
    local curDist = still and distanceTo(still, pc, px, py)
    if curDist and curDist - bestDist < SWITCH_YARDS then best, bestDist = still, curDist end
  end
  current = best
  if not best then
    reading.state, reading.r, reading.g, reading.b, reading.rel = "far", 0.55, 0.5, 0.45, 0
    reading.text, reading.q, reading.point = target.zone or "", points[1].q, nil
    return reading
  end
  local _, tx, ty = worldPos(best.m, best.x / 100, best.y / 100)
  local dist, rel = ns.ArrowMath(px, py, tx, ty, facing())
  reading.q, reading.point = best.q, best
  if dist <= ARRIVE_YARDS then
    reading.state, reading.r, reading.g, reading.b, reading.rel, reading.text = "here", 0.56, 0.75, 0.35, 0, "here"
    return reading
  end
  reading.state, reading.rel, reading.text = "point", rel or 0, formatDistance(dist)
  reading.r, reading.g, reading.b = ns.ArrowColor(rel)
  return reading
end
ns.UpdateArrow = ns.ArrowReading

function ns.SetArrow(step)
  if not ns.Setting("arrow") or not step or not ((step.m and step.x) or step.pts) then
    ns.ClearArrow()
    return false
  end
  target = { m = step.m, x = step.x, y = step.y, zone = step.zone, step = step }
  cacheValid, current = false, nil
  return true
end

function ns.ClearArrow()
  target = nil
end

function ns.ArrowTarget() return target end

-- The point the arrow is leading to right now (a quest's objective area, or the NPC who takes a
-- finished quest when that is on the way), or nil.
function ns.ArrowPoint() return target and current or nil end

----------------------------------------------------------------------------------------------
-- Flight paths you know, and when flying saves time
----------------------------------------------------------------------------------------------
-- The flight paths you have learned are recorded per character each time you open a flight
-- master's map (every path you can fly to from there is one you know). Clients that tell which
-- paths you have discovered (C_TaxiMap.GetTaxiNodesForMap, isUndiscovered) fill the list in
-- without that. Positions are kept as 0-1 coordinates on the continent map.
local CONTINENTS = { 1414, 1415 }   -- Kalimdor, Eastern Kingdoms
local FLY_MIN_YARDS = 1200          -- shorter trips: just ride
local NEAR_MASTER_YARDS = 600       -- a flight master this close to you is worth walking to

local function flightDB()
  EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
  EarthmothersGuideCharDB.flights = EarthmothersGuideCharDB.flights or {}
  return EarthmothersGuideCharDB.flights
end

local function xy(p)
  if not p then return nil end
  if p.GetXY then return p:GetXY() end
  return p.x, p.y
end

-- Leftover nodes the game still lists but nobody can fly to ("zzOLDPowderfuse Port",
-- "[DEPRECATED] ...", "Unused ..."): never suggested.
local function retired(name)
  if type(name) ~= "string" or name == "" then return true end
  local l = name:lower()
  return l:find("^zz") ~= nil or l:find("deprecated", 1, true) ~= nil
    or l:find("unused", 1, true) ~= nil or l:find("^%[") ~= nil
end
ns.RetiredFlightNode = retired

local function remember(key, name, m, x, y)
  if not (key and name and m and x and y) or retired(name) then return end
  flightDB()[key] = { name = name, m = m, x = x, y = y }
end

-- At a flight master (TAXIMAP_OPENED): every node you can fly to, and the one you stand at.
function ns.LearnFlightPaths()
  local m = GetTaxiMapID and select(2, pcall(GetTaxiMapID))
  if type(m) ~= "number" then return end
  local FS = Enum and Enum.FlightPathState or {}
  local CURRENT, REACHABLE = FS.Current or 0, FS.Reachable or 1
  if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes then
    local ok, nodes = pcall(C_TaxiMap.GetAllTaxiNodes, m)
    if ok and type(nodes) == "table" and #nodes > 0 then
      for _, n in ipairs(nodes) do
        if n.state == CURRENT or n.state == REACHABLE then
          local x, y = xy(n.position)
          remember(n.nodeID or n.name, n.name, m, x, y)
        end
      end
      return
    end
  end
end

-- Paths the client says you have discovered (only where it says so: isUndiscovered == false).
-- Done once per session, but only once the client has answered (early at login it may not).
local scanned = false
local function scanDiscovered()
  if scanned or not (C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then return end
  local ALLIANCE = Enum and Enum.FlightPathFaction and Enum.FlightPathFaction.Alliance
  for _, m in ipairs(CONTINENTS) do
    local ok, nodes = pcall(C_TaxiMap.GetTaxiNodesForMap, m)
    if ok and type(nodes) == "table" then
      if #nodes > 0 then scanned = true end
      for _, n in ipairs(nodes) do
        if n.isUndiscovered == false and not (ALLIANCE and n.faction == ALLIANCE) then
          local x, y = xy(n.position)
          remember(n.nodeID or n.name, n.name, m, x, y)
        end
      end
    end
  end
end

-- "Crossroads, The Barrens" -> "Crossroads"
local function shortName(name) return (name or ""):match("^([^,]+)") or name end

-- When flying saves a good part of the way to map point dest ({m, x, y}, coordinates 0-100):
-- returns the flight master near you and the one near dest (names), else nil.
function ns.FlightSuggestion(dest)
  if not (dest and dest.m and dest.x and dest.y) then return nil end
  if UnitOnTaxi and UnitOnTaxi("player") then return nil end
  if IsInInstance then
    local ok, inside = pcall(IsInInstance)
    if ok and inside then return nil end
  end
  scanDiscovered()
  local pc, px, py = playerWorldPos()
  if not pc then return nil end
  local dc, dx, dy = worldPos(dest.m, dest.x / 100, dest.y / 100)
  if dc ~= pc then return nil end
  local direct = math.sqrt((dx - px) ^ 2 + (dy - py) ^ 2)
  if direct < FLY_MIN_YARDS then return nil end
  local from, fromD, to, toD
  for _, n in pairs(flightDB()) do
    local c, nx, ny
    if not retired(n.name) then c, nx, ny = worldPos(n.m, n.x, n.y) end   -- (saved by an older version)
    if c and c == pc then
      local a = math.sqrt((nx - px) ^ 2 + (ny - py) ^ 2)
      local b = math.sqrt((nx - dx) ^ 2 + (ny - dy) ^ 2)
      if not fromD or a < fromD then from, fromD = n, a end
      if not toD or b < toD then to, toD = n, b end
    end
  end
  if not (from and to) or from == to or fromD > NEAR_MASTER_YARDS then return nil end
  -- worth it when the walking left (to the master here, from the one there) is under half the trip
  if fromD + toD > direct * 0.5 then return nil end
  return shortName(from.name), shortName(to.name)
end

-- A flight master close to you whose flight path you have not picked up yet (from the list in
-- Guide/FlightMasters.lua): its NPC name, else nil. A path counts as known when one of your
-- known flight paths is right where the master stands.
local PICKUP_YARDS = 250
local KNOWN_YARDS = 150
function ns.NearbyNewFlightPath()
  if not ns.FLIGHT_MASTERS then return nil end
  if UnitOnTaxi and UnitOnTaxi("player") then return nil end
  scanDiscovered()
  local pc, px, py = playerWorldPos()
  if not pc then return nil end
  local best, bestD
  for _, fm in ipairs(ns.FLIGHT_MASTERS) do
    local c, fx, fy = worldPos(fm.m, fm.x / 100, fm.y / 100)
    if c == pc then
      local d = math.sqrt((fx - px) ^ 2 + (fy - py) ^ 2)
      if d <= PICKUP_YARDS and (not bestD or d < bestD) then
        local known = false
        for _, n in pairs(flightDB()) do
          local nc, nx, ny = worldPos(n.m, n.x, n.y)
          if nc == c and not retired(n.name) and math.sqrt((nx - fx) ^ 2 + (ny - fy) ^ 2) <= KNOWN_YARDS then
            known = true
            break
          end
        end
        if not known then best, bestD = fm, d end
      end
    end
  end
  -- second value: whether the guide knows any of your flight paths yet (if not, the master may
  -- well be one you know: the guide only learns them from a flight master's map)
  return best and best.npc or nil, next(flightDB()) ~= nil
end

-- Yards between two map points ({m, x, y}, 0-100) on the same continent, or nil.
function ns.MapDistance(a, b)
  if not (a and b and a.m and a.x and b.m and b.x) then return nil end
  local ca, ax, ay = worldPos(a.m, a.x / 100, a.y / 100)
  local cb, bx, by = worldPos(b.m, b.x / 100, b.y / 100)
  if not ca or ca ~= cb then return nil end
  return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

local fl = CreateFrame("Frame")
fl:RegisterEvent("TAXIMAP_OPENED")
fl:SetScript("OnEvent", function()
  ns.LearnFlightPaths()
  if ns.Fire then ns.Fire() end
end)

-- Yards from you to map point (m, x, y in 0-100), or nil (unknown / another continent).
function ns.DistanceTo(m, x, y)
  if not (m and x and y) then return nil end
  local pc, px, py = playerWorldPos()
  if not pc then return nil end
  local c, tx, ty = worldPos(m, x / 100, y / 100)
  if c ~= pc then return nil end
  return math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2)
end
