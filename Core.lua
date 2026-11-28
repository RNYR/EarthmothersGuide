-- Earthmother's Guide: step engine.
-- Copyright (C) 2026 Vard Ruun. Licensed under GPL-3.0-only; see LICENSE and NOTICE.md.
-- Chapters register their steps with ns.AddChapter(). The engine tracks the current step,
-- checks completion against the live quest log, and advances automatically.

local ADDON, ns = ...
ns = ns or {}
_G.EarthmothersGuide = ns

ns.chapters = {}
ns.steps = {}        -- flattened list of all steps, in route order
ns.listeners = {}    -- callbacks fired when the current step or its state changes

local DEFAULTS = { scale = 1, panelWidth = 350, maxHeight = 450, locked = false, shown = true,
                   waypoints = true, arrow = true, grayLevels = -1,
                   compact = false, showCarried = true, itemButton = true, professions = true,
                   hideTracker = true }

-- Druid forms and where their quests live, for the catch-up warning when starting mid-route.
ns.FORMS = {
  { name = "Bear Form", spell = 5487, level = 10, chapter = 1 },
  { name = "Aquatic Form", spell = 1066, level = 16, chapter = 3 },
  { name = "Cat Form", spell = 768, level = 20, chapter = 4 },
  { name = "Travel Form", spell = 783, level = 30, chapter = 6 },
  { name = "Dire Bear Form", spell = 9634, level = 40, chapter = 8 },
}

----------------------------------------------------------------------------------------------
-- Client API wrappers (pcall-guarded so a missing function never breaks the addon)
----------------------------------------------------------------------------------------------
local function call(fn, ...)
  if not fn then return nil end
  local ok, a, b, c = pcall(fn, ...)
  if ok then return a, b, c end
  return nil
end

local QL = C_QuestLog or {}

function ns.IsQuestTurnedIn(id)
  if QL.IsQuestFlaggedCompleted then return call(QL.IsQuestFlaggedCompleted, id) == true end
  if IsQuestFlaggedCompleted then return call(IsQuestFlaggedCompleted, id) == true end
  return false
end

function ns.IsQuestInLog(id)
  local idx = call(QL.GetLogIndexForQuestID, id)
  return idx ~= nil and idx > 0
end

function ns.IsQuestReady(id)
  if not ns.IsQuestInLog(id) then return false end
  if call(QL.IsComplete, id) == true then return true end
  -- a delivery quest (no objectives) is ready as soon as you have it, as Questie treats it
  local n = call(QL.GetNumQuestObjectives, id)
  return n == 0 and ns.logReady == true
end

function ns.IsQuestFailed(id)
  return ns.IsQuestInLog(id) and call(QL.IsFailed, id) == true
end

function ns.GetObjectives(id)
  local list = call(QL.GetQuestObjectives, id)
  return type(list) == "table" and list or {}
end

function ns.PlayerLevel()
  -- PLAYER_LEVEL_UP carries the new level; UnitLevel can lag behind it for a moment
  return math.max((UnitLevel and UnitLevel("player")) or 1, ns.levelUp or 0)
end

-- How far you are into your current level, 0-1 (nil when the game does not say).
function ns.LevelProgress()
  if not (UnitXP and UnitXPMax) then return nil end
  local ok1, xp = pcall(UnitXP, "player")
  local ok2, max = pcall(UnitXPMax, "player")
  if not (ok1 and ok2) or type(xp) ~= "number" or type(max) ~= "number" then return nil end
  if ns.IsSecret(xp) or ns.IsSecret(max) or max <= 0 then return nil end   -- secret: never compare
  return xp / max
end

-- "40% of level 15 to go" / "2 levels to go" until you reach level `need`, or nil once there.
function ns.LevelToGo(need)
  local level = ns.PlayerLevel()
  if not need or level >= need then return nil end
  if need - level > 1 then return ("%d levels to go"):format(need - level) end
  local p = ns.LevelProgress()
  local left = p and math.floor((1 - p) * 100 + 0.5)
  if not left or left >= 100 then return "1 level to go" end   -- right after a ding: a whole level
  return ("%d%% of level %d to go"):format(math.max(1, left), level)
end

-- The level a druid class quest pickup needs: the quest's level, except where the game lets you
-- take it earlier (the Torwa Pathfinder chain is level 52 and can be taken from 50).
local CLASS_REQ = { [9063] = 50, [9052] = 50, [9051] = 50, [9053] = 50 }
function ns.ClassPickupLevel(step)
  if not (step and step.cls and step.t == "accept" and step.q) then return nil end
  local need = 0
  for _, q in ipairs(step.q) do need = math.max(need, CLASS_REQ[q] or step.ql or 0) end
  return need > 0 and need or nil
end

-- Waiting for a level before a class quest pickup: the level, or nil (you have it, or the quest).
function ns.ClassLevelGate(step)
  local need = ns.ClassPickupLevel(step)
  if not need or ns.PlayerLevel() >= need then return nil end
  for _, q in ipairs(step.q) do
    if ns.IsQuestInLog(q) or ns.IsQuestTurnedIn(q) then return nil end
  end
  return need
end

-- Training you passed below its level: once you reach that level, the panel reminds you to
-- train until you tick it off or a training step you do covers it. Every postponed level is kept
-- (per character), so a later postponement never hides an earlier reminder.
local function trainLevels()
  EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
  local db = EarthmothersGuideCharDB
  if db.trainDue then   -- 1.0.3 test builds kept a single level
    db.trainLevels = db.trainLevels or {}
    db.trainLevels[db.trainDue] = true
    db.trainDue = nil
  end
  db.trainLevels = db.trainLevels or {}
  return db.trainLevels
end

-- The highest postponed training level you have reached, or nil.
function ns.TrainDue()
  local level, due = ns.PlayerLevel(), nil
  for lvl in pairs(trainLevels()) do
    if lvl <= level and (not due or lvl > due) then due = lvl end
  end
  return due
end

-- You trained: every postponed level up to `upTo` (default: your level) is done. Returns what
-- was cleared, so a misclick can be undone.
function ns.ClearTrainDue(upTo)
  upTo = upTo or ns.PlayerLevel()
  local t, cleared = trainLevels(), {}
  for lvl in pairs(t) do
    if lvl <= upTo then t[lvl] = nil; cleared[#cleared + 1] = lvl end
  end
  return cleared
end

function ns.RestoreTrainDue(levels)
  local t = trainLevels()
  for _, lvl in ipairs(levels or {}) do t[lvl] = true end
end

-- Postponed training you have not reached yet only belongs to where you are in the route: when
-- your place moves back or is worked out again, it goes (the route notes it again when it really
-- passes that step).
function ns.DropFutureTraining()
  local t, level = trainLevels(), ns.PlayerLevel()
  for lvl in pairs(t) do if lvl > level then t[lvl] = nil end end
end

local function postponeTraining(lvl)
  trainLevels()[lvl] = true
end

-- Where to train at `lvl`: Gennia in Bloodhoof Village before 10, Thunder Bluff until you know
-- Teleport: Moonglade, then Moonglade too.
function ns.TrainWhere(lvl)
  if lvl < 10 then return "Bloodhoof Village (Gennia Runetotem) or Thunder Bluff" end
  if ns.KnowsSpell(18960) then return "Teleport: Moonglade (Loganaar) or Thunder Bluff" end
  return "Thunder Bluff (Elder Rise)"
end

-- A trip the route makes to a trainer right after a training step you passed below its level
-- (Thunder Bluff or Moonglade): the level you can train at there, or nil.
function ns.TrainingNotYet(step)
  if not (step and step.index) then return nil end
  local where = (step.zone or "") .. " " .. (step.text or "")
  if not (where:find("Moonglade", 1, true) or where:find("Thunder Bluff", 1, true)) then return nil end
  local level = ns.PlayerLevel()
  for j = step.index - 1, math.max(1, step.index - 3), -1 do
    local st = ns.steps[j]
    if st.t == "train" and st.lvl then
      if level < st.lvl then return st.lvl end
      return nil
    end
  end
  return nil
end

function ns.KnowsSpell(spellID)
  if IsPlayerSpell then return call(IsPlayerSpell, spellID) == true end
  if IsSpellKnown then return call(IsSpellKnown, spellID) == true end
  return false
end

-- True when the client hands out a hidden ("secret") value we must not do maths on.
function ns.IsSecret(v)
  return issecretvalue ~= nil and v ~= nil and issecretvalue(v) == true
end

function ns.PlayerMapPosition()
  if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
  local mapID = call(C_Map.GetBestMapForUnit, "player")
  if not mapID or ns.IsSecret(mapID) then return nil end
  local pos = call(C_Map.GetPlayerMapPosition, mapID, "player")
  if not pos then return mapID end
  local x, y = pos.x, pos.y
  if pos.GetXY then x, y = pos:GetXY() end
  if ns.IsSecret(x) or ns.IsSecret(y) then return mapID end
  return mapID, x, y
end

----------------------------------------------------------------------------------------------
-- Chapters and steps
----------------------------------------------------------------------------------------------
-- step fields:
--   t      "accept" | "complete" | "turnin" | "goto" | "level" | "spell" | "zone" | "note" | "train"
--   q      { questID, ... }  for accept / complete / turnin
--   qn     { [questID] = "Quest name" }
--   text   instruction text;  tip  optional druid tip
--   npc    NPC or object name; m uiMapID; x, y map coordinates in 0-100; zone display name
--   lvl    level for "level";  spell spellID for "spell";  zoneName / m for "zone"
--   d      dungeon name (marks the step as a dungeon step);  dmin, dmax  dungeon level range
function ns.AddChapter(num, chapter)
  chapter.num = num
  ns.chapters[num] = chapter
end

function ns.Build()
  for k in pairs(ns.steps) do ns.steps[k] = nil end
  local nums = {}
  for num in pairs(ns.chapters) do nums[#nums + 1] = num end
  table.sort(nums)
  for _, num in ipairs(nums) do
    local ch = ns.chapters[num]
    for i, step in ipairs(ch.steps) do
      step.chapter = ch
      step.chapterIndex = i
      ns.steps[#ns.steps + 1] = step
      step.index = #ns.steps
    end
  end
  -- fingerprint of this guide build: a saved position is only trusted for the same build
  local h = #ns.steps
  for i, step in ipairs(ns.steps) do
    h = (h * 31 + i * ((step.q and step.q[1]) or #(step.t or ""))) % 2147483647
  end
  ns.guideHash = tostring(h)
  -- quest ID -> index of the step where the guide picks it up / hands it in
  ns.acceptIndex, ns.turninIndex = {}, {}
  -- per quest: its level, whether it is a class quest, and the routed quests it unlocks
  ns.questLevel, ns.classQuest, ns.dependents = {}, {}, {}
  for _, step in ipairs(ns.steps) do
    if step.t == "accept" and step.q then
      for _, q in ipairs(step.q) do
        ns.questLevel[q] = (step.qlv and step.qlv[q]) or step.ql
        if step.cls then ns.classQuest[q] = true end
        for _, list in ipairs({ step.pre and step.pre[q] or {}, step.preAll and step.preAll[q] or {} }) do
          for _, p in ipairs(list) do
            ns.dependents[p] = ns.dependents[p] or {}
            table.insert(ns.dependents[p], q)
          end
        end
      end
    end
  end
  for i, step in ipairs(ns.steps) do
    if step.t == "accept" and step.q then
      for _, q in ipairs(step.q) do ns.acceptIndex[q] = ns.acceptIndex[q] or i end
    elseif step.t == "turnin" and step.q then
      for _, q in ipairs(step.q) do ns.turninIndex[q] = ns.turninIndex[q] or i end
    end
  end
end

local function db() return EarthmothersGuideDB end
local function cdb() return EarthmothersGuideCharDB end

function ns.Setting(key)
  local s = db()
  if s and s[key] ~= nil then return s[key] end
  return DEFAULTS[key]
end

function ns.SetSetting(key, value)
  EarthmothersGuideDB = EarthmothersGuideDB or {}
  EarthmothersGuideDB[key] = value
  ns.Refresh()
end

-- Quest steps are filtered (skipped automatically) when none of their quests are in your log and
--   * the quests are grey for you (the game's grey rule by default, or a fixed number of levels
--     below you: the grayLevels setting), or
--   * the guide would have picked them up before the point where you started using it.
-- Quests already in your log are never filtered, so nothing you are carrying gets lost.
local QUEST_STEP = { accept = true, complete = true, turnin = true }

local function anyInLog(step)
  for _, q in ipairs(step.q or {}) do
    if ns.IsQuestInLog(q) then return true end
  end
  return false
end

local function skippedBeforeStart(step)
  local start = ns.startIndex
  if not start or step.t == "accept" then return false end
  for _, q in ipairs(step.q or {}) do
    local ai = ns.acceptIndex and ns.acceptIndex[q]
    if not ai or ai >= start or ns.IsQuestTurnedIn(q) then return false end
  end
  return true
end

-- Travel, training, note, hearth, level and spell steps behind your real progress (the last
-- quest you handed in or finished, per your quest history) are skipped, so jumping back a
-- chapter (e.g. for a druid form quest) doesn't mean clicking through old travel steps.
local NON_QUEST = { zone = true, train = true, note = true, bind = true, ["goto"] = true, level = true, spell = true }
-- It walks the whole route, so while quest events stream in (every kill updates the log) it is
-- worked out at most once a second, with a refresh queued for the last change.
function ns.ProvenIndex()
  if ns.provenGen ~= ns.questGen then
    local t = GetTime and GetTime()
    if not t or not ns.provenAt or t - ns.provenAt >= 1 then
      ns.provenGen, ns.provenAt = ns.questGen, t
      ns.proven = ns.logReady and (ns.FindResumeIndex(1, #ns.steps, true) - 1) or 0
    elseif not ns.provenRetry and C_Timer and C_Timer.After then
      ns.provenRetry = true
      C_Timer.After(1, function() ns.provenRetry = false; ns.Refresh() end)
    end
  end
  return ns.proven or 0
end

-- The game's grey rule (Classic era): quests at or below this level give almost no XP.
function ns.GreyLevel(level)
  if level <= 5 then return 0 end
  if level <= 39 then return level - 5 - math.floor(level / 10) end
  if level <= 59 then return level - 1 - math.floor(level / 5) end
  return level - 9
end

-- Quests at or below the returned level are skipped: grayLevels -1 = when grey (default),
-- 0 = never, N = N or more levels below you.
function ns.SkipBelowLevel(level)
  local gray = ns.Setting("grayLevels")
  if gray == -1 then return ns.GreyLevel(level) end
  if gray and gray > 0 then return level - gray end
  return nil
end

function ns.IsFiltered(step)
  local level = ns.PlayerLevel()
  -- training for a level you do not have yet: the route goes on (a reminder follows at that level)
  if step.t == "train" and step.lvl and level < step.lvl then return true end
  if NON_QUEST[step.t] and step.index and step.index < ns.ProvenIndex() then
    return true
  end
  -- optional pickup (a quest started by a looted item): only part of the route once you have it
  if step.opt and step.t == "accept" and not anyInLog(step) then
    for _, q in ipairs(step.q or {}) do if ns.IsQuestTurnedIn(q) then return false end end
    return true
  end
  -- Dungeon steps are always part of the route (their quests are a big share of the XP), but only
  -- while you are inside the dungeon's level range: the group finder queues you only then. Steps
  -- for dungeon quests you already carry stay.
  if step.d and step.dmax and level > step.dmax and not anyInLog(step) then return true end
  if QUEST_STEP[step.t] and step.q and #ns.StepQuests(step) == 0 then return true end
  if QUEST_STEP[step.t] and step.q and not step.cls and not anyInLog(step) then
    -- (grey quests are left out one by one in ns.QuestHidden; a step with none left is skipped above)
    if skippedBeforeStart(step) then return true end
  end
  return false
end

-- A profession quest is left out of the route when "Include profession quests" is off,
-- unless you already have it in your log.
-- Quests you chose to skip (the checkbox beside each quest on the panel). Remembered per
-- character. A skipped quest is left out of the route: its pickup, "do" and hand-in steps
-- stop waiting for it; the rest of the step carries on.
function ns.IsSkipped(q)
  local db = EarthmothersGuideCharDB
  return db and db.skipped and db.skipped[q] == true or false
end

function ns.SetSkipped(q, skipped)
  EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
  EarthmothersGuideCharDB.skipped = EarthmothersGuideCharDB.skipped or {}
  EarthmothersGuideCharDB.skipped[q] = skipped and true or nil
  ns.skipGen = (ns.skipGen or 0) + 1
  ns.manualMove = false
  ns.Refresh()
end

function ns.ClearSkips()
  if EarthmothersGuideCharDB then EarthmothersGuideCharDB.skipped = nil end
  ns.skipGen = (ns.skipGen or 0) + 1
  ns.Refresh()
end

-- A quest is worth doing when it is not grey for you, or when it unlocks a routed quest that
-- is (a grey chain start whose later parts still give XP). Class quests always are.
local worthCache, worthKey = {}, nil
function ns.QuestWorthDoing(q)
  local level = ns.PlayerLevel()
  local key = table.concat({ level, tostring(ns.Setting("grayLevels")), ns.questGen or 0, ns.skipGen or 0 }, ":")
  if key ~= worthKey then worthCache, worthKey = {}, key end
  local limit = ns.SkipBelowLevel(level)
  local function worth(id, depth)
    if worthCache[id] ~= nil then return worthCache[id] end
    local r = false
    local lv = ns.questLevel and ns.questLevel[id]
    if (ns.classQuest and ns.classQuest[id]) or not limit or not lv or lv <= 0 or lv > limit then
      r = true
    elseif depth < 30 then
      for _, d in ipairs(ns.dependents and ns.dependents[id] or {}) do
        if not ns.IsSkipped(d) and not ns.IsQuestTurnedIn(d) and worth(d, depth + 1) then r = true break end
      end
    end
    worthCache[id] = r
    return r
  end
  return worth(q, 0)
end

function ns.QuestHidden(step, q)
  if ns.IsSkipped(q) then return true end
  -- grey for you and leading to nothing worth doing (quests in your log always stay)
  if not step.cls and not ns.QuestWorthDoing(q) and not ns.IsQuestInLog(q) then return true end
  if step.t == "accept" and ns.logReady and not ns.IsQuestInLog(q) and ns.PrereqLost(step, q) then
    return true
  end
  if not (step.prof and step.prof[q]) or ns.Setting("professions") then return false end
  return not ns.IsQuestInLog(q)
end

-- A quest whose prerequisite can no longer happen: the prerequisite is not done and not in your
-- log, and the guide's step for picking it up is behind you or skipped (an optional item quest
-- you never looted, a grey quest, one from before your start point).
-- One prerequisite can no longer happen: not done, not carried, and its pickup in the route is
-- behind you or skipped. A prerequisite the route never picks up can't be judged: kept.
local function prereqGone(p)
  if ns.IsQuestTurnedIn(p) or ns.IsQuestInLog(p) then return false end
  local ai = ns.acceptIndex and ns.acceptIndex[p]
  if not ai then return false end
  if ai >= (ns.index or 1) and not ns.IsFiltered(ns.steps[ai]) then return false end
  return true
end

-- step.pre[q]: any one of these unlocks q; step.preAll[q]: all of them are needed.
function ns.PrereqLost(step, q)
  local any = step.pre and step.pre[q]
  if any and #any > 0 then
    local lost = true
    for _, p in ipairs(any) do if not prereqGone(p) then lost = false break end end
    if lost then return true end
  end
  local all = step.preAll and step.preAll[q]
  if all then
    for _, p in ipairs(all) do if prereqGone(p) then return true end end
  end
  return false
end

-- Quests of a step that are part of the route for you right now.
function ns.StepQuests(step)
  local out = {}
  for _, q in ipairs(step.q or {}) do
    if not ns.QuestHidden(step, q) then out[#out + 1] = q end
  end
  return out
end

local function allQuests(step, pred)
  if not step.q or #step.q == 0 then return false end
  -- On a side trip the panel shows only the side quests of a step behind the return point, so
  -- only they decide whether it is done (another quest there, abandoned or skipped earlier,
  -- would otherwise hold it open with no row to tick off).
  local sideOnly = false
  if ns.returnIndex and ns.side and (step.index or 0) < ns.returnIndex then
    for _, id in ipairs(step.q) do if ns.side[id] then sideOnly = true break end end
  end
  local any = false
  for _, id in ipairs(step.q) do
    if not ns.QuestHidden(step, id) and not (sideOnly and not ns.side[id]) then
      any = true
      if not pred(id) then return false end
    end
  end
  return any
end

-- Returns true when the game state shows the step is finished.
-- "Verifiable" steps can be checked from game state; manual ones (note, train) never auto-complete.
function ns.IsStepDone(step)
  local t = step.t
  if t == "accept" then
    return allQuests(step, function(id) return ns.IsQuestInLog(id) or ns.IsQuestTurnedIn(id) end)
  elseif t == "complete" then
    -- A batch is done when every quest in it is finished or handed in. Quests you never picked
    -- up (skipped, or grey) do not hold it up - once the quest log has loaded.
    return allQuests(step, function(id)
      if ns.IsQuestTurnedIn(id) or ns.IsQuestReady(id) then return true end
      return ns.logReady and not ns.IsQuestInLog(id)
    end)
  elseif t == "turnin" then
    -- handed in, or (once the log has loaded) a quest you never took or abandoned, whose
    -- pickup step is already behind you
    return allQuests(step, function(id)
      if ns.IsQuestTurnedIn(id) then return true end
      local ai = ns.acceptIndex and ns.acceptIndex[id]
      return ns.logReady and not ns.IsQuestInLog(id) and ai ~= nil and ai < (step.index or 0)
        and ai < (ns.index or 1)
    end)
  elseif t == "level" then
    return ns.PlayerLevel() >= (step.lvl or 1)
  elseif t == "spell" then
    return step.spell ~= nil and ns.KnowsSpell(step.spell)
  elseif t == "zone" then
    local mapID = ns.PlayerMapPosition()
    if step.m and mapID == step.m then return true end
    local zt = GetRealZoneText and GetRealZoneText()
    return step.zoneName ~= nil and zt == step.zoneName
  elseif t == "bind" then
    -- done once the hearthstone is set at that inn (names compared loosely: "The Crossroads")
    if not step.bind then return false end
    local here = ns.BindLocation()
    return here ~= nil and ns.SameInn(here, step.bind)
  elseif t == "goto" then
    if not (step.m and step.x) then return false end
    local mapID, x, y = ns.PlayerMapPosition()
    if mapID ~= step.m or not x then return false end
    local dx, dy = x * 100 - step.x, y * 100 - step.y
    return (dx * dx + dy * dy) <= (step.radius or 1.5) ^ 2
  end
  return false
end

local VERIFIABLE = { accept = true, complete = true, turnin = true, spell = true }
ns.VERIFIABLE = VERIFIABLE

-- A finished step only shows how far you got if you actually did something there: a batch
-- whose quests are simply absent from your log proves nothing.
function ns.ProvesProgress(step)
  if step.t == "accept" then
    for _, q in ipairs(step.q or {}) do
      if ns.IsQuestTurnedIn(q) or ns.IsQuestInLog(q) then return true end
    end
    return false
  end
  if step.t == "complete" or step.t == "turnin" then
    for _, q in ipairs(step.q or {}) do
      if ns.IsQuestTurnedIn(q) or (step.t == "complete" and ns.IsQuestReady(q)) then return true end
    end
    return false
  end
  return false   -- spells, zones and levels say nothing about which quests you did
end

-- Where to resume when there is no saved position (or SavedVariables did not load):
-- just after the last step the game state proves is done.
-- Last step of the latest chapter your level fits (a chapter starting at most one level above
-- you). Quest history never moves you past it: a quest done far ahead of the route says
-- nothing about where the rest of your route stands.
function ns.LevelCapIndex()
  local level, cap = ns.PlayerLevel(), nil
  for num = 1, 99 do
    local ch = ns.chapters[num]
    if not ch then break end
    if ch.levels[1] <= level + 1 and ch.steps[#ch.steps] then cap = ch.steps[#ch.steps].index end
  end
  return cap or #ns.steps
end

-- Where your quest history says you are: just after the last step it proves, within
-- [from, to] (default: the whole route up to the level cap).
function ns.FindResumeIndex(from, to, strict)
  from = from or 1
  to = math.min(to or #ns.steps, ns.LevelCapIndex())
  local last = from - 1
  for i = from, to do
    local step = ns.steps[i]
    -- strict: only hand-ins and finished objectives count; a quest picked up early (whose
    -- pickup step is far ahead) says nothing about where you are
    if VERIFIABLE[step.t] and not (strict and step.t == "accept")
       and ns.IsStepDone(step) and ns.ProvesProgress(step) then
      last = i
    end
  end
  return math.min(math.max(last + 1, from), math.max(#ns.steps, 1))
end

-- Never go past an unfinished quest you are carrying: the earliest unfinished "do" or hand-in
-- step for a quest in your log, between `from` and `start`, wins.
function ns.StepBackToCarried(from, start)
  for i = from, start - 1 do
    local st = ns.steps[i]
    if (st.t == "complete" or st.t == "turnin") and st.q and not ns.IsStepDone(st) then
      for _, q in ipairs(st.q) do
        if ns.IsQuestInLog(q) then return i end
      end
    end
  end
  return start
end

-- First step of the chapter that fits the character's level (earliest chapter whose range holds it).
function ns.LevelStartIndex()
  local level = ns.PlayerLevel()
  local best
  for num = 1, 99 do
    local ch = ns.chapters[num]
    if not ch then break end
    if level >= ch.levels[1] and ch.steps[1] then
      best = ch.steps[1].index
      if level <= ch.levels[2] then break end
    end
  end
  return best or 1
end

-- Druid forms the character should have by now but does not know.
function ns.MissingForms()
  local missing, level = {}, ns.PlayerLevel()
  for _, f in ipairs(ns.FORMS) do
    if level >= f.level and not ns.KnowsSpell(f.spell) then missing[#missing + 1] = f end
  end
  return missing
end

-- Work out where this character is: the later of "just after the last quest step you have done"
-- and "start of the chapter for your level". Steps before that point whose quests you never
-- picked up are skipped; quests you still carry stay in the route.
function ns.InitPosition(announce)
  if ns.EndSideTrip then ns.EndSideTrip() end   -- your place is worked out afresh
  ns.DropFutureTraining()
  local byQuests = ns.FindResumeIndex()
  local byLevel = ns.LevelStartIndex()
  local start = math.max(byQuests, byLevel)
  -- Step back to the earliest unfinished quest you are carrying in the same chapter, so a quest
  -- already in your log (e.g. a class quest you started) is not jumped over.
  local first = ns.steps[start] and ns.steps[start].chapter.steps[1].index or start
  start = ns.StepBackToCarried(first, start)
  ns.startIndex = start
  EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
  EarthmothersGuideCharDB.startIndex = start
  ns.manualMove = false
  ns.SetIndex(start)
  ns.Advance()
  if announce and print then
    local cur = ns.Current()
    print(("|cff8fbf5aEarthmother's Guide|r: level %d - starting at chapter %d, step %d/%d."):format(
      ns.PlayerLevel(), cur and cur.chapter.num or 0, ns.index or 0, #ns.steps))
    for _, f in ipairs(ns.MissingForms()) do
      print(("|cff8fbf5aEarthmother's Guide|r: you have not learned %s yet - its quest is in chapter %d (|cffd9b77a/emg chapter %d|r)."):format(
        f.name, f.chapter, f.chapter))
    end
  end
end

-- Your standing with a faction: 1 Hated, 2 Hostile, 3 Unfriendly, 4 Neutral ... 8 Exalted.
function ns.FactionStanding(factionID)
  if C_Reputation and C_Reputation.GetFactionDataByID then
    local ok, data = pcall(C_Reputation.GetFactionDataByID, factionID)
    if ok and type(data) == "table" and data.reaction then return data.reaction end
  end
  if GetFactionInfoByID then
    local ok, _, _, standing = pcall(GetFactionInfoByID, factionID)
    if ok and standing then return standing end
  end
  return nil
end

-- Where your hearthstone is set ("Thunder Bluff", "The Crossroads"), or nil when unknown.
function ns.BindLocation()
  if not GetBindLocation then return nil end
  local ok, here = pcall(GetBindLocation)
  if ok and type(here) == "string" and here ~= "" and not ns.IsSecret(here) then return here end
  return nil
end

-- Inn names compared loosely: "The Crossroads" = "Crossroads".
function ns.SameInn(a, b)
  local function norm(x) return ((x or ""):lower():gsub("^the ", ""):gsub("[^%a]", "")) end
  return norm(a) == norm(b)
end

-- The route's hearthstone tips assume your hearthstone is where the route set it. Check them
-- against where it really is: "Use your hearthstone (set to X)." is dropped when it is set
-- elsewhere, and "then hearth back to X" becomes "then travel back to X".
-- Only the inns the route sets your hearthstone at are rewritten ("hearth back to your quests"
-- names no inn and is right wherever it is set).
local inns
local function isRouteInn(place)
  if not inns then
    inns = {}
    for _, st in ipairs(ns.steps) do if st.t == "bind" and st.bind then inns[#inns + 1] = st.bind end end
  end
  for _, b in ipairs(inns) do if ns.SameInn(b, place) then return true end end
  return false
end

local function checkHearth(tip)
  if not tip then return nil end
  local bind = ns.BindLocation()
  if not bind then return tip end   -- unknown: leave the tip as it is
  tip = tip:gsub("Use your hearthstone %(set to ([^)]+)%)%.%s*", function(place)
    if ns.SameInn(bind, place) or not isRouteInn(place) then return nil end   -- nil keeps the text
    return ""
  end)
  tip = tip:gsub("then hearth back to ([^.]+)%.", function(place)
    if ns.SameInn(bind, place) or not isRouteInn(place) then return nil end
    return ("then travel back to %s (your hearthstone is set to %s)."):format(place, bind)
  end)
  tip = tip:gsub("^%s+", ""):gsub("%s+$", "")
  return tip ~= "" and tip or nil
end
ns.CheckHearthTip = checkHearth

-- Setting your hearthstone at a hub the route comes back to. The route has its own "set your
-- hearthstone" steps, but you may have started past one, skipped it, or set it elsewhere since.
-- When you stand at the inn the route has your hearthstone at, it is set somewhere else, and a
-- later step hearths you back here: suggest setting it now. Returns the line, or nil.
local INN_YARDS = 80
local function routeBind(index)
  for i = index, 1, -1 do
    local st = ns.steps[i]
    if st.t == "bind" and st.bind then return st end
  end
  return nil
end

-- Does a step from `from` on hearth you back to bindStep's inn before the route moves your
-- hearthstone? The route data never changes, so the answer is kept per step.
local usedCache = {}
local function hearthsTo(t, want)
  local place = t and (t:match("Use your hearthstone %(set to ([^)]+)%)") or t:match("hearth back to ([^.]+)%."))
  return place ~= nil and ns.SameInn(place, want)
end
local function usedLater(bindStep, from)
  local r = usedCache[from]
  if r == nil then
    r = false
    for i = from, #ns.steps do
      local st = ns.steps[i]
      if st.t == "bind" and st ~= bindStep then break end   -- the route moves it first
      if hearthsTo(st.tip, bindStep.bind) or hearthsTo(st.tipRep and st.tipRep.text, bindStep.bind) then
        r = true
        break
      end
    end
    usedCache[from] = r
  end
  return r
end

-- The route's inn where your hearthstone is set right now (a bind step), or nil.
function ns.BindStep()
  local bind = ns.BindLocation()
  if not bind then return nil end
  for _, st in ipairs(ns.steps) do
    if st.t == "bind" and st.bind and st.m and ns.SameInn(st.bind, bind) then return st end
  end
  return nil
end

-- Is your hearthstone ready to use (not on cooldown)? nil when the game does not say.
function ns.HearthReady()
  local fn = (C_Container and C_Container.GetItemCooldown) or GetItemCooldown
  if not fn then return nil end
  local ok, start, duration = pcall(fn, 6948)
  if not ok or type(start) ~= "number" or ns.IsSecret(start) then return nil end
  return start == 0 or (duration or 0) <= 1.5   -- a running global cooldown does not count
end

function ns.HearthAdvice(step)
  if not (step and step.index and ns.DistanceTo) then return nil end
  local b = routeBind(step.index)
  if not b or b == step then return nil end   -- on the bind step itself the step says it already
  local bind = ns.BindLocation()
  if not bind or ns.SameInn(bind, b.bind) then return nil end
  local d = ns.DistanceTo(b.m, b.x, b.y)
  if not d or d > INN_YARDS then return nil end
  if not usedLater(b, step.index + 1) then return nil end
  return ("Set your hearthstone with %s - the guide hearths you back to %s later."):format(
    b.npc or "the innkeeper", b.bind)
end

-- The tip to show for a step: a reputation-gated tip replaces the normal one once you have
-- the standing (e.g. the Timbermaw tunnel shortcut once Timbermaw Hold is Unfriendly).
function ns.StepTip(step)
  local r = step.tipRep
  if r then
    local standing = ns.FactionStanding(r.faction)
    if standing and standing >= r.standing then return checkHearth(r.text) end
  end
  return checkHearth(step.tip)
end

-- Steps the player continues by hand (clicking the panel).
function ns.IsManual(step)
  return step ~= nil and (step.t == "note" or step.t == "train" or step.t == "bind")
end

-- Quests you carry from this chapter that are not part of the current step and not finished:
-- shown pinned under the step so nothing in your log is forgotten. No limit.
local function rawCarrying()
  local out, seen = {}, {}
  local cur = ns.Current()
  if not cur then return out end
  for _, q in ipairs(cur.q or {}) do seen[q] = true end
  local last = cur.chapter.steps[#cur.chapter.steps].index
  for i = 1, last do
    local st = ns.steps[i]
    if (st.t == "complete") and st.q and not ns.IsFiltered(st) then
      for _, q in ipairs(st.q) do
        if not seen[q] and ns.IsQuestInLog(q) and not ns.IsQuestReady(q) then
          seen[q] = true
          out[#out + 1] = { id = q, name = (st.qn and st.qn[q]) or ("Quest " .. q), step = st }
        end
      end
    end
  end
  return out
end
function ns.Carrying(...)
  -- cached per refresh: the panel and the settings page ask several times
  local key = "_Carrying"
  if ns[key .. "Gen"] == ns.fireGen and select("#", ...) == 0 then return ns[key] end
  local r = rawCarrying(...)
  if select("#", ...) == 0 then ns[key], ns[key .. "Gen"] = r, ns.fireGen end
  return r
end


-- The quests of the batch you are working on: the "do these quests" step your pickups lead to,
-- or the one your hand-ins come from (within the chapter).
function ns.BatchQuests()
  local cur = ns.Current()
  if not cur then return {} end
  local c
  if cur.t == "complete" then c = cur end
  local i = ns.index or 1
  if not c then
    local j = i + 1
    while ns.steps[j] and ns.steps[j].chapter == cur.chapter and (ns.steps[j].t == "accept" or ns.steps[j].t == "zone") do j = j + 1 end
    if cur.t ~= "turnin" and ns.steps[j] and ns.steps[j].chapter == cur.chapter and ns.steps[j].t == "complete" then c = ns.steps[j] end
  end
  if not c then
    local j = i - 1
    while ns.steps[j] and ns.steps[j].chapter == cur.chapter and (ns.steps[j].t == "turnin" or ns.steps[j].t == "zone") do j = j - 1 end
    if ns.steps[j] and ns.steps[j].chapter == cur.chapter and ns.steps[j].t == "complete" then c = ns.steps[j] end
  end
  local set = {}
  for _, q in ipairs(c and c.q or {}) do set[q] = true end
  return set
end

-- Finished quests of the current batch waiting to be handed in (other than the current step's),
-- with who takes them and where, from the guide's turn-in steps.
local function rawReadyToHandIn()
  local out, seen = {}, {}
  local cur = ns.Current()
  local batch = ns.BatchQuests()
  for _, q in ipairs(cur and cur.q or {}) do seen[q] = true end
  local ids = {}
  local QLx = C_QuestLog or {}
  local n = QLx.GetNumQuestLogEntries and select(1, QLx.GetNumQuestLogEntries())
  if n and QLx.GetInfo then
    for i = 1, n do
      local ok, info = pcall(QLx.GetInfo, i)
      if ok and info and not info.isHeader and info.questID then ids[#ids + 1] = info.questID end
    end
  else
    for q in pairs(ns.turninIndex or {}) do ids[#ids + 1] = q end
  end
  for _, q in ipairs(ids) do
    if not seen[q] and batch[q] and ns.IsQuestReady(q) then
      seen[q] = true
      local st = ns.turninIndex and ns.turninIndex[q] and ns.steps[ns.turninIndex[q]]
      local title = st and st.qn and st.qn[q]
      if not title and QLx.GetTitleForQuestID then
        local ok, t = pcall(QLx.GetTitleForQuestID, q)
        if ok then title = t end
      end
      title = title or ("Quest " .. q)
      out[#out + 1] = { id = q, name = title, npc = st and st.npc, zone = st and st.zone, step = st }
    end
  end
  table.sort(out, function(a, b) return (a.step and a.step.index or 1e9) < (b.step and b.step.index or 1e9) end)
  return out
end
function ns.ReadyToHandIn(...)
  -- cached per refresh: the panel and the settings page ask several times
  local key = "_ReadyToHandIn"
  if ns[key .. "Gen"] == ns.fireGen and select("#", ...) == 0 then return ns[key] end
  local r = rawReadyToHandIn(...)
  if select("#", ...) == 0 then ns[key], ns[key .. "Gen"] = r, ns.fireGen end
  return r
end

-- Optional item-started quests you can run into in the zone you are in (this chapter), that you
-- don't have yet: "Look out for: Hoof of Lakota'mani - starts Lakota'mani".
local function rawLookOutFor()
  local out = {}
  local cur = ns.Current()
  if not cur or not cur.zone then return out end
  for _, st in ipairs(cur.chapter.steps) do
    if st.opt and st.t == "accept" and st.zone == cur.zone and st.q then
      local q = st.q[1]
      if not ns.IsQuestInLog(q) and not ns.IsQuestTurnedIn(q) then
        out[#out + 1] = { id = q, item = st.npc, name = (st.qn and st.qn[q]) or ("Quest " .. q) }
      end
    end
  end
  return out
end
function ns.LookOutFor(...)
  -- cached per refresh: the panel and the settings page ask several times
  local key = "_LookOutFor"
  if ns[key .. "Gen"] == ns.fireGen and select("#", ...) == 0 then return ns[key] end
  local r = rawLookOutFor(...)
  if select("#", ...) == 0 then ns[key], ns[key .. "Gen"] = r, ns.fireGen end
  return r
end

function ns.Current()
  return ns.steps[ns.index or 1]
end

----------------------------------------------------------------------------------------------
-- Quests picked up out of route order (a side trip)
----------------------------------------------------------------------------------------------
-- You accept a quest whose steps the route has already passed (an item-started quest looted
-- late, a quest taken early or out of order), or you hand in a quest whose follow-up pickup is
-- behind you. The guide then goes back to that quest's next step, shows only that quest and its
-- follow-ups, and returns to where you were once they are done. Only within the chapter you are
-- in; quests from older chapters stay under "Also carrying".

local function stepHas(st, q)
  for _, x in ipairs(st.q or {}) do if x == q then return true end end
  return false
end

-- The earliest unfinished step of quest q that is behind you (in this chapter), or nil.
local sideTripTarget
function ns.SideTripTarget(q)
  local t = sideTripTarget(q)
  -- a step the guide would skip anyway (a dungeon you have outlevelled, an optional pickup)
  -- is no reason to go back
  if t and ns.IsFiltered(ns.steps[t]) then return nil end
  return t
end

sideTripTarget = function(q)
  local cur = ns.index or 1
  local here = ns.steps[cur]
  if not here or ns.IsSkipped(q) or ns.IsQuestTurnedIn(q) then return nil end
  local function inChapter(i) return i and ns.steps[i] and ns.steps[i].chapter == here.chapter end
  local ai, ti = ns.acceptIndex and ns.acceptIndex[q], ns.turninIndex and ns.turninIndex[q]
  if ns.IsQuestInLog(q) then
    -- the route hands it in later anyway: nothing to go back for
    if not ti or ti >= cur or not inChapter(ti) then return nil end
    if not ns.IsQuestReady(q) then
      for i = ai or ti, ti - 1 do
        local st = ns.steps[i]
        if st.t == "complete" and stepHas(st, q) then return i end
      end
    end
    return ti
  end
  -- a follow-up you can take now, whose pickup the route has passed
  if ai and ai < cur and inChapter(ai) and not ns.QuestHidden(ns.steps[ai], q) then return ai end
  return nil
end

local syncQueue = {}
-- Called from the event handler: quest q was accepted, or turned in (then its follow-ups count).
function ns.QueueSideTrip(q, turnedIn)
  q = tonumber(q)
  if not q then return end
  if turnedIn then
    for _, d in ipairs(ns.dependents and ns.dependents[q] or {}) do
      syncQueue[#syncQueue + 1] = d
      if ns.side and ns.side[q] then ns.side[d] = true end   -- a follow-up of a side trip joins it
    end
  else
    syncQueue[#syncQueue + 1] = q
  end
end

local function saveSide()
  EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
  EarthmothersGuideCharDB.returnIndex = ns.returnIndex
  EarthmothersGuideCharDB.side = ns.side
end

function ns.EndSideTrip()
  ns.returnIndex, ns.side = nil, nil
  saveSide()
end

function ns.InSideTrip()
  return ns.returnIndex ~= nil and (ns.index or 1) < ns.returnIndex
end

-- Go back for queued out-of-order quests (if any have unfinished steps behind you).
function ns.ProcessSideTrips()
  if #syncQueue == 0 then return end
  local queue = syncQueue
  syncQueue = {}
  if not ns.logReady or ns.manualMove then return end
  local best, bestQ
  for _, q in ipairs(queue) do
    local t = ns.SideTripTarget(q)
    if t and (not best or t < best) then best, bestQ = t, q end
  end
  if not best then return end
  ns.returnIndex = math.max(ns.returnIndex or 0, ns.index or 1)
  ns.side = ns.side or {}
  for _, q in ipairs(queue) do if ns.SideTripTarget(q) then ns.side[q] = true end end
  saveSide()
  local st = ns.steps[best]
  if ns.say then
    ns.say(("%s is out of route order - going back to it, then on to step %d."):format(
      (st.qn and st.qn[bestQ]) or ("Quest " .. bestQ), ns.returnIndex))
  end
  ns.SetIndex(best, false)
end

-- During a side trip only the side quests' steps count; everything else up to the return
-- point is already behind you.
local function sideSkip(i, step)
  if not ns.returnIndex or i >= ns.returnIndex then return false end
  for _, q in ipairs(step.q or {}) do if ns.side and ns.side[q] then return false end end
  return true
end

function ns.SetIndex(i, manual)
  if #ns.steps == 0 then return end
  i = math.max(1, math.min(i, #ns.steps))
  if manual and ns.index and i < ns.index then ns.DropFutureTraining() end   -- moved back by hand
  ns.index = i
  EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
  EarthmothersGuideCharDB.index = i
  EarthmothersGuideCharDB.guideHash = ns.guideHash
  ns.manualMove = manual
  EarthmothersGuideCharDB.manual = manual and true or nil
  if manual and ns.returnIndex then ns.EndSideTrip() end   -- you chose a place yourself
  -- remember whether the step was already done when you moved onto it by hand; if it becomes
  -- done later, that is progress and the guide moves on again
  ns.manualStepDone = manual and ns.IsStepDone(ns.steps[i]) or false
  ns.Fire()
end

-- Moves forward past finished or filtered steps. Never stops on a filtered step; stops on
-- manual steps (note/train) so the player can read them.
function ns.Advance()
  -- before the quest log has loaded, "not in your log" means nothing: never move forward then
  if not ns.logReady then ns.Fire() return end
  local i = ns.index or 1
  local moved = false
  while i <= #ns.steps do
    local step = ns.steps[i]
    if ns.IsFiltered(step) or ns.IsStepDone(step) or sideSkip(i, step) then
      if step.t == "train" and step.lvl and ns.PlayerLevel() < step.lvl and i >= (ns.ProvenIndex and ns.ProvenIndex() or 0) then
        postponeTraining(step.lvl)
      end
      if i == #ns.steps then break end
      i = i + 1
      moved = true
    else
      break
    end
  end
  -- back at (or past) the point you left for a side trip: it is over
  if ns.returnIndex and i >= ns.returnIndex then ns.EndSideTrip() end
  if moved then ns.SetIndex(i) else ns.Fire() end
end

function ns.Next()
  if (ns.index or 1) >= #ns.steps then return end   -- the last step has nothing after it
  local fromManual = ns.IsManual(ns.Current())
  local cur = ns.Current()
  if cur and cur.t == "train" and cur.lvl and ns.PlayerLevel() >= cur.lvl then ns.ClearTrainDue(cur.lvl) end   -- trained now
  local i = (ns.index or 1) + 1
  -- skip steps that are filtered out or already finished, so a skip never lands on an empty step;
  -- each is judged as if you stood on it (a hand-in counts as done once its pickup is behind you)
  local saved = ns.index
  while i < #ns.steps do
    ns.index = i
    local st = ns.steps[i]
    if not (ns.IsFiltered(st) or ns.IsStepDone(st)) then break end
    if st.t == "train" and st.lvl and ns.PlayerLevel() < st.lvl then postponeTraining(st.lvl) end
    i = i + 1
  end
  ns.index = saved
  if fromManual then
    -- continuing a note or training step is normal progress, not a manual jump: the guide
    -- keeps advancing on its own (and skips steps that are already finished)
    ns.SetIndex(i, false)
    ns.Advance()
  else
    ns.SetIndex(i, true)
  end
end

function ns.Prev()
  local i = (ns.index or 1) - 1
  while i > 1 and ns.IsFiltered(ns.steps[i]) do i = i - 1 end
  ns.SetIndex(i, true)
end

function ns.GotoChapter(num)
  local ch = ns.chapters[num]
  if ch and ch.steps[1] then ns.SetIndex(ch.steps[1].index, true) end
end

function ns.OnChange(fn) ns.listeners[#ns.listeners + 1] = fn end

function ns.Fire()
  ns.fireGen = (ns.fireGen or 0) + 1
  for _, fn in ipairs(ns.listeners) do
    local ok, err = pcall(fn, ns.Current())
    if not ok then
      -- don't swallow errors: remember them (tests check this) and report them the normal way
      ns.lastError = err
      if geterrorhandler then pcall(geterrorhandler(), err) end
    end
  end
end

function ns.Refresh()
  -- After a manual move, do not jump forward again until the player acts in the game.
  if ns.manualMove then ns.Fire() return end
  ns.Advance()
end

----------------------------------------------------------------------------------------------
-- Waypoints: the built-in arrow (Arrow.lua) plus the Blizzard map pin.
----------------------------------------------------------------------------------------------
function ns.SetWaypoint(step)
  if not step or not ((step.m and step.x) or step.pts) then
    if ns.ClearArrow then ns.ClearArrow() end
    ns.ClearMapPin()
    return false
  end
  local shown = ns.SetArrow and ns.SetArrow(step) or false
  if not ns.Setting("waypoints") or not (step.m and step.x) then return shown end
  return ns.SetMapPin(step.m, step.x, step.y) or shown
end

-- Remove the Blizzard map pin the guide set (if any).
function ns.ClearMapPin()
  -- only removes the pin if it is still the one the guide set (also one left from a previous
  -- session); a pin you placed yourself is never touched
  local db = EarthmothersGuideCharDB
  local ours = ns.pinSet or (db and db.pinSet)
  if ours and C_Map and C_Map.ClearUserWaypoint then
    local mine = db and db.pinAt
    local cur = C_Map.GetUserWaypoint and call(C_Map.GetUserWaypoint)
    local same = true
    if mine and cur and cur.position then
      local x, y = cur.position.x, cur.position.y
      if cur.position.GetXY then x, y = cur.position:GetXY() end
      same = cur.uiMapID == mine[1] and math.abs((x or 0) - mine[2]) < 0.001 and math.abs((y or 0) - mine[3]) < 0.001
    end
    if same then call(C_Map.ClearUserWaypoint) end
  end
  ns.pinSet = false
  if db then db.pinSet, db.pinAt = nil, nil end
end

-- Blizzard map pin (user waypoint) at map coordinates 0-100.
function ns.SetMapPin(m, x, y)
  if not ns.Setting("waypoints") or not (m and x and y) then ns.ClearMapPin() return false end
  if C_Map and C_Map.SetUserWaypoint and UiMapPoint and UiMapPoint.CreateFromCoordinates then
    if C_Map.CanSetUserWaypointOnMap and not call(C_Map.CanSetUserWaypointOnMap, m) then return false end
    local point = call(UiMapPoint.CreateFromCoordinates, m, x / 100, y / 100)
    if point then
      call(C_Map.SetUserWaypoint, point)
      ns.pinSet = true
      EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
      EarthmothersGuideCharDB.pinSet = true
      EarthmothersGuideCharDB.pinAt = { m, x / 100, y / 100 }
      -- don't take super-tracking away from a quest you chose to track yourself
      local tracked = C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and call(C_SuperTrack.GetSuperTrackedQuestID)
      if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint and not (tracked and tracked ~= 0) then
        call(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
      end
      return true
    end
  end
  return false
end

----------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------
local frame = CreateFrame and CreateFrame("Frame") or nil
ns.eventFrame = frame

-- Events that mean you made progress; only these end a manual move ("Back one step",
-- clicking a step in the route browser). Frequent events (quest log updates, subzones) only
-- refresh the panel.
local PROGRESS = {
  QUEST_ACCEPTED = true, QUEST_TURNED_IN = true, QUEST_REMOVED = true, PLAYER_LEVEL_UP = true,
  HEARTHSTONE_BOUND = true, LEARNED_SPELL_IN_TAB = true, LEARNED_SPELL_IN_SKILL_LINE = true, UNIT_LEVEL = true,
  ZONE_CHANGED_NEW_AREA = true,
}
local pending, clearManual = false, false
local pendingXP = false
local function schedule(event)
  if event and PROGRESS[event] then clearManual = true end
  if pending then return end
  pending = true
  local run = function()
    pending = false
    if clearManual then ns.manualMove = false end
    clearManual = false
    -- the step you moved to by hand has just been finished: that is progress too
    local cur = ns.Current()
    if ns.manualMove and cur and not ns.manualStepDone and ns.IsStepDone(cur) then ns.manualMove = false end
    ns.ProcessSideTrips()
    ns.Refresh()
  end
  if C_Timer and C_Timer.After then C_Timer.After(0.3, run) else run() end
end
ns.schedule = schedule

local events = {
  "PLAYER_ENTERING_WORLD", "QUEST_ACCEPTED", "QUEST_TURNED_IN", "QUEST_REMOVED", "QUEST_LOG_UPDATE",
  "UNIT_QUEST_LOG_CHANGED", "PLAYER_LEVEL_UP", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED",
  "LEARNED_SPELL_IN_TAB", "LEARNED_SPELL_IN_SKILL_LINE", "SPELLS_CHANGED", "HEARTHSTONE_BOUND", "UNIT_LEVEL",
  "PLAYER_XP_UPDATE",   -- the "% of level to go" lines
}

-- The quest log is only trusted once it has really loaded: the first update after login can
-- still hold stale data, so wait for a second update at least two seconds after entering the
-- world (or ten seconds at most). Until then, a quest missing from the log never counts as done.
local enteredAt, logUpdates = nil, 0
local function now() return GetTime and GetTime() or 0 end
local needUpdates = 2   -- quest log updates to wait for: 2 after a fresh login, 1 after /reload
local minWait = 2       -- seconds after entering the world: 2 after a fresh login, 0 after /reload

-- The log has loaded: everything worked out before this from an empty log is stale now.
local function setLogReady()
  if ns.logReady then return end
  ns.logReady = true
  ns.questGen = (ns.questGen or 0) + 1        -- drops caches built while the log was empty
  -- a step you moved to by hand: whether it was already done can only be told now
  if ns.manualMove then
    local cur = ns.Current()
    ns.manualStepDone = cur and ns.IsStepDone(cur) or false
  end
end
ns.SetLogReady = setLogReady

local function logLooksReady()
  return enteredAt ~= nil and logUpdates >= needUpdates and now() - enteredAt >= minWait
end
-- only updates after entering the world count; those before it come from the loading screen
local function noteLogUpdate()
  if not enteredAt then return end
  logUpdates = logUpdates + 1
  if logLooksReady() then setLogReady() end
end
local function whenLogReady(fn, tries)
  tries = tries or 0
  if not ns.logReady and logLooksReady() then setLogReady() end
  if ns.logReady or not (C_Timer and C_Timer.After) or tries >= 10 then setLogReady(); fn(); return end
  C_Timer.After(1, function() whenLogReady(fn, tries + 1) end)
end
ns.WhenLogReady = whenLogReady

function ns.OnEvent(_, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    EarthmothersGuideDB = EarthmothersGuideDB or {}
    EarthmothersGuideCharDB = EarthmothersGuideCharDB or {}
    ns.Build()
    local saved = EarthmothersGuideCharDB.index
    -- A saved position only means something for the same guide build; after an update that
    -- changed the steps, work the position out again from quests and level.
    if EarthmothersGuideCharDB.guideHash ~= ns.guideHash then saved = nil end
    ns.index = (saved and ns.steps[saved]) and saved or nil
    ns.startIndex = EarthmothersGuideCharDB.startIndex
    if ns.index and EarthmothersGuideCharDB.returnIndex and ns.steps[EarthmothersGuideCharDB.returnIndex] then
      ns.returnIndex, ns.side = EarthmothersGuideCharDB.returnIndex, EarthmothersGuideCharDB.side or {}
    else
      -- no position to go with it (new guide build, lost save): an old side trip means nothing
      EarthmothersGuideCharDB.returnIndex, EarthmothersGuideCharDB.side = nil, nil
    end
    return
  end
  if event == "PLAYER_LEVEL_UP" and tonumber(arg1) then ns.levelUp = tonumber(arg1) end
  if event == "UNIT_LEVEL" and arg1 ~= "player" then return end
  if event == "PLAYER_XP_UPDATE" then
    -- only the "% of level to go" lines change: redraw when one is on screen, nothing else
    local cur = ns.Current()
    if cur and (cur.t == "level" or ns.ClassLevelGate(cur)) and not pendingXP and C_Timer and C_Timer.After then
      pendingXP = true
      C_Timer.After(0.5, function() pendingXP = false; ns.Fire() end)
    end
    return
  end
  if event == "PLAYER_ENTERING_WORLD" and not ns.started then
    ns.started = true
    enteredAt = now()
    -- PLAYER_ENTERING_WORLD(isInitialLogin, isReloadingUi): the first quest log update after a
    -- fresh login can still be stale, so wait for two then; after /reload one is enough
    needUpdates = (arg1 == true) and 2 or 1
    minWait = (arg1 == true) and 2 or 0
    if ns.index then
      local manualSave = EarthmothersGuideCharDB.manual
      ns.SetIndex(ns.index, manualSave)
      -- a stale save (crash, no SavedVariables write) must not hold you back: once the quest
      -- log has loaded, move forward if your quests prove you are further along - but only
      -- within this chapter and the next, and never over a place you chose by hand
      whenLogReady(function()
        if manualSave or ns.manualMove then return end   -- also respects a move made meanwhile
        -- in a side trip the place you saved is where it left you (a follow-up pickup you have
        -- not taken yet would look skipped): stay on it
        if ns.returnIndex then ns.Advance() return end
        local cur = ns.Current()
        local nextCh = cur and (ns.chapters[cur.chapter.num + 1] or cur.chapter)
        local r = ns.FindResumeIndex(cur and cur.chapter.steps[1].index or 1,
                                     nextCh and nextCh.steps[#nextCh.steps].index, true)
        r = ns.StepBackToCarried(ns.index or 1, r)
        if r > (ns.index or 1) then ns.SetIndex(r) end
        ns.Advance()
      end)
    else
      -- First run on this character (or saved data was lost): read quest history and level
      -- once the quest log has loaded.
      ns.index = 1
      whenLogReady(function() if not ns.manualMove then ns.InitPosition(true) end end)
      return
    end
  end
  if event == "UNIT_QUEST_LOG_CHANGED" and arg1 ~= "player" then return end
  if event == "QUEST_LOG_UPDATE" then noteLogUpdate() end
  if event == "QUEST_TURNED_IN" or event == "QUEST_ACCEPTED" or event == "QUEST_REMOVED" or event == "QUEST_LOG_UPDATE" then
    ns.questGen = (ns.questGen or 0) + 1
  end
  -- quests picked up (or follow-ups unlocked) out of route order: checked on the next refresh
  if event == "QUEST_ACCEPTED" then ns.QueueSideTrip(arg1, false) end
  if event == "QUEST_TURNED_IN" then ns.QueueSideTrip(arg1, true) end
  schedule(event)
end

if frame then
  frame:RegisterEvent("ADDON_LOADED")
  for _, e in ipairs(events) do pcall(frame.RegisterEvent, frame, e) end
  frame:SetScript("OnEvent", ns.OnEvent)
  -- Poll "goto" steps for arrival.
  local acc = 0
  frame:SetScript("OnUpdate", function(_, elapsed)
    acc = acc + elapsed
    if acc < 0.5 then return end
    acc = 0
    local step = ns.Current()
    if step and step.t == "goto" and ns.started and not ns.manualMove and ns.IsStepDone(step) then
      ns.manualMove = false
      ns.Advance()
    end
  end)
end
