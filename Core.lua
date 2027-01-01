--[[
  WarlockFamiliar - core (vanilla 1.12 / Lua 5.0)

  The core owns everything shared between modules:
    * module registry + lifecycle (a module only runs for a Warlock whose
      level meets the module's minLevel and which has not been disabled)
    * one event frame and one update frame that dispatch to running modules
    * ONE main window: a row of module buttons at the top, and below it the
      content of the selected module. Only one module is shown at a time;
      clicking a module button swaps the content inside the same window.
      While you are in combat the window collapses to the module buttons and
      status icons, and expands again when combat ends (unless you had
      collapsed it yourself). This is an option (cog button, default on).
      A second option hides the whole window in combat instead (default off).
    * an Options panel (cog button, bottom-right) that exposes every text
      command as a control
    * helpers: buttons, tooltips, bag scanning, spellbook lookup
    * the /wf slash command

  Writing a module (see Modules\*.lua for real examples):

    local WF = WarlockFamiliar
    local M = WF:RegisterModule("key", {
      title    = "My Module",   -- full name, used in chat messages
      short    = "Mine",        -- label of the module button
      minLevel = 1,             -- module stays off below this level
      events   = { "BAG_UPDATE" },  -- events delivered to M:OnEvent
      interval = 0.2,           -- seconds between M:OnUpdate calls (default and minimum 0.2)
    })
    function M:OnLoad()
      -- build the UI once. This returns the module's CONTENT frame (a child
      -- of the main window, below the module buttons); position widgets
      -- relative to its top-left corner. The width is fixed by the core.
      local f = WF:CreateWindow(self, 0, 100)   -- (mod, ignored, height)
      ...
    end
    function M:OnEnable() ... end
    function M:OnDisable() ... end
    function M:OnEvent(event, a1, a2, a3) ... end
    function M:OnUpdate() ... end           -- self.frame:IsVisible() is true
                                            -- only while this module is shown
    function M:OnSlash(args) ... end        -- /wf key <args>
    function M:OptionsBuild(page, y)
        -- optional: adds a page to the Options panel, named after `short`.
        -- Fill it with sections (see WF:AddSection) and return the new y.
    end
    function M:OptionsAlerts(page, y)
        -- optional: adds sections to the shared Alerts page, the same way
    end
    function M:OptionsAnnounce()
        -- optional: adds rows to the Chat page. Return a list of
        -- { label = "Event", say = k, raid = k, whisper = k, cd = k, lines = {
        --     { label = "Message", key = k, default = "...", help = "...",
        --       fill = function(line) return filledLine end } } }
        -- k is the name of the setting in M.db. Leave out what does not apply.
    end

    -- line widgets up with the other tabs: side margin WF.PAD, full width
    -- WF.CONTENT_W, or column i of n equal columns:
    local x, w = WF:Column(1, 2)

    -- if the content height changes later, call:
    WF:SetModuleHeight(self, newHeight)

    -- The UI refreshes five times a second. Cheap readings (mana, cooldowns,
    -- range) can be taken every time. Expensive scans (bags, buff tooltips)
    -- are cached: set a "dirty" flag from the matching game event, rescan on
    -- the next update, and use WF:Due(owner, key, seconds) as a slow fallback.

    -- to keep the window from collapsing for a combat that should not count
    -- (it ends with the combat, or after the given seconds):
    WF:SetCombatExempt(seconds)

    -- status icons sit in a row under the module buttons and stay visible
    -- even when the window is collapsed: a small icon with short text next to it, the
    -- text green when "active" and red when not. A module creates one in
    -- OnLoad and drives it:
    local ind = WF:CreateStatusIcon("key", 46)   -- 46: slot width, optional
    WF:SetStatusIconShown(ind, true)
    ind:Set(isActive, "DA", iconTexture, "tooltip text")
    ind.onClick = function(mouse) ... end   -- optional; mouse = "LeftButton" / "RightButton"

  Then add the file to WarlockFamiliar.toc.
]]

WarlockFamiliar = { modules = {}, order = {}, version = "1.0" }
local WF = WarlockFamiliar

local evRef = {}
local announced = false

local MAIN_W = 300    -- width of the main window
local HEADER_H = 62   -- module buttons (with the close/collapse buttons) + status icon row, above the module content
local COLLAPSED_PAD = 2  -- extra height under the header when collapsed
local ICON_H = 18         -- size of the status icons and the cog
-- The status icon row runs from the left edge of the first module button to the
-- cog, which sits under the close button. Each icon has a slot as wide as its
-- longest text needs, so the gaps between neighbours are the same.
local COG_X = 770 / 3
local SLOT_W = 46         -- default slot width

-- The layout grid: every tab uses the same side margin, the same gap between
-- buttons and equal columns (see WF:Column), so buttons line up between tabs.
WF.PAD = 12                          -- margin at the window's left, right and bottom
WF.TOP = 8                           -- gap between the header and the content
WF.GAP = 4                           -- space between neighbouring buttons
WF.BTN_H = 22                        -- button height
WF.CONTENT_W = MAIN_W - 2 * WF.PAD   -- width between the side margins
local UNKNOWN_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
-- the Engineering profession icon (a cog); it ships with every 1.12 client
local OPTIONS_ICON = "Interface\\Icons\\Trade_Engineering"
local headerH = HEADER_H  -- header height (fixed)

----------------------------------------------------------------------
-- client mods (optional): SuperWoW and Nampower add extra Lua functions.
-- Everything that uses them keeps a plain 1.12 fallback.
----------------------------------------------------------------------
function WF.HasSuperWoW()
  return SUPERWOW_VERSION ~= nil and SpellInfo ~= nil
end

function WF.HasNampower()
  return GetNampowerVersion ~= nil and IsSpellUsable ~= nil
end

----------------------------------------------------------------------
-- small utilities
----------------------------------------------------------------------
function WF:Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cff9370dbWarlockFamiliar:|r " .. msg)
end

-- sends `text` to /raid, or to /party when not in a raid. Returns false (and
-- sends nothing) without a group.
function WF:SendGroup(text)
  if GetNumRaidMembers() > 0 then
    SendChatMessage(text, "RAID")
  elseif GetNumPartyMembers() > 0 then
    SendChatMessage(text, "PARTY")
  else
    return false
  end
  return true
end

function WF.FormatTime(sec)
  if not sec or sec <= 0 then return "0s" end
  sec = math.floor(sec + 0.5)
  if sec >= 3600 then
    local h = math.floor(sec / 3600)
    local m = math.floor((sec - h * 3600) / 60)
    return h .. "h " .. m .. "m"
  elseif sec >= 60 then
    local m = math.floor(sec / 60)
    local s = sec - m * 60
    return m .. "m " .. s .. "s"
  end
  return sec .. "s"
end

function WF.ItemIdFromLink(link)
  local _, _, id = string.find(link, "item:(%d+)")
  return tonumber(id)
end

function WF.ItemNameFromLink(link)
  local _, _, name = string.find(link, "%[(.-)%]")
  return name
end

-- fn(bag, slot, link, count) is called for every item in the player's bags
function WF:ForEachBagItem(fn)
  for bag = 0, 4 do
    local slots = GetContainerNumSlots(bag)
    for slot = 1, slots do
      local link = GetContainerItemLink(bag, slot)
      if link then
        local _, count = GetContainerItemInfo(bag, slot)
        fn(bag, slot, link, count or 1)
      end
    end
  end
end

-- Rate limiter. Returns true at most once per `seconds` for a given
-- owner/key (and records the time); otherwise false.
--   if WF:Due(self, "tBags", 2) then ...scan the bags... end
function WF:Due(owner, key, seconds)
  local now = GetTime()
  local last = owner[key]
  if last and (now - last) < seconds then return false end
  owner[key] = now
  return true
end

-- counts several items in ONE pass over the bags: { [itemId] = count }
function WF:CountItemIds(ids)
  local counts = {}
  for i = 1, table.getn(ids) do counts[ids[i]] = 0 end
  self:ForEachBagItem(function(bag, slot, link, count)
    local id = WF.ItemIdFromLink(link)
    if id and counts[id] then counts[id] = counts[id] + count end
  end)
  return counts
end

function WF:CountItemId(id)
  local total = 0
  self:ForEachBagItem(function(bag, slot, link, count)
    if WF.ItemIdFromLink(link) == id then
      total = total + count
    end
  end)
  return total
end

----------------------------------------------------------------------
-- spellbook lookup (cached, invalidated when the spellbook changes)
----------------------------------------------------------------------
local spellList = nil   -- array of spell names, index = spellbook index
local spellIndex = nil  -- name -> highest spellbook index

local function BuildSpells()
  spellList = {}
  spellIndex = {}
  local i = 1
  while true do
    local name = GetSpellName(i, BOOKTYPE_SPELL)
    if not name then break end
    spellList[i] = name
    spellIndex[name] = i
    i = i + 1
  end
end

function WF:InvalidateSpells()
  spellList = nil
  spellIndex = nil
end

function WF:GetSpellIndex(name)
  if not spellIndex then BuildSpells() end
  return spellIndex[name]
end

-- returns an array of every spellbook spell name that starts with prefix,
-- in spellbook order. Choosing between matches is the caller's job.
function WF:FindSpellsByPrefix(prefix)
  if not spellList then BuildSpells() end
  local len = string.len(prefix)
  local matches = {}
  for i = 1, table.getn(spellList) do
    local n = spellList[i]
    if string.sub(n, 1, len) == prefix then
      table.insert(matches, n)
    end
  end
  return matches
end

function WF:GetSpellCooldownLeft(name)
  local idx = self:GetSpellIndex(name)
  if not idx then return 0 end
  local start, duration = GetSpellCooldown(idx, BOOKTYPE_SPELL)
  if start and start > 0 and duration and duration > 1.5 then
    local left = start + duration - GetTime()
    if left > 0 then return left end
  end
  return 0
end

----------------------------------------------------------------------
-- UI helpers
----------------------------------------------------------------------
local function SavePosition(frame, key)
  WF.db.pos[key] = { x = frame:GetLeft(), y = frame:GetTop() }
end

local function RestorePosition(frame, key)
  local p = WF.db and WF.db.pos[key]
  if p and p.x and p.y then
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p.x, p.y)
  end
end

function WF:CreateButton(parent, label, width, height)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetWidth(width)
  b:SetHeight(height)
  b:SetText(label)
  return b
end

-- left edge and width of column `i` when `width` (default: the space between
-- the side margins) is split into `n` equal columns
function WF:Column(i, n, width)
  local w = math.floor(((width or self.CONTENT_W) - (n - 1) * self.GAP) / n)
  return self.PAD + (i - 1) * (w + self.GAP), w
end

-- class icons: one sheet of the game's own art, 4 icons per line. Keyed by the
-- class token (UnitClass's second result), so it works in every language.
local CLASS_SHEET = "Interface\\Glues\\CharacterCreate\\UI-CharacterCreate-Classes"
local CLASS_CELL = {   -- column, line
  WARRIOR = { 0, 0 }, MAGE   = { 1, 0 }, ROGUE  = { 2, 0 }, DRUID   = { 3, 0 },
  HUNTER  = { 0, 1 }, SHAMAN = { 1, 1 }, PRIEST = { 2, 1 }, WARLOCK = { 3, 1 },
  PALADIN = { 0, 2 },
}

-- texture, left, right, top, bottom of a class icon; nil for an unknown class
function WF:ClassIcon(class)
  local cell = class and CLASS_CELL[class]
  if not cell then return nil end
  -- a bit is cut off each side: the neighbouring icons and the border
  local size, trim = 0.25, 0.02
  local x, y = cell[1] * size, cell[2] * size
  return CLASS_SHEET, x + trim, x + size - trim, y + trim, y + size - trim
end

function WF:SetTooltip(frame, text)
  frame.tooltipText = text
  frame:SetScript("OnEnter", function()
    GameTooltip:SetOwner(this, "ANCHOR_RIGHT")
    GameTooltip:SetText(this.tooltipText, 1, 1, 1, 1, 1)
    GameTooltip:Show()
  end)
  frame:SetScript("OnLeave", function()
    GameTooltip:Hide()
  end)
end

----------------------------------------------------------------------
-- main window
----------------------------------------------------------------------
function WF:BuildMain()
  local f = CreateFrame("Frame", "WarlockFamiliarFrame", UIParent)
  f:SetWidth(MAIN_W)
  f:SetHeight(HEADER_H + 60)
  f:SetPoint("CENTER", UIParent, "CENTER", -250, 60)
  f:SetFrameStrata("MEDIUM")
  -- background only, no border
  f:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    tile = true, tileSize = 32,
    insets = { left = 0, right = 0, top = 0, bottom = 0 }
  })
  -- the fixed header (module buttons + status icons) gets its own darker,
  -- tinted panel so it reads as separate from the content below it
  local head = f:CreateTexture(nil, "BORDER")
  head:SetTexture(0.16, 0.08, 0.24, 0.95)
  head:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
  head:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
  head:SetHeight(HEADER_H)

  -- bright top edge and a divider line along the bottom of the header
  local topEdge = f:CreateTexture(nil, "ARTWORK")
  topEdge:SetTexture(0.62, 0.35, 0.85, 0.9)
  topEdge:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
  topEdge:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
  topEdge:SetHeight(2)

  local divider = f:CreateTexture(nil, "ARTWORK")
  divider:SetTexture(0.62, 0.35, 0.85, 0.9)
  divider:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -HEADER_H)
  divider:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, -HEADER_H)
  divider:SetHeight(2)

  -- a soft dark shadow just under the divider
  local shade = f:CreateTexture(nil, "ARTWORK")
  shade:SetTexture(0, 0, 0, 0.35)
  shade:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -HEADER_H - 2)
  shade:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, -HEADER_H - 2)
  shade:SetHeight(3)

  -- thin border around the whole window (follows the frame as it resizes)
  local function Edge(p1, p2, w, h)
    local t = f:CreateTexture(nil, "OVERLAY")
    t:SetTexture(0.62, 0.35, 0.85, 0.9)
    t:SetPoint(p1, f, p1, 0, 0)
    t:SetPoint(p2, f, p2, 0, 0)
    if w then t:SetWidth(w) end
    if h then t:SetHeight(h) end
  end
  Edge("TOPLEFT", "TOPRIGHT", nil, 1)
  Edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
  Edge("TOPLEFT", "BOTTOMLEFT", 1, nil)
  Edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)

  f.head, f.divider, f.shade = head, divider, shade

  f:SetMovable(true)
  f:EnableMouse(true)
  f:SetClampedToScreen(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function()
    if not WF.db.locked then this:StartMoving() end
  end)
  f:SetScript("OnDragStop", function()
    this:StopMovingOrSizing()
    SavePosition(this, "main")
  end)

  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  -- the template is 32 wide with an empty edge: this centres it over the cog
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -5)
  close:SetScript("OnClick", function() WF:SetMainShown(false) end)

  -- collapse / expand button, just left of the close button
  local collapse = CreateFrame("Button", nil, f)
  -- its art fills less of the button than the close button's does: at this
  -- size both look equally big
  collapse:SetWidth(24)
  collapse:SetHeight(24)
  collapse:SetPoint("TOPRIGHT", f, "TOPRIGHT", -34, -9)
  collapse:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight", "ADD")
  collapse:SetScript("OnClick", function()
    if WF:CombatLocked() then return end   -- the window is held collapsed in combat
    WF:SetCollapsed(not WF.db.collapsed)
  end)
  WF:SetTooltip(collapse, "Collapse the window")
  f.collapse = collapse

  -- options button (a cog icon): right end of the status icon row, in the
  -- fixed header, so it stays put when the window expands or collapses
  local optBtn = CreateFrame("Button", nil, f)
  optBtn:SetWidth(ICON_H)
  optBtn:SetHeight(ICON_H)
  optBtn:SetPoint("TOPLEFT", f, "TOPLEFT", WF.PAD + COG_X, -36)
  optBtn:SetNormalTexture(OPTIONS_ICON)
  optBtn:SetPushedTexture(OPTIONS_ICON)
  optBtn:GetPushedTexture():SetVertexColor(0.6, 0.6, 0.6)
  optBtn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
  optBtn:SetScript("OnClick", function() WF:ToggleOptions() end)
  WF:SetTooltip(optBtn, "Options")
  f.optBtn = optBtn

  f.tabs = {}   -- module key -> module button
  f:SetScale(WF:GetUIScale())   -- before restoring, positions are in scaled units
  RestorePosition(f, "main")
  f:Hide()
  self.main = f

  -- Escape collapses the expanded window instead of closing it. The game
  -- hides every shown frame listed in UISpecialFrames when Escape is pressed,
  -- so a hidden proxy frame is listed instead of the window. It is shown only
  -- while the window is open and expanded; when the game hides it, the window
  -- collapses (see WF:UpdateEscProxy).
  local proxy = CreateFrame("Frame", "WarlockFamiliarEscProxy", UIParent)
  proxy:Hide()
  proxy:SetScript("OnHide", function()
    if WF.main and WF.main:IsShown() and not WF:IsCollapsed() then
      WF:SetCollapsed(true)
    end
  end)
  table.insert(UISpecialFrames, "WarlockFamiliarEscProxy")
  self.escProxy = proxy
  f:SetScript("OnShow", function() WF:UpdateEscProxy() end)
  f:SetScript("OnHide", function() WF:UpdateEscProxy() end)
  self.statusIcons = {}
  self:UpdateCollapseButton()
end

-- minus = click to collapse, plus = click to expand
-- true while in combat AND the "collapse in combat" option is on (default on),
-- unless a module has exempted this combat (see WF:SetCombatExempt)
function WF:CombatLocked()
  return self:CombatActive() and self.db.combatCollapse ~= false
end

-- true while in combat and no module has exempted this combat
-- (see WF:SetCombatExempt)
function WF:CombatActive()
  if not self.inCombat then return false end
  if self.exemptUntil and GetTime() < self.exemptUntil then return false end
  return true
end

-- true while the whole window is hidden by the "hide in combat" option
-- (default off)
function WF:CombatHidden()
  return self:CombatActive() and self.db.combatHide == true
end

-- A module calls this when the combat you are in (or about to be in) should
-- NOT collapse the window, e.g. the brief combat from sacrificing your own
-- demon. The exemption ends when combat ends or after `seconds`, whichever
-- comes first.
function WF:SetCombatExempt(seconds)
  self.exemptUntil = GetTime() + seconds
  if self.inCombat then self:RefreshCombat() end
end

-- collapsed by the user's choice, or automatically while in combat
function WF:IsCollapsed()
  return self.db.collapsed or self:CombatLocked()
end

function WF:UpdateCollapseButton()
  local b = self.main and self.main.collapse
  if not b then return end
  if self:IsCollapsed() then
    b:SetNormalTexture("Interface\\Buttons\\UI-PlusButton-Up")
    b:SetPushedTexture("Interface\\Buttons\\UI-PlusButton-Down")
    if self:CombatLocked() then
      b.tooltipText = "Collapsed while in combat"
    else
      b.tooltipText = "Expand the window"
    end
  else
    b:SetNormalTexture("Interface\\Buttons\\UI-MinusButton-Up")
    b:SetPushedTexture("Interface\\Buttons\\UI-MinusButton-Down")
    b.tooltipText = "Collapse to the header"
  end
end

-- collapsed: only the module buttons are shown
-- re-applies the effective collapsed state (used when combat starts/ends)
-- re-applies everything combat can change: collapsed state and visibility
function WF:RefreshCombat()
  self:RefreshCollapse()
  self:ApplyMainVisibility()
end

function WF:RefreshCollapse()
  self:UpdateCollapseButton()
  if self.activeMod then
    self:SelectModule(self.activeMod)   -- re-applies content visibility and size
  else
    self:ResizeMain()
  end
end

function WF:SetCollapsed(collapsed)
  self.db.collapsed = collapsed
  self.optReturnCollapsed = nil
  self:UpdateCollapseButton()
  if self.activeMod then
    self:SelectModule(self.activeMod)   -- re-applies content visibility and size
  else
    self:ResizeMain()
  end
end

-- Creates the content frame of a module inside the main window.
-- (width is ignored: every module uses the main window's width)
function WF:CreateWindow(mod, width, height)
  local f = CreateFrame("Frame", "WarlockFamiliar" .. mod.key .. "Frame", self.main)
  f:SetWidth(MAIN_W)
  f:SetHeight(height)
  f:SetPoint("TOPLEFT", self.main, "TOPLEFT", 0, -headerH)
  f:Hide()
  mod.frame = f
  return f
end

-- the Escape proxy is shown exactly while the window is open and expanded
function WF:UpdateEscProxy()
  local proxy = self.escProxy
  if not proxy then return end
  local want = self.main and self.main:IsShown() and not self:IsCollapsed()
  if want and not proxy:IsShown() then
    proxy:Show()
  elseif not want and proxy:IsShown() then
    proxy:Hide()
  end
end

function WF:ResizeMain()
  if not self.main then return end
  local m = self.main
  self:UpdateEscProxy()
  if self:IsCollapsed() then
    -- collapsed: the header fills the window, so no divider (the outer
    -- border is the only bottom edge)
    m.head:SetHeight(headerH + COLLAPSED_PAD)
    m.divider:Hide()
    m.shade:Hide()
    m:SetHeight(headerH + COLLAPSED_PAD)
    return
  end
  m.head:SetHeight(HEADER_H)
  m.divider:Show()
  m.shade:Show()
  local mod = self.activeMod
  if mod and mod.frame then
    self.main:SetHeight(headerH + mod.frame:GetHeight())
  end
end

----------------------------------------------------------------------
-- status icons (header of the main window)
----------------------------------------------------------------------
local function IconSet(ind, active, text, tex, tip)
  ind.icon:SetTexture(tex or UNKNOWN_ICON)
  ind.text:SetText(text or "")
  if active then
    ind.text:SetTextColor(0.25, 1, 0.25)   -- green
  else
    ind.text:SetTextColor(1, 0.25, 0.25)   -- red
  end
  tip = tip or text or ind.key
  if ind.holder.tooltipText ~= tip then
    ind.holder.tooltipText = tip
    -- the mouse is on it: show the new text right away
    if GameTooltip:IsOwned(ind.holder) then
      GameTooltip:SetText(tip, 1, 1, 1, 1, 1)
      GameTooltip:Show()   -- fits its size to the new text
    end
  end
end

-- Creates a status icon (hidden until WF:SetStatusIconShown). Update it with
-- ind:Set(active, text, iconTexture, tooltip)
-- slot: width of the icon, its text and the gap after it (optional)
function WF:CreateStatusIcon(key, slot)
  slot = slot or SLOT_W
  -- a Button so the icon and its text can be clicked (left and right)
  local holder = CreateFrame("Button", nil, self.main)
  holder:SetWidth(slot)
  holder:SetHeight(ICON_H)
  holder:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  holder:Hide()

  local icon = holder:CreateTexture(nil, "ARTWORK")
  icon:SetWidth(ICON_H)
  icon:SetHeight(ICON_H)
  icon:SetPoint("LEFT", holder, "LEFT", 0, 0)

  local text = holder:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  text:SetPoint("LEFT", icon, "RIGHT", 3, 0)

  WF:SetTooltip(holder, key)

  local ind = { key = key, holder = holder, icon = icon, text = text, shown = false, Set = IconSet,
                slot = slot }
  holder.ind = ind
  holder:SetScript("OnClick", function()
    local i = this.ind
    -- ind.onClick(mouseButton) is set by the module that owns the icon
    if i and i.onClick then i.onClick(arg1) end
  end)
  table.insert(self.statusIcons, ind)
  return ind
end

function WF:SetStatusIconShown(ind, shown)
  if ind.shown == shown then return end
  ind.shown = shown
  if shown then ind.holder:Show() else ind.holder:Hide() end
  self:LayoutHeader()
end

-- lays the visible status icons out in one row directly under the module
-- buttons
function WF:LayoutHeader()
  local main = self.main
  if not main then return end

  local x = self.PAD
  for i = 1, table.getn(self.statusIcons) do
    local ind = self.statusIcons[i]
    if ind.shown then
      ind.holder:ClearAllPoints()
      ind.holder:SetPoint("TOPLEFT", main, "TOPLEFT", x, -36)
      x = x + ind.slot
    end
  end
end

-- changes a module's content height (and the window's, if it is shown)
function WF:SetModuleHeight(mod, height)
  if not mod.frame then return end
  mod.frame:SetHeight(height)
  if self.activeMod == mod then self:ResizeMain() end
end

-- swaps the window content to `mod` (does not change whether the window
-- itself is open). Only one module's content is shown at a time.
function WF:SelectModule(mod)
  if not self.main then return end

  for i = 1, table.getn(self.order) do
    local m = self.modules[self.order[i]]
    if m.frame then
      if m == mod and not self:IsCollapsed() then m.frame:Show() else m.frame:Hide() end
    end
  end

  -- the options panel is a content frame owned by the core
  local opt = self.optionsMod
  if opt and opt.frame then
    if mod == opt and not self:IsCollapsed() then opt.frame:Show() else opt.frame:Hide() end
  end

  self.activeMod = mod
  if mod ~= opt then
    self.db.active = mod.key
    self.optReturnCollapsed = nil
  end

  for key, btn in pairs(self.main.tabs) do
    if key == mod.key then btn:LockHighlight() else btn:UnlockHighlight() end
  end

  if self.main.optBtn then
    if mod == opt then self.main.optBtn:LockHighlight() else self.main.optBtn:UnlockHighlight() end
  end

  self:ResizeMain()
end

----------------------------------------------------------------------
-- options panel (content of the main window, opened by the cog button)
--
-- Every page is a stack of titled boxes ("sections"). Inside a section each
-- setting is one row: its name on the left, its control on the right edge.
-- All pages are as tall as the tallest one, so the window keeps its size when
-- you switch pages. Longer explanations are in the tooltips.
--
--   local s = WF:AddSection(page, y, "Title")
--   s:Check("Label", "tooltip", get, set, enabled)
--   s:Number("Label", "tooltip", min, max, get, set)
--   local box = s:Edit()
--   s:Text("a small grey note", lines)
--   s:Buttons({ { "Label", onClick, "tooltip" }, ... })
--   return s:Close()                  -- the y of the next section
----------------------------------------------------------------------
local OPT_TAB_H = WF.TOP + WF.BTN_H + 8   -- height of the options tab row
local INSET = 8                           -- space between a section's edge and its rows
local INNER_W = WF.CONTENT_W - 2 * INSET
local HEAD_H = 20                         -- height of a section's title bar
local OPT_ROW_H = 24
local SECTION_GAP = 8
local optCount = 0

local function OptName(kind)
  optCount = optCount + 1
  return "WarlockFamiliarOpt" .. kind .. optCount
end

local Section = {}
Section.__index = Section

function WF:AddSection(page, y, title)
  local f = CreateFrame("Frame", nil, page)
  f:SetWidth(self.CONTENT_W)
  f:SetPoint("TOPLEFT", page, "TOPLEFT", self.PAD, -y)

  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints(f)
  bg:SetTexture(1, 1, 1, 0.05)

  local bar = f:CreateTexture(nil, "BORDER")
  bar:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
  bar:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
  bar:SetHeight(HEAD_H)
  bar:SetTexture(0.62, 0.35, 0.85, 0.25)

  local fs = f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
  fs:SetPoint("LEFT", bar, "LEFT", INSET, 0)
  fs:SetText(title)

  return setmetatable({ frame = f, top = y, y = HEAD_H + 4 }, Section)
end

function Section:Close()
  local h = self.y + 6
  self.frame:SetHeight(h)
  return self.top + h + SECTION_GAP
end

-- text at the left of the current row
function Section:Label(text)
  local fs = self.frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  fs:SetPoint("LEFT", self.frame, "TOPLEFT", INSET, -(self.y + OPT_ROW_H / 2))
  fs:SetText(text)
  return fs
end

-- A check box whose right edge is `right` pixels from the section's right
-- edge. enabled() is optional: while it returns false the box is greyed out.
function Section:CheckBox(right, tip, get, set, enabled)
  local cb = CreateFrame("CheckButton", OptName("Check"), self.frame, "UICheckButtonTemplate")
  cb:SetWidth(24)
  cb:SetHeight(24)
  cb:SetPoint("TOPRIGHT", self.frame, "TOPRIGHT", -right, -self.y)
  cb.get, cb.usable = get, enabled
  cb:SetScript("OnClick", function()
    set(this:GetChecked() ~= nil)
    WF:RefreshOptions()
  end)
  if tip then WF:SetTooltip(cb, tip) end
  table.insert(WF.optChecks, cb)
  return cb
end

-- one on/off setting; the whole row is clickable
function Section:Check(label, tip, get, set, enabled)
  -- the box art has a 4 pixel empty edge
  local cb = self:CheckBox(INSET - 4, tip, get, set, enabled)
  cb:SetHitRectInsets(-(INNER_W - 20), 0, 0, 0)
  cb.label = self:Label(label)
  self.y = self.y + OPT_ROW_H
  return cb
end

-- one whole-number setting between lo and hi
function Section:Number(label, tip, lo, hi, get, set)
  self:Label(label)
  local eb = self:EditBox(INSET + INNER_W - 40, self.y + 2, 40)
  eb:SetMaxLetters(string.len(tostring(hi)))
  eb:SetText(tostring(get()))
  eb:SetScript("OnTextChanged", function()
    local n = tonumber(this:GetText())
    if n then
      if n < lo then n = lo end
      if n > hi then n = hi end
      set(math.floor(n))
    end
  end)
  eb:SetScript("OnEditFocusLost", function() this:SetText(tostring(get())) end)
  if tip then WF:SetTooltip(eb, tip) end
  self.y = self.y + OPT_ROW_H
  return eb
end

function Section:EditBox(x, y, width)
  local eb = CreateFrame("EditBox", OptName("Edit"), self.frame, "InputBoxTemplate")
  eb:SetWidth(width)
  eb:SetHeight(20)
  eb:SetPoint("TOPLEFT", self.frame, "TOPLEFT", x, -y)
  eb:SetAutoFocus(false)
  eb:SetMaxLetters(60)
  eb:SetScript("OnEscapePressed", function() this:ClearFocus() end)
  eb:SetScript("OnEnterPressed", function() this:ClearFocus() end)
  return eb
end

-- a text box over the full width (its art starts 5 pixels further left)
function Section:Edit()
  local eb = self:EditBox(INSET + 5, self.y + 2, INNER_W - 5)
  self.y = self.y + OPT_ROW_H
  return eb
end

-- small grey text, with room for `lines` lines
function Section:Text(text, lines)
  local fs = self.frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  fs:SetPoint("TOPLEFT", self.frame, "TOPLEFT", INSET, -(self.y + 4))
  fs:SetWidth(INNER_W)
  fs:SetHeight(12 * (lines or 1) + 2)   -- longer text is cut off, not drawn over the next row
  fs:SetJustifyH("LEFT")
  fs:SetJustifyV("TOP")
  fs:SetText(text)
  self.y = self.y + 6 + 12 * (lines or 1)
  return fs
end

-- a row of equally wide buttons; returns the buttons
function Section:Buttons(list)
  local n = table.getn(list)
  local made = {}
  for i = 1, n do
    local x, w = WF:Column(i, n, INNER_W)
    local b = WF:CreateButton(self.frame, list[i][1], w, WF.BTN_H)
    b:SetPoint("TOPLEFT", self.frame, "TOPLEFT", x - WF.PAD + INSET, -(self.y + 2))
    b:SetScript("OnClick", list[i][2])
    if list[i][3] then WF:SetTooltip(b, list[i][3]) end
    made[i] = b
  end
  self.y = self.y + 2 + WF.BTN_H + 2
  return made
end

-- UI scale of the whole window (0.6 - 1.6, default 1)
function WF:GetUIScale()
  local s = self.db and self.db.scale
  if type(s) ~= "number" or s < 0.6 or s > 1.6 then return 1 end
  return s
end

-- rescales the window and keeps its top-left corner where it is on screen
function WF:SetUIScale(s)
  if s < 0.6 then s = 0.6 end
  if s > 1.6 then s = 1.6 end
  s = math.floor(s * 20 + 0.5) / 20
  local f = self.main
  self.db.scale = s
  if not f then return end
  local old = f:GetScale()
  if old == s then return end
  local l, t = f:GetLeft(), f:GetTop()
  f:SetScale(s)
  if l and t then
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l * old / s, t * old / s)
    SavePosition(f, "main")
  end
end

-- slider; the label shows the live value, the change is applied on release
-- (rescaling the window under the cursor mid-drag would make it jump)
function Section:ScaleSlider()
  local label = self:Label("")
  local reset = WF:CreateButton(self.frame, "Reset", 56, 20)
  reset:SetPoint("TOPRIGHT", self.frame, "TOPRIGHT", -INSET, -(self.y + 2))

  local name = OptName("Slider")
  local sl = CreateFrame("Slider", name, self.frame, "OptionsSliderTemplate")
  sl:SetWidth(96)
  sl:SetHeight(16)
  sl:SetPoint("RIGHT", reset, "LEFT", -8, 0)
  sl:SetMinMaxValues(0.6, 1.6)
  sl:SetValueStep(0.05)
  getglobal(name .. "Low"):SetText("")
  getglobal(name .. "High"):SetText("")
  getglobal(name .. "Text"):SetText("")
  local function Show(v) label:SetText("UI scale: " .. math.floor(v * 100 + 0.5) .. "%") end
  sl:SetValue(WF:GetUIScale())
  Show(WF:GetUIScale())
  sl:SetScript("OnValueChanged", function() Show(this:GetValue()) end)
  sl:SetScript("OnMouseUp", function() WF:SetUIScale(this:GetValue()) end)
  reset:SetScript("OnClick", function()
    sl:SetValue(1)
    WF:SetUIScale(1)
  end)
  WF:SetTooltip(sl, "60% to 160%. Drag, then release to resize the whole window")
  self.y = self.y + OPT_ROW_H
end

-- shows the saved state in every check box, and greys out the ones that do
-- nothing at the moment
function WF:RefreshOptions()
  if not self.optChecks then return end
  for i = 1, table.getn(self.optChecks) do
    local cb = self.optChecks[i]
    if cb.get() then cb:SetChecked(1) else cb:SetChecked(nil) end
    local on = not cb.usable or cb.usable()
    if on then cb:Enable() else cb:Disable() end
    cb:SetAlpha(on and 1 or 0.4)
    if cb.label then cb.label:SetAlpha(on and 1 or 0.4) end
  end
end

-- shows one options tab (page)
function WF:SelectOptionsTab(index)
  local tabs = self.optTabs
  local sel = tabs and tabs[index]
  if not sel then return end

  for i = 1, table.getn(tabs) do
    if i == index then
      tabs[i].page:Show()
      tabs[i].btn:LockHighlight()
    else
      tabs[i].page:Hide()
      tabs[i].btn:UnlockHighlight()
    end
  end

  self.db.optTab = sel.name
end

-- General page: the window (/wf show, hide, help) and the module switches
-- (/wf enable <module> | /wf disable <module>)
local function BuildGeneral(page, y)
  local s = WF:AddSection(page, y, "Window")
  s:ScaleSlider()
  s:Check("Lock position", "The window and the Soulstone reminder can't be dragged",
    function() return WF.db.locked == true end,
    function(on) WF.db.locked = on end)
  s:Check("Hide on login", "Start with the window hidden. /wf opens it",
    function() return WF.db.hideOnLogin == true end,
    function(on) WF.db.hideOnLogin = on end)
  s:Buttons({
    { "Hide window", function() WF:SetMainShown(false) end, "Reopen it with /wf" },
    { "List commands", function() WF:PrintHelp() end, "Print the /wf commands in chat" },
  })
  y = s:Close()

  s = WF:AddSection(page, y, "In combat")
  s:Check("Collapse to the header", "Only the module buttons and status icons stay visible in combat",
    function() return WF.db.combatCollapse ~= false end,
    function(on)
      WF.db.combatCollapse = on
      WF:RefreshCombat()
    end,
    function() return WF.db.combatHide ~= true end)
  s:Check("Hide completely", "The window comes back when combat ends",
    function() return WF.db.combatHide == true end,
    function(on)
      WF.db.combatHide = on
      WF:RefreshCombat()
    end)
  y = s:Close()

  s = WF:AddSection(page, y, "Modules")
  for i = 1, table.getn(WF.order) do
    local mod = WF.modules[WF.order[i]]
    s:Check(mod.title, nil,
      function() return mod.db.enabled end,
      function(on)
        mod.db.enabled = on
        WF:Refresh()
      end)
  end
  return s:Close()
end

-- Chat page: one grid with every chat announcement (a row for each event,
-- a column for each place it is said), and one editor for all the messages.
-- The rows come from the modules: see M:OptionsAnnounce in the file header.
local ANNOUNCE_COLS = {
  { key = "say",     label = "Say",     tip = "Say it in /say" },
  { key = "raid",    label = "Raid",    tip = "Say it in /raid, or in /party without a raid" },
  { key = "whisper", label = "Whisper", tip = "Whisper it to the target" },
  { key = "cd",      label = "CD",      tip = "When you try it on cooldown: tell the raid or party how long it still takes" },
}
local ANNOUNCE_COL_W = 44

local function BuildAnnounce(page, y, rows)
  local s = WF:AddSection(page, y, "Announce in chat")
  local nCols = table.getn(ANNOUNCE_COLS)
  -- pixels from the section's right edge to the middle of column c
  local function Middle(c) return INSET + (nCols - c + 0.5) * ANNOUNCE_COL_W end

  for c = 1, nCols do
    local fs = s.frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    fs:SetPoint("CENTER", s.frame, "TOPRIGHT", -Middle(c), -(s.y + 8))
    fs:SetText(ANNOUNCE_COLS[c].label)
  end
  s.y = s.y + 16

  local lines = {}
  for i = 1, table.getn(rows) do
    local row = rows[i]
    s:Label(row.label)
    for c = 1, nCols do
      local col = ANNOUNCE_COLS[c]
      local key = row[col.key]   -- the setting behind this cell, on by default
      if key then
        s:CheckBox(Middle(c) - 12, row.label .. "\n" .. col.tip,
          function() return row.mod.db[key] ~= false end,
          function(on) row.mod.db[key] = on end)
      else
        local dash = s.frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
        dash:SetPoint("CENTER", s.frame, "TOPRIGHT", -Middle(c), -(s.y + OPT_ROW_H / 2))
        dash:SetText("-")
      end
    end
    s.y = s.y + OPT_ROW_H
    for k = 1, table.getn(row.lines) do
      row.lines[k].mod = row.mod
      table.insert(lines, row.lines[k])
    end
  end
  y = s:Close()

  -- the message editor: pick a message, edit it, see the result
  s = WF:AddSection(page, y, "Messages")
  local current
  local picks = {}
  local box, help, preview, buttons

  local function Preview()
    local text = box:GetText()
    if not text or text == "" then text = current.default end
    preview:SetText("|cffffd100Preview:|r " .. current.fill(text))
  end

  local function Pick(i)
    current = lines[i]
    for k = 1, table.getn(picks) do
      if k == i then picks[k]:LockHighlight() else picks[k]:UnlockHighlight() end
    end
    box:ClearFocus()
    box:SetText(current.mod.db[current.key] or current.default)
    box:SetCursorPosition(0)
    help:SetText(current.help)
    if current.whisper then buttons[2]:Disable() else buttons[2]:Enable() end
    Preview()
  end

  -- two message buttons in each row
  for i = 1, table.getn(lines), 2 do
    local pair = {}
    for k = i, math.min(i + 1, table.getn(lines)) do
      local index = k
      table.insert(pair, { lines[k].label, function() Pick(index) end })
    end
    local made = s:Buttons(pair)
    for k = 1, table.getn(made) do table.insert(picks, made[k]) end
  end

  box = s:Edit()
  box:SetMaxLetters(200)
  -- saved as you type; the default itself is not stored
  box:SetScript("OnTextChanged", function()
    local text = this:GetText()
    if text == current.default then text = nil end
    current.mod.db[current.key] = text
    Preview()
  end)
  help = s:Text("", 2)
  preview = s:Text("", 3)
  preview:SetTextColor(1, 1, 1)
  buttons = s:Buttons({
    { "Reset", function()
      box:SetText(current.default)
      box:ClearFocus()
    end, "Go back to the default message" },
    { "Test in /say", function()
      local text = box:GetText()
      if text and text ~= "" then SendChatMessage(current.fill(text), "SAY") end
    end, "Say the preview out loud" },
  })
  Pick(1)
  return s:Close()
end

function WF:BuildOptions()
  if self.optionsMod then return end

  local f = CreateFrame("Frame", "WarlockFamiliarOptionsFrame", self.main)
  f:SetWidth(MAIN_W)
  f:SetPoint("TOPLEFT", self.main, "TOPLEFT", 0, -headerH)
  f:Hide()

  self.optionsMod = { key = "options", title = "Options", running = true, frame = f }
  self.optChecks = {}
  self.optTabs = {}

  -- one tab = one page; build(page, y) fills the page and returns the new y
  local tallest = 0
  local function AddTab(name, build)
    local page = CreateFrame("Frame", nil, f)
    page:SetWidth(MAIN_W)
    page:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -OPT_TAB_H)
    local h = build(page, 0) - SECTION_GAP + WF.PAD
    if h > tallest then tallest = h end
    page:Hide()

    local index = table.getn(WF.optTabs) + 1
    local btn = WF:CreateButton(f, name, 60, WF.BTN_H)
    if btn.SetTextFontObject then   -- the small font: five names fit in one row
      btn:SetTextFontObject(GameFontNormalSmall)
      btn:SetHighlightFontObject(GameFontHighlightSmall)
    end
    btn:SetScript("OnClick", function() WF:SelectOptionsTab(index) end)
    table.insert(WF.optTabs, { name = name, page = page, btn = btn })
  end

  AddTab("General", BuildGeneral)

  local rows, alerts = {}, {}
  for i = 1, table.getn(self.order) do
    local mod = self.modules[self.order[i]]
    if mod.OptionsAlerts then table.insert(alerts, mod) end
    if mod.OptionsBuild then
      AddTab(mod.short or mod.title, function(page, y) return mod:OptionsBuild(page, y) end)
    end
    if mod.OptionsAnnounce then
      local list = mod:OptionsAnnounce()
      for k = 1, table.getn(list) do
        list[k].mod = mod
        table.insert(rows, list[k])
      end
    end
  end
  if table.getn(alerts) > 0 then
    AddTab("Alerts", function(page, y)
      for i = 1, table.getn(alerts) do y = alerts[i]:OptionsAlerts(page, y) end
      return y
    end)
  end
  if table.getn(rows) > 0 then
    AddTab("Chat", function(page, y) return BuildAnnounce(page, y, rows) end)
  end

  -- lay the tab buttons out in one row
  local n = table.getn(self.optTabs)
  for i = 1, n do
    local btn = self.optTabs[i].btn
    local x, w = self:Column(i, n)
    btn:SetWidth(w)
    btn:SetPoint("TOPLEFT", f, "TOPLEFT", x, -self.TOP)
    self.optTabs[i].page:SetHeight(tallest)
  end
  f:SetHeight(OPT_TAB_H + tallest)

  -- open on the tab you used last
  local want = 1
  for i = 1, n do
    if self.optTabs[i].name == self.db.optTab then want = i end
  end
  self:SelectOptionsTab(want)
end

-- opens the options panel in the window (expanding the window if needed)
function WF:ShowOptions()
  if not self.main then return end
  self:BuildOptions()
  local opt = self.optionsMod

  if self.activeMod ~= opt then
    self.prevMod = self.activeMod
    self.optReturnCollapsed = self.db.collapsed and true or nil   -- recollapse when options close
  end
  if self.db.collapsed then
    self.db.collapsed = false
    self:UpdateCollapseButton()
  end
  self:RefreshOptions()
  self:SelectModule(opt)
end

-- cog button: shows the options in the window; click again to go back
function WF:ToggleOptions()
  if not self.main then return end
  self:BuildOptions()
  local opt = self.optionsMod

  if self.activeMod == opt and not self:IsCollapsed() then
    local back = self.prevMod
    if not (back and back.running and back.frame) then
      back = nil
      for i = 1, table.getn(self.order) do
        local m = self.modules[self.order[i]]
        if not back and m.running and m.frame then back = m end
      end
    end
    local recollapse = self.optReturnCollapsed
    if back then self:SelectModule(back) end
    if recollapse then self:SetCollapsed(true) end
    return
  end

  self:ShowOptions()
end

-- The window is shown unless the user has closed it, or it is hidden by the
-- "hide in combat" option.
function WF:ApplyMainVisibility()
  local main = self.main
  if not main then return end
  if self.db.mainShown ~= false and not self:CombatHidden() then
    main:Show()
  else
    main:Hide()
  end
end

function WF:SetMainShown(show)
  if not self.main then return end
  self.db.mainShown = show
  self:ApplyMainVisibility()
  if show and self:CombatHidden() then
    self:Print("The window is hidden during combat and will return when it ends.")
  end
end

-- select the module and open the window
function WF:ShowModule(mod)
  if not self.main then return end
  if self.db.collapsed then
    self.db.collapsed = false
    self:UpdateCollapseButton()
  end
  self:SelectModule(mod)
  self:SetMainShown(true)
end

-- /wf <module>: open it, or close the window if it is already the one shown
function WF:ToggleModule(mod)
  if not self.main then return end
  if self.db.mainShown ~= false and self.activeMod == mod and not self.db.collapsed then
    self:SetMainShown(false)
  else
    self:ShowModule(mod)
  end
end

-- rebuilds the module buttons, keeps a valid module selected
function WF:UpdateMain()
  local main = self.main
  if not main then return end

  local running = {}
  for i = 1, table.getn(self.order) do
    local mod = self.modules[self.order[i]]
    local btn = main.tabs[mod.key]
    if not btn then
      btn = self:CreateButton(main, mod.short or mod.title, 80, self.BTN_H)
      btn:SetScript("OnClick", function()
        -- in combat the window stays collapsed: only switch the selection
        if WF:CombatLocked() then
          WF:SelectModule(mod)
          return
        end
        -- clicking the module that is already showing collapses the window
        if WF.activeMod == mod and not WF.db.collapsed then
          WF:SetCollapsed(true)
          return
        end
        -- otherwise expand if needed and show this module
        if WF.db.collapsed then
          WF.db.collapsed = false
          WF:UpdateCollapseButton()
        end
        WF:SelectModule(mod)
      end)
      main.tabs[mod.key] = btn
    end
    if mod.running and mod.frame then
      table.insert(running, mod)
    else
      btn:Hide()
    end
  end

  local n = table.getn(running)
  if n == 0 then
    self.activeMod = nil
    main:Hide()
    return
  end

  -- lay the buttons out in one row at the top of the window, to the left
  -- of the collapse/close buttons
  for i = 1, n do
    local btn = main.tabs[running[i].key]
    local x, w = self:Column(i, n, MAIN_W - self.PAD - 60)   -- 60: collapse and close
    btn:SetWidth(w)
    btn:ClearAllPoints()
    btn:SetPoint("TOPLEFT", main, "TOPLEFT", x, -10)
    btn:Show()
  end

  -- keep a running module selected: current, else last used, else first
  local active = self.activeMod
  if not (active and active.running and active.frame) then
    active = nil
    local saved = self.db.active and self.modules[self.db.active]
    if saved and saved.running and saved.frame then active = saved end
    if not active then active = running[1] end
  end
  self:SelectModule(active)

  self:ApplyMainVisibility()
end

----------------------------------------------------------------------
-- event frame / update frame
----------------------------------------------------------------------
local ev = CreateFrame("Frame", "WarlockFamiliarEvents")
ev:RegisterEvent("VARIABLES_LOADED")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("PLAYER_LEVEL_UP")

local updater = CreateFrame("Frame", "WarlockFamiliarUpdater")
updater:Hide()

local function RefEvent(name)
  evRef[name] = (evRef[name] or 0) + 1
  if evRef[name] == 1 then ev:RegisterEvent(name) end
end

local function UnrefEvent(name)
  local c = evRef[name]
  if not c then return end
  c = c - 1
  if c <= 0 then
    evRef[name] = nil
    ev:UnregisterEvent(name)
  else
    evRef[name] = c
  end
end

ev:SetScript("OnEvent", function()
  local e, a1, a2, a3 = event, arg1, arg2, arg3

  if e == "VARIABLES_LOADED" then
    WF:InitDB()
    WF.loaded = true
    WF:Refresh()
  elseif e == "PLAYER_ENTERING_WORLD" then
    WF:Refresh()
  elseif e == "PLAYER_LEVEL_UP" then
    WF:Refresh(a1) -- a1 = new level
  elseif e == "SPELLS_CHANGED" or e == "LEARNED_SPELL_IN_TAB" then
    WF:InvalidateSpells()
  elseif e == "PLAYER_REGEN_DISABLED" then
    -- entered combat: collapse the window to the module bar + status icons
    WF.inCombat = true
    WF:RefreshCombat()
  elseif e == "PLAYER_REGEN_ENABLED" then
    -- left combat: restore the window to the state the user left it in
    WF.inCombat = false
    WF.exemptUntil = nil
    WF:RefreshCombat()
  end

  for i = 1, table.getn(WF.order) do
    local mod = WF.modules[WF.order[i]]
    if mod.running and mod.eventSet[e] and mod.OnEvent then
      mod:OnEvent(e, a1, a2, a3)
    end
  end
end)

local UI_INTERVAL = 0.2   -- seconds: five UI updates a second

updater:SetScript("OnUpdate", function()
  local elapsed = arg1

  -- a combat exemption ran out? if combat is still on, collapse now
  WF.tickAcc = (WF.tickAcc or 0) + elapsed
  if WF.tickAcc >= UI_INTERVAL then
    WF.tickAcc = 0
    if WF.exemptUntil and GetTime() >= WF.exemptUntil then
      WF.exemptUntil = nil
      if WF.inCombat then WF:RefreshCombat() end
    end
  end

  for i = 1, table.getn(WF.order) do
    local mod = WF.modules[WF.order[i]]
    if mod.running and mod.OnUpdate then
      mod.acc = (mod.acc or 0) + elapsed
      local interval = mod.interval or UI_INTERVAL
      if interval < UI_INTERVAL then interval = UI_INTERVAL end
      if mod.acc >= interval then
        -- keep the remainder, so the rate does not drop below the interval;
        -- after a long frame, missed updates are skipped, not replayed
        mod.acc = math.mod(mod.acc, interval)
        mod:OnUpdate()
      end
    end
  end
end)

----------------------------------------------------------------------
-- module registry / lifecycle
----------------------------------------------------------------------
function WF:RegisterModule(key, mod)
  mod.key = key
  mod.events = mod.events or {}
  mod.eventSet = {}
  for i = 1, table.getn(mod.events) do
    mod.eventSet[mod.events[i]] = true
  end
  mod.running = false
  self.modules[key] = mod
  table.insert(self.order, key)
  return mod
end

function WF:InitDB()
  if not WarlockFamiliarDB then WarlockFamiliarDB = {} end
  local db = WarlockFamiliarDB
  if not db.mod then db.mod = {} end
  if not db.pos then db.pos = {} end
  self.db = db

  for i = 1, table.getn(self.order) do
    local key = self.order[i]
    if not db.mod[key] then db.mod[key] = {} end
    if db.mod[key].enabled == nil then db.mod[key].enabled = true end
    self.modules[key].db = db.mod[key]
  end

  -- per-character data (cooldowns, last demon...): mod.cdb. Settings stay
  -- account-wide in mod.db.
  if not WarlockFamiliarCharDB then WarlockFamiliarCharDB = {} end
  local cdb = WarlockFamiliarCharDB
  if not cdb.mod then cdb.mod = {} end
  for i = 1, table.getn(self.order) do
    local key = self.order[i]
    if not cdb.mod[key] then cdb.mod[key] = {} end
    self.modules[key].cdb = cdb.mod[key]
  end
end

function WF:IsWarlock()
  local localized, token = UnitClass("player")
  return (token == "WARLOCK") or (localized == "Warlock")
end

function WF:StartModule(mod)
  if mod.running then return end
  if not mod.loaded then
    mod.loaded = true
    if mod.OnLoad then mod:OnLoad() end
  end
  mod.running = true
  mod.acc = 0
  for i = 1, table.getn(mod.events) do
    RefEvent(mod.events[i])
  end
  if mod.OnEnable then mod:OnEnable() end
end

function WF:StopModule(mod)
  if not mod.running then return end
  mod.running = false
  for i = 1, table.getn(mod.events) do
    UnrefEvent(mod.events[i])
  end
  if mod.OnDisable then mod:OnDisable() end
  if mod.frame then mod.frame:Hide() end
end

-- Re-evaluates what should be running. Non-warlocks: everything stays off,
-- the update frame is hidden and no game events are registered.
function WF:Refresh(newLevel)
  if not self.loaded then return end

  local active = self:IsWarlock()
  self.active = active

  if active then
    updater:Show()
    if not self.coreEvents then
      self.coreEvents = true
      RefEvent("SPELLS_CHANGED")
      RefEvent("LEARNED_SPELL_IN_TAB")
      RefEvent("PLAYER_REGEN_DISABLED")
      RefEvent("PLAYER_REGEN_ENABLED")
    end
    self.inCombat = (UnitAffectingCombat("player") ~= nil)
    if not self.main then self:BuildMain() end
  else
    updater:Hide()
    if self.coreEvents then
      self.coreEvents = false
      UnrefEvent("SPELLS_CHANGED")
      UnrefEvent("LEARNED_SPELL_IN_TAB")
      UnrefEvent("PLAYER_REGEN_DISABLED")
      UnrefEvent("PLAYER_REGEN_ENABLED")
    end
  end

  local level = newLevel or UnitLevel("player") or 0
  for i = 1, table.getn(self.order) do
    local mod = self.modules[self.order[i]]
    local should = active and mod.db.enabled and (level >= (mod.minLevel or 1))
    if should then self:StartModule(mod) else self:StopModule(mod) end
  end

  -- "hide the window on login" (once per session; closing it is remembered)
  if active and not self.loginHandled then
    self.loginHandled = true
    if self.db.hideOnLogin then self.db.mainShown = false end
  end

  self:UpdateMain()

  if active and not announced then
    announced = true
    self:Print("Loaded. Type /wf for the command list.")
  end
end

----------------------------------------------------------------------
-- slash commands
----------------------------------------------------------------------
function WF:ModuleStatus(mod)
  if not mod.db.enabled then return "|cff999999disabled|r" end
  if mod.running then return "|cff40ff40enabled|r" end
  return "|cffffd100locked (needs level " .. (mod.minLevel or 1) .. ")|r"
end

function WF:PrintHelp()
  self:Print("Modules (/wf <module> opens it in the main window):")
  for i = 1, table.getn(self.order) do
    local mod = self.modules[self.order[i]]
    DEFAULT_CHAT_FRAME:AddMessage("  |cffffffff" .. mod.key .. "|r - " .. mod.title .. " [" .. self:ModuleStatus(mod) .. "]")
  end
  DEFAULT_CHAT_FRAME:AddMessage("  /wf   - show the window and open the options")
  DEFAULT_CHAT_FRAME:AddMessage("  /wf show | hide | toggle   - the main window")
  DEFAULT_CHAT_FRAME:AddMessage("  /wf <module> [show | hide]   - open or hide a module (more commands: see the module)")
  DEFAULT_CHAT_FRAME:AddMessage("  /wf enable | disable <module>   - turn a module on or off")
end

function WF:RunModuleCommand(key, args)
  local mod = self.modules[key]
  if not self.loaded or not mod then return end

  if not mod.running then
    self:Print(mod.title .. " is not active (disabled, not a Warlock, or below level " .. (mod.minLevel or 1) .. ").")
    return
  end

  args = args or ""
  local lower = string.lower(args)
  if lower == "" or lower == "toggle" then
    self:ToggleModule(mod)
  elseif lower == "show" then
    self:ShowModule(mod)
  elseif lower == "hide" then
    if self.activeMod == mod then self:SetMainShown(false) end
  elseif mod.OnSlash then
    mod:OnSlash(args)
  else
    self:Print(mod.title .. " has no extra commands.")
  end
end

function WF:HandleSlash(msg)
  if not self.loaded then return end
  local _, _, cmd, rest = string.find(msg or "", "^%s*(%S+)%s*(.*)$")

  if not self.active then
    self:Print("WarlockFamiliar only runs on Warlock characters.")
    return
  end

  if not cmd then
    -- just "/wf": unhide the window and open the options
    self:SetMainShown(true)
    self:ShowOptions()
    return
  end
  cmd = string.lower(cmd)

  if cmd == "help" or cmd == "status" then
    self:PrintHelp()
  elseif cmd == "show" then
    self:SetMainShown(true)
  elseif cmd == "hide" then
    self:SetMainShown(false)
  elseif cmd == "toggle" then
    if self.main and self.db.mainShown ~= false then
      self:SetMainShown(false)
    else
      self:SetMainShown(true)
    end
  elseif cmd == "enable" or cmd == "disable" then
    local key = string.lower(rest or "")
    local mod = self.modules[key]
    if not mod then
      self:Print("Unknown module '" .. key .. "'. Use: " .. table.concat(self.order, ", ") .. ".")
      return
    end
    mod.db.enabled = (cmd == "enable")
    self:Refresh()
    self:Print(mod.title .. " " .. self:ModuleStatus(mod) .. ".")
  elseif self.modules[cmd] then
    self:RunModuleCommand(cmd, rest)
  else
    self:PrintHelp()
  end
end

SLASH_WARLOCKFAMILIAR1 = "/wf"
SLASH_WARLOCKFAMILIAR2 = "/warlockfamiliar"
SlashCmdList["WARLOCKFAMILIAR"] = function(msg)
  WF:HandleSlash(msg)
end
