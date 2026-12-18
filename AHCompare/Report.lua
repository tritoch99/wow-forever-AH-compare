-- AHCompare report window: a shopping list for your budget, a sortable table
-- of every opportunity, and the settings behind them.

local _, ns = ...
local Calc = ns.Calc

local ORANGE, GREY, GREEN = "|cffff9933", "|cff9d9d9d", "|cff33ff99"
local FLAG = "|TInterface\\DialogFrame\\UI-Dialog-Icon-AlertNew:12:12|t"
local ROW_H = 18

local S             -- settings (AHCOMPARE_DB.settings)
local hidden        -- AHCOMPARE_DB.hidden: [itemID] = true
local frame         -- the report window
local job           -- running calculation, if any
local result        -- last finished calculation: { rows, itemCount, summary }
local factionName = "Faction"

-- ---------------------------------------------------------------------------
-- Formatting
-- ---------------------------------------------------------------------------

local function Money(c)
  c = math.floor(c + 0.5)
  local neg = c < 0
  c = math.abs(c)
  local g, s, cu = math.floor(c / 10000), math.floor((c % 10000) / 100), c % 100
  local out
  if g > 0 then
    out = string.format("|cffffd700%dg|r |cffc7c7cf%02ds|r |cffeda55f%02dc|r", g, s, cu)
  elseif s > 0 then
    out = string.format("|cffc7c7cf%ds|r |cffeda55f%02dc|r", s, cu)
  else
    out = string.format("|cffeda55f%dc|r", cu)
  end
  return (neg and "-" or "") .. out
end

local function Pct(x) return string.format("%d%%", math.floor(x * 100 + 0.5)) end

local function Route(dir)
  if dir == "toN" then return factionName .. " > Neutral" end
  return "Neutral > " .. factionName
end

local function NameCell(r)
  return r.it.name .. (#r.flags > 0 and (" " .. FLAG) or "")
end

local function RowTooltip(owner, r, extra)
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip:SetItemByID(r.it.id)
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine("AHCompare: " .. Route(r.dir), 0.2, 1, 0.6)
  GameTooltip:AddDoubleLine("Pay at most", Money(r.maxBuy), 1, 1, 1, 1, 1, 1)
  GameTooltip:AddDoubleLine("Sell at", Money(r.sell), 1, 1, 1, 1, 1, 1)
  if r.mailUnit > 0 then
    GameTooltip:AddDoubleLine("Postage per unit", Money(r.mailUnit) .. (r.it.st and (" (stack of " .. r.it.st .. ")") or ""),
      1, 1, 1, 1, 1, 1)
  end
  GameTooltip:AddDoubleLine("Net per unit after costs", Money(r.net), 1, 1, 1, 1, 1, 1)
  if extra then extra(GameTooltip) end
  for _, f in ipairs(r.flags) do
    GameTooltip:AddLine("Warning: " .. f, 1, 0.6, 0.2, true)
  end
  GameTooltip:Show()
end

-- ---------------------------------------------------------------------------
-- Small widget helpers
-- ---------------------------------------------------------------------------

local function Label(parent, text, x, y, font)
  local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontNormalSmall")
  fs:SetPoint("TOPLEFT", x, y)
  fs:SetJustifyH("LEFT")
  fs:SetText(text)
  return fs
end

local inputs = {}  -- key -> edit box/check button, for refilling after a reset

-- An edit box bound to S[key]. kind "number" or "text".
local function Input(parent, label, key, kind, x, y, width, onChange)
  Label(parent, label, x, y)
  local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  box:SetSize(width, 20)
  box:SetPoint("TOPLEFT", x + 6, y - 14)
  box:SetAutoFocus(false)
  box:SetFontObject("ChatFontNormal")
  local timer
  local function apply()
    local text = box:GetText()
    local value = text
    if kind == "number" then value = tonumber(text) end
    if value ~= nil and value ~= S[key] then
      S[key] = value
      onChange(key)
    end
  end
  box:SetScript("OnTextChanged", function(_, userInput)
    if not userInput then return end
    if timer then timer:Cancel() end
    timer = C_Timer.NewTimer(0.6, apply)
  end)
  box:SetScript("OnEnterPressed", function(self) apply() self:ClearFocus() end)
  box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  box:SetScript("OnEditFocusLost", apply)
  box.Fill = function() box:SetText(tostring(S[key])) box:SetCursorPosition(0) end
  inputs[key] = box
  return box
end

local function Check(parent, label, key, x, y, onChange)
  local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  cb:SetSize(24, 24)
  cb:SetPoint("TOPLEFT", x, y)
  local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  fs:SetPoint("LEFT", cb, "RIGHT", 2, 0)
  fs:SetText(label)
  cb.label = fs
  cb:SetScript("OnClick", function(self)
    S[key] = self:GetChecked() and true or false
    onChange(key)
  end)
  cb.Fill = function() cb:SetChecked(S[key]) end
  inputs[key] = cb
  return cb
end

-- ---------------------------------------------------------------------------
-- Scrolling, sortable table
-- ---------------------------------------------------------------------------

-- cols: { key, label, w, align ("LEFT"/"RIGHT"), text = function(row) }
-- opts: { rows, onSort(key), onHide(row), tooltip(owner, row), sortable }
local function CreateTable(parent, cols, opts)
  local t = CreateFrame("Frame", nil, parent)
  t.data, t.offset, t.cols = {}, 0, cols
  local width = 0
  for _, c in ipairs(cols) do width = width + c.w end
  if opts.onHide then width = width + 22 end
  t:SetSize(width, ROW_H * (opts.rows + 1))

  t.headers = {}
  local x = 0
  for i, c in ipairs(cols) do
    local h = CreateFrame("Button", nil, t)
    h:SetSize(c.w, ROW_H)
    h:SetPoint("TOPLEFT", x, 0)
    h.text = h:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    h.text:SetPoint("LEFT", 4, 0)
    h.text:SetPoint("RIGHT", -4, 0)
    h.text:SetJustifyH(c.align or "RIGHT")
    if opts.sortable then
      h:SetScript("OnClick", function() opts.onSort(c.key) end)
      h:SetScript("OnEnter", function(self) self.text:SetTextColor(1, 1, 1) end)
      h:SetScript("OnLeave", function() t:UpdateHeaders() end)
    end
    t.headers[i] = h
    x = x + c.w
  end
  local line = t:CreateTexture(nil, "ARTWORK")
  line:SetColorTexture(0.6, 0.5, 0.2, 0.6)
  line:SetHeight(1)
  line:SetPoint("TOPLEFT", 0, -ROW_H)
  line:SetPoint("TOPRIGHT", 0, -ROW_H)

  t.rows = {}
  for r = 1, opts.rows do
    local row = CreateFrame("Button", nil, t)
    row:SetSize(width, ROW_H)
    row:SetPoint("TOPLEFT", 0, -ROW_H * r)
    if r % 2 == 0 then
      local stripe = row:CreateTexture(nil, "BACKGROUND")
      stripe:SetAllPoints()
      stripe:SetColorTexture(1, 1, 1, 0.04)
    end
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.12)
    row.cells = {}
    local cx = 0
    for i, c in ipairs(cols) do
      local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      fs:SetPoint("LEFT", cx + 4, 0)
      fs:SetWidth(c.w - 8)
      fs:SetJustifyH(c.align or "RIGHT")
      fs:SetWordWrap(false)
      row.cells[i] = fs
      cx = cx + c.w
    end
    if opts.onHide then
      local x2 = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
      x2:SetSize(20, 16)
      x2:SetPoint("RIGHT", 0, 0)
      x2:SetText("x")
      x2:SetScript("OnClick", function() if row.data then opts.onHide(row.data) end end)
      x2:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Hide this item")
        GameTooltip:AddLine("Restore it from the Settings tab.", 1, 1, 1)
        GameTooltip:Show()
      end)
      x2:SetScript("OnLeave", function() GameTooltip:Hide() end)
      row.hideBtn = x2
    end
    row:SetScript("OnEnter", function(self) if self.data and opts.tooltip then opts.tooltip(self, self.data) end end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    t.rows[r] = row
  end

  t.scrollText = t:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  t.scrollText:SetPoint("TOPRIGHT", t, "BOTTOMRIGHT", 0, -4)
  t.emptyText = t:CreateFontString(nil, "OVERLAY", "GameFontDisable")
  t.emptyText:SetPoint("TOPLEFT", 8, -ROW_H - 10)
  t.emptyText:SetWidth(width - 16)
  t.emptyText:SetJustifyH("LEFT")

  t:EnableMouseWheel(true)
  t:SetScript("OnMouseWheel", function(self, delta)
    self.offset = math.max(0, math.min(self.offset - delta * 3, #self.data - opts.rows))
    self:Refresh()
  end)

  function t:UpdateHeaders()
    for i, c in ipairs(cols) do
      local h = self.headers[i]
      local label = c.label
      if opts.sortable and S.sortKey == c.key then
        label = label .. (S.sortDir > 0 and " ^" or " v")
        h.text:SetTextColor(1, 1, 1)
      else
        h.text:SetTextColor(1, 0.82, 0)
      end
      h.text:SetText(label)
    end
  end

  function t:Refresh()
    self:UpdateHeaders()
    local n = #self.data
    self.offset = math.max(0, math.min(self.offset, n - opts.rows))
    for r, row in ipairs(self.rows) do
      local d = self.data[self.offset + r]
      row.data = d
      if d then
        for i, c in ipairs(cols) do row.cells[i]:SetText(c.text(d)) end
        row:Show()
      else
        row:Hide()
      end
    end
    if n > opts.rows then
      self.scrollText:SetText(string.format("%d-%d of %d (mouse wheel to scroll)", self.offset + 1,
        math.min(self.offset + opts.rows, n), n))
    else
      self.scrollText:SetText("")
    end
  end

  function t:SetData(data, emptyMessage)
    self.data = data
    self.emptyText:SetText(#data == 0 and (emptyMessage or "") or "")
    self:Refresh()
  end

  return t
end

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

local planTable, oppTable, planTotals, countText, hiddenText

local function SortRows(rows)
  local key, dir = S.sortKey, S.sortDir
  local getters = {
    name = function(r) return r.it.name end,
    dir = function(r) return r.dir end,
    srcVol = function(r) return r.srcVol or 0 end,
    dstVol = function(r) return r.dstVol or 0 end,
  }
  local get = getters[key] or function(r) return r[key] or 0 end
  table.sort(rows, function(a, b)
    local x, y = get(a), get(b)
    if x == y then return a.it.id < b.it.id end
    if dir > 0 then return x < y end
    return x > y
  end)
end

local function RefreshViews()
  if not frame then return end
  if hiddenText then
    local names = {}
    for id in pairs(hidden) do names[#names + 1] = (AHCOMPARE_DB.names[id] or ("item " .. id)) end
    table.sort(names)
    hiddenText:SetText(#names > 0 and table.concat(names, ", ") or GREY .. "none|r")
    frame.hiddenTitle:SetText(string.format("Hidden items (%d)", #names))
  end
  if not result then return end

  local rows = Calc.Filter(result.rows, S, hidden, result.summary, false)
  SortRows(rows)
  oppTable:SetData(rows, "No items match these settings. Try a lower minimum, fewer exclusions, "
    .. "or check the Settings tab.")
  countText:SetText(string.format("%d opportunities. Click a column to sort; hover a row for details.", #rows))

  local plan = Calc.Plan(Calc.Filter(result.rows, S, hidden, result.summary, true), S)
  planTable:SetData(plan, "Nothing fits this budget and these settings. Try a bigger budget, a lower "
    .. "minimum profit per item, or fewer exclusions.")
  local spend, dep, mail, profit = 0, 0, 0, 0
  for _, e in ipairs(plan) do
    spend, dep, mail, profit = spend + e.spend, dep + e.dep, mail + e.mail, profit + e.profit
  end
  local used = spend + dep + mail
  planTotals:SetText(string.format(
    "Spend on items: %s     Deposits (refunded on sale): %s     %sLeft over: %s     "
      .. "Expected profit: %s     Return: %s",
    Money(spend), Money(dep), S.includeMail and ("Postage: " .. Money(mail) .. "     ") or "",
    Money(math.max(0, S.budget * 10000 - used)), Money(profit),
    used > 0 and Pct(profit / used) or "-"))
end

-- ---------------------------------------------------------------------------
-- Running the calculation
-- ---------------------------------------------------------------------------

local function SetInfo()
  local fscan, nscan = ns.LatestScans()
  local warnings, possible = Calc.DataWarnings(fscan, nscan, time())
  local parts = {}
  if fscan then
    factionName = fscan.ah
    parts[#parts + 1] = string.format("%s scan: %s (%s)", fscan.ah, date("%d %b %H:%M", fscan.time), fscan.zone or "?")
  end
  if nscan then
    parts[#parts + 1] = string.format("Neutral scan: %s (%s)", date("%d %b %H:%M", nscan.time), nscan.zone or "?")
  end
  if result then parts[#parts + 1] = result.itemCount .. " items on both" end
  local text = table.concat(parts, "  -  ")
  if #warnings > 0 then
    text = text .. "\n" .. ORANGE .. "Warning: " .. table.concat(warnings, "; ") .. "|r"
  end
  frame.info:SetText(text)
  return fscan, nscan, possible
end

local function StartCalculation()
  local fscan, nscan, possible = SetInfo()
  if not possible then
    result = nil
    job = nil
    frame.progress:Hide()
    oppTable:SetData({}, "Scan both auction houses first. Use the minimap button at each one.")
    planTable:SetData({}, "Scan both auction houses first.")
    planTotals:SetText("")
    countText:SetText("")
    return
  end
  job = Calc.NewJob(fscan, nscan, S)
  frame.progress:SetValue(0)
  frame.progress.text:SetText("Calculating... 0%")
  frame.progress:Show()
end

local function OnUpdate()
  if not job then return end
  local done = Calc.Step(job, 8)
  frame.progress:SetValue(job.progress)
  frame.progress.text:SetText(string.format("Calculating... %d%%", math.floor(job.progress * 100)))
  if done then
    if job.error then
      ns.Print("calculation failed: " .. tostring(job.error))
    else
      result = job.result
    end
    job = nil
    frame.progress:Hide()
    SetInfo()
    RefreshViews()
  end
end

local evalKeys = {}
for _, k in ipairs(Calc.EVAL_KEYS) do evalKeys[k] = true end

local function OnSettingChanged(key)
  if evalKeys[key] then
    StartCalculation()
  else
    RefreshViews()
  end
end

-- ---------------------------------------------------------------------------
-- Building the window
-- ---------------------------------------------------------------------------

local function BuildShoppingTab(p)
  Input(p, "Gold to invest", "budget", "number", 0, 0, 90, OnSettingChanged)
  Input(p, "Max different items", "maxItems", "number", 150, 0, 60, OnSettingChanged)
  Input(p, "Min profit per item (silver)", "minItemProfit", "number", 300, 0, 60, OnSettingChanged)
  Check(p, "Leave warning items (" .. FLAG .. ") out of the list", "planSkipFlagged", 490, -12, OnSettingChanged)

  planTotals = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  planTotals:SetPoint("TOPLEFT", 0, -50)
  planTotals:SetJustifyH("LEFT")

  planTable = CreateTable(p, {
    { key = "name", label = "Item", w = 210, align = "LEFT", text = function(e) return NameCell(e.r) end },
    { key = "dir", label = "Route", w = 120, align = "LEFT", text = function(e) return Route(e.r.dir) end },
    { key = "units", label = "Buy", w = 55, text = function(e) return e.units end },
    { key = "maxP", label = "Pay at most", w = 90, text = function(e) return Money(e.maxP) end },
    { key = "avg", label = "Avg price", w = 90, text = function(e) return Money(e.spend / e.units) end },
    { key = "spend", label = "Spend", w = 95, text = function(e) return Money(e.spend) end },
    { key = "dep", label = "Deposits", w = 85, text = function(e) return Money(e.dep) end },
    { key = "sell", label = "Sell at", w = 90, text = function(e) return Money(e.r.sell) end },
    { key = "profit", label = "Est. profit", w = 95, text = function(e) return GREEN .. Money(e.profit) end },
    { key = "roi", label = "Return", w = 55, text = function(e) return Pct(e.profit / math.max(1, e.spend + e.dep + e.mail)) end },
  }, {
    rows = 15,
    tooltip = function(owner, e)
      RowTooltip(owner, e.r, function(tt)
        tt:AddDoubleLine("Buy", e.units .. " units, highest price " .. Money(e.maxP), 1, 1, 1, 1, 1, 1)
      end)
    end,
  })
  planTable:SetPoint("TOPLEFT", 0, -76)

  local hint = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("TOPLEFT", planTable, "BOTTOMLEFT", 0, -22)
  hint:SetWidth(960)
  hint:SetJustifyH("LEFT")
  hint:SetText("The list spends your gold on the best return per gold first, and only buys up to the "
    .. "\"pay at most\" price. Deposits are paid when you post and refunded when items sell, so you need "
    .. "them up front, along with any postage. Prices move: check them at the auction house before buying.")
end

local function BuildOpportunitiesTab(p)
  Input(p, "Search item name", "search", "text", 0, 0, 160, OnSettingChanged)
  Input(p, "Min listings on both sides", "minVol", "number", 200, 0, 60, OnSettingChanged)
  frame.dirToN = Check(p, "", "dirToN", 380, -12, OnSettingChanged)
  frame.dirToF = Check(p, "", "dirToF", 540, -12, OnSettingChanged)
  Check(p, "Hide warning items", "hideFlagged", 700, -12, OnSettingChanged)

  oppTable = CreateTable(p, {
    { key = "name", label = "Item", w = 200, align = "LEFT", text = NameCell },
    { key = "dir", label = "Route", w = 115, align = "LEFT", text = function(r) return Route(r.dir) end },
    { key = "srcVol", label = "Buy list.", w = 58, text = function(r) return r.srcVol or "?" end },
    { key = "dstVol", label = "Sell list.", w = 58, text = function(r) return r.dstVol or "?" end },
    { key = "avgBuy", label = "Buy avg", w = 80, text = function(r) return Money(r.avgBuy) end },
    { key = "maxBuy", label = "Pay at most", w = 80, text = function(r) return Money(r.maxBuy) end },
    { key = "sell", label = "Sell at", w = 80, text = function(r) return Money(r.sell) end },
    { key = "perUnit", label = "Profit/unit", w = 75, text = function(r) return Money(r.perUnit) end },
    { key = "units", label = "Units", w = 45, text = function(r) return r.units end },
    { key = "capital", label = "Gold needed", w = 85, text = function(r) return Money(r.capital) end },
    { key = "profit", label = "Profit", w = 85, text = function(r) return GREEN .. Money(r.profit) end },
    { key = "roi", label = "Return", w = 50, text = function(r) return Pct(r.roi) end },
  }, {
    rows = 22,
    sortable = true,
    onSort = function(key)
      if S.sortKey == key then
        S.sortDir = -S.sortDir
      else
        S.sortKey = key
        S.sortDir = (key == "name" or key == "dir") and 1 or -1
      end
      RefreshViews()
    end,
    onHide = function(r)
      hidden[r.it.id] = true
      ns.Print(r.it.name .. " hidden. Restore it from the Settings tab.")
      RefreshViews()
    end,
    tooltip = function(owner, r) RowTooltip(owner, r) end,
  })
  oppTable:SetPoint("TOPLEFT", 0, -46)

  countText = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  countText:SetPoint("TOPLEFT", oppTable, "BOTTOMLEFT", 0, -4)
end

local function BuildSettingsTab(p)
  Input(p, "Exclude items whose name contains (separate with commas)", "exclude", "text", 0, 0, 600, OnSettingChanged)

  Label(p, "Fees and assumptions", 0, -52, "GameFontNormal")
  local fields = {
    { "Faction AH cut (0.05 = 5%)", "cutFaction" },
    { "Neutral AH cut (0.15 = 15%)", "cutNeutral" },
    { "Undercut by (copper)", "undercut" },
    { "Faction deposit (x vendor price)", "depFaction" },
    { "Neutral deposit (x vendor price)", "depNeutral" },
    { "Expected sell-through (0.7 = 70%)", "sellThrough" },
    { "Min margin on each unit (0.10)", "minMargin" },
    { "Sell price: cheapest share (0.05)", "sellQuantile" },
    { "Max share of the market (0.25)", "maxShare" },
    { "Postage per mail slot (copper)", "mailCost" },
  }
  for i, f in ipairs(fields) do
    local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
    Input(p, f[1], f[2], "number", col * 240, -76 - row * 44, 70, OnSettingChanged)
  end

  Check(p, "Include postage (mailing items to a character at the other auction house)", "includeMail",
    240, -76 - 3 * 44 - 12, OnSettingChanged)

  local hint = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("TOPLEFT", 0, -258)
  hint:SetWidth(720)
  hint:SetJustifyH("LEFT")
  hint:SetText("Deposits are refunded when an item sells; the unsold share is lost. To calibrate, post "
    .. "one item and divide the deposit shown by its vendor price. Postage is charged per mail slot, "
    .. "one stack per slot, so it matters most for cheap items with small stacks. Changes here "
    .. "recalculate the report.")

  frame.hiddenTitle = Label(p, "Hidden items (0)", 0, -306, "GameFontNormal")
  local restore = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  restore:SetSize(110, 20)
  restore:SetPoint("TOPLEFT", 180, -302)
  restore:SetText("Restore all")
  restore:SetScript("OnClick", function()
    wipe(hidden)
    RefreshViews()
  end)
  hiddenText = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  hiddenText:SetPoint("TOPLEFT", 0, -330)
  hiddenText:SetWidth(960)
  hiddenText:SetJustifyH("LEFT")

  local reset = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  reset:SetSize(160, 22)
  reset:SetPoint("BOTTOMLEFT", 0, 0)
  reset:SetText("Reset all settings")
  reset:SetScript("OnClick", function()
    for k, v in pairs(Calc.DEFAULTS) do S[k] = v end
    for _, w in pairs(inputs) do w.Fill() end
    StartCalculation()
  end)
end

local function SelectTab(index)
  for i, tab in ipairs(frame.tabs) do
    if i == index then
      tab:LockHighlight()
      frame.pages[i]:Show()
    else
      tab:UnlockHighlight()
      frame.pages[i]:Hide()
    end
  end
  AHCOMPARE_DB.reportTab = index
end

local function BuildFrame()
  frame = CreateFrame("Frame", "AHCompareReport", UIParent)
  frame:SetSize(1070, 600)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("HIGH")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:Hide()
  table.insert(UISpecialFrames, "AHCompareReport")

  local bg = frame:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0.06, 0.05, 0.04, 0.96)
  local edge = frame:CreateTexture(nil, "BACKGROUND", nil, -1)
  edge:SetPoint("TOPLEFT", -1, 1)
  edge:SetPoint("BOTTOMRIGHT", 1, -1)
  edge:SetColorTexture(0.6, 0.5, 0.2, 0.9)

  Label(frame, "AHCompare report", 12, -10, "GameFontNormalLarge")
  local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, 2)

  frame.info = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.info:SetPoint("TOPLEFT", 12, -32)
  frame.info:SetWidth(1040)
  frame.info:SetJustifyH("LEFT")

  frame.tabs, frame.pages = {}, {}
  local names = { "Shopping list", "All opportunities", "Settings" }
  local builders = { BuildShoppingTab, BuildOpportunitiesTab, BuildSettingsTab }
  for i, name in ipairs(names) do
    local tab = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    tab:SetSize(130, 22)
    tab:SetPoint("TOPLEFT", 12 + (i - 1) * 134, -62)
    tab:SetText(name)
    tab:SetScript("OnClick", function() SelectTab(i) end)
    frame.tabs[i] = tab

    local page = CreateFrame("Frame", nil, frame)
    page:SetPoint("TOPLEFT", 12, -96)
    page:SetPoint("BOTTOMRIGHT", -12, 12)
    frame.pages[i] = page
    builders[i](page)
  end

  local recalc = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  recalc:SetSize(110, 22)
  recalc:SetPoint("TOPRIGHT", -12, -62)
  recalc:SetText("Recalculate")
  recalc:SetScript("OnClick", StartCalculation)

  local bar = CreateFrame("StatusBar", nil, frame)
  bar:SetSize(260, 16)
  bar:SetPoint("RIGHT", recalc, "LEFT", -12, 0)
  bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  bar:SetStatusBarColor(0.2, 0.75, 0.3)
  bar:SetMinMaxValues(0, 1)
  local barBg = bar:CreateTexture(nil, "BACKGROUND")
  barBg:SetAllPoints()
  barBg:SetColorTexture(0, 0, 0, 0.6)
  bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  bar.text:SetPoint("CENTER")
  bar:Hide()
  frame.progress = bar

  frame:SetScript("OnUpdate", OnUpdate)
  SelectTab(AHCOMPARE_DB.reportTab or 1)
end

function ns.OpenReport()
  if not frame then BuildFrame() end
  local fscan = ns.LatestScans()
  factionName = fscan and fscan.ah or (UnitFactionGroup("player")) or "Faction"
  frame.dirToN.label:SetText("Buy " .. factionName .. ", sell Neutral")
  frame.dirToF.label:SetText("Buy Neutral, sell " .. factionName)
  for _, w in pairs(inputs) do w.Fill() end
  frame:Show()
  StartCalculation()
end

-- Recalculate when a new scan arrives while the report is open.
function ns.OnScanSaved()
  if frame and frame:IsShown() then StartCalculation() end
end

table.insert(ns.onLoad, function()
  AHCOMPARE_DB.settings = AHCOMPARE_DB.settings or {}
  AHCOMPARE_DB.hidden = AHCOMPARE_DB.hidden or {}
  S, hidden = AHCOMPARE_DB.settings, AHCOMPARE_DB.hidden
  for k, v in pairs(Calc.DEFAULTS) do
    if S[k] == nil then S[k] = v end
  end
end)
