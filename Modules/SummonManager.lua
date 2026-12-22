--[[
  Summon Manager
  A paged list (10 per page) of your party / raid, showing where each member
  is, plus two buttons:

    Summon target  - casts Ritual of Summoning on your current target
    Auto summon    - picks the member who most needs a summon and casts it

  123 List       - shows only the members who typed "123" as a number of its
                   own in a chat line (say, yell, party, raid or whisper) in
                   the last 3 minutes, oldest first.
                   The small x beside a name removes that member from the list.
                   Someone who was out of range or out of zone leaves the list
                   when they come within 60 yards of you. Auto summon picks
                   these members first.

  Auto 123       - when on, the addon targets and summons the members on the
                   123 list by itself, oldest request first. Each ritual is
                   held for 10 seconds from its start (changeable in the Summon options) and
                   then the next member is summoned. It pauses in combat.

  Clicking a member in the list targets them; right-clicking summons them.

  Dead members can never be summoned, by Auto summon or by hand. Auto summon
  also skips: offline members, members already inside an instance, members
  who are near you and members you summoned a moment ago. It prefers living
  members in another zone, then living members who are far away in your zone.

  When a Ritual of Summoning starts, the addon can say a line in /say and /raid and
  whisper the target (both editable in the Options panel, with
  %t = target name and %z = zone). Nothing is announced for a dead target, a
  non-player, yourself, or when there is no target.

  Client mods (optional, used automatically when present):
    SuperWoW  - UnitPosition gives exact distances
    Nampower  - IsSpellUsable tells whether you are out of mana

  /wf summon                 show / hide the window
  /wf summon auto            summon the member who most needs it
  /wf summon 123 [on|off]    turn 123 auto summon on or off
  /wf summon 123 status      show the 123 list and why nobody is being summoned
  /wf summon target          summon your current target
  /wf summon ignore <zone>   treat a zone as an instance (members there are skipped)
  /wf summon unignore <zone>
  /wf summon list            show the ignored zones
]]

local WF = WarlockFamiliar

local SUM_SPELL = "Ritual of Summoning"
local SHARD_ID = 6265
local PAGE_SIZE = 10
local ROW_TOP = WF.TOP
local ROW_H = 18
local NEAR_YARDS = 40       -- default radius: closer than this, no summon is needed
local MIN_YARDS, MAX_YARDS = 5, 200
local RECENT_SECS = 90      -- a member summoned this recently is skipped by Auto summon
local SUM_COOLDOWN = 30     -- seconds before the same target is announced again
local FAIL_SECS = 60        -- Auto summon skips a member whose summon failed for this long
local REQUEST_SECS = 180     -- a "123" request stays on the 123 list this long
local CLOSE_YARDS = 60       -- a requester who comes this close leaves the 123 list
local HOLD_SECS = 10         -- 123 auto summon: seconds a ritual is held before the next member
local MIN_HOLD, MAX_HOLD = 3, 60
local RETRY_SECS = 3         -- 123 auto summon: pause after a cast that could not start
local CAST_SECS = 7          -- the 5 second cast plus some slack for lag
local RITUAL_SECS = 600      -- the portal stays open this long at most
local START_WAIT = 3        -- seconds to wait for a cast to start before calling it failed

-- error texts that are NOT the target's fault (the target is not blamed)
local NOT_TARGET_ERRORS = { "mana", "not ready", "cooldown", "moving", "already",
                            "in progress", "reagent", "shard", "busy", "combat",
                            "stunned", "silenced", "interrupted" }

local DEFAULT_SAY = "Summoning %t! I need 2 more people to click the portal!"
local DEFAULT_WHISPER = "I'm summoning you to %z! Accept the summon when the portal is ready."

-- Zone names that count as "instanced" (lowercase). Members whose zone is in
-- here are skipped by Auto summon. Add more with /wf summon ignore <zone>.
local INSTANCES = {
  -- vanilla dungeons
  ["ragefire chasm"] = true, ["wailing caverns"] = true, ["the deadmines"] = true,
  ["deadmines"] = true, ["shadowfang keep"] = true, ["blackfathom deeps"] = true,
  ["the stockade"] = true, ["gnomeregan"] = true, ["razorfen kraul"] = true,
  ["scarlet monastery"] = true, ["razorfen downs"] = true, ["uldaman"] = true,
  ["zul'farrak"] = true, ["maraudon"] = true, ["the temple of atal'hakkar"] = true,
  ["sunken temple"] = true, ["blackrock depths"] = true, ["blackrock spire"] = true,
  ["lower blackrock spire"] = true, ["upper blackrock spire"] = true,
  ["dire maul"] = true, ["scholomance"] = true, ["stratholme"] = true,
  -- vanilla raids
  ["molten core"] = true, ["onyxia's lair"] = true, ["blackwing lair"] = true,
  ["zul'gurub"] = true, ["ruins of ahn'qiraj"] = true, ["temple of ahn'qiraj"] = true,
  ["naxxramas"] = true,
  -- battlegrounds
  ["warsong gulch"] = true, ["arathi basin"] = true, ["alterac valley"] = true,
  -- Turtle WoW custom instances (check the names against your server)
  ["dragonmaw retreat"] = true, ["stormwind vault"] = true, ["hateforge quarry"] = true,
  ["lower karazhan halls"] = true, ["karazhan"] = true, ["gilneas city"] = true,
  ["the crescent grove"] = true, ["crescent grove"] = true, ["emerald sanctum"] = true,
  ["black morass"] = true, ["the black morass"] = true
}

-- display order of the list (smaller first) and the status text of each state
local STATE_ORDER = { away = 1, far = 2, summoning = 3, failed = 4, dead = 5, near = 6, instance = 7, offline = 8 }

local M = WF:RegisterModule("summon", {
  title = "Summon Manager",
  short = "Summon",
  minLevel = 20,
  interval = 0.2,
  events = { "BAG_UPDATE", "SPELLCAST_START", "SPELLCAST_CHANNEL_START", "SPELLCAST_CHANNEL_STOP",
             "SPELLCAST_FAILED", "SPELLCAST_INTERRUPTED", "UI_ERROR_MESSAGE",
             "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_PARTY", "CHAT_MSG_RAID",
             "CHAT_MSG_RAID_LEADER", "CHAT_MSG_WHISPER", "PLAYER_TARGET_CHANGED" },
})

M.rows = {}
M.page = 1
M.summoned = {}   -- name -> GetTime() of the last summon cast on them
M.requests = {}   -- name -> { t = GetTime() of the last "123", needs = true/false/nil }
M.view123 = false -- true: the list shows only the 123 requesters
M.failed = {}     -- name -> { t = GetTime(), reason = text } of a summon that failed

----------------------------------------------------------------------
-- helpers
----------------------------------------------------------------------
local function IsInstanceZone(zone)
  if not zone or zone == "" then return false end
  local z = string.lower(zone)
  if INSTANCES[z] then return true end
  local ignore = M.db and M.db.ignore
  if ignore and ignore[z] then return true end
  return false
end

-- fills in %t (target) and %z (zone)
local function FillText(line, name, zone)
  line = string.gsub(line, "%%t", function() return name end)
  line = string.gsub(line, "%%z", function() return zone end)
  return line
end

-- exact distance in yards (SuperWoW's UnitPosition), or nil
local function ExactYards(unit)
  if not (WF.HasSuperWoW() and UnitPosition) then return nil end
  local px, py = UnitPosition("player")
  local ux, uy = UnitPosition(unit)
  if not (px and py and ux and uy) then return nil end
  -- map fractions (0..1) are not yards: refuse to use them
  if math.abs(px) <= 1.5 and math.abs(py) <= 1.5
     and math.abs(ux) <= 1.5 and math.abs(uy) <= 1.5 then
    return nil
  end
  local dx, dy = px - ux, py - uy
  return math.sqrt(dx * dx + dy * dy)
end

-- the unit id ("raidN" / "partyN") of a group member by name, or nil
local function FindUnit(name)
  if GetNumRaidMembers() > 0 then
    for i = 1, GetNumRaidMembers() do
      if UnitName("raid" .. i) == name then return "raid" .. i end
    end
  else
    for i = 1, GetNumPartyMembers() do
      if UnitName("party" .. i) == name then return "party" .. i end
    end
  end
  return nil
end

-- true when a chat line has "123" as a number of its own: "123", "123 pls" and
-- "summon 123!" count; "1230g", "123g", "1,123" and item links do not
local function HasRequest(msg)
  if not msg then return false end
  -- links carry hidden ids that can contain 123
  local text = " " .. string.gsub(msg, "|H.-|h.-|h", " ") .. "  "
  local from = 1
  while true do
    local s, e = string.find(text, "123", from, true)
    if not s then return false end
    if not string.find(string.sub(text, s - 1, s - 1), "%w")
       and not string.find(string.sub(text, e + 1, e + 1), "%w")
       and not string.find(string.sub(text, 1, s - 1), "%d[.,]$")
       and not string.find(string.sub(text, e + 1, e + 2), "^[.,]%d") then
      return true
    end
    from = e + 1
  end
end

local function Short(text, n)
  if not text then return "" end
  if string.len(text) > n then return string.sub(text, 1, n - 1) .. "." end
  return text
end

----------------------------------------------------------------------
-- scanning (the group every update, bags when they change)
----------------------------------------------------------------------
-- builds one list entry and works out its state
function M:MakeMember(name, unit, fileName, level, zone, online, dead, myZone)
  local m = {
    name = name, unit = unit, class = fileName, level = level,
    zone = zone or "", online = online and true or false, dead = dead and true or false
  }
  m.sameZone = (m.zone ~= "" and m.zone == myZone)
  m.instance = (not m.sameZone) and IsInstanceZone(m.zone)

  if m.online and m.sameZone then
    local radius = self.db.nearYards or NEAR_YARDS
    local yards = ExactYards(unit)
    if yards then
      m.yards = yards
      m.near = (yards <= radius)
    else
      -- no exact distance: the closest interact check that fits the radius
      -- (about 10, 11 or 28 yards)
      local idx = 4
      if radius <= 10 then idx = 3 elseif radius <= 20 then idx = 2 end
      m.near = CheckInteractDistance(unit, idx) and true or false
    end
    -- "close" for the 123 list: within 60 yards (exact with SuperWoW; without
    -- it the best available check is the 28 yard interact distance)
    if yards then
      m.close = (yards <= CLOSE_YARDS)
    else
      m.close = CheckInteractDistance(unit, 4) and true or false
    end
    m.visible = UnitIsVisible(unit) and true or false
  end

  local t = self.summoned[name]
  m.recent = (t and GetTime() - t < RECENT_SECS) and true or false
  local f = self.failed[name]
  if f and GetTime() - f.t < FAIL_SECS then
    m.failed = f
  else
    self.failed[name] = nil
  end

  if not m.online then
    m.state = "offline"
  elseif m.instance then
    m.state = "instance"
  elseif m.dead then
    m.state = "dead"
  elseif m.sameZone and m.near then
    m.state = "near"
  elseif m.recent then
    m.state = "summoning"
  elseif m.failed then
    m.state = "failed"          -- the last summon on them failed: skipped for a while
  elseif m.sameZone then
    m.state = "far"
  else
    m.state = "away"
  end
  return m
end

function M:ScanGroup()
  local list = {}
  local myName = UnitName("player")
  local myZone = GetRealZoneText() or ""
  local nRaid = GetNumRaidMembers()

  if nRaid > 0 then
    for i = 1, nRaid do
      local name, rank, subgroup, level, class, fileName, zone, online, isDead = GetRaidRosterInfo(i)
      if name and name ~= myName then
        local unit = "raid" .. i
        if not zone or zone == "" then
          -- no roster zone: a visible member must be in your zone
          if UnitIsVisible(unit) then zone = myZone else zone = "" end
        end
        local dead = isDead or UnitIsDeadOrGhost(unit)
        table.insert(list, self:MakeMember(name, unit, fileName, level, zone, online, dead, myZone))
      end
    end
  else
    -- 1.12 has no zone name for party members. A member who is visible, or who
    -- shows on the map of your current zone, is in your zone.
    local mapOK = false
    if not (WorldMapFrame and WorldMapFrame:IsVisible()) and not IsInstanceZone(myZone) then
      -- once a second is enough, and it is an event for every map addon
      if WF:Due(self, "tMap", 1) then SetMapToCurrentZone() end
      mapOK = true
    end
    for i = 1, GetNumPartyMembers() do
      local unit = "party" .. i
      local name = UnitName(unit)
      if name then
        local _, fileName = UnitClass(unit)
        local here = UnitIsVisible(unit)
        if not here and mapOK then
          local x, y = GetPlayerMapPosition(unit)
          here = (x and y and (x ~= 0 or y ~= 0)) and true or false
        end
        local zone = ""
        if here then zone = myZone end
        table.insert(list, self:MakeMember(name, unit, fileName, UnitLevel(unit), zone,
                                           UnitIsConnected(unit), UnitIsDeadOrGhost(unit), myZone))
      end
    end
  end

  -- members who need a summon first, then by name
  table.sort(list, function(a, b)
    local oa, ob = STATE_ORDER[a.state], STATE_ORDER[b.state]
    if oa ~= ob then return oa < ob end
    return a.name < b.name
  end)
  return list
end

-- Brings the 123 requests up to date against the member list: expired
-- requests, people who left the group, and people who were out of range or
-- out of zone and are now within 60 yards are dropped.
-- a short line in chat about what the 123 list is doing (only while auto 123 is on)
function M:Note(text)
  if self.db.auto123 then WF:Print("123: " .. text) end
end

function M:UpdateRequests()
  local byName = {}
  for i = 1, table.getn(self.members) do
    byName[self.members[i].name] = self.members[i]
  end
  local now = GetTime()
  for name, r in pairs(self.requests) do
    local m = byName[name]
    if now - r.t > REQUEST_SECS or not m then
      self.requests[name] = nil
      self:Note(name .. " left the 123 list (" .. (m and "expired" or "not in your group") .. ").")
    elseif r.needs == nil then
      -- first look since the request: only people who were out of range count
      if m.close then
        self.requests[name] = nil
        self:Note(name .. " is already close (within " .. CLOSE_YARDS .. " yards): not listed.")
      else
        r.needs = true
        self:Note(name .. " asked for a summon (" .. (m.zone ~= "" and m.zone or "elsewhere") .. ").")
      end
    elseif m.close then
      self.requests[name] = nil
      self:Note(name .. " arrived: removed from the 123 list.")
    end
  end
end

function M:Scan()
  if self.bagsDirty or not self.shards or WF:Due(self, "tSlow", 2) then
    self.bagsDirty = nil
    self.shards = WF:CountItemId(SHARD_ID)
  end
  self.members = self:ScanGroup()
  self:UpdateRequests()
end

-- the members on the 123 list, oldest request first
function M:Requesters()
  local out = {}
  if not self.members then return out end
  for i = 1, table.getn(self.members) do
    local m = self.members[i]
    local r = self.requests[m.name]
    if r and r.needs then
      m.requestT = r.t
      table.insert(out, m)
    end
  end
  table.sort(out, function(a, b) return a.requestT < b.requestT end)
  return out
end

----------------------------------------------------------------------
-- summoning
----------------------------------------------------------------------
-- true while a Ritual of Summoning is being cast or is being channelled
function M:Busy()
  local now = GetTime()
  if self.channeling and now - self.channeling < RITUAL_SECS then return true end
  if self.castingAt and now - self.castingAt < CAST_SECS then return true end
  return false
end

-- the summon on `name` did not go through: Auto summon may pick them again
function M:Unmark(name)
  if name then self.summoned[name] = nil end
end

-- Casts Ritual of Summoning on the member `m`. `token` is "target" when the
-- member is already your target.
function M:CastSummon(m, token)
  if not WF:GetSpellIndex(SUM_SPELL) then
    WF:Print("You have not learned " .. SUM_SPELL .. ".")
    return false
  end
  if not m.online then
    WF:Print(m.name .. " is offline.")
    return false
  end
  if m.dead or UnitIsDeadOrGhost(m.unit) then
    WF:Print(m.name .. " is dead and cannot be summoned.")
    return false
  end
  if self:Busy() then
    WF:Print("A summoning ritual is already in progress.")
    return false
  end
  if WF:CountItemId(SHARD_ID) == 0 then
    WF:Print("You need a Soul Shard to summon.")
    return false
  end
  if WF.HasNampower() then
    local _, oom = IsSpellUsable(SUM_SPELL)
    if oom == 1 then
      WF:Print("Not enough mana for " .. SUM_SPELL .. ".")
      return false
    end
  end

  -- remember who this cast is for (the announcement reads it), and that we
  -- are waiting for it to start: if it never does, this member is skipped
  self.pending = { name = m.name, t = GetTime() }
  self.attempt = { name = m.name, t = GetTime() }
  self.failed[m.name] = nil

  -- Ritual of Summoning needs the member targeted, and the follow-up after the
  -- cast needs them to STAY targeted: so they are targeted and the target is
  -- never cleared or restored afterwards.
  local hadTarget = UnitExists("target")
  local sameTarget = (token == "target") or (hadTarget and UnitIsUnit("target", m.unit))
  if not sameTarget then
    TargetUnit(m.unit)
    if UnitName("target") ~= m.name then
      TargetByName(m.name, true)       -- second try: by name (needs them in view)
    end
    if UnitName("target") ~= m.name then
      -- they cannot be targeted: skip them
      self:MarkFailed("could not target them")
      return false
    end
  end

  CastSpellByName(SUM_SPELL)
  if SpellIsTargeting() then SpellTargetUnit(m.unit) end
  -- the cast is on its way: they count as summoned now, and nothing waits for
  -- the game to answer. An error, a failed cast or an interruption takes the
  -- mark away again (see OnEvent).
  self.summoned[m.name] = GetTime()
  self.castTarget = m.name      -- must stay targeted until the next summon
  self.holdUntil = GetTime() + (self.db.holdSecs or HOLD_SECS)
  return true
end

-- "Summon target" button: Ritual of Summoning on your current target
function M:SummonTarget()
  if not UnitExists("target") or not UnitIsPlayer("target") or UnitIsUnit("target", "player") then
    WF:Print("Target a party or raid member first.")
    return
  end
  local name = UnitName("target")
  self.members = self:ScanGroup()
  for i = 1, table.getn(self.members) do
    if self.members[i].name == name then
      self:CastSummon(self.members[i], "target")
      return
    end
  end
  WF:Print(name .. " is not in your group.")
end

-- who should Auto summon pick? nil when nobody needs a summon.
-- 1. living members in another zone   2. living members far away in your zone
-- Never dead or offline members, members inside an instance, near members or
-- members summoned a moment ago.
function M:PickAuto()
  local best, bestKey
  for i = 1, table.getn(self.members) do
    local m = self.members[i]
    local tier = nil
    if not m.recent and not m.failed then
      if m.state == "away" then
        tier = 1
      elseif m.state == "far" then
        tier = 2
      end
    end
    if tier then
      -- farthest first inside a tier (exact distance if known; otherwise a
      -- member you cannot see counts as farther than one you can)
      local far = m.yards
      if not far then
        if m.visible then far = 60 else far = 1000 end
      end
      local key = tier * 100000 - far
      -- members who typed 123 go first (oldest request first)
      local r = self.requests[m.name]
      if r and r.needs then key = key - 10000000 + (GetTime() - r.t) * -1 end
      if not bestKey or key < bestKey then
        best, bestKey = m, key
      end
    end
  end
  return best
end

-- "Auto summon" button
function M:AutoSummon()
  self.members = self:ScanGroup()
  self:UpdateRequests()
  local m
  if self.view123 then
    -- the 123 list is showing: only its members are summoned
    m = self:NextRequester()
    if not m then
      WF:Print("Nobody on the 123 list can be summoned right now.")
      return
    end
  else
    m = self:PickAuto()
    if not m then
      WF:Print("Nobody needs a summon.")
      return
    end
  end
  local where = m.zone
  if where == "" then where = "elsewhere" end
  if self:CastSummon(m) then
    WF:Print("Summoning " .. m.name .. " (" .. where .. ").")
  end
end

----------------------------------------------------------------------
-- 123 auto summon: the addon summons the members on the 123 list, one at a
-- time, oldest request first. Each ritual is held for the hold time (10
-- seconds by default) and then stopped so the next member can be summoned.
-- A ritual that finishes sooner (people clicked the portal) moves on at once.
----------------------------------------------------------------------
-- called when a Ritual of Summoning starts: the hold time runs from here
function M:StartHold()
  local now = GetTime()
  if not self.holdUntil or now > self.holdUntil then
    self.holdUntil = now + (self.db.holdSecs or HOLD_SECS)
  end
end

-- the next member on the 123 list who can be summoned right now
function M:NextRequester()
  local list = self:Requesters()
  for i = 1, table.getn(list) do
    local m = list[i]
    if (m.state == "away" or m.state == "far") and not m.recent and not m.failed then
      return m
    end
  end
  return nil
end

function M:SetAuto123(on)
  self.db.auto123 = on and true or false
  self.autoCast = nil
  self.autoRetryAt = nil
  WF:Print("123 auto summon " .. (on and "on." or "off."))
  if self.frame and self.frame:IsVisible() then self:Draw() end
end

-- one line per reason, at most once every 10 seconds, so a silent failure
-- explains itself without flooding the chat
function M:AutoSay(text)
  local now = GetTime()
  if self.autoSaid ~= text or not self.autoSaidAt or now - self.autoSaidAt > 10 then
    self.autoSaid, self.autoSaidAt = text, now
    WF:Print("123: " .. text)
  end
end

-- why nobody on the list can be summoned right now
local function WhyNot(m)
  if m.dead then return "dead" end
  if not m.online then return "offline" end
  if m.instance then return "in an instance" end
  if m.recent then return "summoned a moment ago" end
  if m.failed then return "last summon failed" end
  if m.state == "near" then return "near you" end
  return m.state
end

-- runs twice a second at most (also with the window closed or collapsed)
function M:AutoTick()
  if not self.db.auto123 then return end
  if GetNumRaidMembers() == 0 and GetNumPartyMembers() == 0 then return end
  if UnitAffectingCombat("player") or UnitIsDeadOrGhost("player") then return end
  local now = GetTime()
  if self.autoRetryAt and now < self.autoRetryAt then return end
  if not self.members or WF:Due(self, "tAutoScan", 1) then
    self.members = self:ScanGroup()
    self:UpdateRequests()
  end

  -- the hold: after a ritual starts, nothing new is started until the hold
  -- time is over; a ritual that is still going then gets stopped
  if self.holdUntil and now < self.holdUntil then return end
  if self:Busy() then
    if self:NextRequester() then
      SpellStopCasting()
      self.channeling = nil
      self.castingAt = nil
    else
      return
    end
  end

  local m = self:NextRequester()
  if not m then
    local list = self:Requesters()
    if table.getn(list) > 0 then
      self:AutoSay(list[1].name .. " cannot be summoned: " .. WhyNot(list[1]) .. ".")
    end
    return
  end
  self.autoRetryAt = now + RETRY_SECS
  if self:CastSummon(m) then
    WF:Print("123: summoning " .. m.name .. ".")
  else
    self:AutoSay("could not start the summon on " .. m.name .. ".")
  end
end

-- /wf summon 123 status
function M:AutoStatus()
  WF:Print("123 auto summon is " .. (self.db.auto123 and "on" or "off") ..
           ", hold " .. (self.db.holdSecs or HOLD_SECS) .. "s.")
  local n = 0
  for name, r in pairs(self.requests) do
    n = n + 1
    local m
    for i = 1, table.getn(self.members or {}) do
      if self.members[i].name == name then m = self.members[i] end
    end
    WF:Print("  " .. name .. ": asked " .. math.floor(GetTime() - r.t) .. "s ago, " ..
             (r.needs and "waiting" or "not waiting") ..
             (m and (", " .. WhyNot(m)) or ", not in group"))
  end
  if n == 0 then WF:Print("  Nobody on the 123 list.") end
  WF:Print("  combat: " .. (UnitAffectingCombat("player") and "yes" or "no") ..
           ", ritual busy: " .. (self:Busy() and "yes" or "no") ..
           ", shards: " .. WF:CountItemId(SHARD_ID))
end

----------------------------------------------------------------------
-- announcements (Ritual of Summoning started)
----------------------------------------------------------------------
function M:Announce()
  local doSay = self.db.say ~= false
  local doRaid = self.db.raid ~= false
  local doWhisper = self.db.whisper ~= false

  -- who is it for: the member a click here aimed at, else your player target
  local name
  local p = self.pending
  if p and GetTime() - p.t < 8 then
    name = p.name
  elseif UnitExists("target") and UnitIsPlayer("target") and not UnitIsUnit("target", "player") then
    name = UnitName("target")
  end
  self.pending = nil
  if not name then return end

  local unit = FindUnit(name)
  if not unit then return end            -- not in your group: not a summon target
  self.summoned[name] = GetTime()        -- Auto summon leaves them alone for a while
  self.ritualFor = name                  -- unmarked again if the cast is interrupted

  if not doSay and not doRaid and not doWhisper then return end
  if UnitIsDeadOrGhost(unit) then return end   -- nothing is announced for the dead

  -- 30 second cooldown per target; a different target is announced right away
  local now = GetTime()
  self.lastAnnounce = self.lastAnnounce or {}
  local last = self.lastAnnounce[name]
  if last and now - last < SUM_COOLDOWN then return end
  for k, t in pairs(self.lastAnnounce) do
    if now - t >= SUM_COOLDOWN then self.lastAnnounce[k] = nil end
  end
  self.lastAnnounce[name] = now

  local zone = GetRealZoneText() or ""

  if doSay or doRaid then
    local line = self.db.sayLine
    if line == nil then line = DEFAULT_SAY end
    if line ~= "" then
      local text = FillText(line, name, zone)
      if doSay then SendChatMessage(text, "SAY") end
      if doRaid then WF:SendGroup(text) end
    end
  end

  if doWhisper then
    local line = self.db.whisperLine
    if line == nil then line = DEFAULT_WHISPER end
    if line ~= "" then
      SendChatMessage(FillText(line, name, zone), "WHISPER", nil, name)
    end
  end
end

-- the cast on self.attempt did not start: remember it and skip that member
function M:MarkFailed(reason)
  local a = self.attempt
  if not a then return end
  self.attempt = nil
  self.pending = nil
  self.summoned[a.name] = nil
  self.holdUntil = nil
  self.failed[a.name] = { t = GetTime(), reason = reason }
  local why = ""
  if reason and reason ~= "" then why = ": " .. reason end
  WF:Print("Could not summon " .. a.name .. why .. ". Auto summon skips them for "
           .. FAIL_SECS .. " seconds.")
  self.members = self:ScanGroup()   -- show the new state now
end

local function IsNotTargetError(msg)
  local lower = string.lower(msg or "")
  for i = 1, table.getn(NOT_TARGET_ERRORS) do
    if string.find(lower, NOT_TARGET_ERRORS[i], 1, true) then return true end
  end
  return false
end

-- called every update: the game does not have to answer a cast. An error
-- message right after the click marks the member failed (see OnEvent);
-- silence just ends the wait.
function M:CheckAttempt()
  local a = self.attempt
  if a and GetTime() - a.t > START_WAIT then
    self.attempt = nil
  end
end

function M:OnEvent(event, a1, a2)
  if event == "BAG_UPDATE" then
    self.bagsDirty = true   -- recounted on the next update
    return
  end
  if string.sub(event, 1, 9) == "CHAT_MSG_" and a2 and a2 ~= UnitName("player")
     and HasRequest(a1) and not FindUnit(a2) then
    self:Note(a2 .. " typed 123 but is not in your group.")
  end
  if string.sub(event, 1, 9) == "CHAT_MSG_" then
    -- a group member typed "123": they want a summon
    if a2 and a2 ~= UnitName("player") and HasRequest(a1) and FindUnit(a2) then
      if WF:Due(self, "tChat", 1) or not self.members then
        self.members = self:ScanGroup()   -- fresh positions for the first look
      end
      local r = self.requests[a2]
      if not r then
        r = {}
        self.requests[a2] = r
      end
      r.t = GetTime()
      r.needs = nil
      self:UpdateRequests()
      if self.frame and self.frame:IsVisible() then self:Draw() end
    end
  elseif event == "PLAYER_TARGET_CHANGED" then
    -- the summoned member has to stay targeted until the next summon starts
    local want = self.castTarget
    if self.db.auto123 and want and self.holdUntil and GetTime() < self.holdUntil + 30
       and UnitName("target") ~= want then
      WF:Print("123: your target changed to " .. (UnitName("target") or "nothing")
               .. " while " .. want .. " was being summoned.")
    end
  elseif event == "SPELLCAST_START" then
    self.castingAt = nil          -- whatever was being cast before is over
    self.ritualFor = nil
    if a1 == SUM_SPELL then
      self:StartHold()
      self.castingAt = GetTime()
      self.attempt = nil          -- it started: not a failure
      self:Announce()
    end
  elseif event == "SPELLCAST_CHANNEL_START" then
    -- 1.12 only says "Channeling" here, not which spell: a channel that follows
    -- our ritual cast is the ritual (already announced when the cast started)
    local ours = self.castingAt and GetTime() - self.castingAt < CAST_SECS
    if ours or a2 == SUM_SPELL then
      self:StartHold()
      self.channeling = GetTime()
      self.castingAt = nil
      self.attempt = nil
      if not ours then self:Announce() end
    end
  elseif event == "UI_ERROR_MESSAGE" then
    if self.db.auto123 and self.holdUntil and GetTime() < self.holdUntil + 5 then
      WF:Print("123: game message: " .. tostring(a1))
    end
    -- an error right after our click: blame the target unless the text says
    -- the problem is something else (mana, cooldown, movement...)
    local a = self.attempt
    if a and GetTime() - a.t < START_WAIT then
      if IsNotTargetError(a1) then
        self:Unmark(a.name)
        self.attempt = nil
        self.pending = nil
      else
        self:MarkFailed(a1)
      end
    end
  elseif event == "SPELLCAST_CHANNEL_STOP" then
    self.channeling = nil
    self.castingAt = nil
  elseif event == "SPELLCAST_INTERRUPTED" then
    if self.db.auto123 and self.castTarget and self.holdUntil and GetTime() < self.holdUntil + 30 then
      WF:Print("123: the ritual on " .. self.castTarget .. " was interrupted.")
    end
    if self.castingAt then self:Unmark(self.ritualFor) end   -- no portal was opened
    self.channeling = nil
    self.castingAt = nil
  elseif event == "SPELLCAST_FAILED" then
    -- our cast never started. (While a ritual is already being cast this is
    -- some other spell failing, and the ritual goes on.) The attempt is kept:
    -- the error text that says why may still follow.
    if self.attempt then self:Unmark(self.attempt.name) end
  end
end

----------------------------------------------------------------------
-- drawing (cache only: no scanning in here)
----------------------------------------------------------------------
local function StateText(m)
  local s = m.state
  if s == "away" then return "|cffff8800Away|r" end
  if s == "far" then
    if m.yards then return "|cffffd100Far " .. math.floor(m.yards + 0.5) .. "y|r" end
    return "|cffffd100Far|r"
  end
  if s == "summoning" then return "|cff00ccffSummoning|r" end
  if s == "failed" then return "|cffff6040Failed|r" end
  if s == "dead" then return "|cffff4040Dead|r" end
  if s == "near" then
    if m.yards then return "|cff40ff40Near " .. math.floor(m.yards + 0.5) .. "y|r" end
    return "|cff40ff40Near|r"
  end
  if s == "instance" then return "|cff999999Instance|r" end
  return "|cff999999Offline|r"
end

function M:Draw()
  if not self.frame or not self.members then return end

  local list = self.members
  if self.view123 then list = self:Requesters() end
  local n = table.getn(list)
  local pages = math.ceil(n / PAGE_SIZE)
  if pages < 1 then pages = 1 end
  if self.page > pages then self.page = pages end
  if self.page < 1 then self.page = 1 end

  local first = (self.page - 1) * PAGE_SIZE
  for i = 1, PAGE_SIZE do
    local row = self.rows[i]
    local m = list[first + i]
    if m then
      row.unit = m.unit
      row.member = m
      local c = m.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[m.class]
      if c then
        row.name:SetTextColor(c.r, c.g, c.b)
      else
        row.name:SetTextColor(1, 0.82, 0)
      end
      row.name:SetText(Short(m.name, 12))
      local zone = m.zone
      if zone == "" then zone = "Elsewhere" end
      row.zone:SetText(Short(zone, 17))
      row.status:SetText(StateText(m))
      if self.view123 then
        row.remove:Show()
        row.status:SetPoint("RIGHT", row, "RIGHT", -18, 0)
      else
        row.remove:Hide()
        row.status:SetPoint("RIGHT", row, "RIGHT", -4, 0)
      end
      if m.failed then
        row.tooltipText = "Left-click: target\nRight-click: summon\nLast summon failed: "
                          .. (m.failed.reason or "no response")
      else
        row.tooltipText = "Left-click: target\nRight-click: summon"
      end
      if UnitExists("target") and UnitIsUnit("target", m.unit) then
        row.sel:Show()
      else
        row.sel:Hide()
      end
      row:Show()
    else
      row.unit = nil
      row.member = nil
      row.remove:Hide()
      row:Hide()
    end
  end

  if n == 0 then
    if self.view123 then
      self.emptyText:SetText("Nobody has asked for a summon (123) lately.")
    else
      self.emptyText:SetText("Join a party or raid to see members here.")
    end
    self.emptyText:Show()
  else
    self.emptyText:Hide()
  end

  -- the 123 button: green while that list is showing, with the request count
  local waiting = 0
  for name, r in pairs(self.requests) do
    if r.needs then waiting = waiting + 1 end
  end
  local label = "123 List"
  if waiting > 0 then label = label .. " (" .. waiting .. ")" end
  if self.view123 then label = "|cff40ff40" .. label .. "|r" end
  self.listBtn:SetText(label)
  if self.db.auto123 then
    self.autoToggle:SetText("|cff40ff40Auto 123: On|r")
  else
    self.autoToggle:SetText("Auto 123: Off")
  end

  self.pageText:SetText("Page " .. self.page .. "/" .. pages .. "  (" .. n .. ")")
  if self.page > 1 then self.prevBtn:Enable() else self.prevBtn:Disable() end
  if self.page < pages then self.nextBtn:Enable() else self.nextBtn:Disable() end

  -- one-line summary: who needs a summon, shards
  local need = 0
  for i = 1, n do
    if list[i].state == "away" or list[i].state == "far" then need = need + 1 end
  end
  local shards = self.shards or 0
  local shardText = tostring(shards)
  if shards == 0 then shardText = "|cffff4040" .. shardText .. "|r" end
  self.info:SetText("Need a summon: |cffffffff" .. need .. "|r    Soul Shards: " .. shardText)
end

function M:Refresh()
  if not self.frame then return end
  self:Scan()
  self:Draw()
end

----------------------------------------------------------------------
-- window
----------------------------------------------------------------------
function M:OnLoad()
  -- the summon announcement settings used to live in the Buff Manager
  local old = WarlockFamiliarDB and WarlockFamiliarDB.mod and WarlockFamiliarDB.mod.buffs
  if old then
    local moves = { sumSay = "say", sumWhisper = "whisper",
                    sumSayLine = "sayLine", sumWhisperLine = "whisperLine" }
    for from, to in pairs(moves) do
      if old[from] ~= nil then
        if self.db[to] == nil then self.db[to] = old[from] end
        old[from] = nil
      end
    end
  end

  local height = ROW_TOP + PAGE_SIZE * ROW_H + 6 + 3 * (WF.BTN_H + WF.GAP) + 2 + 10 + WF.PAD
                 -- list, pager and two button rows, summary line
  local f = WF:CreateWindow(self, 0, height)

  self.emptyText = f:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  self.emptyText:SetPoint("TOP", f, "TOP", 0, -14)
  self.emptyText:SetText("Join a party or raid to see members here.")

  for i = 1, PAGE_SIZE do
    local row = CreateFrame("Button", nil, f)
    row:SetWidth(WF.CONTENT_W)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", f, "TOPLEFT", WF.PAD, -ROW_TOP - (i - 1) * ROW_H)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")

    -- marks the member you have targeted
    row.sel = row:CreateTexture(nil, "BACKGROUND")
    row.sel:SetAllPoints(row)
    row.sel:SetTexture(1, 1, 1, 0.12)
    row.sel:Hide()

    row.name = row:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    row.name:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.name:SetJustifyH("LEFT")

    row.zone = row:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    row.zone:SetPoint("LEFT", row, "LEFT", 82, 0)
    row.zone:SetJustifyH("LEFT")
    row.zone:SetTextColor(0.7, 0.7, 0.7)

    row.status = row:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    row.status:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.status:SetJustifyH("RIGHT")

    -- small x at the right end of the row (123 list only): removes the member
    -- from the list. Draw moves the status text left to make room for it.
    local x = CreateFrame("Button", nil, row)
    x:SetWidth(16)
    x:SetHeight(16)
    x:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    x.text = x:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    x.text:SetPoint("CENTER", x, "CENTER", 0, 0)
    x.text:SetText("x")
    x.text:SetTextColor(1, 0.3, 0.3)
    x:SetScript("OnClick", function()
      local m = this:GetParent().member
      if m then
        M.requests[m.name] = nil
        M:Draw()
      end
    end)
    WF:SetTooltip(x, "Remove from the 123 list")
    x:Hide()
    row.remove = x

    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function()
      local r = this
      if not r.unit then return end
      if arg1 == "RightButton" then
        if r.member then M:CastSummon(r.member) end
      else
        TargetUnit(r.unit)
      end
    end)
    WF:SetTooltip(row, "Left-click: target\nRight-click: summon")

    row:Hide()
    self.rows[i] = row
  end

  -- pager
  local pagerY = ROW_TOP + PAGE_SIZE * ROW_H + 6
  self.prevBtn = WF:CreateButton(f, "<", 30, WF.BTN_H)
  self.prevBtn:SetPoint("TOPLEFT", f, "TOPLEFT", WF.PAD, -pagerY)
  self.prevBtn:SetScript("OnClick", function()
    M.page = M.page - 1
    M:Draw()
  end)

  self.nextBtn = WF:CreateButton(f, ">", 30, WF.BTN_H)
  self.nextBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -WF.PAD, -pagerY)
  self.nextBtn:SetScript("OnClick", function()
    M.page = M.page + 1
    M:Draw()
  end)

  self.pageText = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  self.pageText:SetPoint("TOP", f, "TOP", 0, -(pagerY + 6))

  -- action buttons
  local btnY = pagerY + WF.BTN_H + WF.GAP
  local btnY2 = btnY + WF.BTN_H + WF.GAP
  local leftX, btnW = WF:Column(1, 2)
  local rightX = WF:Column(2, 2)
  local targetBtn = WF:CreateButton(f, "Summon target", btnW, WF.BTN_H)
  targetBtn:SetPoint("TOPLEFT", f, "TOPLEFT", leftX, -btnY)
  targetBtn:SetScript("OnClick", function() M:SummonTarget() end)
  WF:SetTooltip(targetBtn, "Cast Ritual of Summoning on your current target")

  local autoBtn = WF:CreateButton(f, "Auto summon", btnW, WF.BTN_H)
  autoBtn:SetPoint("TOPLEFT", f, "TOPLEFT", rightX, -btnY)
  autoBtn:SetScript("OnClick", function() M:AutoSummon() end)
  WF:SetTooltip(autoBtn, "Summon the member who most needs it: living members in another zone first, then far away members in your zone.\nSkips dead and offline members, members in instances, near members and members summoned a moment ago.\nWhile the 123 list is showing, only members on that list are summoned.")

  -- 123 priority: only the members who typed "123" in chat in the last 3 minutes
  self.listBtn = WF:CreateButton(f, "123 List", btnW, WF.BTN_H)
  self.listBtn:SetPoint("TOPLEFT", f, "TOPLEFT", leftX, -btnY2)
  self.listBtn:SetScript("OnClick", function()
    M.view123 = not M.view123
    M.page = 1
    M:Draw()
  end)
  WF:SetTooltip(self.listBtn, "Show only members who typed 123 in chat in the last 3 minutes (oldest first).\nThey leave the list when they come within 60 yards of you.\nAuto summon picks these members first.")

  -- 123 auto summon on / off
  self.autoToggle = WF:CreateButton(f, "Auto 123", btnW, WF.BTN_H)
  self.autoToggle:SetPoint("TOPLEFT", f, "TOPLEFT", rightX, -btnY2)
  self.autoToggle:SetScript("OnClick", function() M:SetAuto123(not M.db.auto123) end)
  WF:SetTooltip(self.autoToggle, "123 auto summon: targets and summons the members on the 123 list one after another, oldest request first.\nEach ritual is held for the hold time (Summon options, 10 seconds by default), then the next member is summoned.\nPauses in combat.")

  self.info = f:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  self.info:SetPoint("TOP", f, "TOP", 0, -(btnY2 + WF.BTN_H + WF.GAP + 2))

  f:SetScript("OnShow", function() M:Refresh() end)
end

function M:OnUpdate()
  self:CheckAttempt()
  -- 123 auto summon keeps its own half-second pace
  if WF:Due(self, "tAuto", 0.5) then
    local ok, err = pcall(self.AutoTick, self)
    if not ok then self:AutoSay("error: " .. tostring(err)) end
  end
  if self.frame and self.frame:IsVisible() then
    self:Refresh()
  end
end

function M:OnDisable()
  self.channeling = nil
  self.castingAt = nil
  self.pending = nil
  self.attempt = nil
  self.autoCast = nil
end

----------------------------------------------------------------------
-- options: the Summon tab
----------------------------------------------------------------------
function M:OptionsTabs()
  return {
    { name = "Summon", build = function(p, y) return M:OptionsSummon(p, y) end },
  }
end

function M:OptionsSummon(parent, y)
  y = WF:AddHeading(parent, y, "Auto summon")
  -- members closer than this many yards are "Near" and are not summoned
  local radiusLabel = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  radiusLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", WF.PAD, -(y + 8))
  radiusLabel:SetText("Skip members closer than (yards):")
  local radiusBox = WF:AddEditBox(parent, WF.PAD + WF.CONTENT_W - 50, y + 2, 50)
  radiusBox:SetMaxLetters(3)
  radiusBox:SetText(tostring(M.db.nearYards or NEAR_YARDS))
  radiusBox:SetScript("OnTextChanged", function()
    local n = tonumber(this:GetText())
    if n then
      if n < MIN_YARDS then n = MIN_YARDS end
      if n > MAX_YARDS then n = MAX_YARDS end
      M.db.nearYards = math.floor(n)
    end
  end)
  radiusBox:SetScript("OnEditFocusLost", function()
    this:SetText(tostring(M.db.nearYards or NEAR_YARDS))
  end)
  y = y + 32

  local radiusHelp = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  radiusHelp:SetPoint("TOPLEFT", parent, "TOPLEFT", WF.PAD, -y)
  radiusHelp:SetWidth(WF.CONTENT_W)
  radiusHelp:SetJustifyH("LEFT")
  radiusHelp:SetText("Default " .. NEAR_YARDS .. ", " .. MIN_YARDS .. "-" .. MAX_YARDS ..
                     ". Exact only with SuperWoW; otherwise about 10, 11 or 28 yards are used.")
  y = y + 30

  y = WF:AddHeading(parent, y + 4, "123 auto summon")
  y = WF:AddCheck(parent, y, "Summon members who type 123 automatically",
    function() return M.db.auto123 == true end,
    function(on) M:SetAuto123(on) end)
  local holdLabel = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  holdLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", WF.PAD, -(y + 8))
  holdLabel:SetText("Hold each ritual for (seconds):")
  local holdBox = WF:AddEditBox(parent, WF.PAD + WF.CONTENT_W - 50, y + 2, 50)
  holdBox:SetMaxLetters(2)
  holdBox:SetText(tostring(M.db.holdSecs or HOLD_SECS))
  holdBox:SetScript("OnTextChanged", function()
    local n = tonumber(this:GetText())
    if n then
      if n < MIN_HOLD then n = MIN_HOLD end
      if n > MAX_HOLD then n = MAX_HOLD end
      M.db.holdSecs = math.floor(n)
    end
  end)
  holdBox:SetScript("OnEditFocusLost", function()
    this:SetText(tostring(M.db.holdSecs or HOLD_SECS))
  end)
  y = y + 32

  y = WF:AddHeading(parent, y + 4, "Announcements")
  y = WF:AddCheck(parent, y, "Announce Ritual of Summoning in /say",
    function() return M.db.say ~= false end,
    function(on) M.db.say = on end)
  y = WF:AddCheck(parent, y, "Announce it in /raid (or /party) too",
    function() return M.db.raid ~= false end,
    function(on) M.db.raid = on end)
  y = WF:AddCheck(parent, y, "Whisper the summon target",
    function() return M.db.whisper ~= false end,
    function(on) M.db.whisper = on end)

  local help = parent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
  help:SetPoint("TOPLEFT", parent, "TOPLEFT", WF.PAD, -(y + 2))
  help:SetText("Placeholders: %t = target's name, %z = zone")
  y = y + 20

  local sayLabel = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  sayLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", WF.PAD, -(y + 4))
  sayLabel:SetText("Message in /say and /raid:")
  y = y + 22
  local sayBox = WF:AddEditBox(parent, WF.EDIT_X, y, WF.EDIT_W)
  sayBox:SetMaxLetters(200)
  sayBox:SetText(M.db.sayLine or DEFAULT_SAY)
  sayBox:SetScript("OnTextChanged", function() M.db.sayLine = this:GetText() end)
  y = y + 28

  local whLabel = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
  whLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", WF.PAD, -(y + 4))
  whLabel:SetText("Whisper to the summon target:")
  y = y + 22
  local whBox = WF:AddEditBox(parent, WF.EDIT_X, y, WF.EDIT_W)
  whBox:SetMaxLetters(200)
  whBox:SetText(M.db.whisperLine or DEFAULT_WHISPER)
  whBox:SetScript("OnTextChanged", function() M.db.whisperLine = this:GetText() end)
  y = y + 28

  return WF:AddButtonRow(parent, y, {
    { "Reset", function()
      M.db.sayLine = nil
      M.db.whisperLine = nil
      sayBox:SetText(DEFAULT_SAY)
      whBox:SetText(DEFAULT_WHISPER)
    end },
    { "Test /say", function()
      local line = sayBox:GetText()
      if line and line ~= "" then
        SendChatMessage(FillText(line, "Friend", GetRealZoneText() or ""), "SAY")
      end
    end },
  })
end

----------------------------------------------------------------------
-- /wf summon ...
----------------------------------------------------------------------
function M:OnSlash(args)
  local _, _, cmd, rest = string.find(args or "", "^%s*(%S+)%s*(.*)$")
  cmd = string.lower(cmd or "")

  if cmd == "auto" then
    self:AutoSummon()
  elseif cmd == "123" then
    local a = string.lower(rest or "")
    if a == "status" then self:AutoStatus()
    elseif a == "on" then self:SetAuto123(true)
    elseif a == "off" then self:SetAuto123(false)
    else self:SetAuto123(not self.db.auto123) end
  elseif cmd == "target" or cmd == "summon" then
    self:SummonTarget()
  elseif cmd == "ignore" and rest ~= "" then
    self.db.ignore = self.db.ignore or {}
    self.db.ignore[string.lower(rest)] = true
    WF:Print("Treating '" .. rest .. "' as an instance: members there are skipped.")
  elseif cmd == "unignore" and rest ~= "" then
    if self.db.ignore then self.db.ignore[string.lower(rest)] = nil end
    WF:Print("No longer ignoring '" .. rest .. "'.")
  elseif cmd == "list" then
    local any = false
    if self.db.ignore then
      for z in pairs(self.db.ignore) do
        WF:Print("ignored zone: " .. z)
        any = true
      end
    end
    if not any then WF:Print("No custom ignored zones.") end
  else
    WF:Print("Summon Manager: auto | 123 [on|off] | target | ignore <zone> | unignore <zone> | list")
  end
end
