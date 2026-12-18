-- AHCompare minimap button and its menu: scan the open auction house, see
-- how old the stored data is, and open the report.

local _, ns = ...

local ICON = "Interface\\Icons\\INV_Misc_Coin_02"
local ORANGE, GREY, GREEN, WHITE = "|cffff9933", "|cff9d9d9d", "|cff33ff99", "|cffffffff"

local button, menu

-- ---------------------------------------------------------------------------
-- Minimap button
-- ---------------------------------------------------------------------------

local function PlaceButton()
  local angle = math.rad(AHCOMPARE_DB.minimap.angle or 200)
  local radius = (Minimap:GetWidth() / 2) + 10
  button:ClearAllPoints()
  button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function DragUpdate()
  local mx, my = Minimap:GetCenter()
  local cx, cy = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  cx, cy = cx / scale, cy / scale
  AHCOMPARE_DB.minimap.angle = math.deg(math.atan2(cy - my, cx - mx)) % 360
  PlaceButton()
end

local function CreateButton()
  button = CreateFrame("Button", "AHCompareMinimapButton", Minimap)
  button:SetSize(31, 31)
  button:SetFrameStrata("MEDIUM")
  button:SetFrameLevel(8)
  button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  button:RegisterForDrag("LeftButton")
  button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  local bg = button:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetSize(20, 20)
  bg:SetPoint("TOPLEFT", 7, -5)

  local icon = button:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(ICON)
  icon:SetSize(17, 17)
  icon:SetPoint("TOPLEFT", 7, -6)
  icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)

  local border = button:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")

  button:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", DragUpdate)
  end)
  button:SetScript("OnDragStop", function(self)
    self:SetScript("OnUpdate", nil)
  end)
  button:SetScript("OnClick", function()
    GameTooltip:Hide()
    ns.ToggleMenu()
  end)
  button:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("AHCompare")
    GameTooltip:AddLine("Click: scan / report menu", 1, 1, 1)
    GameTooltip:AddLine("Drag: move this button", 1, 1, 1)
    GameTooltip:Show()
  end)
  button:SetScript("OnLeave", function() GameTooltip:Hide() end)

  PlaceButton()
  if AHCOMPARE_DB.minimap.hide then button:Hide() end
end

function ns.ToggleMinimapButton()
  AHCOMPARE_DB.minimap.hide = not AHCOMPARE_DB.minimap.hide
  if AHCOMPARE_DB.minimap.hide then
    button:Hide()
    if menu then menu:Hide() end
    ns.Print("minimap button hidden. /ahc minimap shows it again; /ahc report opens the report.")
  else
    button:Show()
    ns.Print("minimap button shown.")
  end
end

-- ---------------------------------------------------------------------------
-- Menu
-- ---------------------------------------------------------------------------

local MENU_WIDTH = 270

local function AddText(parent, font)
  local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
  fs:SetWidth(MENU_WIDTH - 24)
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(true)
  return fs
end

local function ScanLine(label, scan)
  if not scan then
    return label .. ": " .. GREY .. "no scan yet|r"
  end
  local age = time() - (scan.time or 0)
  local color = age > ns.Calc.STALE_HOURS * 3600 and ORANGE or WHITE
  return string.format("%s: %s%s old|r %s(%s)|r", label, color, ns.Calc.FormatAge(age), GREY, scan.zone or "?")
end

local function RefreshMenu()
  local ah, zone = ns.GetCurrentAH()
  local waiting = ns.WaitingFor()
  local cooldown = ns.CooldownRemaining()

  if ah then
    menu.ahText:SetText("Auction house: " .. GREEN .. ah .. "|r " .. GREY .. "(" .. (zone or "?") .. ")|r")
  else
    menu.ahText:SetText("Auction house: " .. GREY .. "not open|r")
  end

  -- Scan button and its status line.
  if not ah then
    menu.scanBtn:SetText("Scan auction house")
    menu.scanBtn:Disable()
    menu.scanStatus:SetText(GREY .. "Open an auction house to scan it.|r")
  elseif waiting then
    menu.scanBtn:SetText("Scanning...")
    menu.scanBtn:Disable()
    local secs = math.floor(waiting)
    if secs >= 120 then
      menu.scanStatus:SetText(ORANGE .. "No data after " .. secs .. "s: the server probably ignored the request. "
        .. "Try again later.|r")
    else
      menu.scanStatus:SetText("Waiting for data: " .. secs .. "s. Keep the auction house open.")
    end
  elseif cooldown > 0 then
    menu.scanBtn:SetText("Scan anyway")
    menu.scanBtn:Enable()
    menu.scanStatus:SetText(ORANGE .. string.format("Server cooldown: %d:%02d left. A scan now will "
      .. "probably be ignored.|r", math.floor(cooldown / 60), cooldown % 60))
  else
    menu.scanBtn:SetText("Scan " .. ah .. " auction house")
    menu.scanBtn:Enable()
    menu.scanStatus:SetText("Full scan takes a few seconds to a minute.")
  end

  -- Stored data and report button.
  local fscan, nscan = ns.LatestScans()
  menu.factionText:SetText(ScanLine(fscan and fscan.ah or (UnitFactionGroup("player")), fscan))
  menu.neutralText:SetText(ScanLine("Neutral", nscan))

  local warnings, possible = ns.Calc.DataWarnings(fscan, nscan, time())
  if possible then
    menu.reportBtn:Enable()
  else
    menu.reportBtn:Disable()
  end
  if not possible then
    menu.reportStatus:SetText(GREY .. "Report " .. table.concat(warnings, "; ") .. ".|r")
  elseif #warnings > 0 then
    menu.reportStatus:SetText(ORANGE .. "Warning: " .. table.concat(warnings, "; ") .. ".|r")
  else
    menu.reportStatus:SetText(GREEN .. "Data is fresh.|r")
  end

  -- Stack the lines, since wrapped text changes height.
  local y = -10
  local function place(widget, height, gap)
    widget:ClearAllPoints()
    widget:SetPoint("TOPLEFT", 12, y)
    y = y - (height or widget:GetStringHeight()) - (gap or 4)
  end
  place(menu.title, 14, 6)
  place(menu.ahText)
  place(menu.scanBtn, 22, 4)
  place(menu.scanStatus, nil, 10)
  place(menu.dataTitle, 12, 4)
  place(menu.factionText)
  place(menu.neutralText, nil, 8)
  place(menu.reportBtn, 22, 4)
  place(menu.reportStatus, nil, 10)
  menu:SetHeight(-y)
end

local function CreateMenu()
  menu = CreateFrame("Frame", "AHCompareMenu", UIParent)
  menu:SetSize(MENU_WIDTH, 200)
  menu:SetFrameStrata("DIALOG")
  menu:SetClampedToScreen(true)
  menu:EnableMouse(true)
  menu:Hide()

  local bg = menu:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0.05, 0.05, 0.05, 0.94)
  local edge = menu:CreateTexture(nil, "BORDER")
  edge:SetPoint("TOPLEFT", -1, 1)
  edge:SetPoint("BOTTOMRIGHT", 1, -1)
  edge:SetColorTexture(0.6, 0.5, 0.2, 0.9)
  edge:SetDrawLayer("BACKGROUND", -1)

  menu.title = menu:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  menu.title:SetText("AHCompare")
  menu.ahText = AddText(menu)

  menu.scanBtn = CreateFrame("Button", nil, menu, "UIPanelButtonTemplate")
  menu.scanBtn:SetSize(MENU_WIDTH - 24, 22)
  menu.scanBtn:SetScript("OnClick", function()
    local ok, reason = ns.RequestScan(ns.CooldownRemaining() > 0)
    if not ok then ns.Print(reason) end
    RefreshMenu()
  end)
  menu.scanStatus = AddText(menu)

  menu.dataTitle = menu:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  menu.dataTitle:SetText("Stored data")
  menu.factionText = AddText(menu)
  menu.neutralText = AddText(menu)

  menu.reportBtn = CreateFrame("Button", nil, menu, "UIPanelButtonTemplate")
  menu.reportBtn:SetSize(MENU_WIDTH - 24, 22)
  menu.reportBtn:SetText("Generate report")
  menu.reportBtn:SetScript("OnClick", function()
    menu:Hide()
    ns.OpenReport()
  end)
  menu.reportStatus = AddText(menu)

  -- Keep the countdowns live while open.
  local elapsed = 0
  menu:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed >= 0.5 then
      elapsed = 0
      RefreshMenu()
    end
  end)

  -- Close on Escape, and when clicking anywhere else.
  table.insert(UISpecialFrames, "AHCompareMenu")
  pcall(menu.RegisterEvent, menu, "GLOBAL_MOUSE_DOWN")
  menu:SetScript("OnEvent", function(self)
    if self:IsShown() and not self:IsMouseOver() and not (button and button:IsMouseOver()) then
      self:Hide()
    end
  end)
end

function ns.ToggleMenu()
  if not menu then CreateMenu() end
  if menu:IsShown() then
    menu:Hide()
    return
  end
  menu:ClearAllPoints()
  -- Open towards the middle of the screen from the button.
  local bx, by = button:GetCenter()
  local sw, sh = UIParent:GetWidth(), UIParent:GetHeight()
  local vert = (by and by > sh / 2) and "TOP" or "BOTTOM"
  local horiz = (bx and bx > sw / 2) and "RIGHT" or "LEFT"
  local other = { TOP = "BOTTOM", BOTTOM = "TOP", LEFT = "RIGHT", RIGHT = "LEFT" }
  menu:SetPoint(vert .. horiz, button, other[vert] .. horiz, 0, 0)
  RefreshMenu()
  menu:Show()
end

table.insert(ns.onLoad, function()
  AHCOMPARE_DB.minimap = AHCOMPARE_DB.minimap or {}
  CreateButton()
end)
