-- ZonkyTracker: keeps ONLY the quests of the zone you are in on your quest tracker.
--
-- How it works (and why it is light):
--   * Listens to ZONE_CHANGED_NEW_AREA (the zone name banner), PLAYER_ENTERING_WORLD (login, /reload, entering or
--     leaving an instance) and PLAYER_CONTROL_GAINED (landing from a flight). Zones you fly over count as zone changes too.
--     No OnUpdate and no polling: between those events it does nothing.
--   * It also listens to QUEST_WATCH_LIST_CHANGED (the game, Questie or a click adds a quest to the tracker): a short pass
--     then removes whatever is tracked and is not on your literal map. That pass never adds anything.
--   * On a change it reads the quest log (the game groups quests by zone), removes the tracked quests of other zones
--     and tracks the ones of the current zone.
--   * It works on the game's own tracked-quest list, so it works with any tracker that reads it (Blizzard's, Questie,
--     DaylightUI, etc.). It does not depend on any other addon.
--   * Entering a zone does a full clean (same as Apply now): the tracker ends up with ONLY this zone's quests, no exceptions.
--     The same clean also runs once every 15 minutes (not in combat). In between it touches nothing.

local ADDON = "ZonkyTracker"
local PREFIX = "|cff00ccff[ZonkyTracker]|r "

local db   -- ZonkyTrackerDB (options, account-wide)
local schedule         -- defined with the events below
local CLEAN_EVERY = 900   -- seconds between the automatic cleanings that happen even if you do not change zone (15 min)
local tickStarted = false
local lastProblem       -- the last problem already said in chat (so it is not repeated)
local retries = 0      -- login retries while the quest log is not ready yet
local busy = false     -- true while the addon itself changes the tracker (its own changes fire the same events)
local lastRunMap       -- the map the last full clean was done on
local settleUntil = 0  -- the light pass waits until the map data had time to load after a zone change
local guardPending, guardWaiting = false, false
-- Default = the simplest behaviour: keep the tracker clean. Every extra is off until you tick it.
local DEFAULTS = { enabled = true, minimap = false, mmAngle = 215, keepReady = false, keepFocus = false, parentMap = false }

local M = C_QuestLog
local MODERN = M and M.GetInfo and M.AddQuestWatch and M.RemoveQuestWatch and true or false

local function say(msg) print(PREFIX .. msg) end

local function addonVersion()
  local get = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
  local ok, v = pcall(get, ADDON, "Version")
  return ok and v or "?"
end

-- ---------------------------------------------------------------------------
-- Quest log
-- ---------------------------------------------------------------------------

local function numEntries()
  if MODERN then return M.GetNumQuestLogEntries() end
  return GetNumQuestLogEntries()
end

-- Returns title, isHeader, isCollapsed, questID for entry i
local function entryInfo(i)
  if MODERN then
    local info = M.GetInfo(i)
    if not info then return nil end
    return info.title, info.isHeader and true or false, info.isCollapsed and true or false,
           info.questID, info.isHidden and true or false
  end
  local title, _, _, isHeader, isCollapsed, _, _, questID = GetQuestLogTitle(i)
  if not title then return nil end
  return title, isHeader and true or false, isCollapsed and true or false, questID, false
end

local function expandHeader(i)
  if MODERN and M.ExpandQuestHeader then return M.ExpandQuestHeader(i) end
  if ExpandQuestHeader then return ExpandQuestHeader(i) end
end

local function collapseHeader(i)
  if MODERN and M.CollapseQuestHeader then return M.CollapseQuestHeader(i) end
  if CollapseQuestHeader then return CollapseQuestHeader(i) end
end

-- Quests under a collapsed header are not listed when walking the log: expand them for a moment, then collapse again.
local function expandCollapsed()
  local was = {}
  for i = numEntries(), 1, -1 do
    local title, isHeader, isCollapsed = entryInfo(i)
    if title and isHeader and isCollapsed then
      was[title] = true
      expandHeader(i)
    end
  end
  return was
end

local function restoreCollapsed(was)
  if not next(was) then return end
  for i = numEntries(), 1, -1 do
    local title, isHeader, isCollapsed = entryInfo(i)
    if title and isHeader and not isCollapsed and was[title] then collapseHeader(i) end
  end
end

-- true if the quest is ready to turn in
local function isComplete(questID, index)
  if MODERN then return M.IsComplete and M.IsComplete(questID) and true or false end
  local _, _, _, _, _, complete = GetQuestLogTitle(index)
  return complete == 1
end

-- List { id=, zone=, index=, complete= } of every quest in the log
local function scanLog()
  local out, zone = {}, nil
  for i = 1, numEntries() do
    local title, isHeader, _, questID, isHidden = entryInfo(i)
    if title then
      if isHeader then
        zone = title
      elseif questID and questID > 0 and not isHidden then
        out[#out + 1] = { id = questID, title = title, zone = zone, index = i, complete = isComplete(questID, i) }
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Current zone
-- ---------------------------------------------------------------------------

-- Compares names ignoring case, a leading "The " and punctuation
local function norm(n)
  n = tostring(n):lower():gsub("^the ", ""):gsub("[%s%p]", "")   -- ASCII only: keeps Cyrillic/CJK/accented letters
  return n
end

-- Returns: set of (normalized) names the quest log may use for where you are, the list to display, and the set of
-- quest IDs whose objectives are on this map (a quest can be listed under another zone, e.g. where you got it)
-- The map the game says a quest leads to (C_QuestLog.GetNextWaypoint), or nil when it does not know / the API does not exist
local function nextWaypointMap(questID)
  if not (C_QuestLog and C_QuestLog.GetNextWaypoint) then return nil end
  local ok, mapID = pcall(C_QuestLog.GetNextWaypoint, questID)
  if ok and type(mapID) == "number" and mapID > 0 then return mapID end
  return nil
end

local function hereNames()
  local set, list, zoneNames, ids, dset = {}, {}, {}, {}, {}
  local info = { skipped = {}, raw = {}, away = {} }   -- for /zonky zone: the literal map and the quests ignored as map indicators
  local mapData = false   -- true when the game answers "which quests have objectives on this map"
  local function add(n, isZone, isDungeon)
    if type(n) ~= "string" or n == "" then return end
    local k = norm(n)
    if not set[k] then set[k] = true list[#list + 1] = n end
    if isZone then zoneNames[n] = true end
    if isDungeon then dset[k] = true end
  end
  local inInstance = IsInInstance and IsInInstance()
  add(GetRealZoneText and GetRealZoneText(), true)
  add(GetZoneText and GetZoneText(), true)
  if inInstance and GetInstanceInfo then add((GetInstanceInfo()), false, true) end

  local chain = {}
  if C_Map and C_Map.GetBestMapForUnit and C_Map.GetMapInfo then
    local zoneType = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3
    local contType = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2
    local id = C_Map.GetBestMapForUnit("player")
    local mapIds = { id }   -- ONLY the map you are standing on (not its parents, not the map the world map shows)
    info.mapID = id
    local mi = id and C_Map.GetMapInfo(id)
    -- option "Include the parent map": inside a cave or sub-map, also the quests of the zone that contains it
    if db and db.parentMap and mi and mi.parentMapID and mi.parentMapID > 0 then
      local pi = C_Map.GetMapInfo(mi.parentMapID)
      if pi and pi.mapType == zoneType then mapIds[#mapIds + 1] = mi.parentMapID end
    end
    local allowed = {}
    for _, m in ipairs(mapIds) do allowed[m] = true end
    info.mapName = mi and mi.name
    for _ = 1, 8 do
      local minfo = id and C_Map.GetMapInfo(id)
      if not minfo or (minfo.mapType and minfo.mapType <= contType) then break end
      if minfo.mapType and minfo.mapType >= zoneType then
        add(minfo.name, true)
        chain[#chain + 1] = id
        if inInstance then break end   -- inside a dungeon: only the dungeon's own
      end
      id = minfo.parentMapID
    end
    if MODERN and M.GetQuestsOnMap then
      for _, mapID in ipairs(mapIds) do
        local ok, quests = pcall(M.GetQuestsOnMap, mapID)
        if ok and type(quests) == "table" then
          mapData = true
          for _, q in ipairs(quests) do
            if q.questID then
              info.raw[q.questID] = q
              -- isMapIndicatorQuest = the game only draws it here as a pointer to a neighbouring/child map: not on THIS map
              if q.isMapIndicatorQuest then
                info.skipped[q.questID] = true
              else
                -- if the game knows where the quest really leads (its next waypoint) and that is another map, it is not here
                local wm = nextWaypointMap(q.questID)
                if wm and not allowed[wm] then info.away[q.questID] = wm else ids[q.questID] = true end
              end
            end
          end
        end
      end
    end
  end

  -- Where the game gives map data, a quest counts for a zone by where its objectives are (or where you turn it in), NOT
  -- by the group it sits in in the quest log (that group is where you got it, or "Warrior" for class quests). Only the
  -- dungeon names still match by group. Without map data the old rule (group = zone) is the fallback.
  if mapData then set = dset end
  info.mapData = mapData
  return set, list, ids, info
end

-- A quest belongs here if its group in the quest log is this zone, or its objectives are on this map
local function isHere(names, e, ids)
  return (e.zone ~= nil and names[norm(e.zone)] == true) or (ids ~= nil and ids[e.id] == true)
end

-- ---------------------------------------------------------------------------
-- The game's tracked-quest list
-- ---------------------------------------------------------------------------

local function watchedSet(entries)
  local set, n = {}, 0
  if MODERN and M.GetNumQuestWatches and M.GetQuestIDForQuestWatchIndex then
    for i = 1, M.GetNumQuestWatches() do
      local id = M.GetQuestIDForQuestWatchIndex(i)
      if id then set[id] = true n = n + 1 end
    end
  elseif GetNumQuestWatches and GetQuestIndexForWatch then
    local byIndex = {}
    for _, e in ipairs(entries) do byIndex[e.index] = e.id end
    for i = 1, GetNumQuestWatches() do
      local idx = GetQuestIndexForWatch(i)
      local id = idx and byIndex[idx]
      if id then set[id] = true n = n + 1 end
    end
  end
  return set, n
end

local function addWatch(e)
  if MODERN then pcall(M.AddQuestWatch, e.id) else pcall(AddQuestWatch, e.index) end
end

-- Removes a quest from the tracker and CHECKS it is really gone; if not, tries the other flavour of the API.
local function removeWatch(e, entries)
  if MODERN then pcall(M.RemoveQuestWatch, e.id) else pcall(RemoveQuestWatch, e.index) end
  if not watchedSet(entries)[e.id] then return true end
  if MODERN then
    if RemoveQuestWatch and e.index then pcall(RemoveQuestWatch, e.index) end
  elseif C_QuestLog and C_QuestLog.RemoveQuestWatch then
    pcall(C_QuestLog.RemoveQuestWatch, e.id)
  end
  return not watchedSet(entries)[e.id]
end

-- ---------------------------------------------------------------------------
-- Main logic
-- ---------------------------------------------------------------------------

-- The game keeps the quest you "super-tracked" (the one with the target/arrow marker) on the tracker even when it is not
-- in the watch list, and it can re-add it. Untracking it alone is not enough: the super-tracked mark has to go too.
local function superTrackedId()
  local get = (C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID) or GetSuperTrackedQuestID
  if get then
    local ok, id = pcall(get)
    if ok and type(id) == "number" and id > 0 then return id end
  end
end

local function clearSuperTracked()
  local set = (C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID) or SetSuperTrackedQuestID
  if set then pcall(set, 0) end
end

local function run(reason)
  -- the Enabled option governs the automatic runs; an explicit Apply always works
  if not db.enabled and reason ~= "manual" then return 0, 0 end
  -- flights are not skipped: each zone you fly into updates the tracker, so you see its quests before landing
  local was = expandCollapsed()
  local entries = scanLog()
  if #entries == 0 and reason == "auto" then
    restoreCollapsed(was)
    -- right after login the quest log may not be loaded yet: try again a few times
    if retries < 3 then retries = retries + 1 schedule(4) end
    return 0, 0
  end

  local names, nameList, ids, rinfo = hereNames()
  -- no zone name yet (loading): do nothing rather than treating every quest as "from another zone"
  if #nameList == 0 then
    restoreCollapsed(was)
    if reason == "auto" then
      if retries < 3 then retries = retries + 1 schedule(4) end
    else
      say("could not detect your zone yet. Try again in a few seconds.")
    end
    return 0, 0
  end
  retries = 0

  -- The rule is one and the same for automatic runs and Apply now: when it finishes, the tracker holds ONLY this zone's
  -- quests. Nothing is kept from other zones (not even quests ready to turn in or ones you tracked by hand).
  local watched = watchedSet(entries)
  local inLog = {}
  local here = 0
  for _, e in ipairs(entries) do
    inLog[e.id] = true
    if isHere(names, e, ids) then here = here + 1 end
  end
  local added, removed = 0, 0
  local failed = {}

  -- 0) if the super-tracked quest is from another zone, drop that mark first (otherwise the game keeps showing it)
  local sup = superTrackedId()
  if sup then
    for _, e in ipairs(entries) do
      if e.id == sup then
        if not isHere(names, e, ids) and not db.keepFocus then clearSuperTracked() end
        break
      end
    end
  end

  -- 1) remove every tracked quest that is not from this zone
  for _, e in ipairs(entries) do
    if watched[e.id] and not isHere(names, e, ids) and not (db.keepReady and e.complete) and not (db.keepFocus and e.id == sup) then
      if removeWatch(e, entries) then
        watched[e.id] = nil
        removed = removed + 1
      else
        failed[#failed + 1] = e.title or tostring(e.id)
      end
    end
  end
  -- also clear tracked quests the addon cannot find in the quest log (hidden or custom ones)
  if MODERN then
    for id in pairs(watched) do
      if not inLog[id] then
        pcall(M.RemoveQuestWatch, id)
        if not watchedSet(entries)[id] then
          watched[id] = nil
          removed = removed + 1
        else
          failed[#failed + 1] = "#" .. id
        end
      end
    end
  end

  -- 2) track the ones of this zone. The limit is whatever the game says: try to add, check that it really got tracked,
  --    and when the game refuses one, stop trying (the rest are counted as "did not fit").
  local skipped = 0
  local full = false
  for _, e in ipairs(entries) do
    if isHere(names, e, ids) and not watched[e.id] then
      if full then
        skipped = skipped + 1
      else
        addWatch(e)
        if watchedSet(entries)[e.id] then
          watched[e.id] = true
          added = added + 1
        else
          full = true
          skipped = skipped + 1
        end
      end
    end
  end

  restoreCollapsed(was)
  if rinfo and rinfo.mapData then lastRunMap = rinfo.mapID settleUntil = GetTime() + 3 else lastRunMap = nil end
  -- Chat, only what is needed:
  --   * Apply now (button, minimap click, /zonky apply) always answers with one short line.
  --   * Automatic runs (zone change, every 15 min) stay silent, except for a real problem (the game's tracker is full, or a
  --     quest could not be untracked), and each problem is said once, not every time.
  local zone = GetRealZoneText and GetRealZoneText() or "?"
  local problem = {}
  if skipped > 0 then problem[#problem + 1] = skipped .. " quest(s) did not fit (the game's tracker is full)" end
  if #failed > 0 then problem[#problem + 1] = "could not untrack: " .. table.concat(failed, ", ") .. " (/zonky zone shows why)" end
  if reason == "manual" then
    local parts = {}
    if added > 0 then parts[#parts + 1] = added .. " tracked" end
    if removed > 0 then parts[#parts + 1] = removed .. " removed" end
    if #parts == 0 then
      if #entries == 0 then parts[1] = "your quest log looks empty"
      elseif here == 0 then parts[1] = "nothing to track here, tracker left empty"
      else parts[1] = "already clean" end
    end
    say(zone .. ": " .. table.concat(parts, ", ") .. ".")
    for _, line in ipairs(problem) do say(line .. ".") end
    lastProblem = nil
  elseif #problem > 0 then
    local key = zone .. "|" .. table.concat(problem, ";")
    if key ~= lastProblem then
      lastProblem = key
      say(zone .. ": " .. table.concat(problem, "; ") .. ".")
    end
  else
    lastProblem = nil
  end
  return added, removed
end

local function safeRun(reason)
  busy = true
  local ok, err = pcall(run, reason)
  busy = false
  if not ok and reason == "manual" then say("error: " .. tostring(err)) end
end

-- Light pass, after anything adds a quest to the tracker (the game does it by itself when you accept a quest or make
-- progress on one, Questie and the trackers' buttons can too). It only REMOVES tracked quests that are not on your
-- literal map; it never adds. It does nothing until the last full clean is a few seconds old (map data may still be loading),
-- inside instances, without map data, or when you are on another map than that clean was done on.
local function guardPass()
  if not (db and db.enabled and MODERN and M.GetNumQuestWatches and M.GetQuestIDForQuestWatchIndex) then return end
  if IsInInstance and IsInInstance() then return end
  if GetTime() < settleUntil or not lastRunMap then return end
  local _, nameList, ids, info = hereNames()
  if #nameList == 0 or not (info and info.mapData and info.mapID == lastRunMap) then return end
  local drop = {}
  for i = 1, M.GetNumQuestWatches() do
    local id = M.GetQuestIDForQuestWatchIndex(i)
    if id and not ids[id] then
      local ready = false
      if db.keepReady and M.IsComplete then local ok, c = pcall(M.IsComplete, id) ready = ok and c and true or false end
      if not ready and not (db.keepFocus and id == superTrackedId()) then drop[#drop + 1] = id end
    end
  end
  local sup = superTrackedId()
  busy = true
  for _, id in ipairs(drop) do pcall(M.RemoveQuestWatch, id) end
  if sup and not ids[sup] and not db.keepFocus then clearSuperTracked() end
  busy = false
end

local function guardSoon()
  if busy or guardPending or not (db and db.enabled) then return end
  guardPending = true
  -- wait for the map data to settle after a full clean (a quest the game adds right after it would otherwise stay)
  local delay = math.max(0.6, settleUntil - GetTime() + 0.2)
  C_Timer.After(delay, function()
    guardPending = false
    if busy or not db.enabled then return end
    if InCombatLockdown and InCombatLockdown() then guardWaiting = true return end
    pcall(guardPass)
    busy = false
  end)
end

-- Looks at the log without changing anything: zone names, quests per group and how many match
local function analyze()
  local names, list, ids, minfo = hereNames()
  local was = expandCollapsed()
  local entries = scanLog()
  local zones, matched = {}, 0
  for _, e in ipairs(entries) do
    local z = e.zone or "?"
    zones[z] = (zones[z] or 0) + 1
    if isHere(names, e, ids) then matched = matched + 1 end
  end
  restoreCollapsed(was)
  return names, entries, zones, matched, list, ids, minfo
end

-- Debug only: on which zone maps of this continent the game lists a quest (a quest listed on many is not really "somewhere")
local scanned
local function alsoOnMaps(minfo, questID)
  if not (minfo and minfo.mapID and C_Map and C_Map.GetMapInfo and M and M.GetQuestsOnMap and C_Map.GetMapChildrenInfo) then return nil end
  if not scanned then
    scanned = {}
    local zoneType = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3
    local contType = (Enum and Enum.UIMapType and Enum.UIMapType.Continent) or 2
    local id = minfo.mapID
    for _ = 1, 8 do
      local mi = id and C_Map.GetMapInfo(id)
      if not mi then return nil end
      if mi.mapType == contType then break end
      id = mi.parentMapID
    end
    if not id then return nil end
    local ok, kids = pcall(C_Map.GetMapChildrenInfo, id, zoneType, true)
    if ok and type(kids) == "table" then
      for _, k in ipairs(kids) do
        local ok2, qs = pcall(M.GetQuestsOnMap, k.mapID)
        if ok2 and type(qs) == "table" then
          for _, q in ipairs(qs) do
            if q.questID then
              scanned[q.questID] = scanned[q.questID] or {}
              table.insert(scanned[q.questID], k.name or tostring(k.mapID))
            end
          end
        end
      end
    end
  end
  local t = scanned[questID]
  if not t then return "none" end
  return ("%d (%s%s)"):format(#t, table.concat(t, ", ", 1, math.min(#t, 5)), #t > 5 and ", ..." or "")
end

-- Show which zone it detects and which headers match (for debugging)
local function debugZone()
  scanned = nil
  local names, entries, zones, matched, list, ids, minfo = analyze()
  local _, gv, gb, _, gi = pcall(GetBuildInfo)
  say(("ZonkyTracker %s | game %s (build %s, interface %s) | locale %s | API: %s"):format(addonVersion(), tostring(gv), tostring(gb), tostring(gi), GetLocale and GetLocale() or "?", MODERN and "C_QuestLog" or "classic"))
  say("zone names (and its dungeons): " .. (#list > 0 and table.concat(list, ", ") or "(none)"))
  local zl = {}
  for z, c in pairs(zones) do zl[#zl + 1] = ("%s (%d)"):format(z, c) end
  table.sort(zl)
  say(("quest log: %d quests in %s"):format(#entries, #zl > 0 and table.concat(zl, ", ") or "no zone"))
  local nIds = 0
  for _ in pairs(ids) do nIds = nIds + 1 end
  if MODERN and M.GetQuestsOnMap then
    local nSk = 0
    for _ in pairs(minfo and minfo.skipped or {}) do nSk = nSk + 1 end
    say(("your map: %s (id %s). map data: available, %d quests have objectives ON it, %d ignored (only a pointer to a neighbouring map)."):format(
      tostring(minfo and minfo.mapName), tostring(minfo and minfo.mapID), nIds, nSk))
  else
    say("map data: NOT provided by this game (only the quest log groups are used).")
  end
  say(("matching this zone: %d."):format(matched))
  -- every tracked quest and why it stays or goes
  local watched = watchedSet(entries)
  local byId = {}
  for _, e in ipairs(entries) do byId[e.id] = e end
  local rows = {}
  for id in pairs(watched) do
    local e = byId[id]
    local why
    if not e then why = "not found in your quest log"
    elseif e.zone and names[norm(e.zone)] then why = "this zone"
    elseif ids[id] then why = "its objectives are on this map"
    elseif minfo and minfo.skipped[id] then why = "only a map pointer (not on your map)"
    elseif minfo and minfo.away[id] then why = "the game says it leads to another map"
    elseif db.keepReady and e.complete then why = "ready to turn in (kept by the option)"
    elseif db.keepFocus and id == superTrackedId() then why = "the quest you are following (kept by the option)"
    else why = "other zone" .. (e.complete and ", ready to turn in" or "") end
    local q = minfo and minfo.raw and minfo.raw[id]
    local raw = q and (" | map entry: x=%s y=%s type=%s indicator=%s"):format(tostring(q.x and ("%.2f"):format(q.x)), tostring(q.y and ("%.2f"):format(q.y)), tostring(q.type), tostring(q.isMapIndicatorQuest)) or ""
    local wm = nextWaypointMap(id)
    local wmName = wm and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(wm)
    raw = raw .. (" | waypoint: %s"):format(wm and ("%s (%d)"):format(wmName and wmName.name or "?", wm) or "none")
    local also = alsoOnMaps(minfo, id)
    if also then raw = raw .. " | on maps: " .. also end
    rows[#rows + 1] = ("[%d] %s (%s): %s%s"):format(id, e and e.title or "?", e and e.zone or "?", why, raw)
  end
  table.sort(rows)
  local sup = superTrackedId()
  if sup then
    local e = byId[sup]
    say(("super-tracked: [%d] %s (%s): %s"):format(sup, e and e.title or "?", e and e.zone or "?",
      (e and (names[norm(e.zone or "")] or ids[sup])) and "this zone" or "other zone (it is cleared on the next clean)"))
  end
  say(("tracked now: %d"):format(#rows))
  for i = 1, math.min(#rows, 15) do say("  " .. rows[i]) end
end

-- ---------------------------------------------------------------------------
-- Options window (only created the first time you open it)
-- ---------------------------------------------------------------------------

local panel
local updateMinimap   -- defined with the minimap button below

local OPTIONS = {
  { key = "enabled",   label = "Enabled",
    tip = "Tracks only the quests of the zone you are in whenever you change zone." },
  { key = "keepReady", label = "Keep quests ready to turn in",
    tip = "Off by default. Quests that are done and ready to hand in stay on the tracker even if you are on another map." },
  { key = "keepFocus", label = "Keep the quest I am following",
    tip = "Off by default. The quest with the arrow/target marker stays on the tracker wherever you are." },
  { key = "parentMap", label = "Include the parent map",
    tip = "Off by default. Inside a cave or sub-map, also tracks the quests of the zone that contains it." },
  { key = "minimap",   label = "Minimap button",
    tip = "A button on the minimap. Left-click: clean the tracker now. Right-click: this window. Drag it to move it.",
    after = function() updateMinimap() end },
}

local function refreshPanel()
  if not panel or not panel:IsShown() then return end
  for _, o in ipairs(OPTIONS) do panel.checks[o.key]:SetChecked(db[o.key]) end
  local ok, names, _, _, matched = pcall(analyze)
  local zone = GetRealZoneText and GetRealZoneText() or "?"
  if ok then
    panel.status:SetText(("Zone: %s\nQuests in your log that match: %d"):format(zone, matched))
  else
    panel.status:SetText("Zone: " .. zone)
  end
end

local function buildPanel()
  panel = CreateFrame("Frame", "ZonkyTrackerPanel", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  panel:SetSize(330, 60 + #OPTIONS * 26 + 70)
  panel:SetPoint("CENTER")
  panel:SetFrameStrata("DIALOG")
  panel:SetMovable(true)
  panel:EnableMouse(true)
  panel:RegisterForDrag("LeftButton")
  panel:SetScript("OnDragStart", panel.StartMoving)
  panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
  if panel.SetBackdrop then
    panel:SetBackdrop({
      bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
      edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
      tile = true, tileSize = 32, edgeSize = 24,
      insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
  end
  panel:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, "ZonkyTrackerPanel") end

  local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOP", 0, -16)
  title:SetText("ZonkyTracker " .. addonVersion())

  local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -2, -2)

  panel.checks = {}
  for i, o in ipairs(OPTIONS) do
    local cb = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", 20, -34 - i * 26)
    cb:SetSize(24, 24)
    cb:SetScript("OnClick", function(self)
      db[o.key] = self:GetChecked() and true or false
      if o.after then o.after() end
    end)
    cb:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetText(o.tip, 1, 1, 1, 1, true)
      GameTooltip:Show()
    end)
    cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    fs:SetPoint("LEFT", cb, "RIGHT", 4, 0)
    fs:SetText(o.label)
    panel.checks[o.key] = cb
  end

  panel.status = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.status:SetPoint("BOTTOMLEFT", 22, 44)
  panel.status:SetJustifyH("LEFT")

  local apply = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  apply:SetSize(150, 24)
  apply:SetPoint("BOTTOMLEFT", 18, 14)
  apply:SetText("Apply now")
  apply:SetScript("OnClick", function()
    safeRun("manual")
    refreshPanel()
  end)

  local zoneBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  zoneBtn:SetSize(130, 24)
  zoneBtn:SetPoint("BOTTOMRIGHT", -18, 14)
  zoneBtn:SetText("Show details")
  zoneBtn:SetScript("OnClick", debugZone)

  panel:SetScript("OnShow", refreshPanel)
end

local function togglePanel()
  if not panel then buildPanel() end
  if panel:IsShown() then panel:Hide() else panel:Show() end
end

-- ---------------------------------------------------------------------------
-- Minimap button (built only if "Minimap button" is on; it does nothing while you play, the only
-- script that ever runs is the one while you are dragging it)
-- ---------------------------------------------------------------------------

local mmButton
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

local function placeMinimapButton()
  if not (mmButton and Minimap) then return end
  local a = math.rad(db.mmAngle or 215)
  local c, s = math.cos(a), math.sin(a)
  local hw, hh = (Minimap:GetWidth() or 140) / 2, (Minimap:GetHeight() or 140) / 2
  local x, y
  if GetMinimapShape and GetMinimapShape() == "SQUARE" then
    local m = math.max(math.abs(c), math.abs(s))
    x, y = c / m * (hw + 6), s / m * (hh + 6)
  else
    x, y = c * (hw + 8), s * (hw + 8)
  end
  mmButton:ClearAllPoints()
  mmButton:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function buildMinimapButton()
  local b = CreateFrame("Button", "ZonkyTrackerMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")
  local bg = b:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetSize(17, 17)
  icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")   -- a map from the game's own icons
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  icon:SetPoint("TOPLEFT", 7, -6)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  b:SetScript("OnClick", function(_, btn)
    if btn == "RightButton" then togglePanel() else safeRun("manual") end
  end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("ZonkyTracker")
    GameTooltip:AddLine("Left-click: clean the tracker now", 1, 1, 1)
    GameTooltip:AddLine("Right-click: options", 1, 1, 1)
    GameTooltip:AddLine("Drag: move the button", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local sc = Minimap:GetEffectiveScale()
      local cx, cy = GetCursorPosition()
      db.mmAngle = math.deg(atan2(cy / sc - my, cx / sc - mx)) % 360
      placeMinimapButton()
    end)
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  mmButton = b
end

updateMinimap = function()
  if not Minimap then return end
  if db.minimap then
    if not mmButton then buildMinimapButton() end
    placeMinimapButton()
    mmButton:Show()
  elseif mmButton then
    mmButton:Hide()
  end
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------

-- Once every 15 minutes (not in combat): the same clean as entering a zone. It is one timer call every 15 minutes,
-- nothing runs in between. It writes in the chat only when there is a real problem.
local function tick()
  C_Timer.After(CLEAN_EVERY, function()
    if db and db.enabled and not (InCombatLockdown and InCombatLockdown()) then safeRun("auto") end
    tick()
  end)
end

local pending = false
schedule = function(delay)
  if pending then return end
  pending = true
  C_Timer.After(delay, function()
    pending = false
    safeRun("auto")
  end)
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(self, event, arg1, arg2)
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    self:UnregisterEvent("ADDON_LOADED")
    ZonkyTrackerDB = ZonkyTrackerDB or {}
    db = ZonkyTrackerDB
    for k, v in pairs(DEFAULTS) do if db[k] == nil then db[k] = v end end
    -- 2.2: these exceptions are gone (the tracker always holds only this zone's quests); old keys are dropped
    db.clean, db.keepMine, db.verbose, db.welcomed = nil, nil, nil, nil
    -- 2.8: "keep ready" is an option again, off for everybody once (old versions saved it as on by default)
    if db.optsV ~= 1 then db.keepReady, db.keepFocus, db.parentMap, db.optsV = false, false, false, 1 end
    db.dungeons = nil   -- 2.7: gone (it brought in quests whose objectives are on other maps)
    ZonkyTrackerCharDB = nil   -- per-character list of older versions, no longer used

    self:RegisterEvent("PLAYER_ENTERING_WORLD")
    self:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    self:RegisterEvent("PLAYER_CONTROL_GAINED")   -- when landing from a flight
    self:RegisterEvent("QUEST_WATCH_LIST_CHANGED") -- something added a quest to the tracker: light pass
    self:RegisterEvent("PLAYER_REGEN_ENABLED")     -- a light pass waiting for the end of a fight
    return
  end
  if event == "QUEST_WATCH_LIST_CHANGED" then guardSoon() return end
  if event == "PLAYER_REGEN_ENABLED" then
    if guardWaiting then guardWaiting = false guardSoon() end
    return
  end
  retries = 0
  if event == "PLAYER_ENTERING_WORLD" then
    updateMinimap()
    if not tickStarted then tickStarted = true tick() end
    schedule(1.5)
  else
    schedule(0.3)
    -- safety pass: if the game had not finished switching zone, this one catches it
    C_Timer.After(2.5, function() safeRun("auto") end)
  end
end)

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------

local function onoff(v) return v and "on" or "off" end

SLASH_ZONKYTRACKER1 = "/zonky"
SLASH_ZONKYTRACKER2 = "/zt"
SlashCmdList["ZONKYTRACKER"] = function(msg)
  msg = (msg or ""):lower()
  local cmd, arg = msg:match("^(%S*)%s*(%S*)")
  if cmd == "apply" or cmd == "now" or cmd == "all" then
    safeRun("manual")
  elseif cmd == "zone" then
    debugZone()
  elseif cmd == "on" then
    db.enabled = true say("enabled.")
  elseif cmd == "off" then
    db.enabled = false say("disabled (it does nothing until you type /zonky on).")
  elseif cmd == "minimap" then
    db.minimap = not db.minimap
    updateMinimap()
    say("minimap button: " .. onoff(db.minimap))
  elseif cmd == "" or cmd == "config" or cmd == "options" then
    togglePanel()
  else
    say("tracks only the quests of the zone you are in (runs when you change zone). /zonky opens the options.")
    say(("enabled: %s | keep ready: %s | keep followed: %s | parent map: %s | minimap button: %s"):format(onoff(db.enabled), onoff(db.keepReady), onoff(db.keepFocus), onoff(db.parentMap), onoff(db.minimap)))
    say("/zonky apply  - clean now (it also happens by itself every time you enter a zone): remove every tracked quest that is not from this zone and track this zone's")
    say("/zonky zone  - show which zone it detects and which quests match")
    say("/zonky on | off  - enable or disable")
    say("/zonky minimap  - show or hide the minimap button")
    say("/zonky config  - open the options window")
  end
end
