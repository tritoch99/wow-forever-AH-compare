-- AHCompare: captures full auction house replicate scans and stores them
-- separately per auction house (faction vs neutral/goblin). Calc.lua and the
-- UI files compare them in game; ahcompare.py can do the same outside it.
--
-- It listens passively for REPLICATE_ITEM_LIST_UPDATE, so an Auctionator full
-- scan is captured too. /ahc scan requests one itself.

local ADDON, ns = ...
local MAX_SCANS_PER_AH = 3
ns.onLoad = {}  -- functions other files want run once saved data is loaded

-- Subzones/zones whose auctioneers are the neutral goblin auction house.
local NEUTRAL_PLACES = {
  ["Booty Bay"] = true,
  ["Ratchet"] = true,
  ["Gadgetzan"] = true,
  ["Everlook"] = true,
}

local currentAH       -- "Horde", "Alliance" or "Neutral" while the AH is open
local override        -- set by /ahc set, cleared on AH close
local pendingCapture  -- debounce flag
local replicateArmed = false  -- set when anyone (us or Auctionator) requests a full scan

local SCAN_COOLDOWN = 15 * 60  -- server allows one full (replicate) scan per 15 minutes
local NOTICE_EVERY = 15        -- seconds between "still waiting" messages
local GIVE_UP_AFTER = 120      -- seconds without data before assuming the request was ignored
local waitTicker, waitStarted

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99AHCompare|r: " .. msg)
end
ns.Print = Print

-- When the next full scan should be allowed, based on the last scan whose
-- data actually arrived (stored account-wide, so it survives /reload).
local function NextScanText()
  local last = AHCOMPARE_DB and AHCOMPARE_DB.lastFullScanData
  if not last then return "now (no full scan recorded yet)" end
  local remaining = SCAN_COOLDOWN - (time() - last)
  if remaining <= 0 then return "now" end
  return string.format("in %dm %02ds (at %s)", math.floor(remaining / 60), remaining % 60,
    date("%H:%M", last + SCAN_COOLDOWN))
end

local function StopWaiting()
  if waitTicker then
    waitTicker:Cancel()
    waitTicker = nil
  end
end

local function StartWaiting()
  StopWaiting()
  waitStarted = GetTime()
  waitTicker = C_Timer.NewTicker(NOTICE_EVERY, function()
    local elapsed = math.floor(GetTime() - waitStarted + 0.5)
    if elapsed >= GIVE_UP_AFTER then
      StopWaiting()
      local nextText = AHCOMPARE_DB.lastFullScanData and NextScanText()
        or "try again in 15 minutes"
      Print(string.format("no scan data after %ds. The server most likely ignored the request "
        .. "(one full scan per 15 minutes). Next full scan: %s. If data still turns up while "
        .. "the auction house is open, it will be saved.", elapsed, nextText))
    else
      Print(string.format("still waiting for scan data (%ds)... nothing has arrived yet; "
        .. "keep the auction house open.", elapsed))
    end
  end)
end

hooksecurefunc(C_AuctionHouse, "ReplicateItems", function()
  replicateArmed = true
  StartWaiting()
end)

local function DetectAH()
  if override then return override end
  for _, place in ipairs({ GetSubZoneText(), GetMinimapZoneText(), GetZoneText() }) do
    if place and NEUTRAL_PLACES[place] then
      return "Neutral"
    end
  end
  local npcFaction = UnitFactionGroup("npc")
  if npcFaction == "Horde" or npcFaction == "Alliance" then
    return npcFaction
  end
  return (UnitFactionGroup("player"))
end

local function EnsureDB()
  AHCOMPARE_DB = AHCOMPARE_DB or {}
  AHCOMPARE_DB.version = 1
  AHCOMPARE_DB.scans = AHCOMPARE_DB.scans or {}
  AHCOMPARE_DB.names = AHCOMPARE_DB.names or {}
  AHCOMPARE_DB.vendor = AHCOMPARE_DB.vendor or {}
  AHCOMPARE_DB.stack = AHCOMPARE_DB.stack or {}
end

local function RecordItemInfo(itemID)
  local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name, _, _, _, _, _, _, stackCount, _, _, sellPrice = getInfo(itemID)
  if name then
    AHCOMPARE_DB.names[itemID] = name
    if sellPrice then AHCOMPARE_DB.vendor[itemID] = sellPrice end
    if stackCount and stackCount > 0 then AHCOMPARE_DB.stack[itemID] = stackCount end
    return true
  end
  return false
end
ns.RecordItemInfo = RecordItemInfo

-- Keep only the newest MAX_SCANS_PER_AH scans for each auction house.
local function PruneScans()
  local byAH = {}
  for i, scan in ipairs(AHCOMPARE_DB.scans) do
    byAH[scan.ah] = byAH[scan.ah] or {}
    table.insert(byAH[scan.ah], i)
  end
  local drop = {}
  for _, indexes in pairs(byAH) do
    for j = 1, #indexes - MAX_SCANS_PER_AH do
      drop[indexes[j]] = true
    end
  end
  local kept = {}
  for i, scan in ipairs(AHCOMPARE_DB.scans) do
    if not drop[i] then table.insert(kept, scan) end
  end
  AHCOMPARE_DB.scans = kept
end

local SaveScan -- defined below

local function Capture()
  pendingCapture = false
  if not currentAH then
    Print("auction house closed before the scan could be read.")
    return
  end

  local total = C_AuctionHouse.GetNumReplicateItems()
  if not total or total == 0 then
    Print("scan returned no auctions.")
    return
  end

  local items = {}
  local missingInfo = {}
  local auctions, bidOnly = 0, 0

  for i = 0, total - 1 do
    local name, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID =
      C_AuctionHouse.GetReplicateItemInfo(i)
    if itemID and count and count > 0 then
      auctions = auctions + 1
      local entry = items[itemID]
      if not entry then
        entry = { n = 0, q = 0, b = 0, p = {} }
        items[itemID] = entry
      end
      entry.n = entry.n + 1
      entry.q = entry.q + count
      if buyout and buyout > 0 then
        local unit = math.floor(buyout / count)
        entry.p[unit] = (entry.p[unit] or 0) + count
      else
        entry.b = entry.b + 1
        bidOnly = bidOnly + 1
      end
      if name and name ~= "" then
        AHCOMPARE_DB.names[itemID] = name
      end
      if not (AHCOMPARE_DB.vendor[itemID] and AHCOMPARE_DB.stack[itemID]) and not RecordItemInfo(itemID) then
        missingInfo[itemID] = true
      end
    end
  end

  SaveScan("full", items, missingInfo, string.format("%d auctions (%d bid-only)", auctions, bidOnly))
end

-- Auctionator's default "summary" scan (browse results): one entry per item
-- with the lowest unit price and the total quantity listed, but no listing
-- counts or price ladder.
local function CaptureSummary(rawScan)
  if not currentAH then
    Print("auction house closed before Auctionator's scan finished; nothing saved.")
    return
  end
  local items, missingInfo = {}, {}
  for _, result in ipairs(rawScan or {}) do
    local itemID = result.itemKey and result.itemKey.itemID
    if itemID and result.totalQuantity and result.totalQuantity > 0 then
      local entry = items[itemID]
      if not entry then
        entry = { q = 0 }
        items[itemID] = entry
      end
      entry.q = entry.q + result.totalQuantity
      if result.minPrice and result.minPrice > 0 and (not entry.m or result.minPrice < entry.m) then
        entry.m = result.minPrice
      end
      if not (AHCOMPARE_DB.vendor[itemID] and AHCOMPARE_DB.stack[itemID]) and not RecordItemInfo(itemID) then
        missingInfo[itemID] = true
      end
    end
  end
  SaveScan("summary", items, missingInfo, "Auctionator summary scan")
end

function SaveScan(kind, items, missingInfo, detail)
  local now = time()
  local distinct = 0
  for _ in pairs(items) do distinct = distinct + 1 end
  if distinct == 0 then
    Print("scan contained no items; nothing saved.")
    return
  end
  -- A second capture of the same auction house within 10 minutes replaces
  -- the earlier one instead of piling up near-identical copies.
  local scans = AHCOMPARE_DB.scans
  for i = #scans, 1, -1 do
    if scans[i].ah == currentAH and scans[i].kind == kind and now - (scans[i].time or 0) < 600 then
      table.remove(scans, i)
    end
  end
  table.insert(AHCOMPARE_DB.scans, {
    ah = currentAH,
    kind = kind,
    faction = (UnitFactionGroup("player")),
    realm = GetRealmName(),
    zone = GetSubZoneText() ~= "" and GetSubZoneText() or GetZoneText(),
    time = now,
    items = items,
  })
  PruneScans()

  Print(string.format("saved %s %s scan: %d items, %s. Open the report from the minimap button or /ahc report.",
    currentAH, kind, distinct, detail))

  if ns.OnScanSaved then ns.OnScanSaved() end

  -- Item names/vendor prices/stack sizes that weren't cached yet: retry a few times.
  local function Retry(attempt)
    local still = false
    for itemID in pairs(missingInfo) do
      if RecordItemInfo(itemID) then
        missingInfo[itemID] = nil
      else
        still = true
      end
    end
    if still and attempt < 5 then
      C_Timer.After(3, function() Retry(attempt + 1) end)
    end
  end
  C_Timer.After(2, function() Retry(1) end)
end

local hooked = false
local function HookAuctionator()
  if hooked then return end
  local A = Auctionator
  if not (A and A.EventBus and A.IncrementalScan and A.IncrementalScan.Events) then
    return
  end
  local listener = {}
  function listener:ReceiveEvent(eventName, rawScan)
    if eventName == A.IncrementalScan.Events.ScanComplete then
      CaptureSummary(rawScan)
    end
  end
  A.EventBus:Register(listener, { A.IncrementalScan.Events.ScanComplete })
  hooked = true
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("AUCTION_HOUSE_SHOW")
frame:RegisterEvent("AUCTION_HOUSE_CLOSED")
frame:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")

frame:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == ADDON then
    EnsureDB()
    HookAuctionator()
    for _, fn in ipairs(ns.onLoad) do fn() end
  elseif event == "PLAYER_LOGIN" then
    HookAuctionator()
    if not hooked then
      Print("Auctionator not found; only /ahc scan (full scans) will be captured.")
    end
  elseif event == "AUCTION_HOUSE_SHOW" then
    currentAH = DetectAH()
    Print("auction house detected as " .. currentAH .. ". Use Auctionator's Full Scan button, or /ahc scan for a detailed scan.")
  elseif event == "AUCTION_HOUSE_CLOSED" then
    if replicateArmed then
      Print("auction house closed before the scan data arrived; that scan was lost. "
        .. "If the server accepted it, the next one may be blocked for up to 15 minutes.")
    end
    StopWaiting()
    currentAH = nil
    replicateArmed = false
    override = nil
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
    -- This fires repeatedly after a scan (e.g. as item data loads), so only
    -- capture once per ReplicateItems() request, after it settles.
    if currentAH and replicateArmed and not pendingCapture then
      replicateArmed = false
      pendingCapture = true
      StopWaiting()
      AHCOMPARE_DB.lastFullScanData = time()
      local waited = waitStarted and math.floor(GetTime() - waitStarted + 0.5) or 0
      Print(string.format("scan data arrived after %ds (%d auctions), processing...",
        waited, C_AuctionHouse.GetNumReplicateItems() or 0))
      C_Timer.After(2, Capture)
    end
  end
end)

-- ---------------------------------------------------------------------------
-- State for the UI
-- ---------------------------------------------------------------------------

function ns.GetCurrentAH()
  if not currentAH then return nil end
  local zone = GetSubZoneText()
  if not zone or zone == "" then zone = GetZoneText() end
  return currentAH, zone
end

-- Seconds spent waiting for requested scan data, or nil if not waiting.
function ns.WaitingFor()
  if waitTicker and waitStarted then return GetTime() - waitStarted end
  return nil
end

-- Seconds until the server should accept another full scan (0 if ready).
function ns.CooldownRemaining()
  local last = AHCOMPARE_DB and AHCOMPARE_DB.lastFullScanData
  if not last then return 0 end
  return math.max(0, SCAN_COOLDOWN - (time() - last))
end

-- Returns true if a scan was requested, or false and a reason.
function ns.RequestScan(force)
  if not currentAH then
    return false, "open the auction house first."
  end
  if waitTicker then
    return false, string.format("a full scan is already waiting for data (%ds so far).",
      math.floor(GetTime() - waitStarted + 0.5))
  end
  local last = AHCOMPARE_DB.lastFullScanData
  if last and time() - last < SCAN_COOLDOWN and not force then
    return false, "the last full scan was " .. math.floor((time() - last) / 60) .. " min ago and the server allows one "
      .. "per 15 minutes. Next full scan: " .. NextScanText() .. ". Use /ahc scan force to try anyway."
  end
  Print("requesting full scan of the " .. currentAH .. " auction house; I'll report progress every "
    .. NOTICE_EVERY .. "s until the data arrives...")
  C_AuctionHouse.ReplicateItems()
  return true
end

-- Latest scan per side: faction (newest Horde/Alliance scan) and neutral.
function ns.LatestScans()
  local faction, neutral
  for _, scan in ipairs(AHCOMPARE_DB and AHCOMPARE_DB.scans or {}) do
    if scan.ah == "Neutral" then
      if not neutral or (scan.time or 0) > (neutral.time or 0) then neutral = scan end
    elseif not faction or (scan.time or 0) > (faction.time or 0) then
      faction = scan
    end
  end
  return faction, neutral
end

SLASH_AHCOMPARE1 = "/ahc"
SlashCmdList.AHCOMPARE = function(msg)
  local cmd, arg = msg:match("^(%S*)%s*(.-)$")
  cmd = (cmd or ""):lower()
  if cmd == "scan" then
    local ok, reason = ns.RequestScan((arg or ""):lower() == "force")
    if not ok then Print(reason) end
  elseif cmd == "report" or cmd == "show" then
    ns.OpenReport()
  elseif cmd == "minimap" then
    ns.ToggleMinimapButton()
  elseif cmd == "set" then
    local v = (arg or ""):lower()
    local map = { neutral = "Neutral", horde = "Horde", alliance = "Alliance" }
    if map[v] then
      override = map[v]
      if currentAH then currentAH = override end
      Print("auction house set to " .. override .. " until it is closed.")
    else
      Print("usage: /ahc set neutral|horde|alliance")
    end
  elseif cmd == "status" then
    local counts = {}
    for _, scan in ipairs(AHCOMPARE_DB.scans) do
      counts[scan.ah] = (counts[scan.ah] or 0) + 1
    end
    for ah, n in pairs(counts) do
      Print(string.format("%s: %d scan(s) stored", ah, n))
    end
    if next(counts) == nil then Print("no scans stored yet.") end
    Print("current auction house: " .. (currentAH or "closed"))
    Print("next full scan: " .. NextScanText())
  elseif cmd == "clear" then
    AHCOMPARE_DB.scans = {}
    if ns.Calc then ns.Calc.ClearCache() end
    Print("all stored scans cleared.")
  else
    Print("commands: /ahc report, /ahc scan [force], /ahc set neutral|horde|alliance, /ahc status, "
      .. "/ahc minimap, /ahc clear")
  end
end
