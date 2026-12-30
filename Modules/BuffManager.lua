--[[
  Buff Manager
  Lines are split into two lists: the main list (always visible) and the
  extras (hidden behind the "Show extras" button at the bottom of the
  window). By default Demon Armor, Healthstone and Soulstone are in the main
  list and everything else is in the extras.

  SHIFT-CLICK any line (icon or text) to move it between the main list and
  the extras. The choice is saved.

  Clicking an icon:
    * Healthstone  - left-click uses it (if you have one off cooldown),
                     otherwise creates one. Right-click casts Ritual of Souls.
    * Soulstone    - a drop-down on the line picks a group member. With a
                     stone in your bags, left-click and right-click both use
                     it on that player. If you have none, left-click creates
                     one. There is no way to soulstone yourself from this
                     addon. While the Soulstone is on cooldown, a click also
                     tells your raid or party the minutes left and the server
                     time.
    * Spellstone / Firestone - creates one if missing
    * Voidstone / Felstone   - uses the item from your bags (left-click or
                     right-click); if you have none, left-click creates one
    * buffs        - casts the buff on yourself if it is missing
  Clicking the TEXT of a line does exactly the same as clicking its icon
  (left-click, right-click and shift-click).

  (Ritual of Summoning announcements now live in the Summon Manager.)

  When you start casting Ritual of Souls, the addon says a line in /say and /raid
  (default: asking people to click the portal for healthstones). The line, and
  turning it off, are in the Options panel.

  Trying to cast Ritual of Souls while it is on cooldown (from this addon, an
  action bar, a macro or the spellbook) tells your raid or party how long it
  still takes, at most once every five seconds.

  Right-clicking the Unending Breath or Detect Invisibility icon casts that
  buff on the next in-range raid/party member who does not have it yet. Keep
  right-clicking to work through the group. A click during the global cooldown
  or another cast does nothing, and a member whose cast failed stays next in
  line (out of sight or out of range: they are retried a few seconds later, so
  they do not hold up the rest). When every online, living member
  has both buffs, "RAID BUFFED" is printed in your chat window.

  The Rebuff icon in the header (between Healthstone and Soul Shards, also
  visible when the window is collapsed) puts everything back after a death.
  Every press does the next missing step (each step can be turned off in the
  Options panel). The tooltip names that step, and the
  icon goes dark when there is nothing left to do:
    1. Demon Armor
    2. create the stone shown in the header, unless one is in your bags
    3. use that stone
    4. summon your last demon
    5. Demonic Sacrifice, if you have learned it
  A press during a cast or the global cooldown does nothing. For an action bar,
  put /wf buffs rebuff in a macro.

  /wf buffs                  toggle window
  /wf buffs rebuff           the same as clicking the Rebuff icon
  /wf buffs more             show/hide the extras (same as the button)
  /wf buffs item <name>      also track any bag item whose name contains <name>
                             (e.g. /wf buffs item voidstone)
  /wf buffs buff <name>      also track any buff by its exact name
  /wf buffs remove <name>    stop tracking a custom item/buff
  /wf buffs list             list custom entries
]]

local WF = WarlockFamiliar

local GREEN  = "|cff40ff40"
local RED    = "|cffff4040"
local YELLOW = "|cffffd100"
local GRAY   = "|cff999999"
local BLUE   = "|cff5080ff"   -- "No mana" (same blue as the Pet Manager)

local UNKNOWN_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
local MAXROWS = 18
local ROWH = 20
local ICONSIZE = 16
local BUTTON_SPACE = 28 -- (button height plus a 6 pixel gap) extra window height when the extras button is shown

-- Self buffs. Spell lists are ordered best-first (used for the click cast).
-- The first entry (Demon Armor) is one of the three always-visible lines;
-- the rest are "extras".
local BUFFS = {
  { label = "Demon Armor", recast = true,
    buffs  = { "Demon Armor", "Demon Skin" },
    spells = { "Demon Armor", "Demon Skin" } },
  { label = "Unending Breath", optional = true, raid = true, key = "breath",
    buffs  = { "Unending Breath" },
    spells = { "Unending Breath" } },
  { label = "Detect Invisibility", optional = true, raid = true, key = "detect",
    buffs  = { "Detect Greater Invisibility", "Detect Invisibility", "Detect Lesser Invisibility" },
    spells = { "Detect Greater Invisibility", "Detect Invisibility", "Detect Lesser Invisibility" } },
  { label = "Sacrifice", optional = true,
    buffs  = { "Sacrifice" },
    spells = { "Sacrifice" } },
  { label = "Shadow Ward", optional = true,
    buffs  = { "Shadow Ward" },
    spells = { "Shadow Ward" } },
}

-- Warlock stones. match = lowercase text found in the item name.
-- use         = clicking the icon uses the stone from your bags
-- soul        = use on the group member picked in the drop-down
-- rightSpell  = spell cast on right-click (if known)
-- (Soulstone: never used on yourself; there is no self-soulstone option.)
-- Healthstone (1) and Soulstone (2) start in the main list; the rest in the extras.
local STONES = {
  { label = "Healthstone", match = "healthstone", create = "Create Healthstone",
    use = true, rightSpell = "Ritual of Souls" },
  { label = "Soulstone",   match = "soulstone",   create = "Create Soulstone",
    use = true, soul = true, trackCd = true, buffs = { "Soulstone Resurrection" },
    -- exact item names (lowercase), best rank first; avoids matching
    -- unrelated items that merely contain the word "soulstone"
    names = { "major soulstone", "greater soulstone", "soulstone",
              "lesser soulstone", "minor soulstone" } },
  { label = "Spellstone",  match = "spellstone",  create = "Create Spellstone" },
  { label = "Firestone",   match = "firestone",   create = "Create Firestone" },
  -- splitClick = the buff is tracked while clicks stay available: a click uses
  --              the item, or creates one when there is none in your bags
  -- plainUse   = use the item with no self-cast flag (it may need a target)
  { label = "Voidstone",   match = "voidstone",   create = "Create Voidstone",
    splitClick = true, plainUse = true, buffs = { "Voidstone" } },
  { label = "Felstone",    match = "felstone",    create = "Create Felstone",
    splitClick = true, plainUse = true, buffs = { "Felstone" } },
}

-- Ritual of Souls announcement (in /say and /raid when the cast starts)
local ROS_SPELL = "Ritual of Souls"
local ROS_DEFAULT_LINE = "Ritual of Souls! Click the portal for free healthstones!"

-- Soulstone announcement: /say and /raid (or /party) when a Soulstone has been
-- used on a player. In the message  %t  is the target's name,  %m  the minutes
-- until the next Soulstone is available,  %s  the SERVER time now and  %r  the
-- SERVER time the Soulstone is ready again.
local SS_CAST = "Soulstone Resurrection"   -- name of the spell the stone casts
local SS_COOLDOWN_MIN = 30
local SS_DEFAULT_LINE = "Soulstone on %t. Next Soulstone in %m min. Server time: %s."
-- the default before %m existed; the options panel may have saved it
local SS_OLD_DEFAULT = "Soulstone on %t at %s server time. Ready again at %r."

-- server time (GetGameTime) plus `addMin` minutes, as "HH:MM"
local function ServerTimeText(addMin)
  local h, m = GetGameTime()
  local total = (h * 60 + m + (addMin or 0))
  total = math.mod(total, 1440)
  return string.format("%02d:%02d", math.floor(total / 60), math.mod(total, 60))
end

-- fills in %t (target), %m (minutes left), %s (server time now) and %r (server
-- time ready again)
local function FillSoulText(line, name, minutes)
  local now = ServerTimeText(0)
  local ready = ServerTimeText(minutes)
  line = string.gsub(line, "%%t", function() return name end)
  line = string.gsub(line, "%%m", function() return tostring(minutes) end)
  line = string.gsub(line, "%%s", function() return now end)
  line = string.gsub(line, "%%r", function() return ready end)
  return line
end

-- the lines for a click while the cooldown is still running
local SS_CD_DEFAULT_LINE = "Next Soulstone in %m min. Server time: %s."
local ROS_CD_DEFAULT_LINE = "Ritual of Souls is on cooldown: %l left."

-- fills in %l (time left), %m (minutes left), %s (server time) and %r (server
-- time it is ready); `left` is in seconds
local function FillCooldown(line, default, left)
  if not line or line == "" then line = default end
  local minutes = math.ceil(left / 60)
  local now, ready = ServerTimeText(0), ServerTimeText(minutes)
  line = string.gsub(line, "%%l", function() return WF.FormatTime(left) end)
  line = string.gsub(line, "%%m", function() return tostring(minutes) end)
  line = string.gsub(line, "%%s", function() return now end)
  line = string.gsub(line, "%%r", function() return ready end)
  return line
end

local M = WF:RegisterModule("buffs", {
  title = "Buff Manager",
  short = "Buffs",
  minLevel = 1,
  interval = 0.2,
  events = { "BAG_UPDATE", "BAG_UPDATE_COOLDOWN", "UNIT_INVENTORY_CHANGED",
             "PLAYER_AURAS_CHANGED", "SPELLCAST_START", "SPELLCAST_CHANNEL_START",
             "SPELLCAST_STOP", "SPELLCAST_FAILED", "SPELLCAST_INTERRUPTED",
             "SPELLCAST_DELAYED", "UI_ERROR_MESSAGE",
             "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" },
})

M.rows = {}

----------------------------------------------------------------------
-- scanning
----------------------------------------------------------------------
-- returns table: lowercase buff name -> { left = seconds (0 if none), tex = icon }
function M:ScanBuffs()
  local found = {}
  if not self.tip then return found end
  local superwow = WF.HasSuperWoW() and GetPlayerBuffID ~= nil
  for i = 0, 63 do
    local idx = GetPlayerBuff(i, "HELPFUL")
    if not idx or idx < 0 then break end
    local name
    if superwow then
      -- SuperWoW: the aura id gives the name directly, no tooltip needed
      local id = GetPlayerBuffID(idx)
      if id and id > 0 then name = SpellInfo(id) end
    end
    if not name then
      self.tip:SetOwner(WorldFrame, "ANCHOR_NONE")
      self.tip:SetPlayerBuff(idx)
      local fs = getglobal("WarlockFamiliarBuffTipTextLeft1")
      name = fs and fs:GetText()
    end
    if name then
      local left = GetPlayerBuffTimeLeft(idx) or 0
      found[string.lower(name)] = {
        left = left,
        endsAt = left > 0 and GetTime() + left or nil,   -- nil: no duration
        tex = GetPlayerBuffTexture(idx)
      }
    end
  end
  return found
end

-- d.names (exact lowercase item names) wins over d.match (substring)
local function ItemMatches(d, lname)
  if d.names then
    for k = 1, table.getn(d.names) do
      if lname == d.names[k] then return true end
    end
    return false
  end
  return string.find(lname, d.match, 1, true) ~= nil
end

-- defs: array of { match = lowercase text } or { names = {...} }.
-- returns array of { count, cd, tex }
function M:ScanItems(defs)
  local res = {}
  local n = table.getn(defs)
  for i = 1, n do res[i] = { count = 0, cd = 0, slots = 0 } end

  WF:ForEachBagItem(function(bag, slot, link, count)
    local name = WF.ItemNameFromLink(link)
    if name then
      local lname = string.lower(name)
      for i = 1, n do
        if ItemMatches(defs[i], lname) then
          local r = res[i]
          r.count = r.count + count
          r.slots = r.slots + 1
          if not r.tex then
            r.tex = GetContainerItemInfo(bag, slot)
          end
          if r.cd == 0 then
            local start, dur = GetContainerItemCooldown(bag, slot)
            -- 1.5 seconds or less is the global cooldown, not the item's own
            if start and start > 0 and dur and dur > 1.5 then
              local left = start + dur - GetTime()
              if left > 0 then
                r.cd = left
                r.cdEnd = GetTime() + left   -- absolute, so timers stay exact between scans
              end
            end
          end
        end
      end
    end
  end)

  return res
end

-- Ranks of the Create spells ("Create Healthstone (Major)") are part of the
-- NAME and the spellbook order is not reliable, so the rank is scored from
-- the name: Minor < Lesser < (no suffix) < Greater < Major.
local RANK_ORDER = { minor = 1, lesser = 2, greater = 4, major = 5 }

local function RankScore(name)
  local _, _, tag = string.find(name, "%((%a+)%)%s*$")
  if tag then
    local s = RANK_ORDER[string.lower(tag)]
    if s then return s end
  end
  return 3
end

-- highest-ranked known spell whose name starts with prefix, or nil
local function BestSpell(prefix)
  local matches = WF:FindSpellsByPrefix(prefix)
  local best, bestScore
  for i = 1, table.getn(matches) do
    local score = RankScore(matches[i])
    if not bestScore or score >= bestScore then
      best = matches[i]
      bestScore = score
    end
  end
  return best
end

local function FirstKnownSpell(names)
  for i = 1, table.getn(names) do
    if WF:GetSpellIndex(names[i]) then return names[i] end
  end
  return nil
end

-- returns the first active buff entry ({ left, tex }) among names, or nil
local function FirstActiveBuff(names, active)
  for i = 1, table.getn(names) do
    local a = active[string.lower(names[i])]
    if a then return a end
  end
  return nil
end

local function SpellIcon(spellName)
  if not spellName then return nil end
  local idx = WF:GetSpellIndex(spellName)
  if idx then return GetSpellTexture(idx, BOOKTYPE_SPELL) end
  return nil
end

local function TimeSuffix(left)
  if left and left > 0 then return " " .. WF.FormatTime(left) end
  return ""
end

-- Finds the bag slot to use. With `names` (exact lowercase names, best
-- first) the best-ranked match wins; otherwise the first item whose name
-- contains `match`.
local function FindBagItem(match, names)
  local fb, fs, best
  WF:ForEachBagItem(function(bag, slot, link, count)
    local name = WF.ItemNameFromLink(link)
    if name then
      local lname = string.lower(name)
      if names then
        for k = 1, table.getn(names) do
          if lname == names[k] then
            if not best or k < best then
              best = k
              fb = bag
              fs = slot
            end
            break
          end
        end
      elseif not fb and string.find(lname, match, 1, true) then
        fb = bag
        fs = slot
      end
    end
  end)
  return fb, fs
end

----------------------------------------------------------------------
-- icon click actions
----------------------------------------------------------------------
-- Global cooldown guard: nothing the Buff Manager does is sent faster than the
-- GCD. A click is ignored while an earlier cast of ours is less than one GCD
-- old, or while the spell itself shows a global-cooldown sweep.
local GCD_SECS = 1.5
local lastCastAt = 0

local function OnGcd(spell)
  local now = GetTime()
  if now - lastCastAt < GCD_SECS then return true end
  local idx = spell and WF:GetSpellIndex(spell)
  if idx then
    local start, duration = GetSpellCooldown(idx, BOOKTYPE_SPELL)
    if start and start > 0 and duration and duration > 0
       and duration <= GCD_SECS + 0.1 and start + duration - now > 0 then
      return true
    end
  end
  return false
end

-- uses a bag item (the same guard applies)
local function UseBagItem(bag, slot, onSelf)
  lastCastAt = GetTime()
  UseContainerItem(bag, slot, onSelf)
end

-- CastSpellByName reads "(...)" in a name as a spell RANK, which breaks
-- ranked-by-name spells such as "Create Soulstone (Major)". Names with
-- parentheses are therefore cast by spellbook index instead.
local function CastKnown(name, onSelf)
  if not name then return end
  if OnGcd(name) then return end
  if string.find(name, "(", 1, true) then
    local idx = WF:GetSpellIndex(name)
    if idx then
      lastCastAt = GetTime()
      CastSpell(idx, BOOKTYPE_SPELL)
    else
      WF:Print("You have not learned " .. name .. ".")
    end
  else
    lastCastAt = GetTime()
    CastSpellByName(name, onSelf)
  end
end

----------------------------------------------------------------------
-- raid buffing: Unending Breath / Detect Invisibility on group members
----------------------------------------------------------------------
local RECENT_SECS = 6  -- don't re-target a member while our cast is landing
local FAIL_WAIT = 1.5  -- an error this soon after a group-buff cast is about that cast
local CHECK_DELAY = 4  -- seconds after a raid-buff cast before checking for "RAID BUFFED"

-- Casts `spell` on a specific unit without permanently changing your
-- target: target it, cast, answer a pending target cursor, restore target.
local function CastOnUnit(spell, unit)
  if OnGcd(spell) then return end
  -- SuperWoW: cast straight at the unit, your target is never touched
  if WF.HasSuperWoW() and not string.find(spell, "(", 1, true) then
    lastCastAt = GetTime()
    CastSpellByName(spell, unit)
    return
  end
  local hadTarget = UnitExists("target")
  local sameTarget = hadTarget and UnitIsUnit("target", unit)

  if not sameTarget then TargetUnit(unit) end
  CastKnown(spell)
  if SpellIsTargeting() then SpellTargetUnit(unit) end

  if not sameTarget then
    if hadTarget then TargetLastTarget() else ClearTarget() end
  end
end

local function GroupUnits()
  local units = {}
  if GetNumRaidMembers() > 0 then
    for i = 1, GetNumRaidMembers() do
      table.insert(units, "raid" .. i)
    end
  else
    table.insert(units, "player")
    for i = 1, GetNumPartyMembers() do
      table.insert(units, "party" .. i)
    end
  end
  return units
end

-- sorted names of the other players in your group (never yourself), and the
-- class token of each by name
local function GroupNames()
  local names, classes = {}, {}
  local units = GroupUnits()
  for i = 1, table.getn(units) do
    local u = units[i]
    if not UnitIsUnit(u, "player") then
      local n = UnitName(u)
      if n then
        table.insert(names, n)
        local _, class = UnitClass(u)
        classes[n] = class
      end
    end
  end
  table.sort(names)
  return names, classes
end

-- the unit id of a group member by name (never yourself), or nil
local function FindGroupUnit(name)
  local units = GroupUnits()
  for i = 1, table.getn(units) do
    local u = units[i]
    if not UnitIsUnit(u, "player") and UnitName(u) == name then return u end
  end
  return nil
end

local function PrintRaidBuffed()
  DEFAULT_CHAT_FRAME:AddMessage("|cff40ff40RAID BUFFED|r")
end

-- everything on a unit: set of lowercase buff names and set of icon paths
-- (names come from a hidden tooltip; icons are a fallback)
function M:ScanUnitBuffs(unit)
  local names, texs = {}, {}
  local superwow = WF.HasSuperWoW()
  for i = 1, 32 do
    local tex, _, id = UnitBuff(unit, i)   -- SuperWoW adds the aura id as 3rd value
    if not tex then break end
    texs[tex] = true
    local n
    if superwow and id and id > 0 then n = SpellInfo(id) end
    if not n then
      self.tip:SetOwner(WorldFrame, "ANCHOR_NONE")
      self.tip:SetUnitBuff(unit, i)
      local fs = getglobal("WarlockFamiliarBuffTipTextLeft1")
      n = fs and fs:GetText()
    end
    if n then names[string.lower(n)] = true end
  end
  return names, texs
end

-- one entry per group member:
-- { unit, name, valid (online and alive), inRange, has = { [key] = bool } }
function M:ScanRaid()
  -- icons of the spells you know, as a fallback way to recognise the buffs
  local icons = {}
  for i = 1, table.getn(BUFFS) do
    local b = BUFFS[i]
    if b.raid then
      icons[b.key] = {}
      for k = 1, table.getn(b.spells) do
        local tex = SpellIcon(b.spells[k])
        if tex then icons[b.key][tex] = true end
      end
    end
  end

  local out = {}
  local units = GroupUnits()
  for u = 1, table.getn(units) do
    local unit = units[u]
    if UnitExists(unit) then
      local e = { unit = unit, name = UnitName(unit), has = {} }
      e.valid = UnitIsConnected(unit) and not UnitIsDeadOrGhost(unit)
      e.inRange = UnitIsUnit(unit, "player")
                  or (UnitIsVisible(unit) and CheckInteractDistance(unit, 4))

      if e.valid then
        local names, texs = self:ScanUnitBuffs(unit)
        for i = 1, table.getn(BUFFS) do
          local b = BUFFS[i]
          if b.raid then
            local has = false
            for k = 1, table.getn(b.buffs) do
              if names[string.lower(b.buffs[k])] then has = true end
            end
            if not has then
              for tex, _ in pairs(icons[b.key]) do
                if texs[tex] then has = true end
              end
            end
            e.has[b.key] = has
          end
        end
      end

      table.insert(out, e)
    end
  end
  return out
end

-- true when every online, living group member has every raid buff
-- (offline and dead members are ignored since they can't be buffed)
function M:AllBuffed(members)
  if GetNumRaidMembers() == 0 and GetNumPartyMembers() == 0 then return false end
  local any = false
  for i = 1, table.getn(members) do
    local e = members[i]
    if e.valid then
      any = true
      for j = 1, table.getn(BUFFS) do
        local b = BUFFS[j]
        if b.raid and not e.has[b.key] then return false end
      end
    end
  end
  return any
end

-- errors about the member rather than about you: skip them for a few seconds
local function IsMemberError(msg)
  if not msg then return false end
  if msg == SPELL_FAILED_LINE_OF_SIGHT or msg == SPELL_FAILED_OUT_OF_RANGE
     or msg == SPELL_FAILED_AURA_BOUNCED then
    return true
  end
  local lower = string.lower(msg)
  return string.find(lower, "line of sight", 1, true) ~= nil
         or string.find(lower, "out of range", 1, true) ~= nil
         or string.find(lower, "more powerful spell", 1, true) ~= nil
end

-- The game refused a cast. If that was our group buff, the member was not
-- buffed: forget the cast, so the next click tries them again. `msg` is the
-- error text (nil from SPELLCAST_FAILED, which can come before or after it).
function M:RaidCastFailed(msg)
  local c = self.raidCast
  if not c then return end
  if GetTime() - c.t > FAIL_WAIT then
    self.raidCast = nil
    return
  end
  c.failed = true
  self.checkAt = nil
  lastCastAt = 0            -- nothing was cast, so our own GCD guard is off
  if msg and IsMemberError(msg) then
    self.recent[c.key] = c.t
  else
    self.recent[c.key] = nil
  end
  if msg then self.raidCast = nil end
end

-- Casts buff `b` on the first in-range group member who lacks it.
function M:BuffRaid(b)
  -- impossible to cast now (global cooldown, or another spell is being cast):
  -- ignore the click, so nobody is marked as buffed
  local known = FirstKnownSpell(b.spells)
  if OnGcd(known) then return end
  if self.castUntil and GetTime() < self.castUntil then return end
  if self:OutOfMana(known) then
    WF:Print("Not enough mana for " .. known .. ".")
    return
  end

  -- group scans read every member's buffs: at most once a second
  if not WF:Due(self, "tRaid", 1) then return end

  local castName = FirstKnownSpell(b.spells)
  if not castName then
    WF:Print("You have not learned " .. b.label .. ".")
    return
  end

  local members = self:ScanRaid()
  local now = GetTime()
  local lacking, outOfRange = 0, 0
  local target = nil

  for i = 1, table.getn(members) do
    local e = members[i]
    if e.valid and not e.has[b.key] then
      lacking = lacking + 1
      local last = self.recent[e.name .. ":" .. b.key]
      if last and (now - last) < RECENT_SECS then
        -- a cast on this member was just sent; wait for it to land
      elseif not e.inRange then
        outOfRange = outOfRange + 1
      elseif not target then
        target = e
      end
    end
  end

  if target then
    -- noted before the cast: the game can refuse it right inside the call
    local cast = { key = target.name .. ":" .. b.key, t = now }
    self.recent[cast.key] = now
    self.raidCast = cast
    CastOnUnit(castName, target.unit)
    if cast.failed then return end
    WF:Print(b.label .. " -> " .. target.name)
    self.checkAt = now + CHECK_DELAY
    return
  end

  if lacking == 0 then
    if self:AllBuffed(members) then
      PrintRaidBuffed()
    else
      WF:Print("Everyone has " .. b.label .. ".")
    end
  elseif outOfRange > 0 then
    if outOfRange == 1 then
      WF:Print("1 member still needs " .. b.label .. " but is out of range.")
    else
      WF:Print(outOfRange .. " members still need " .. b.label .. " but are out of range.")
    end
  else
    WF:Print("Waiting for the " .. b.label .. " casts to land.")
  end
end

-- btn is the clicked icon button (btn.action, btn.rightRaid, btn.rightSpell,
-- btn.rightAction, btn.key, btn.isTop); mouse is "LeftButton" or "RightButton"
function M:IconClick(btn, mouse)
  -- shift-click: move this line between the main list and the extras
  if IsShiftKeyDown() then
    if btn.key then self:TogglePin(btn.key, btn.isTop) end
    return
  end

  -- Soulstone on cooldown: a click says how long it still takes. A left-click
  -- without a stone in the bags still goes on to create one.
  if btn.key == "Soulstone" then
    local left = self:SoulstoneLeft()
    if left > 0 then self:AnnounceSoulstoneCooldown(left) end
  end

  if mouse == "RightButton" then
    if btn.rightRaid then
      -- Unending Breath / Detect Invisibility: buff the group
      self:BuffRaid(btn.rightRaid)
    elseif btn.rightSpell then
      -- Healthstone line: Ritual of Souls
      if btn.rightSpell == ROS_SPELL then
        self:CastRitual()
      else
        CastKnown(btn.rightSpell)
      end
    elseif btn.rightAction then
      -- Voidstone / Felstone: use the item
      self:RunAction(btn.rightAction)
    end
    return
  end

  self:RunAction(btn.action)
end

-- moves a line between the main list and the extras (saved in db.pin)
function M:TogglePin(key, isTop)
  self.db.pin[key] = not isTop
  self:Draw()   -- cache only: no scanning
end

function M:RunAction(action)
  if not action then return end

  if action.kind == "cast" then
    CastKnown(action.spell, 1)
  elseif action.kind == "use" then
    if OnGcd() then return end
    local bag, slot = FindBagItem(action.match, action.names)
    if not bag then
      WF:Print("Could not find that item in your bags.")
      return
    end

    if action.soul then
      -- use it on the player picked in the drop-down.
      -- Only group members other than yourself can ever be chosen.
      local name = M.cdb.soulTarget
      if not name or name == "" then
        WF:Print("Pick a player with the Soulstone arrow first.")
        return
      end
      local unit = FindGroupUnit(name)
      if not unit then
        WF:Print(name .. " is not in your group.")
      elseif not UnitIsConnected(unit) or UnitIsDeadOrGhost(unit) then
        WF:Print(name .. " must be online and alive to be soulstoned.")
      else
        local hadTarget = UnitExists("target")
        local sameTarget = hadTarget and UnitIsUnit("target", unit)
        if not sameTarget then TargetUnit(unit) end
        if UnitIsUnit("target", unit) and not UnitIsUnit("target", "player") then
          self.ssPending = { name = name, t = GetTime() }
          self.soulUsedAt = GetTime()
          UseBagItem(bag, slot)
        end
        -- answer / cancel a pending target cursor, never onto yourself
        if SpellIsTargeting() then
          if UnitIsUnit(unit, "player") then SpellStopTargeting() else SpellTargetUnit(unit) end
        end
        if not sameTarget then
          if hadTarget then TargetLastTarget() else ClearTarget() end
        end
      end
    elseif action.plain then
      UseBagItem(bag, slot)
    else
      UseBagItem(bag, slot, 1)
    end
  end
end

----------------------------------------------------------------------
-- remembered Soulstone cooldown
-- A Soulstone is used up when cast, so once it has been used there is no
-- bag item to read a cooldown from. The cooldown is therefore remembered
-- (as a real-world end time, so it survives relogs):
--   * an item in your bags with a cooldown is the authoritative reading
--   * an item in your bags with no cooldown means the cooldown is over
--   * a Soulstone vanishing from your bags right after it was used means the
--     cooldown has just started (banking or deleting one does not count)
----------------------------------------------------------------------
local SOUL_CD = 1800  -- seconds (30 minutes)
local SOUL_USE_SECS = 15  -- cast time plus the bag scan delay, with some slack

function M:SoulCooldownLeft()
  local e = self.cdb.soulEnd
  if not e then return 0 end
  local left = e - time()
  if left <= 0 then
    self.cdb.soulEnd = nil
    return 0
  end
  return left
end

function M:TrackSoulstone()
  local r = self.res and self.res[2]   -- from the shared bag scan
  if not r then return end

  -- one stone fewer right after a use: the cast went through
  local used = self.lastSoulCount and r.count < self.lastSoulCount
               and self.soulUsedAt and GetTime() - self.soulUsedAt < SOUL_USE_SECS

  if r.count > 0 and r.cd > 0 then
    self.cdb.soulEnd = time() + r.cd
    self.soulClearAt = nil
  elseif used then
    self.cdb.soulEnd = time() + SOUL_CD
    self.soulClearAt = nil
  elseif r.count > 0 then
    -- the bag change can arrive just before the item's cooldown does, so "no
    -- cooldown" has to hold for a moment before it is believed
    if not self.soulClearAt then
      self.soulClearAt = GetTime() + 1.5
    elseif GetTime() >= self.soulClearAt then
      self.cdb.soulEnd = nil
    end
  else
    self.soulClearAt = nil
  end

  self.lastSoulCount = r.count
  if used then
    self.soulUsedAt = nil
    self:AnnounceSoulstone()
  end
end

----------------------------------------------------------------------
-- Soulstone ready reminder
-- When the Soulstone cooldown runs out: a sound plays (even in combat) and,
-- in a party or raid, a small window asks you to recast the stone and use it
-- on the player picked with the arrow on the Soulstone line. The window is
-- hidden while you are in combat and returns when combat ends.
----------------------------------------------------------------------
local PROMPT_SOUND = "RaidWarning"

local function InGroup()
  return GetNumRaidMembers() > 0 or GetNumPartyMembers() > 0
end

-- seconds of Soulstone cooldown left: the remembered one or the bag item's
function M:SoulstoneLeft()
  local left = self:SoulCooldownLeft()
  local r = self.res and self.res[2]
  if r and r.cdEnd then
    local item = r.cdEnd - GetTime()
    if item > left then left = item end
  end
  return left
end

local MAX_EARLY = 15   -- minutes, for the early reminder

-- a warning in the middle of the screen and in chat
local function Warn(text, sound)
  UIErrorsFrame:AddMessage(text, 1, 0.5, 0.2, 1, UIERRORS_HOLD_TIME)
  WF:Print(text)
  if sound then PlaySound(PROMPT_SOUND) end
end

-- The early reminder (off at 0 minutes): once per cooldown, when the time left
-- drops to the chosen number of minutes.
function M:CheckSoulEarly(left)
  local early = (self.db.soulEarly or 0) * 60
  if left > early then
    self.soulEarlyArmed = true
  elseif self.soulEarlyArmed then
    self.soulEarlyArmed = false
    if early > 0 and left > 0 and self.db.soulRemind ~= false then
      Warn("Soulstone ready in " .. math.ceil(left / 60) .. " min.", self.db.soulSound ~= false)
    end
  end
end

-- The low shard warning (off by default): once each time the count drops below
-- the chosen number. The low count has to last a moment, because the bags can
-- look empty during a loading screen.
local SHARD_MIN = 5
local MAX_SHARD_MIN = 50
local SHARD_SETTLE = 2   -- seconds

function M:CheckShards()
  if not self.shardRes then return end
  local count = self.shardRes.count
  if count >= (self.db.shardMin or SHARD_MIN) then
    self.shardArmed = true
    self.shardLowAt = nil
  elseif self.shardArmed then
    if not self.shardLowAt then self.shardLowAt = GetTime() end
    if GetTime() - self.shardLowAt >= SHARD_SETTLE then
      self.shardArmed = false
      if self.db.shardWarn then
        Warn("Low on Soul Shards: " .. count .. " left.", self.db.shardSound ~= false)
      end
    end
  end
end

-- called after every scan: notices the moment the cooldown runs out
function M:CheckSoulReady()
  if not self.res then return end
  self:CheckSoulEarly(self:SoulstoneLeft())
  if self:SoulstoneLeft() > 0 then
    self.soulWasCd = true
    if not self.soulPromptTest then self.soulPrompt = nil end   -- used again: reminder over
  elseif self.soulWasCd then
    self.soulWasCd = false
    if self.db.soulRemind ~= false then
      if self.db.soulSound ~= false then PlaySound(PROMPT_SOUND) end
      if self.db.soulPrompt ~= false and InGroup() then self.soulPrompt = true end
    end
  end
  self:UpdateSoulPrompt()
end

function M:BuildSoulPrompt()
  if self.promptFrame then return end
  local f = CreateFrame("Frame", "WarlockFamiliarSoulPrompt", UIParent)
  f:SetWidth(284)
  f:SetHeight(120)
  f:SetFrameStrata("DIALOG")
  f:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 }
  })
  local p = self.db.promptPos
  if p and p.x and p.y then
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p.x, p.y)
  else
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 160)
  end
  f:SetMovable(true)
  f:EnableMouse(true)
  f:SetClampedToScreen(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function()
    if not WF.db.locked then this:StartMoving() end
  end)
  f:SetScript("OnDragStop", function()
    this:StopMovingOrSizing()
    M.db.promptPos = { x = this:GetLeft(), y = this:GetTop() }
  end)

  local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
  title:SetPoint("TOP", f, "TOP", 0, -18)
  title:SetText("Soulstone is ready!")

  f.text = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
  f.text:SetPoint("TOP", f, "TOP", 0, -40)
  f.text:SetWidth(240)

  f.createBtn = WF:CreateButton(f, "Recast Soulstone", 120, 22)
  f.createBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 20, 22)
  f.createBtn:SetScript("OnClick", function()
    local spell = BestSpell(STONES[2].create)
    if spell then CastKnown(spell) end
  end)

  f.useBtn = WF:CreateButton(f, "Use", 120, 22)
  f.useBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -20, 22)
  f.useBtn:SetScript("OnClick", function()
    local d = STONES[2]
    M:RunAction({ kind = "use", match = d.match, names = d.names,
                  soul = true })
  end)

  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
  close:SetScript("OnClick", function()
    M.soulPrompt = nil
    M.soulPromptTest = nil
    f:Hide()
  end)

  f:Hide()
  self.promptFrame = f
end

-- shows / hides / refreshes the reminder window (cached data only)
function M:UpdateSoulPrompt()
  if not self.soulPrompt then
    if self.promptFrame and self.promptFrame:IsShown() then self.promptFrame:Hide() end
    return
  end
  if not InGroup() and not self.soulPromptTest then
    self.soulPrompt = nil            -- you left the group: the reminder is dropped
    if self.promptFrame then self.promptFrame:Hide() end
    return
  end
  if UnitAffectingCombat("player") then
    if self.promptFrame and self.promptFrame:IsShown() then self.promptFrame:Hide() end
    return                            -- hidden in combat; shown again afterwards
  end

  self:BuildSoulPrompt()
  local f = self.promptFrame
  local d = STONES[2]
  local r = self.res and self.res[2]
  local count = r and r.count or 0
  local sel = self.cdb.soulTarget
  local hasTarget = sel and sel ~= ""
  local createName = BestSpell(d.create)

  if not hasTarget then
    f.text:SetText("Pick a player with the arrow on the Soulstone line in the Buffs window.")
  elseif count > 0 then
    f.text:SetText("Use it on |cffffffff" .. sel .. "|r.")
  else
    f.text:SetText("Recast it, then use it on |cffffffff" .. sel .. "|r.")
  end

  if hasTarget then
    local short = sel
    if string.len(short) > 10 then short = string.sub(short, 1, 9) .. "." end
    f.useBtn:SetText("Use on " .. short)
  else
    f.useBtn:SetText("Use")
  end

  if createName and count == 0 then f.createBtn:Enable() else f.createBtn:Disable() end
  if count > 0 and hasTarget then f.useBtn:Enable() else f.useBtn:Disable() end

  if not f:IsShown() then f:Show() end
end

----------------------------------------------------------------------
-- status icons (shown in the core window header)
--   DA   = Demon Armor
--   BW / FS / TS / FE = the Demonic Sacrifice buff: Burning Wish (Imp), Fel
--   Stamina (Voidwalker), Touch of Shadow (Succubus), Fel Energy (Felhunter)
--   last = the most recently applied stone effect: the Felstone / Voidstone
--          buffs, or a Firestone / Spellstone weapon enchant
-- Green text = active, red text = not active.
----------------------------------------------------------------------
-- The permanent demons. The one you most recently had out is remembered, so
-- the sacrifice icon can summon it again after a Demonic Sacrifice.
-- sac = Demonic Sacrifice gives a buff for it; shard = summoning costs a Soul Shard
local SAC_SPELL = "Demonic Sacrifice"
local DEMONS = {
  { family = "Imp",        spell = "Summon Imp",        label = "IMP",
    icon = "Interface\\Icons\\Spell_Shadow_SummonImp", sac = true },
  { family = "Voidwalker", spell = "Summon Voidwalker", label = "VW",
    icon = "Interface\\Icons\\Spell_Shadow_SummonVoidWalker", sac = true, shard = true },
  { family = "Succubus",   spell = "Summon Succubus",   label = "SUC",
    icon = "Interface\\Icons\\Spell_Shadow_SummonSuccubus", sac = true, shard = true },
  { family = "Felhunter",  spell = "Summon Felhunter",  label = "FH",
    icon = "Interface\\Icons\\Spell_Shadow_SummonFelHunter", sac = true, shard = true },
  { family = "Felguard",   spell = "Demon Gate",        label = "FG",
    icon = "Interface\\Icons\\Spell_Shadow_SummonFelGuard" },
}

-- Soul Shards (item 6265)
local SHARD_ID = 6265
local SHARD_ICON = "Interface\\Icons\\INV_Misc_Gem_Amethyst_02"

-- The buff from Demonic Sacrifice depends on the demon that was sacrificed.
-- The icon shows the abbreviation of whichever one is active.
local SAC_FX = {
  { key = "bw", label = "BW", name = "Burning Wish",    match = "burning wish" },    -- Imp
  { key = "fs", label = "FS", name = "Fel Stamina",     match = "fel stamina" },     -- Voidwalker
  { key = "ts", label = "TS", name = "Touch of Shadow", match = "touch of shadow" }, -- Succubus
  { key = "fe", label = "FE", name = "Fel Energy",      match = "fel energy" },      -- Felhunter
}

-- Any active buff whose name contains `text` (lowercase) counts, so every
-- version of a buff is recognised, not just one exact name. If several are
-- active, the one with the most time left is used.
local function FindBuffContaining(active, text)
  local best
  for name, a in pairs(active) do
    if string.find(name, text, 1, true) then
      if not best or (a.left or 0) > (best.left or 0) then best = a end
    end
  end
  return best
end

local STONE_FX = {
  { key = "felstone",   label = "Fel",   name = "Felstone",   buff = "felstone" },
  { key = "voidstone",  label = "Void",  name = "Voidstone",  buff = "voidstone" },
  -- a buff on Octo, a weapon enchant on other servers
  { key = "firestone",  label = "Fire",  name = "Firestone",  buff = "firestone", weapon = "firestone" },
  { key = "spellstone", label = "Spell", name = "Spellstone", weapon = "spellstone" },
}

-- Firestone / Spellstone are temporary weapon enchants. The weapon's tooltip
-- names the enchant, which tells them apart.
-- returns { [key] = { left = seconds } }
function M:ScanWeaponStones()
  local found = {}
  local hasMain, mainExp, _, hasOff, offExp = GetWeaponEnchantInfo()
  if not hasMain and not hasOff then return found end

  local slots = { { 16, hasMain, mainExp }, { 17, hasOff, offExp } }
  for s = 1, 2 do
    local slot = slots[s][1]
    local has = slots[s][2]
    local exp = slots[s][3]
    if has then
      self.tip:SetOwner(WorldFrame, "ANCHOR_NONE")
      self.tip:SetInventoryItem("player", slot)
      for i = 1, self.tip:NumLines() do
        local fs = getglobal("WarlockFamiliarBuffTipTextLeft" .. i)
        local line = fs and fs:GetText()
        if line then
          local l = string.lower(line)
          for k = 1, table.getn(STONE_FX) do
            local fx = STONE_FX[k]
            if fx.weapon and string.find(l, fx.weapon, 1, true) then
              found[fx.key] = { left = (exp or 0) / 1000 }
            end
          end
        end
      end
    end
  end
  return found
end

local function StatusTip(name, a)
  if not a then return name .. ": not active" end
  if a.left and a.left > 0 then
    return name .. ": " .. WF.FormatTime(a.left) .. " left"
  end
  return name .. ": active"
end

-- adds the matching list line's click hints to a status icon tooltip
local function WithHint(tip, entry)
  if entry and entry.tip then return tip .. "\n" .. entry.tip end
  return tip
end

-- Casting Demonic Sacrifice puts you in combat for a few seconds with your own
-- dying demon. When a sacrifice buff newly appears, tell the core not to
-- collapse the window for that combat.
local SAC_EXEMPT_SECS = 15

function M:DetectSacrifice(active)
  active = active or self:GetActive()
  local found = false
  for k = 1, table.getn(SAC_FX) do
    if FindBuffContaining(active, SAC_FX[k].match) then found = true end
  end

  -- sacWas == false means "seen without it before"; nil is the first reading
  -- after login, which is not a new sacrifice
  if found and self.sacWas == false then
    WF:SetCombatExempt(SAC_EXEMPT_SECS)
  end
  self.sacWas = found
end

function M:UpdateStatusIcons(active)
  if not self.indDA then return end
  active = active or self:GetActive()
  self:DetectSacrifice(active)

  -- Demon Armor (spell icon)
  local b = BUFFS[1]
  local castName = FirstKnownSpell(b.spells)
  local act = FirstActiveBuff(b.buffs, active)
  if not act and not castName then
    WF:SetStatusIconShown(self.indDA, false)
  else
    WF:SetStatusIconShown(self.indDA, true)
    self.indDA:Set(act ~= nil, "DA", SpellIcon(castName) or (act and act.tex),
                   WithHint(StatusTip("Demon Armor", act),
                            self.entries and self.entries["Demon Armor"]))
  end

  -- Healthstones in your bags: green with the count when one is ready,
  -- red with the cooldown when they are all cooling down, red "0" when none
  local createHS = BestSpell("Create Healthstone")
  local hs = self.res and self.res[1]
  if not hs or (hs.count == 0 and not createHS) then
    WF:SetStatusIconShown(self.indHS, false)
  else
    WF:SetStatusIconShown(self.indHS, true)
    local cd = 0
    if hs.cdEnd then cd = hs.cdEnd - GetTime() end
    local text, ready
    if hs.count > 0 and cd <= 0 then
      text, ready = tostring(hs.count), true
    elseif hs.count > 0 then
      -- "1:32": the longer "1m 32s" would run into the next icon
      local s = math.ceil(cd)
      if s >= 60 then
        text = string.format("%d:%02d", math.floor(s / 60), math.mod(s, 60))
      else
        text = s .. "s"
      end
      ready = false
    else
      text, ready = "0", false
    end
    local tip = "Healthstones: " .. hs.count
    if hs.count > 0 and cd > 0 then tip = tip .. " (cooldown " .. WF.FormatTime(cd) .. ")" end
    if createHS then tip = tip .. "\nClick to create: " .. createHS end
    if WF:GetSpellIndex(ROS_SPELL) then
      tip = tip .. "\nRight-click to cast " .. ROS_SPELL
      local rcd = WF:GetSpellCooldownLeft(ROS_SPELL)
      if rcd > 0 then
        tip = tip .. "\n" .. ROS_SPELL .. " cooldown: " .. WF.FormatTime(rcd)
      else
        tip = tip .. "\n" .. ROS_SPELL .. ": ready"
      end
    end
    self.indHS:Set(ready, text, hs.tex or SpellIcon(createHS), tip)
  end

  -- the demon you have out (and remember it: this survives a Demonic Sacrifice)
  local aliveDemon = nil
  if UnitExists("pet") and not UnitIsDead("pet") then
    local fam = UnitCreatureFamily("pet")
    for k = 1, table.getn(DEMONS) do
      if DEMONS[k].family == fam then
        aliveDemon = DEMONS[k]
        self.cdb.lastDemon = fam
        if DEMONS[k].sac then self.cdb.rebuffDemon = fam end
      end
    end
  end

  -- Demonic Sacrifice buff: BW (Imp), FS (Voidwalker), TS (Succubus) or FE
  -- (Felhunter)
  local sacFx, sacBuff
  for k = 1, table.getn(SAC_FX) do
    local a = FindBuffContaining(active, SAC_FX[k].match)
    if a and (not sacBuff or (a.left or 0) > (sacBuff.left or 0)) then
      sacFx = SAC_FX[k]
      sacBuff = a
    end
  end

  local sacKnown = WF:GetSpellIndex("Demonic Sacrifice")
  local anySummon = false
  for k = 1, table.getn(DEMONS) do
    if WF:GetSpellIndex(DEMONS[k].spell) then anySummon = true end
  end

  if not (aliveDemon or sacBuff or sacKnown or anySummon) then
    WF:SetStatusIconShown(self.indSac, false)
  else
    WF:SetStatusIconShown(self.indSac, true)

    -- the demon a click would summon: the last one you had out, else an Imp
    local nextFam = self.cdb.lastDemon or "Imp"
    local nextDemon = DEMONS[1]
    for k = 1, table.getn(DEMONS) do
      if DEMONS[k].family == nextFam then nextDemon = DEMONS[k] end
    end

    local label, tex, isActive, tip
    if aliveDemon then
      -- a demon is out: its icon and an abbreviation of its name (green)
      label = aliveDemon.label
      tex = SpellIcon(aliveDemon.spell) or aliveDemon.icon
      isActive = true
      tip = aliveDemon.family .. " is out"
    elseif sacBuff then
      -- sacrificed: the buff you got (green)
      label = sacFx.label
      tex = sacBuff.tex or SpellIcon("Demonic Sacrifice")
      isActive = true
      tip = StatusTip(sacFx.name, sacBuff)
    else
      -- no demon and no sacrifice buff: shows what a click would summon (red)
      label = nextDemon.label
      tex = SpellIcon(nextDemon.spell) or nextDemon.icon
      isActive = false
      tip = "No demon out"
    end

    if not aliveDemon then
      tip = tip .. "\nClick to summon " .. nextDemon.family
    end
    if sacKnown then
      tip = tip .. "\nRight-click to cast Demonic Sacrifice"
    end
    self.indSac:Set(isActive, label, tex, tip)
  end

  -- most recently applied stone effect
  local now = {}
  for k = 1, table.getn(STONE_FX) do
    local fx = STONE_FX[k]
    if fx.buff and active[fx.buff] then now[fx.key] = active[fx.buff] end
  end
  local weapons = self.weapons or {}   -- from the bag scan
  for key, a in pairs(weapons) do now[key] = a end

  local last = self.cdb.lastStone
  if not self.prevStone then
    -- first reading after login: keep the remembered stone if it is still
    -- active, otherwise take the active one with the most time left
    local pick, pickLeft
    for key, a in pairs(now) do
      if last and last.key == key then
        pick = key
        break
      end
      if not pickLeft or (a.left or 0) > pickLeft then
        pick = key
        pickLeft = a.left or 0
      end
    end
    if pick and not (last and last.key == pick) then
      last = { key = pick }
      self.cdb.lastStone = last
    end
  else
    -- an effect that was not active before and is now: newly applied
    for key, a in pairs(now) do
      if not self.prevStone[key] then
        last = { key = key }
        self.cdb.lastStone = last
      end
    end
  end
  self.prevStone = {}
  for key, a in pairs(now) do self.prevStone[key] = true end

  local fx = nil
  if last then
    for k = 1, table.getn(STONE_FX) do
      if STONE_FX[k].key == last.key then fx = STONE_FX[k] end
    end
  end

  if not fx then
    self.stoneKey = nil
    WF:SetStatusIconShown(self.indStone, false)
  else
    self.stoneKey = fx.name
    WF:SetStatusIconShown(self.indStone, true)
    local a = now[fx.key]
    if a and a.tex then last.tex = a.tex end   -- remember the icon
    local tex = last.tex
    if not tex then tex = SpellIcon(BestSpell("Create " .. fx.name)) end
    self.indStone:Set(a ~= nil, fx.label, tex,
                      WithHint(StatusTip(fx.name, a), self.entries and self.entries[fx.name]))
  end

  -- Soul Shards in your bags (green when you have any, red when you have none)
  local sr = self.shardRes or { count = 0, slots = 0 }   -- from the bag scan
  local shards, shardSlots, shardTex = sr.count, sr.slots or 0, sr.tex
  if shards == 0 and UnitLevel("player") < 10 then
    WF:SetStatusIconShown(self.indShard, false)
  else
    WF:SetStatusIconShown(self.indShard, true)
    if shardTex then self.db.shardIcon = shardTex end   -- remember the icon
    local tex = shardTex or self.db.shardIcon or SHARD_ICON
    local tip = "Soul Shards: " .. shards
    if shardSlots > 0 then
      if shardSlots == 1 then tip = tip .. " in 1 slot" else tip = tip .. " in " .. shardSlots .. " slots" end
    end
    if shards > 0 then
      tip = tip .. "\nRight-click to delete a stack (outside soul bags first, smallest first)"
      tip = tip .. "\nShift-right-click to delete ALL shards outside soul bags (asks first)"
    end
    self.indShard:Set(shards > 0, tostring(shards), tex, tip)
  end
end

----------------------------------------------------------------------
-- refresh
----------------------------------------------------------------------
-- Shared data is scanned and cached; building and drawing only read the
-- caches. Game events mark the caches as out of date, and the next update (at
-- most 0.2 seconds later) rescans them. Without an event they are still
-- rescanned now and then:
--   once a second         : player buffs
--   once every 2 seconds  : bags (stones, shards, custom items) and the weapon
----------------------------------------------------------------------
function M:GetActive()
  if WF:Due(self, "tBuff", 1) or not self.activeCache then
    self.activeCache = self:ScanBuffs()
  else
    -- count down between scans
    local now = GetTime()
    for _, a in pairs(self.activeCache) do
      if a.endsAt then
        a.left = a.endsAt - now
        if a.left < 0 then a.left = 0 end
      end
    end
  end
  return self.activeCache
end

-- bag and weapon scans: ONE pass over the bags for everything
function M:ScanSlow()
  local defs = {}
  local nStones = table.getn(STONES)
  for i = 1, nStones do defs[i] = STONES[i] end

  local items = self.db.items
  for i = 1, table.getn(items) do
    defs[nStones + i] = { match = string.lower(items[i]) }
  end

  local shardIdx = table.getn(defs) + 1
  defs[shardIdx] = { names = { "soul shard" } }

  local r = self:ScanItems(defs)
  self.res = {}
  for i = 1, nStones do self.res[i] = r[i] end
  self.cres = {}
  for i = 1, table.getn(items) do self.cres[i] = r[nStones + i] end
  self.shardRes = r[shardIdx]

  -- spell costs are re-read every two seconds at most, however often the bags
  -- change
  if WF:Due(self, "tCost", 2) then self.costCache = nil end
  self.weapons = self:ScanWeaponStones()
  self:TrackSoulstone()
end

-- mana cost of a spell, read from its spellbook tooltip (1.12 has no cost
-- API). Cached for about two seconds.
function M:CostOf(spell)
  self.costCache = self.costCache or {}
  local c = self.costCache[spell]
  if c ~= nil then return c end
  c = 0
  local idx = WF:GetSpellIndex(spell)
  if idx and self.tip then
    self.tip:SetOwner(WorldFrame, "ANCHOR_NONE")
    self.tip:SetSpell(idx, BOOKTYPE_SPELL)
    for line = 2, 4 do
      local fs = getglobal("WarlockFamiliarBuffTipTextLeft" .. line)
      local text = fs and fs:GetText()
      if text then
        local _, _, cost = string.find(text, "^(%d+) Mana")
        if cost then
          c = tonumber(cost)
          break
        end
      end
    end
  end
  self.costCache[spell] = c
  return c
end

-- true when you have less mana than `spell` costs (a known spell only).
-- Nampower answers this directly; otherwise the tooltip cost is compared.
function M:OutOfMana(spell)
  if not spell or not WF:GetSpellIndex(spell) then return false end

  -- one answer per spell per update, however many lines ask
  local now = GetTime()
  if self.oomAt ~= now then
    self.oomCache = {}
    self.oomAt = now
  end
  local hit = self.oomCache[spell]
  if hit ~= nil then return hit end
  local result = self:OutOfManaNow(spell)
  self.oomCache[spell] = result
  return result
end

function M:OutOfManaNow(spell)
  if WF.HasNampower() and not string.find(spell, "(", 1, true) then
    local usable, oom = IsSpellUsable(spell)
    if oom ~= nil then return oom == 1 end
  end
  local cost = self:CostOf(spell)
  return cost > 0 and cost > UnitMana("player")
end

-- builds the lines from the caches (no API scans in here)
function M:Build(active)
  local res = self.res
  local all = {}   -- every line, in display order
  local curKey, curDefault = nil, false

  -- the key and default list of the next line(s); the user's pin choice
  -- (shift-click) is applied later, in Draw
  local function Group(key, defaultTop)
    curKey = key
    curDefault = defaultTop
  end

  -- tex: icon, action: icon left-click action, tip: icon tooltip,
  -- rowSpell: (unused now: the text line follows the icon), rightSpell: icon right-click cast,
  -- rightRaid: icon right-click raid buff, rightAction: icon right-click action
  local pendingNoMana = false   -- set just before Add() for an out-of-mana line
  local function Add(label, status, tex, action, tip, rowSpell, rightSpell, rightRaid, rightAction)
    local noMana = pendingNoMana
    pendingNoMana = false
    table.insert(all, {
      noMana = noMana,
      label = label, status = status, tex = tex, action = action, tip = tip,
      rowSpell = rowSpell, rightSpell = rightSpell, rightRaid = rightRaid,
      rightAction = rightAction, key = curKey, defaultTop = curDefault
    })
  end

  -- item cooldowns count down from their absolute end time
  local now = GetTime()
  for i = 1, table.getn(res) do
    local r = res[i]
    if r.cdEnd then
      r.cd = r.cdEnd - now
      if r.cd < 0 then r.cd = 0 end
    end
  end
  if self.cres then
    for i = 1, table.getn(self.cres) do
      local r = self.cres[i]
      if r.cdEnd then
        r.cd = r.cdEnd - now
        if r.cd < 0 then r.cd = 0 end
      end
    end
  end

  local function AddBuff(b)
    local castName = FirstKnownSpell(b.spells)
    local act = FirstActiveBuff(b.buffs, active)
    local tex = SpellIcon(castName)

    -- right-click buffs a group member (only for buffs flagged raid = true)
    local rightRaid = nil
    local rightTip = ""
    if b.raid and castName then
      rightRaid = b
      rightTip = "\nRight-click to buff the next group member who lacks it"
    end

    if act then
      local status = GREEN .. "Active" .. TimeSuffix(act.left) .. "|r"
      if b.recast and castName then
        -- clicking recasts the buff to refresh its duration
        Add(b.label, status, tex or act.tex, { kind = "cast", spell = castName },
            "Click to recast " .. castName .. " (refreshes duration)" .. rightTip,
            castName, nil, rightRaid)
      else
        Add(b.label, status, tex or act.tex, nil, b.label .. rightTip, nil, nil, rightRaid)
      end
    elseif castName then
      local status
      if b.optional then status = GRAY .. "Off|r" else status = RED .. "Missing|r" end
      if self:OutOfMana(castName) then
        status = BLUE .. "No mana|r"
        pendingNoMana = true
      end
      Add(b.label, status, tex, { kind = "cast", spell = castName },
          "Click to cast " .. castName .. rightTip, castName, nil, rightRaid)
    end
  end

  local function AddStone(i)
    local d = STONES[i]
    local r = res[i]
    local createName = BestSpell(d.create)
    local createTex = SpellIcon(createName)
    local buffAct = nil
    if d.buffs then buffAct = FirstActiveBuff(d.buffs, active) end

    -- right-click spell (only offered if you have learned it)
    local rightSpell = nil
    local rightTip = ""
    if d.rightSpell and WF:GetSpellIndex(d.rightSpell) then
      rightSpell = d.rightSpell
      rightTip = "\nRight-click: " .. d.rightSpell
    end

    if not (r.count > 0 or createName or buffAct) then return end

    local suffix = ""
    if r.count > 1 then suffix = " x" .. r.count end

    ------------------------------------------------------------------
    -- stones whose buff is tracked while the click actions stay available
    -- (Voidstone / Felstone): a click uses the item in your bags; without
    -- one, left-click creates it
    ------------------------------------------------------------------
    if d.splitClick then
      local status
      if buffAct then
        status = GREEN .. "Active" .. TimeSuffix(buffAct.left) .. "|r"
      elseif r.count > 0 then
        if r.cd > 0 then
          status = YELLOW .. "CD " .. WF.FormatTime(r.cd) .. suffix .. "|r"
        else
          status = GREEN .. "Ready" .. suffix .. "|r"
        end
      else
        status = RED .. "Missing|r"
        if self:OutOfMana(createName) then
          status = BLUE .. "No mana|r"
          pendingNoMana = true
        end
      end

      local tex = r.tex
      if not tex and buffAct then tex = buffAct.tex end
      if not tex then tex = createTex end

      local action = nil
      local rightAction = nil
      local tip = d.label
      if r.count > 0 then
        if r.cd <= 0 then
          action = { kind = "use", match = d.match, names = d.names, plain = d.plainUse }
          rightAction = action   -- both buttons do the same
          tip = "Click to use"
        end
      elseif createName then
        action = { kind = "cast", spell = createName }
        tip = "Click to create: " .. createName
      end

      Add(d.label, status, tex, action, tip .. rightTip, nil, rightSpell, nil, rightAction)
      return
    end

    ------------------------------------------------------------------
    -- all other stones
    ------------------------------------------------------------------
    if buffAct then
      Add(d.label, GREEN .. "Active" .. TimeSuffix(buffAct.left) .. "|r",
          r.tex or buffAct.tex or createTex, nil,
          d.label .. " is active" .. rightTip, nil, rightSpell)
    elseif r.count > 0 then
      local status
      local action = nil
      local rightAction = nil
      local tip = d.label
      if r.cd > 0 then
        status = YELLOW .. "CD " .. WF.FormatTime(r.cd) .. suffix .. "|r"
      else
        status = GREEN .. "Ready" .. suffix .. "|r"
        if d.use then
          action = { kind = "use", match = d.match, names = d.names, soul = d.soul }
          if d.soul then
            rightAction = action   -- both buttons do the same
            local sel = M.cdb.soulTarget
            if sel and sel ~= "" then
              tip = "Click to use on " .. sel
            else
              tip = "Pick a player with the arrow, then click to use it on them"
            end
          else
            tip = "Click to use"
          end
        end
      end
      Add(d.label, status, r.tex or createTex, action, tip .. rightTip, nil, rightSpell,
          nil, rightAction)
    else
      -- no item in your bags: show a remembered cooldown instead of Missing
      local trackedCd = 0
      if d.trackCd then trackedCd = self:SoulCooldownLeft() end

      local status
      local action = nil
      local tip
      if trackedCd > 0 then
        status = YELLOW .. "CD " .. WF.FormatTime(trackedCd) .. "|r"
        tip = d.label .. " on cooldown"
      else
        status = RED .. "Missing|r"
        tip = d.label .. " missing"
        if self:OutOfMana(createName) then
          status = BLUE .. "No mana|r"
          pendingNoMana = true
        end
      end
      if createName then
        action = { kind = "cast", spell = createName }
        tip = tip .. "\nClick to create: " .. createName
      end
      Add(d.label, status, createTex, action, tip .. rightTip, nil, rightSpell)
    end
  end

  -- build the lines. Demon Armor, Healthstone and Soulstone default to the
  -- main list; everything else defaults to the extras.
  for i = 1, table.getn(BUFFS) do
    local b = BUFFS[i]
    Group(b.label, i == 1)
    AddBuff(b)
  end
  for i = 1, table.getn(STONES) do
    Group(STONES[i].label, i <= 2)
    AddStone(i)
  end

  -- custom items
  local items = self.db.items
  if table.getn(items) > 0 then
    local cres = self.cres or {}
    for i = 1, table.getn(items) do
      Group("item:" .. string.lower(items[i]), false)
      local r = cres[i] or { count = 0, cd = 0 }
      if r.count > 0 then
        local suffix = ""
        if r.count > 1 then suffix = " x" .. r.count end
        if r.cd > 0 then
          Add(items[i], YELLOW .. "CD " .. WF.FormatTime(r.cd) .. suffix .. "|r",
              r.tex, nil, items[i], nil, nil)
        else
          Add(items[i], GREEN .. "In bags" .. suffix .. "|r", r.tex, nil, items[i], nil, nil)
        end
      else
        Add(items[i], RED .. "Missing|r", nil, nil, items[i] .. " missing", nil, nil)
      end
    end
  end

  -- custom buffs
  local cbuffs = self.db.cbuffs
  for i = 1, table.getn(cbuffs) do
    Group("buff:" .. string.lower(cbuffs[i]), false)
    local act = active[string.lower(cbuffs[i])]
    if act then
      Add(cbuffs[i], GREEN .. "Active" .. TimeSuffix(act.left) .. "|r",
          act.tex, nil, cbuffs[i], nil, nil)
    else
      Add(cbuffs[i], RED .. "Missing|r", nil, nil, cbuffs[i] .. " missing", nil, nil)
    end
  end

  self.all = all
  self.entries = {}
  for i = 1, table.getn(all) do self.entries[all[i].key] = all[i] end
end

-- draws the lines (reads the cache only)
-- Soulstone player drop-down: the group members (never yourself)
function M:SoulMenuInit()
  local info = {}
  info.text = "(none)"
  info.value = ""
  info.checked = (not self.cdb.soulTarget or self.cdb.soulTarget == "")
  info.func = M.SoulMenuPick
  UIDropDownMenu_AddButton(info)

  local names, classes = GroupNames()
  for i = 1, table.getn(names) do
    local item = {}
    item.text = names[i]
    item.value = names[i]
    item.checked = (names[i] == self.cdb.soulTarget)
    item.func = M.SoulMenuPick
    item.icon, item.tCoordLeft, item.tCoordRight, item.tCoordTop, item.tCoordBottom =
      WF:ClassIcon(classes[names[i]])
    UIDropDownMenu_AddButton(item)
  end
end

function M.SoulMenuPick()
  if this.value == "" then M.cdb.soulTarget = nil else M.cdb.soulTarget = this.value end
  M:UpdateSoulDD()
  M:Build(M:GetActive())   -- refresh the tooltip text from cached data
  M:Draw()
end

function M:UpdateSoulDD()
  if not self.soulBtn then return end
  local sel = self.cdb.soulTarget
  if sel and sel ~= "" then
    self.soulBtn.tooltipText = "Soulstone target: " .. sel .. "\nClick to choose another player"
  else
    self.soulBtn.tooltipText = "Click to choose the player to soulstone"
  end
end

function M:Draw()
  if not self.frame or not self.all then return end

  -- split into the main list and the extras: the user's pin choice wins over
  -- each line's default
  local pin = self.db.pin
  local top, more = {}, {}
  for i = 1, table.getn(self.all) do
    local d = self.all[i]
    local isTop = d.defaultTop
    if pin[d.key] ~= nil then isTop = pin[d.key] end
    d.isTop = isTop
    if isTop then table.insert(top, d) else table.insert(more, d) end
  end

  -- combine: top always, extras only when expanded
  local data = {}
  for i = 1, table.getn(top) do table.insert(data, top[i]) end
  local moreCount = table.getn(more)
  if self.db.showMore then
    for i = 1, moreCount do table.insert(data, more[i]) end
  end

  -- draw
  local n = table.getn(data)
  if n > MAXROWS then n = MAXROWS end
  local soulRow = nil
  for i = 1, MAXROWS do
    local row = self.rows[i]
    local d = data[i]
    if d and i <= n then
      row.label:SetText(d.label)
      row.status:SetText(d.status)
      row.spell = d.rowSpell
      row.key = d.key
      row.isTop = d.isTop
      if d.label == "Soulstone" then soulRow = row end

      local ib = row.iconBtn
      ib.tex:SetTexture(d.tex or UNKNOWN_ICON)
      if d.noMana then
        ib.tex:SetVertexColor(0.45, 0.55, 1)
        row.label:SetTextColor(0.45, 0.55, 1)
      else
        ib.tex:SetVertexColor(1, 1, 1)
        row.label:SetTextColor(1, 0.82, 0)
      end
      ib.action = d.action
      ib.rightSpell = d.rightSpell
      ib.rightRaid = d.rightRaid
      ib.rightAction = d.rightAction
      ib.key = d.key
      ib.isTop = d.isTop

      local hint
      if d.isTop then
        hint = "\nShift-click: move to the extras"
      else
        hint = "\nShift-click: always show"
      end
      ib.tooltipText = (d.tip or d.label) .. hint
      row:Show()
    else
      row.spell = nil
      row.key = nil
      local ib = row.iconBtn
      ib.action = nil
      ib.rightSpell = nil
      ib.rightRaid = nil
      ib.rightAction = nil
      ib.key = nil
      row:Hide()
    end
  end

  -- the Soulstone player drop-down sits on the Soulstone line (if shown)
  if self.soulBtn then
    if soulRow then
      self.soulBtn:ClearAllPoints()
      self.soulBtn:SetPoint("LEFT", soulRow.label, "RIGHT", 2, 0)
      self:UpdateSoulDD()
      self.soulBtn:Show()
    else
      self.soulBtn:Hide()
    end
  end

  -- extras toggle button
  local extra = 0
  if moreCount > 0 then
    extra = BUTTON_SPACE
    if self.db.showMore then
      self.moreBtn:SetText("Hide extras")
    else
      self.moreBtn:SetText("Show extras (" .. moreCount .. ")")
    end
    self.moreBtn:Show()
  else
    self.moreBtn:Hide()
  end

  if n == 0 then
    self.emptyText:Show()
    WF:SetModuleHeight(self, 54 + extra)
  else
    self.emptyText:Hide()
    WF:SetModuleHeight(self, WF.TOP + n * ROWH + extra + WF.PAD)
  end
end

-- refresh the cached data when it is due, and rebuild the lines
function M:Scan()
  if not self.frame then return end

  -- bags and weapon: when they changed, else every two seconds
  if self.bagsDirty then
    self.bagsDirty = nil
    self.tSlow = nil
  end
  if WF:Due(self, "tSlow", 2) or not self.res then
    self:ScanSlow()
  end

  -- buffs: when they changed, else once a second; shared with everything else
  -- that needs them
  if self.aurasDirty then
    self.aurasDirty = nil
    self.tBuff = nil
  end
  local active = self:GetActive()
  self:Build(active)
  self:CheckShards()
  self:CheckSoulReady()   -- Soulstone cooldown ran out? sound + reminder window

  self:UpdateStatusIcons(active)   -- header icons (pet, demon, buffs, shards)
  self:UpdateRebuffIcon()
end

-- scan what is due, then draw if the window is showing this module
function M:Refresh()
  self:Scan()
  if self.frame and self.frame:IsVisible() then
    self:Draw()
  end
end

function M:ToggleExtras()
  self.db.showMore = not self.db.showMore
  self:Draw()   -- cache only: no scanning
end

----------------------------------------------------------------------
-- lifecycle
----------------------------------------------------------------------
function M:OnLoad()
  if not self.db.items then self.db.items = {} end
  if not self.db.cbuffs then self.db.cbuffs = {} end
  if not self.db.pin then self.db.pin = {} end   -- key -> true (main list) / false (extras)
  if self.db.ssLine == SS_OLD_DEFAULT then self.db.ssLine = nil end
  -- these used to be shared by every character; they are per character now
  self.db.soulEnd, self.db.soulTarget = nil, nil
  self.db.lastDemon, self.db.lastStone = nil, nil
  self.recent = {}   -- "name:key" -> time of the last raid-buff cast sent

  -- hidden tooltip used to read buff names (1.12 has no buff-name API)
  self.tip = CreateFrame("GameTooltip", "WarlockFamiliarBuffTip", nil, "GameTooltipTemplate")
  self.tip:SetOwner(WorldFrame, "ANCHOR_NONE")
  self:HookCasts()

  -- status icons in the core window header, in this order. The slot widths
  -- add up to the 256 pixels before the cog
  self.indDA = WF:CreateStatusIcon("Demon Armor", 42)
  self.indSac = WF:CreateStatusIcon("Sacrifice", 47)
  self.indStone = WF:CreateStatusIcon("Stone", 51)
  self.indHS = WF:CreateStatusIcon("Healthstone", 46)
  self.indRebuff = WF:CreateStatusIcon("Rebuff", 25)
  self.indShard = WF:CreateStatusIcon("Soul Shards", 45)
  self.indRebuff.onClick = function() M:Rebuff() end

  -- Demon Armor and the latest stone act like their lines in the list.
  -- the sacrifice icon has no line in the list: left-click summons your most
  -- recent demon, right-click casts Demonic Sacrifice.
  self.indSac.onClick = function(mouse) M:SacClick(mouse) end
  self.indDA.onClick = function(mouse) M:IndicatorClick("Demon Armor", mouse) end
  -- Healthstone icon: left-click creates one (highest rank), right-click
  -- casts Ritual of Souls
  self.indHS.onClick = function(mouse) M:HealthstoneClick(mouse) end
  self.indStone.onClick = function(mouse) M:IndicatorClick(M.stoneKey, mouse) end

  -- right-click the Soul Shard icon to delete a stack of shards
  -- (shift-right-click: delete ALL shards that are outside soul bags)
  self.indShard.onClick = function(mouse)
    if mouse == "RightButton" then
      if IsShiftKeyDown() then M:ConfirmDeleteLoose() else M:DeleteShardStack() end
    end
  end

  local f = WF:CreateWindow(self, 0, 54)

  self.emptyText = f:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  self.emptyText:SetPoint("TOP", f, "TOP", 0, -10)
  self.emptyText:SetText("Nothing to track. Add entries in Options.")

  for i = 1, MAXROWS do
    local row = CreateFrame("Button", nil, f)
    row:SetWidth(WF.CONTENT_W)
    row:SetHeight(ROWH)
    row:SetPoint("TOPLEFT", f, "TOPLEFT", WF.PAD, -WF.TOP - (i - 1) * ROWH)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")

    row.label = row:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    row.label:SetPoint("LEFT", row, "LEFT", ICONSIZE + 10, 0)
    row.label:SetJustifyH("LEFT")

    row.status = row:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    row.status:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.status:SetJustifyH("RIGHT")

    -- the text of a line does exactly what its icon does: left-click,
    -- right-click and shift-click are all passed to the icon's handler
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function()
      M:IconClick(this.iconBtn, arg1)
    end)

    -- clickable icon at the left of the line
    local ib = CreateFrame("Button", nil, row)
    ib:SetWidth(ICONSIZE)
    ib:SetHeight(ICONSIZE)
    ib:SetPoint("LEFT", row, "LEFT", 3, 0)
    ib.tex = ib:CreateTexture(nil, "ARTWORK")
    ib.tex:SetAllPoints(ib)
    ib:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
    ib:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    ib:SetScript("OnClick", function() M:IconClick(this, arg1) end)
    WF:SetTooltip(ib, "")
    row.iconBtn = ib

    row:Hide()
    self.rows[i] = row
  end

  -- player picker for the Soulstone line (right-click uses the stone on them)
  -- the menu itself is never shown as a frame ("MENU" style); a small
  -- down-arrow button opens it
  local dd = CreateFrame("Frame", "WarlockFamiliarSoulDropDown", UIParent, "UIDropDownMenuTemplate")
  UIDropDownMenu_Initialize(dd, function() M:SoulMenuInit() end, "MENU")
  dd:Hide()
  self.soulDD = dd

  local arrow = CreateFrame("Button", nil, f)
  arrow:SetWidth(18)
  arrow:SetHeight(18)
  arrow:SetFrameLevel(f:GetFrameLevel() + 8)
  arrow:SetNormalTexture("Interface\\Buttons\\UI-ScrollBar-ScrollDownButton-Up")
  arrow:SetPushedTexture("Interface\\Buttons\\UI-ScrollBar-ScrollDownButton-Down")
  arrow:SetHighlightTexture("Interface\\Buttons\\UI-ScrollBar-ScrollDownButton-Highlight", "ADD")
  arrow:SetScript("OnClick", function()
    ToggleDropDownMenu(1, nil, M.soulDD, this, 0, 0)
  end)
  WF:SetTooltip(arrow, "")
  arrow:Hide()
  self.soulBtn = arrow

  -- show/hide the rarely used lines
  local _, moreW = WF:Column(1, 2)
  self.moreBtn = WF:CreateButton(f, "Show extras", moreW, WF.BTN_H)
  self.moreBtn:SetPoint("BOTTOM", f, "BOTTOM", 0, WF.PAD)
  self.moreBtn:SetScript("OnClick", function() M:ToggleExtras() end)
  self.moreBtn:Hide()

  f:SetScript("OnShow", function() M:Draw() end)   -- cache only: no scanning
end

-- the steps of the Rebuff icon that can be turned off; key = its setting
local REBUFF_STEPS = {
  { key = "rbArmor",  label = "Demon Armor" },
  { key = "rbStone",  label = "Stone buff", tip = "Create the stone shown in the header, then use it" },
  { key = "rbDemon",  label = "Summon demon", tip = "The last demon you used that gives a sacrifice buff" },
  { key = "rbSac",    label = "Demonic Sacrifice", tip = "Sacrifice the demon that is out" },
}

-- Options panel, Buffs page: the list and the Rebuff icon
function M:OptionsBuild(page, y)
  local s = WF:AddSection(page, y, "Buff list")
  -- /wf buffs more
  s:Check("Show the extra lines", "Same as the Show extras button and /wf buffs more",
    function() return M.db.showMore end,
    function(on)
      M.db.showMore = on
      if M.running then M:Draw() end
    end)

  -- /wf buffs item <name> | buff <name> | remove <name> | list
  s:Text("Track something else (type its exact name):")
  local box = s:Edit()

  local function Run(sub, needsName)
    if not M.running then
      WF:Print("Buff Manager is not active.")
      return
    end
    local text = box:GetText() or ""
    if needsName and text == "" then
      WF:Print("Type a name in the box first.")
      return
    end
    if needsName then sub = sub .. " " .. text end
    M:OnSlash(sub)
  end

  s:Buttons({
    { "Add item", function() Run("item", true) end, "Track an item in your bags. It is listed under the extras" },
    { "Add buff", function() Run("buff", true) end, "Track a buff on you. It is listed under the extras" },
    { "Remove", function() Run("remove", true) end, "Stop tracking the item or buff with this name" },
    { "List", function() Run("list") end, "Print what you have added in chat" },
  })
  y = s:Close()

  s = WF:AddSection(page, y, "Rebuff icon")
  s:Text("Steps it does, in this order:")
  for i = 1, table.getn(REBUFF_STEPS) do
    local key = REBUFF_STEPS[i].key
    s:Check(REBUFF_STEPS[i].label, REBUFF_STEPS[i].tip,
      function() return M.db[key] ~= false end,
      function(on) M.db[key] = on end)
  end
  return s:Close()
end

-- Options panel, Alerts page: the Soulstone reminder and the shard warning
function M:OptionsAlerts(page, y)
  local s = WF:AddSection(page, y, "Soulstone ready reminder")
  local function RemindOn() return M.db.soulRemind ~= false end
  s:Check("Remind me", "When the Soulstone cooldown ends",
    RemindOn,
    function(on)
      M.db.soulRemind = on
      if not on then
        M.soulPrompt = nil
        M.soulPromptTest = nil
        M:UpdateSoulPrompt()
      end
    end)
  s:Check("Show a window", "Only while you are in a group",
    function() return M.db.soulPrompt ~= false end,
    function(on) M.db.soulPrompt = on end,
    RemindOn)
  s:Check("Play a sound", nil,
    function() return M.db.soulSound ~= false end,
    function(on) M.db.soulSound = on end,
    RemindOn)
  s:Number("Also warn this early (minutes, 0 = off)", "0 to " .. MAX_EARLY .. ". Text on your screen, and the sound if it is on",
    0, MAX_EARLY,
    function() return M.db.soulEarly or 0 end,
    function(n) M.db.soulEarly = n end)
  s:Buttons({
    { "Test reminder", function()
      PlaySound(PROMPT_SOUND)
      M.soulPrompt = true
      M.soulPromptTest = true
      M:UpdateSoulPrompt()
    end, "Show the window and play the sound now" },
  })
  y = s:Close()

  s = WF:AddSection(page, y, "Low on Soul Shards")
  local function ShardOn() return M.db.shardWarn == true end
  s:Check("Warn me", "Text on your screen and in chat, once each time you drop below the number",
    ShardOn,
    function(on) M.db.shardWarn = on end)
  s:Check("Play a sound", nil,
    function() return M.db.shardSound ~= false end,
    function(on) M.db.shardSound = on end,
    ShardOn)
  s:Number("When you have fewer than", "1 to " .. MAX_SHARD_MIN .. ", default " .. SHARD_MIN,
    1, MAX_SHARD_MIN,
    function() return M.db.shardMin or SHARD_MIN end,
    function(n) M.db.shardMin = n end)
  return s:Close()
end

-- Options panel, Chat page: this module's rows and messages
function M:OptionsAnnounce()
  local cdHelp = "%l = time left, %m = minutes left,\n%s = server time, %r = server time it is ready"
  return {
    { label = "Soulstone", say = "ssSay", raid = "ssRaid", cd = "ssCdAnnounce",
      lines = {
        { label = "Soulstone", key = "ssLine", default = SS_DEFAULT_LINE,
          help = "%t = target, %m = minutes until the next one,\n%s = server time, %r = server time it is ready",
          fill = function(line) return FillSoulText(line, "Friend", SS_COOLDOWN_MIN) end },
        { label = "Soulstone CD", key = "ssCdLine", default = SS_CD_DEFAULT_LINE, help = cdHelp,
          fill = function(line) return FillCooldown(line, SS_CD_DEFAULT_LINE, 754) end },
      } },
    { label = "Ritual of Souls", say = "rosAnnounce", raid = "rosRaid", cd = "rosCdAnnounce",
      lines = {
        { label = "Ritual of Souls", key = "rosLine", default = ROS_DEFAULT_LINE,
          help = "Said when the cast starts.",
          fill = function(line) return line end },
        { label = "Ritual of Souls CD", key = "rosCdLine", default = ROS_CD_DEFAULT_LINE, help = cdHelp,
          fill = function(line) return FillCooldown(line, ROS_CD_DEFAULT_LINE, 754) end },
      } },
  }
end

-- A header status icon behaves like the matching line in the list: the same
-- left-click and right-click actions. Shift-click is not forwarded, so
-- shift-clicking a header icon never moves a line between the lists.
-- Healthstone header icon: left-click casts the highest rank of Create
-- Healthstone, right-click casts Ritual of Souls
function M:HealthstoneClick(mouse)
  if mouse == "RightButton" then
    if WF:GetSpellIndex(ROS_SPELL) then
      self:CastRitual()
    else
      WF:Print("You have not learned " .. ROS_SPELL .. ".")
    end
    return
  end

  local spell = BestSpell("Create Healthstone")
  if spell then
    CastKnown(spell)
  else
    WF:Print("You have not learned Create Healthstone.")
  end
end

function M:IndicatorClick(key, mouse)
  local e = key and self.entries and self.entries[key]
  if not e then return end
  self:IconClick({
    action = e.action,
    rightRaid = e.rightRaid,
    rightSpell = e.rightSpell,
    rightAction = e.rightAction
  }, mouse)
end

-- true if `bag` is a soul bag (a container that only holds soul shards)
local function IsSoulBag(bag)
  if bag == 0 then return false end   -- the backpack
  local invSlot = ContainerIDToInventoryID(bag)
  local link = invSlot and GetInventoryItemLink("player", invSlot)
  if not link then return false end

  -- soul bags have the item subtype "Soul Bag"
  local id = WF.ItemIdFromLink(link)
  if id then
    local _, _, _, _, _, subType = GetItemInfo(id)
    if subType and string.find(string.lower(subType), "soul", 1, true) then
      return true
    end
  end

  -- fallback: recognise the usual soul bag names
  local name = string.lower(WF.ItemNameFromLink(link) or "")
  return (string.find(name, "soul", 1, true)
          or string.find(name, "felcloth", 1, true)
          or string.find(name, "shadowbag", 1, true)) ~= nil
end

-- Right-click on the Soul Shard icon: deletes ONE whole stack from your bags.
-- Order: shards OUTSIDE soul bags go first, then the smallest stacks first
-- (so stacks of 1 or 2 shards go before stacks of 3, then anything larger).
function M:DeleteShardStack()
  if CursorHasItem() then
    WF:Print("Your cursor is holding something. Put it down first.")
    return
  end

  local soulBag = {}   -- bag -> true/false, looked up once per bag
  local stacks = {}
  WF:ForEachBagItem(function(bag, slot, link, count)
    if WF.ItemIdFromLink(link) == SHARD_ID then
      if soulBag[bag] == nil then soulBag[bag] = IsSoulBag(bag) end
      table.insert(stacks, { bag = bag, slot = slot, count = count, soul = soulBag[bag] })
    end
  end)

  if table.getn(stacks) == 0 then
    WF:Print("You have no Soul Shards.")
    return
  end

  table.sort(stacks, function(a, b)
    if a.soul ~= b.soul then return not a.soul end          -- outside soul bags first
    if a.count ~= b.count then return a.count < b.count end -- smallest stack first
    if a.bag ~= b.bag then return a.bag > b.bag end
    return a.slot > b.slot
  end)

  local s = stacks[1]
  PickupContainerItem(s.bag, s.slot)
  if not CursorHasItem() then
    WF:Print("Could not pick up that Soul Shard. Try again in a moment.")
    return
  end
  DeleteCursorItem()

  local where = ""
  if s.soul then where = " (from a soul bag)" end
  if s.count == 1 then
    WF:Print("Deleted a stack of 1 Soul Shard" .. where .. ".")
  else
    WF:Print("Deleted a stack of " .. s.count .. " Soul Shards" .. where .. ".")
  end
end

-- every shard stack that is outside a soul bag, and how many shards they hold
local function LooseShards()
  local soulBag = {}
  local stacks, total = {}, 0
  WF:ForEachBagItem(function(bag, slot, link, count)
    if WF.ItemIdFromLink(link) == SHARD_ID then
      if soulBag[bag] == nil then soulBag[bag] = IsSoulBag(bag) end
      if not soulBag[bag] then
        table.insert(stacks, { bag = bag, slot = slot, count = count })
        total = total + count
      end
    end
  end)
  return stacks, total
end

StaticPopupDialogs["WARLOCKFAMILIAR_DELETE_SHARDS"] = {
  text = "Delete all %s Soul Shards outside your soul bags?",
  button1 = "Delete",
  button2 = "Cancel",
  OnAccept = function() M:DeleteLooseShards() end,
  timeout = 0,
  whileDead = 1,
  hideOnEscape = 1
}

-- Shift-right-click on the Soul Shard icon: asks before deleting them all
function M:ConfirmDeleteLoose()
  local _, total = LooseShards()
  if total == 0 then
    WF:Print("You have no Soul Shards outside your soul bags.")
    return
  end
  StaticPopup_Show("WARLOCKFAMILIAR_DELETE_SHARDS", total)
end

-- Deletes EVERY shard stack that is outside a soul bag. Shards inside soul
-- bags are never touched.
function M:DeleteLooseShards()
  if CursorHasItem() then
    WF:Print("Your cursor is holding something. Put it down first.")
    return
  end

  local stacks = LooseShards()
  if table.getn(stacks) == 0 then
    WF:Print("You have no Soul Shards outside your soul bags.")
    return
  end

  local deleted, shards = 0, 0
  for i = 1, table.getn(stacks) do
    local s = stacks[i]
    PickupContainerItem(s.bag, s.slot)
    if not CursorHasItem() then break end   -- the pickup failed: stop here
    DeleteCursorItem()
    deleted = deleted + 1
    shards = shards + s.count
  end

  if shards == 1 then
    WF:Print("Deleted 1 Soul Shard from outside your soul bags.")
  else
    WF:Print("Deleted " .. shards .. " Soul Shards (" .. deleted .. " stack" ..
             (deleted == 1 and "" or "s") .. ") from outside your soul bags.")
  end
end

-- Summons the demon you most recently had out. It refuses while a living
-- demon is already out, so a click can't waste a Soul Shard on a re-summon.
function M:ResummonDemon()
  local fam = self.cdb.lastDemon or "Imp"   -- default: an Imp

  if UnitExists("pet") and not UnitIsDead("pet") then
    WF:Print("Your " .. (UnitCreatureFamily("pet") or "demon") .. " is already out.")
    return
  end

  for k = 1, table.getn(DEMONS) do
    if DEMONS[k].family == fam then
      if WF:GetSpellIndex(DEMONS[k].spell) then
        CastKnown(DEMONS[k].spell)
      else
        WF:Print("You have not learned " .. DEMONS[k].spell .. ".")
      end
      return
    end
  end
end

-- Sacrifice icon: left-click summons your most recent demon,
-- right-click casts Demonic Sacrifice (which sacrifices your current demon).
function M:SacClick(mouse)
  if mouse == "RightButton" then
    if not WF:GetSpellIndex("Demonic Sacrifice") then
      WF:Print("You have not learned Demonic Sacrifice.")
      return
    end
    CastKnown("Demonic Sacrifice")
  else
    self:ResummonDemon()
  end
end

----------------------------------------------------------------------
-- Rebuff icon: each press does the next missing step (see the top of the
-- file). The step is worked out from what is missing right now, so it does not
-- matter where you start or which steps you did yourself.
----------------------------------------------------------------------
local REBUFF_ICON = "Interface\\Icons\\Spell_Holy_Resurrection"
local REBUFF_SETTLE = 2   -- seconds a finished step gets to show its result

-- Returns the next step { order, label, spell | item }, or nil when nothing can
-- be done, and a list of the reasons why missing steps had to be skipped.
-- Reads the caches only.
function M:NextRebuff()
  local active = self.activeCache or {}
  local skipped = {}
  local shards = self.shardRes and self.shardRes.count or 0
  local db = self.db

  -- 1. armor
  local armor = BUFFS[1]
  if db.rbArmor ~= false and not FirstActiveBuff(armor.buffs, active) then
    local spell = FirstKnownSpell(armor.spells)
    if spell then return { order = 1, label = spell, spell = spell }, skipped end
  end

  -- 2 and 3. the stone in the header: create it, then use it
  local stone, stoneRes
  for i = 1, table.getn(STONES) do
    if STONES[i].label == self.stoneKey then
      stone = STONES[i]
      stoneRes = self.res and self.res[i]
    end
  end
  if db.rbStone ~= false and stone and stoneRes and not self.prevStone[stone.match] then
    if stoneRes.count > 0 then
      local cd = (stoneRes.cdEnd or 0) - GetTime()
      if cd <= 0 then
        return { order = 3, label = "Use " .. stone.label, item = stone }, skipped
      end
      table.insert(skipped, stone.label .. " is on cooldown (" .. WF.FormatTime(cd) .. ")")
    else
      local spell = BestSpell(stone.create)
      if spell and shards > 0 then
        return { order = 2, label = "Create " .. stone.label, spell = spell }, skipped
      elseif spell then
        table.insert(skipped, "no Soul Shard for a " .. stone.label)
      end
    end
  end

  -- 4 and 5. the demon, and its sacrifice
  for k = 1, table.getn(SAC_FX) do
    -- summoning a demon would cancel this buff
    if FindBuffContaining(active, SAC_FX[k].match) then return nil, skipped end
  end

  if UnitExists("pet") and not UnitIsDead("pet") then
    local fam = UnitCreatureFamily("pet")
    for k = 1, table.getn(DEMONS) do
      -- only demons that give a buff: never a Felguard or an enslaved demon
      if db.rbSac ~= false and DEMONS[k].family == fam and DEMONS[k].sac
         and WF:GetSpellIndex(SAC_SPELL) then
        return { order = 5, label = "Sacrifice " .. fam, spell = SAC_SPELL }, skipped
      end
    end
    return nil, skipped
  end

  if db.rbDemon == false then return nil, skipped end
  local fam = self.cdb.rebuffDemon or self.cdb.lastDemon
  local demon = DEMONS[1]
  for k = 1, table.getn(DEMONS) do
    if DEMONS[k].family == fam and DEMONS[k].sac then demon = DEMONS[k] end
  end
  if WF:GetSpellIndex(demon.spell) then
    if demon.shard and shards == 0 then
      table.insert(skipped, "no Soul Shard for a " .. demon.family)
    else
      return { order = 4, label = demon.spell, spell = demon.spell }, skipped
    end
  end
  return nil, skipped
end

-- the Rebuff icon: bright while there is a step to do, dark when there is none
function M:UpdateRebuffIcon()
  local step, skipped = self:NextRebuff()
  local tip
  if step then
    tip = "Rebuff: " .. step.label .. "\nEach click does the next missing step"
  elseif table.getn(skipped) > 0 then
    tip = "Rebuff: nothing left to cast"
  else
    tip = "Rebuff: done"
  end
  for i = 1, table.getn(skipped) do tip = tip .. "\nSkipped: " .. skipped[i] end
  self.indRebuff:Set(step ~= nil, "", REBUFF_ICON, tip)
  local c = step and 1 or 0.35
  self.indRebuff.icon:SetVertexColor(c, c, c)
  WF:SetStatusIconShown(self.indRebuff, true)
end

function M:Rebuff()
  if UnitIsDeadOrGhost("player") then
    WF:Print("You can rebuff once you are alive.")
    return
  end
  local now = GetTime()
  if self.castUntil and now < self.castUntil then return end   -- still casting

  -- decide on fresh data, not on a scan from before the last cast landed
  self.bagsDirty = true
  self.aurasDirty = true
  self:Scan()
  local step, skipped = self:NextRebuff()

  -- The result of the last step can arrive a moment after its cast ends: the
  -- stone is gone but its buff is not there yet. Going back a step then would
  -- waste a Soul Shard, or summon a demon that cancels the sacrifice buff.
  local last = self.rebuffLast
  if last and step and step.order <= last.order and now - last.t < REBUFF_SETTLE then return end

  if OnGcd(step and step.spell) then return end

  if table.getn(skipped) > 0 and (not step or WF:Due(self, "tRebuffSkip", 30)) then
    WF:Print("Rebuff skipped: " .. table.concat(skipped, ", ") .. ".")
  end
  if not step then
    if table.getn(skipped) == 0 then WF:Print("Nothing to rebuff.") end
    return
  end

  if step.spell and self:OutOfManaNow(step.spell) then
    WF:Print("Not enough mana for " .. step.spell .. ".")
    return
  end

  self.rebuffLast = { order = step.order, t = now }
  if step.item then
    self:RunAction({ kind = "use", match = step.item.match, names = step.item.names, plain = true })
  else
    CastKnown(step.spell)
  end
end

-- keeps track of how the last step ended; a failed one can be retried at once
function M:RebuffCastEvent(event)
  if not self.rebuffLast then return end
  if event == "SPELLCAST_STOP" then
    self.rebuffLast.t = GetTime()
  elseif event == "SPELLCAST_INTERRUPTED" or not self.castUntil then
    -- a FAILED while a cast is running is about another spell
    self.rebuffLast = nil
  end
end

function M:OnEnable()
  self:Refresh()
end

-- Says the configured line in /say and /raid (or /party) when you start casting Ritual of Souls.
-- A restarted cast within 10 seconds is not announced a second time.
function M:AnnounceRitual()
  local doSay = self.db.rosAnnounce ~= false
  local doRaid = self.db.rosRaid ~= false
  if not doSay and not doRaid then return end

  local line = self.db.rosLine
  if line == nil then line = ROS_DEFAULT_LINE end
  if line == "" then return end

  if not WF:Due(self, "tRos", 10) then return end
  if doSay then SendChatMessage(line, "SAY") end
  if doRaid then WF:SendGroup(line) end
end

-- /raid (or /party) line when Ritual of Souls is tried on cooldown; without a
-- group the line is only printed for you.
local CD_REPEAT = 5   -- seconds between two cooldown lines of the same kind

function M:AnnounceRitualCooldown(left)
  if self.db.rosCdAnnounce == false then return end
  if not WF:Due(self, "tRosCd", CD_REPEAT) then return end
  local text = FillCooldown(self.db.rosCdLine, ROS_CD_DEFAULT_LINE, left)
  if not WF:SendGroup(text) then WF:Print(text) end
end

-- A click on Ritual of Souls in this window: on cooldown it only says so.
function M:CastRitual()
  local left = WF:GetSpellCooldownLeft(ROS_SPELL)
  if left > 0 then
    self:AnnounceRitualCooldown(left)
  else
    CastKnown(ROS_SPELL)
  end
end

-- /raid (or /party) line when the Soulstone line is clicked on cooldown
function M:AnnounceSoulstoneCooldown(left)
  if self.db.ssCdAnnounce == false then return end
  if not WF:Due(self, "tSsCd", CD_REPEAT) then return end
  local text = FillCooldown(self.db.ssCdLine, SS_CD_DEFAULT_LINE, left)
  if not WF:SendGroup(text) then WF:Print(text) end
end

-- Casts from outside this window (action bars, macros, the spellbook):
-- the game's "not ready yet" error does not say which spell it is about, so the
-- cast functions are watched instead. isRitual() is only asked while the ritual
-- is on cooldown, which is read BEFORE the cast: a cast that works is silent.
local function CheckRitualTry(isRitual)
  if not M.running then return end
  -- an error in here must never stop the player's own cast
  local ok, err = pcall(function()
    local left = WF:GetSpellCooldownLeft(ROS_SPELL)
    if left > 0 and isRitual() then M:AnnounceRitualCooldown(left) end
  end)
  if not ok and WF:Due(M, "tHookErr", 30) then
    WF:Print("Ritual of Souls cooldown check failed: " .. tostring(err))
  end
end

function M:HookCasts()
  if self.castsHooked then return end
  self.castsHooked = true

  local castSpell = CastSpell
  CastSpell = function(id, book)
    CheckRitualTry(function() return GetSpellName(id, book) == ROS_SPELL end)
    return castSpell(id, book)
  end

  local castByName = CastSpellByName
  CastSpellByName = function(name, onSelf)
    CheckRitualTry(function()
      -- the name may carry a rank: "Ritual of Souls(Rank 1)"
      local base = string.gsub(name or "", "%s*%(.*$", "")
      return string.lower(base) == string.lower(ROS_SPELL)
    end)
    return castByName(name, onSelf)
  end

  local useAction = UseAction
  UseAction = function(slot, checkCursor, onSelf)
    CheckRitualTry(function()
      if GetActionText(slot) then return false end   -- a macro: its cast is seen above
      M.tip:SetOwner(WorldFrame, "ANCHOR_NONE")
      M.tip:SetAction(slot)
      local fs = getglobal("WarlockFamiliarBuffTipTextLeft1")
      return fs and fs:GetText() == ROS_SPELL
    end)
    return useAction(slot, checkCursor, onSelf)
  end
end

-- A Soulstone cast started: remember who it is for. That is the player a click
-- here aimed at, else (stone used straight from the bags) your friendly target.
function M:NoteSoulstoneCast()
  local now = GetTime()
  self.soulUsedAt = now
  local p = self.ssPending
  if p and now - p.t < 8 then
    p.t = now
  elseif UnitExists("target") and UnitIsPlayer("target") and UnitIsFriend("player", "target")
         and not UnitIsUnit("target", "player") then
    self.ssPending = { name = UnitName("target"), t = now }
  else
    self.ssPending = nil
  end
end

-- A Soulstone was used up (an interrupted cast never gets here): /say and /raid
-- (or /party when not in a raid) with the target, the minutes until the next
-- one and the server time.
function M:AnnounceSoulstone()
  local p = self.ssPending
  self.ssPending = nil
  local doSay = self.db.ssSay ~= false
  local doRaid = self.db.ssRaid ~= false
  if not doSay and not doRaid then return end

  -- no valid player target: say nothing
  if not p or GetTime() - p.t >= SOUL_USE_SECS then return end

  local line = self.db.ssLine
  if line == nil then line = SS_DEFAULT_LINE end
  if line == "" then return end
  local text = FillSoulText(line, p.name, math.ceil(self:SoulCooldownLeft() / 60))

  if doSay then SendChatMessage(text, "SAY") end
  if doRaid then WF:SendGroup(text) end
end

function M:OnEvent(event, a1, a2)
  if event == "SPELLCAST_STOP" or event == "SPELLCAST_FAILED" or event == "SPELLCAST_INTERRUPTED" then
    self:RebuffCastEvent(event)
  end
  if event == "BAG_UPDATE" or event == "BAG_UPDATE_COOLDOWN" then
    self.bagsDirty = true    -- rescanned on the next update
  elseif event == "UNIT_INVENTORY_CHANGED" then
    if a1 == "player" then self.bagsDirty = true end   -- weapon stones
  elseif event == "PLAYER_AURAS_CHANGED" then
    -- look for a freshly applied sacrifice buff (only while none is known to
    -- be active). The buff scan behind this is limited to once a second.
    if self.sacWas ~= true then
      self:DetectSacrifice()
    end
    self.aurasDirty = true   -- rescanned on the next update
  elseif event == "UI_ERROR_MESSAGE" then
    self:RaidCastFailed(a1)
  elseif event == "SPELLCAST_FAILED" then
    self:RaidCastFailed()
  elseif event == "SPELLCAST_STOP" or event == "SPELLCAST_INTERRUPTED" then
    self.castUntil = nil
  elseif event == "SPELLCAST_DELAYED" then
    if self.castUntil then self.castUntil = self.castUntil + (a1 or 0) / 1000 end
  elseif event == "SPELLCAST_START" then
    -- a2 = cast time in milliseconds; the end is normally reported by an event
    self.castUntil = GetTime() + (a2 or 0) / 1000 + 0.5
    if a1 == ROS_SPELL then
      self:AnnounceRitual()
    elseif a1 == SS_CAST then
      self:NoteSoulstoneCast()
    end
  elseif event == "SPELLCAST_CHANNEL_START" then
    if a2 == ROS_SPELL then
      self:AnnounceRitual()
    end
  elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
    self:UpdateSoulPrompt()   -- the reminder window hides in combat, returns after
  end
end

function M:OnDisable()
  self.soulPrompt = nil
  self.soulPromptTest = nil
  self.soulWasCd = nil
  if self.promptFrame then self.promptFrame:Hide() end
  self.sacWas = nil
  self.prevStone = nil
  self.castUntil = nil
  self.raidCast = nil
  self.rebuffLast = nil
  if self.indDA then
    WF:SetStatusIconShown(self.indDA, false)
    WF:SetStatusIconShown(self.indHS, false)
    WF:SetStatusIconShown(self.indSac, false)
    WF:SetStatusIconShown(self.indStone, false)
    WF:SetStatusIconShown(self.indShard, false)
    WF:SetStatusIconShown(self.indRebuff, false)
  end
end

function M:OnUpdate()
  -- a short while after a raid-buff cast, see whether everyone is buffed now
  if self.checkAt and GetTime() >= self.checkAt then
    self.checkAt = nil
    if self:AllBuffed(self:ScanRaid()) then
      PrintRaidBuffed()
    end
  end

  -- scan what changed or is due and rebuild the
  -- cached lines: this also updates the header status icons and their click
  -- actions, even while the window shows another module
  self:Refresh()
end

----------------------------------------------------------------------
-- commands for custom tracking (e.g. a server-specific "Voidstone")
----------------------------------------------------------------------
local function IndexOfNoCase(list, name)
  local lname = string.lower(name)
  for i = 1, table.getn(list) do
    if string.lower(list[i]) == lname then return i end
  end
  return nil
end

function M:OnSlash(args)
  local _, _, sub, rest = string.find(args, "^(%S+)%s*(.*)$")
  sub = sub and string.lower(sub) or ""

  if sub == "more" then
    self:ToggleExtras()
  elseif sub == "rebuff" then
    self:Rebuff()
  elseif sub == "item" and rest ~= "" then
    if not IndexOfNoCase(self.db.items, rest) then
      table.insert(self.db.items, rest)
    end
    WF:Print("Buff Manager now tracks item: " .. rest .. " (shown under extras).")
    self.tSlow = nil   -- one bag scan now, so the new item appears
    self:Refresh()
  elseif sub == "buff" and rest ~= "" then
    if not IndexOfNoCase(self.db.cbuffs, rest) then
      table.insert(self.db.cbuffs, rest)
    end
    WF:Print("Buff Manager now tracks buff: " .. rest .. " (shown under extras).")
    self:Refresh()
  elseif sub == "remove" and rest ~= "" then
    local i = IndexOfNoCase(self.db.items, rest)
    if i then
      table.remove(self.db.items, i)
      WF:Print("Stopped tracking item: " .. rest)
    else
      i = IndexOfNoCase(self.db.cbuffs, rest)
      if i then
        table.remove(self.db.cbuffs, i)
        WF:Print("Stopped tracking buff: " .. rest)
      else
        WF:Print("No custom entry named '" .. rest .. "'.")
      end
    end
    self.tSlow = nil   -- one bag scan now, so the list is right
    self:Refresh()
  elseif sub == "list" then
    local any = false
    for i = 1, table.getn(self.db.items) do
      WF:Print("item: " .. self.db.items[i])
      any = true
    end
    for i = 1, table.getn(self.db.cbuffs) do
      WF:Print("buff: " .. self.db.cbuffs[i])
      any = true
    end
    if not any then WF:Print("No custom entries.") end
  else
    WF:Print("Buff Manager: show | hide | rebuff | more | item <name> | buff <name> | remove <name> | list")
  end
end
