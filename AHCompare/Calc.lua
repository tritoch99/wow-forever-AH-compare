-- AHCompare calculations: compare the latest faction and neutral scans and
-- work out what is worth moving, after the auction house cut and deposits.
--
-- The heavy part runs as a coroutine that yields whenever it has used its
-- time slice, so the game keeps a smooth frame rate while it works.

local _, ns = ...
local Calc = {}
ns.Calc = Calc

Calc.DEFAULTS = {
  -- budget plan
  budget = 10, maxItems = 8, minItemProfit = 20, planSkipFlagged = true,
  -- filters
  dirToN = true, dirToF = true, minVol = 100, search = "",
  exclude = "Waylaid Crate, Writ", hideFlagged = false,
  sortKey = "profit", sortDir = -1,
  -- fees and assumptions
  cutFaction = 0.05, cutNeutral = 0.15, depFaction = 0.15, depNeutral = 0.75,
  sellThrough = 0.7, sellQuantile = 0.05, undercut = 1, minMargin = 0.10, maxShare = 0.25,
  -- postage: mailing the goods to a character at the other auction house
  includeMail = true, mailCost = 30,
}

-- Settings that change the per-item numbers (the others only filter/sort).
Calc.EVAL_KEYS = { "cutFaction", "cutNeutral", "depFaction", "depNeutral", "sellThrough",
  "sellQuantile", "undercut", "minMargin", "maxShare", "includeMail", "mailCost" }

Calc.STALE_HOURS = 12  -- warn when the oldest scan is older than this
Calc.GAP_HOURS = 6     -- warn when the two scans are further apart than this

local floor, max, min = math.floor, math.max, math.min

-- ---------------------------------------------------------------------------
-- Data age
-- ---------------------------------------------------------------------------

function Calc.FormatAge(seconds)
  seconds = math.max(0, seconds)
  local h = seconds / 3600
  if h < 1 then return string.format("%d min", floor(seconds / 60)) end
  if h < 48 then return string.format("%.1f h", h) end
  return string.format("%.1f days", h / 24)
end

-- Returns a list of warning strings about the scans (empty if all fine),
-- and whether a report is possible at all.
function Calc.DataWarnings(fscan, nscan, now)
  local warnings = {}
  if not fscan or not nscan then
    if not fscan then table.insert(warnings, "needs a faction auction house scan (e.g. Orgrimmar)") end
    if not nscan then table.insert(warnings, "needs a Neutral scan (Booty Bay or Ratchet)") end
    return warnings, false
  end
  local oldest = min(fscan.time or 0, nscan.time or 0)
  local age = now - oldest
  if age > Calc.STALE_HOURS * 3600 then
    local which = (fscan.time or 0) < (nscan.time or 0) and fscan.ah or "Neutral"
    table.insert(warnings, which .. " data is " .. Calc.FormatAge(age) .. " old; rescan before buying")
  end
  local gap = math.abs((fscan.time or 0) - (nscan.time or 0))
  if gap > Calc.GAP_HOURS * 3600 then
    table.insert(warnings, "scans are " .. Calc.FormatAge(gap) .. " apart")
  end
  if fscan.kind == "summary" or nscan.kind == "summary" then
    table.insert(warnings, "summary scan data: units and profit are upper bounds")
  end
  return warnings, true
end

-- ---------------------------------------------------------------------------
-- Preparing scan data (cached per pair of scans)
-- ---------------------------------------------------------------------------

local cache  -- { key, items = { {id, name, v, f = side, n = side}, ... }, summary }

function Calc.ClearCache()
  cache = nil
end

local function Quantile(side, frac)
  local target = max(1, frac * side.bq)
  local seen = 0
  for i = 1, #side.l do
    seen = seen + side.l[i][2]
    if seen >= target then return side.l[i][1] end
  end
  return side.l[#side.l][1]
end
Calc.Quantile = Quantile

local function PrepareSide(raw, kind)
  local side = { q = raw.q or 0, l = {}, s = (kind == "summary") }
  if side.s then
    side.n = nil
    if raw.m then side.l[1] = { raw.m, side.q } end
  else
    side.n = raw.n or 0
    for price, qty in pairs(raw.p or {}) do
      side.l[#side.l + 1] = { price, qty }
    end
    table.sort(side.l, function(a, b) return a[1] < b[1] end)
  end
  local bq = 0
  for i = 1, #side.l do bq = bq + side.l[i][2] end
  side.bq = bq
  if #side.l > 0 then side.med = Quantile(side, 0.5) end
  return side
end

-- ---------------------------------------------------------------------------
-- Evaluating one item in one direction
-- ---------------------------------------------------------------------------

-- dir "toN": buy at the faction AH, sell at the neutral one; "toF" reverse.
local function Evaluate(it, dir, S, summary)
  local toN = dir == "toN"
  local src, dst = it.f, it.n
  if not toN then src, dst = it.n, it.f end
  local cut = toN and S.cutNeutral or S.cutFaction
  local depRate = toN and S.depNeutral or S.depFaction

  local floorPrice = dst.s and dst.l[1][1] or Quantile(dst, S.sellQuantile)
  local sell = max(1, floorPrice - S.undercut)
  local depUnit = (it.v or 0) * depRate
  -- Postage is per attachment slot, one stack per slot; assume full stacks.
  -- An unknown stack size counts as 1, the most expensive case.
  local mailUnit = S.includeMail and (S.mailCost or 0) / (it.st or 1) or 0
  local net = sell * (1 - cut) - depUnit * (1 - S.sellThrough) - mailUnit
  local maxBuy = net / (1 + S.minMargin)
  local cap = max(floor(dst.bq * S.maxShare), 1)

  local slices, units, cost = {}, 0, 0
  for i = 1, #src.l do
    local p, q = src.l[i][1], src.l[i][2]
    if p > maxBuy or units >= cap then break end
    local take = min(q, cap - units)
    slices[#slices + 1] = { p, take }
    units = units + take
    cost = cost + take * p
  end
  if units == 0 then return nil end

  local srcMin = src.l[1][1]
  local srcMed = src.med or srcMin
  local flags = {}
  if srcMin < 0.25 * srcMed then
    flags[#flags + 1] = "cheapest listing is under a quarter of the typical price"
  end
  if sell > 3 * srcMed then
    flags[#flags + 1] = "sell price is over 3x the typical buy-side price"
  end
  -- "Soft" flags are about missing item info, not suspicious prices.
  local soft = 0
  if not it.v and depRate > 0 then
    flags[#flags + 1] = "vendor price unknown, deposit not counted"
    soft = soft + 1
  end
  if not it.st and S.includeMail then
    flags[#flags + 1] = "stack size unknown, postage assumes one item per mail slot"
    soft = soft + 1
  end

  local profit = units * net - cost
  return {
    it = it, dir = dir, sell = sell, net = net, maxBuy = maxBuy, slices = slices,
    units = units, cost = cost, depUnit = depUnit, mailUnit = mailUnit, avgBuy = cost / units,
    profit = profit, roi = profit / cost, capital = cost + units * (depUnit + mailUnit),
    perUnit = net - cost / units, flags = flags,
    -- "suspicious": any flag about prices, not just missing item info
    wide = #flags > soft,
    srcVol = summary and src.q or src.n, dstVol = summary and dst.q or dst.n,
  }
end
Calc.Evaluate = Evaluate

-- ---------------------------------------------------------------------------
-- The background job
-- ---------------------------------------------------------------------------

local now = debugprofilestop

-- Builds a job that prepares (if needed) and evaluates every item.
-- Step it with Calc.Step(job, ms); job.result is set when done.
function Calc.NewJob(fscan, nscan, settings)
  local job = { progress = 0 }
  job.co = coroutine.create(function()
    local key = tostring(fscan.time) .. ":" .. tostring(nscan.time) .. ":" .. fscan.ah
    local names, vendor = AHCOMPARE_DB.names or {}, AHCOMPARE_DB.vendor or {}
    local stacks = AHCOMPARE_DB.stack or {}

    -- Phase 1 (0-80%): sort price ladders for items on both sides.
    if not cache or cache.key ~= key then
      local fk, nk = fscan.kind or "full", nscan.kind or "full"
      local ids = {}
      for id in pairs(fscan.items or {}) do
        if nscan.items[id] then ids[#ids + 1] = id end
      end
      table.sort(ids)
      local items = {}
      for i, id in ipairs(ids) do
        local f = PrepareSide(fscan.items[id], fk)
        local n = PrepareSide(nscan.items[id], nk)
        if #f.l > 0 and #n.l > 0 then
          if not (vendor[id] and stacks[id]) and ns.RecordItemInfo then ns.RecordItemInfo(id) end
          items[#items + 1] = { id = id, name = names[id] or ("item " .. id), v = vendor[id], st = stacks[id],
            f = f, n = n }
        end
        if i % 25 == 0 then coroutine.yield(0.8 * i / #ids) end
      end
      cache = { key = key, items = items, summary = (fk == "summary" or nk == "summary") }
    end

    -- Phase 2 (80-100%): evaluate both directions with the current settings.
    local rows, items = {}, cache.items
    for i, it in ipairs(items) do
      for _, dir in ipairs({ "toN", "toF" }) do
        local r = Evaluate(it, dir, settings, cache.summary)
        if r then rows[#rows + 1] = r end
      end
      if i % 100 == 0 then coroutine.yield(0.8 + 0.2 * i / #items) end
    end
    job.result = { rows = rows, itemCount = #items, summary = cache.summary }
  end)
  return job
end

-- Runs the job for up to `ms` milliseconds. Returns true when finished.
function Calc.Step(job, ms)
  local deadline = now() + ms
  while true do
    local ok, progress = coroutine.resume(job.co)
    if not ok then
      job.error = progress
      return true
    end
    if coroutine.status(job.co) == "dead" then
      job.progress = 1
      return true
    end
    job.progress = progress or job.progress
    if now() >= deadline then return false end
  end
end

-- ---------------------------------------------------------------------------
-- Filtering and the budget plan (cheap, run synchronously)
-- ---------------------------------------------------------------------------

local function ExcludePatterns(text)
  local pats = {}
  for part in string.gmatch(text or "", "[^,\n]+") do
    part = part:gsub("^%s+", ""):gsub("%s+$", ""):lower()
    if part ~= "" then pats[#pats + 1] = part end
  end
  return pats
end

local function Contains(haystack, needle)
  return string.find(haystack, needle, 1, true) ~= nil
end

-- Rows that pass the filters (not yet sorted).
function Calc.Filter(rows, S, hidden, summary, forPlan)
  local out = {}
  local pats = ExcludePatterns(S.exclude)
  local q = (S.search or ""):lower()
  for _, r in ipairs(rows) do
    local it = r.it
    local lname = it.name:lower()
    local keep = not hidden[it.id]
      and (r.dir ~= "toN" or S.dirToN) and (r.dir ~= "toF" or S.dirToF)
      and (q == "" or Contains(lname, q))
    if keep then
      local vf = summary and it.f.q or it.f.n
      local vn = summary and it.n.q or it.n.n
      keep = vf >= S.minVol and vn >= S.minVol
    end
    if keep then
      for _, pat in ipairs(pats) do
        if Contains(lname, pat) then keep = false break end
      end
    end
    if keep and r.wide and ((forPlan and S.planSkipFlagged) or (not forPlan and S.hideFlagged)) then
      keep = false
    end
    if keep then out[#out + 1] = r end
  end
  return out
end

-- Spend the budget on the best return per gold of capital first. Deposits
-- count as capital, since they're paid up front.
function Calc.Plan(rows, S)
  local budget = max(0, S.budget or 0) * 10000
  -- Only the best candidates matter; keeps the work small on huge lists.
  local candidates = {}
  for _, r in ipairs(rows) do candidates[#candidates + 1] = r end
  table.sort(candidates, function(a, b) return a.roi > b.roi end)
  for i = #candidates, 301, -1 do candidates[i] = nil end

  local result = {}
  for _ = 1, 20 do
    local slices = {}
    for _, r in ipairs(candidates) do
      for _, sl in ipairs(r.slices) do
        local capUnit = sl[1] + r.depUnit + r.mailUnit
        slices[#slices + 1] = { r = r, p = sl[1], q = sl[2], per = r.net - sl[1], capUnit = capUnit,
          ret = (r.net - sl[1]) / max(capUnit, 1) }
      end
    end
    table.sort(slices, function(a, b) return a.ret > b.ret end)

    local left, byRow = budget, {}
    result = {}
    for _, sl in ipairs(slices) do
      if left >= sl.capUnit and sl.capUnit > 0 then
        local take = min(sl.q, floor(left / sl.capUnit))
        if take > 0 then
          left = left - take * sl.capUnit
          local e = byRow[sl.r]
          if not e then
            e = { r = sl.r, units = 0, spend = 0, dep = 0, mail = 0, profit = 0, maxP = 0 }
            byRow[sl.r] = e
            result[#result + 1] = e
          end
          e.units = e.units + take
          e.spend = e.spend + take * sl.p
          e.dep = e.dep + take * sl.r.depUnit
          e.mail = e.mail + take * sl.r.mailUnit
          e.profit = e.profit + take * sl.per
          e.maxP = max(e.maxP, sl.p)
        end
      end
    end
    table.sort(result, function(a, b) return a.profit > b.profit end)

    -- Drop items not worth the trip, then trim to the item limit; re-spend.
    local drop = {}
    for _, e in ipairs(result) do
      if e.profit < (S.minItemProfit or 0) * 100 then drop[e.r] = true end
    end
    if next(drop) == nil and #result > (S.maxItems or 8) then
      for i = (S.maxItems or 8) + 1, #result do drop[result[i].r] = true end
    end
    if next(drop) == nil then break end
    local kept = {}
    for _, r in ipairs(candidates) do
      if not drop[r] then kept[#kept + 1] = r end
    end
    candidates = kept
    local keptResult = {}
    for _, e in ipairs(result) do
      if not drop[e.r] then keptResult[#keptResult + 1] = e end
    end
    result = keptResult
  end
  return result
end
