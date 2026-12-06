-- MissingBuffs: icon bar that lights up (and alerts) when a watched buff is missing from you.

local ADDON, ns = ...  -- ns is shared with WeaponEnchantSpells.lua (ns.weaponEnchantSpells)
ns.weaponEnchantSpells = ns.weaponEnchantSpells or {}  -- (empty if that file didn't load: weapon enchants are then just treated as spells)
ns.weaponEnchantNames = ns.weaponEnchantNames or {}

-- Is this spell (by ID or by name) one that puts a temporary enchant on a weapon?
local function IsWeaponEnchant(spellID, name)
  if spellID and ns.weaponEnchantSpells[spellID] then return true end
  return name ~= nil and ns.weaponEnchantNames[name:lower()] == true
end

local DB  -- this character's settings (assigned in LoadSettings; saved as MissingBuffsCharDB)

-- Saved-settings schema version. To change how settings are stored: bump SETTINGS_VERSION and add a
-- MIGRATIONS[n] function that upgrades a table saved at version n-1. Runs once per character.
local SETTINGS_VERSION = 3
local MIGRATIONS = {
  [1] = function(db)  -- v0 (before versioning) -> v1
    db.dir = nil      -- old four-way direction setting, replaced by `vertical`
    db.ids = db.ids or {}
  end,
  [2] = function(db)  -- v1 -> v2: the visual alert list now matches the Cooldown Manager's
    local renamed = { red = "ants_red", yellow = "ants", outline = "ants_red" }
    if renamed[db.highlight] then db.highlight = renamed[db.highlight] end
  end,
  [3] = function(db)  -- v2 -> v3: weapon enchants are added by dragging now, not by the hand checkboxes
    for _, name in ipairs({ "Main Hand Enchant", "Off Hand Enchant" }) do
      for i = #(db.buffs or {}), 1, -1 do
        if db.buffs[i] == name then table.remove(db.buffs, i) end
      end
      local key = name:lower()
      if db.icons then db.icons[key] = nil end
    end
    db.weaponSlots = nil
    db.weaponBuffs = db.weaponBuffs or {}
  end,
}

local DEFAULTS = { buffs = {}, icons = {}, ids = {}, weaponBuffs = {}, size = 40, locked = true, sound = true, text = true, point = { "CENTER", "UIParent", "CENTER", 0, -150 }, vertical = false, rows = 1, spacing = 1, style = "actionbar", highlight = "ants_red", count = 4, showActive = false, collapse = false, collapseAlign = "LEFT", pinned = {}, combatOnly = {}, durations = {}, minimap = { angle = 215, hidden = false }, welcome = true, panelPoint = { "CENTER", "UIParent", "CENTER", 0, 100 } }
-- px between icons (the setting is DB.spacing). Negative values pull icons together, to cancel out the
-- transparent padding some border textures have around their visible edge.
local MIN_SPACING, MAX_SPACING = -12, 16

-- Inventory slot numbers of the two weapon hands.
local MAINHAND_SLOT, OFFHAND_SLOT = 16, 17
local MAX_SLOTS = 12
local MAX_ROWS = 3
local MIN_SIZE, MAX_SIZE = 16, 128

-- Deep-copy default values so saved variables never share tables with DEFAULTS.
local function CopyDefault(v)
  if type(v) ~= "table" then return v end
  local t = {}
  for k, x in pairs(v) do t[k] = CopyDefault(x) end
  return t
end

-- Icon border styles. Add an entry here (and to STYLE_ORDER) to add a new look.
--   frameTexture / frameAtlas : border drawn over the icon (scaled by frameScale x icon size)
--   mask                      : optional atlas used to round the icon's corners
--   frameTint                 : optional brightness of the border art, 0 to 1 (default 1)
--   flashInset                : how far the Flash tint is pulled in from the icon edge, as a fraction of the
--                               icon size, so it stays inside the border (default 0)
local STYLES = {
  flat = { label = "Flat" },
  actionbar = {
    label = "Action bar",
    frameTexture = "Interface\\Buttons\\UI-Quickslot2", frameScale = 66 / 36,
    flashInset = 0.06,
  },
  cooldown = {
    label = "Cooldown Manager",
    frameAtlas = "UI-HUD-CoolDownManager-IconOverlay", frameScale = 1.2,
    flashInset = 0.08,
    mask = "UI-HUD-CoolDownManager-Mask",
  },
}
local STYLE_ORDER = { "flat", "actionbar", "cooldown" }

-- Visual alerts for a missing buff (the "Visual alert" setting), named and ordered like the built-in
-- Cooldown Manager's list: Marching Ants and Flash, each in the default colour plus Cyan/Red/Green/Blue.
--   kind "ants"  : the game's own button glow (marching ants), drawn by the bundled LibCustomGlow
--   kind "flash" : the whole icon pulses
--   kind "none"  : no alert; the icon simply becomes bright
--   color        : tint for the coloured variants (nil = the default colour)
local HIGHLIGHTS, HIGHLIGHT_ORDER = {}, {}
local function AddHighlight(key, label, kind, color)
  HIGHLIGHTS[key] = { label = label, kind = kind, color = color }
  table.insert(HIGHLIGHT_ORDER, key)
end
local ALERT_COLORS = {
  { "cyan", "Cyan", { 0.2, 1, 1 } }, { "red", "Red", { 1, 0.2, 0.2 } },
  { "green", "Green", { 0.2, 1, 0.2 } }, { "blue", "Blue", { 0.3, 0.45, 1 } },
}
for _, kind in ipairs({ "ants", "flash" }) do
  local name = (kind == "ants") and "Marching Ants" or "Flash"
  AddHighlight(kind, name, kind)
  for _, c in ipairs(ALERT_COLORS) do AddHighlight(kind .. "_" .. c[1], name .. " (" .. c[2] .. ")", kind, c[3]) end
end
AddHighlight("none", "None", "none")
local DEFAULT_HIGHLIGHT = "ants_red"

-- Marching ants come from LibCustomGlow, which reuses the game's own button-glow art and animation.
local LCG = LibStub and LibStub("LibCustomGlow-1.0", true)
-- Flash: a colour tint over the icon that fades in and out between FLASH_MIN and FLASH_MAX opacity.
-- FLASH_PERIOD is seconds per pulse.
local FLASH_PERIOD, FLASH_MIN, FLASH_MAX = 0.8, 0.08, 0.4
local FLASH_DEFAULT_COLOR = { 1, 0.9, 0.4 }
local warnedStyle = {}
local buttons = {}
local wasMissing = {}
local ready = false

local function msg(text) print("|cff33ff99MissingBuffs:|r " .. text) end

---------------------------------------------------------------- drag sounds
-- The same sounds the spellbook and action bars use when you pick something up or drop it.
-- Looked up by name so a client without them stays silent instead of erroring.
local function PlayDragSound(kind)
  local kit = SOUNDKIT
  if not kit then return end
  local id = (kind == "pickup" and (kit.IG_ABILITY_ICON_PICKUP or kit.IG_ABILITY_ICON_DROP)) or kit.IG_ABILITY_ICON_DROP
  if id then PlaySound(id) end
end

---------------------------------------------------------------- spell names / ids
-- Each tracked buff is saved under its name (the key) and, when we know it, a spell ID. The ID is what
-- makes tracking survive a client language change: we look the name up from the ID in the current locale.
-- Name and icon for a spell ID. Works with both the newer C_Spell API and the older global function.
local function SpellInfoByID(id)
  if C_Spell and C_Spell.GetSpellInfo then
    local info = C_Spell.GetSpellInfo(id)
    if info then return info.name, info.iconID end
  elseif GetSpellInfo then
    local name, _, icon = GetSpellInfo(id)
    return name, icon
  end
end

local function ResolveSpellID(name)
  if C_Spell and C_Spell.GetSpellInfo then
    local info = C_Spell.GetSpellInfo(name)
    return info and info.spellID
  elseif GetSpellInfo then
    return select(7, GetSpellInfo(name))
  end
end

-- The name to show and to match against current auras: the locale-correct name from the saved ID,
-- falling back to the name we saved.
local function DisplayName(buff)
  local id = DB.ids[buff:lower()]
  return (id and (SpellInfoByID(id))) or buff
end

-- The (lower-case) name to look for among a button's current auras. It's cached on the button as soon as it
-- can't change: immediately for a buff with no spell ID, or once the ID has resolved to a name. (An ID can
-- fail to resolve for a moment right at login, so that case isn't cached and is retried next time.)
local function MatchName(b)
  if b.matchName then return b.matchName end
  local id = DB.ids[b.key]
  if not id then
    b.matchName = b.key
  else
    local resolved = SpellInfoByID(id)
    if resolved then b.matchName = resolved:lower() end
  end
  return b.matchName or b.key
end

---------------------------------------------------------------- weapon enchants
-- A weapon-enchant entry (a poison, imbue, stone or oil that was dragged onto the bar) is active when
-- EITHER hand has a temporary enchant, and missing when neither does.

-- True if the item in this slot is a weapon, i.e. something that can hold an enchant.
local function SlotHoldsWeapon(slot)
  local itemID = GetInventoryItemID("player", slot)
  if not itemID then return false end
  if slot == MAINHAND_SLOT then return true end  -- whatever is in the main hand can be enchanted
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  local _, _, _, _, _, classID = instant(itemID)
  return classID == 2  -- 2 = weapon; a shield or held-in-off-hand item can't hold one
end

-- True when a weapon is equipped and neither hand has a temporary enchant. Returns false ("nothing to
-- track") when there's no weapon that could hold one.
local function WeaponEnchantMissing()
  if not GetWeaponEnchantInfo then return false end
  if not (SlotHoldsWeapon(MAINHAND_SLOT) or SlotHoldsWeapon(OFFHAND_SLOT)) then return false end
  local hasMain, _, _, _, hasOff = GetWeaponEnchantInfo()
  -- the client may hand back secret values in combat; testing one would throw (callers use pcall)
  if issecretvalue and (issecretvalue(hasMain) or issecretvalue(hasOff)) then error("secret weapon enchant") end
  return not (hasMain or hasOff)
end

---------------------------------------------------------------- aura scan
-- Returns sets of the player's current buff names (lowercase), icons by name, and spell IDs.
-- The three tables are reused on every call (this runs on every aura change), so use the results
-- straight away and don't keep them.
local scanFound, scanIcons, scanIDs = {}, {}, {}
local scanPartial = false
-- Combat tracking. Reading auras is blocked in combat (even which aura was added or removed is hidden),
-- so out of combat we remember when each tracked buff runs out (expireAt), and how long it lasts
-- (DB.durations). In combat, your own cast of a tracked spell restarts its timer, and when a timer runs
-- out the icon lights. A buff that is cancelled or dispelled early is only noticed when combat ends.
local scanExpire, scanDur = {}, {}   -- from the latest scan, by aura name: GetTime() it expires at / its duration
local expireAt = {}      -- tracked key -> GetTime() when its buff runs out (nil = unknown or no expiry)

-- What /mb log shows: recent lines about what the addon saw and did in combat. Newest last, capped.
local combatLog = {}
local function LogNote(text)
  combatLog[#combatLog + 1] = ("%.1fs %s"):format(GetTime() % 1000, text)
  if #combatLog > 40 then table.remove(combatLog, 1) end
end

local secret = issecretvalue  -- nil on a client without secret values
local function ScanAuras(found, icons, ids)
  for i = 1, 40 do
    local name, icon, spellID, expires, duration
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
      local d = C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")
      if not d then break end
      name, icon, spellID, expires, duration = d.name, d.icon, d.spellId, d.expirationTime, d.duration
    else
      local n, ic, _, _, dur, exp, _, _, _, sid = UnitBuff("player", i)
      if not n then break end
      name, icon, spellID, expires, duration = n, ic, sid, exp, dur
    end
    -- An aura whose fields are secret (combat) is skipped field by field; `partial` records that the list
    -- is incomplete, so "not in the list" no longer proves a buff is missing.
    if secret and secret(name) then
      scanPartial = true
    else
      if secret and secret(icon) then icon = nil; scanPartial = true end
      if secret and secret(spellID) then spellID = nil; scanPartial = true end
      local lname = name:lower()
      found[lname] = true
      icons[lname] = icon
      if spellID then ids[spellID] = true end
      if type(expires) == "number" and not (secret and secret(expires)) then scanExpire[lname] = expires end
      if type(duration) == "number" and not (secret and secret(duration)) then scanDur[lname] = duration end
    end
  end
end

-- Returns found, icons, ids, or nil when the client won't let addons read the auras right now (in combat
-- this client marks them "secret"). Callers then keep the icons as they are until a read works again.
local function ScanPlayerBuffs()
  local found, icons, ids = scanFound, scanIcons, scanIDs
  wipe(found); wipe(icons); wipe(ids); wipe(scanExpire); wipe(scanDur)
  scanPartial = false
  if not pcall(ScanAuras, found, icons, ids) then return nil end
  return found, icons, ids, scanPartial
end

---------------------------------------------------------------- frames
local bar = CreateFrame("Frame", "MissingBuffsBar", UIParent)
bar:SetMovable(true)
bar:SetClampedToScreen(true)
bar:SetSize(10, 10)

local grip = CreateFrame("Button", nil, bar)
grip:SetSize(16, 16)
grip:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 4, -4)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
grip:Hide()

-- Visible backdrop shown while config is open, so there's something to see and drop onto.
local bg = bar:CreateTexture(nil, "BACKGROUND")
bg:SetPoint("TOPLEFT", -4, 4)
bg:SetPoint("BOTTOMRIGHT", 4, -4)
bg:SetColorTexture(0, 0, 0, 0.5)
-- Handle above the bar: drag it to move the bar (icons themselves are dragged to reorder/remove).
local handle = CreateFrame("Frame", nil, bar)
handle:SetSize(190, 18)
handle:SetPoint("BOTTOM", bar, "TOP", 0, 6)
handle:EnableMouse(true)
local handleBg = handle:CreateTexture(nil, "BACKGROUND")
handleBg:SetAllPoints()
handleBg:SetColorTexture(0, 0, 0, 0.5)
local hint = handle:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
hint:SetPoint("CENTER")
hint:SetText("Drag here to move the bar")
handle:Hide()

local Layout, Update, AddBuff, ShowLogWindow, UpdateMinimapButton  -- defined below

-- Config window, shown while config is open (/mb config). Settings live here; Done closes it.
local panel = CreateFrame("Frame", "MissingBuffsConfigPanel", UIParent, "BackdropTemplate")
panel:SetSize(230, 410)
panel:SetPoint("CENTER", UIParent, "CENTER", 0, 100)  -- real position applied from saved vars on load
panel:SetFrameStrata("DIALOG")
panel:SetMovable(true)
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:RegisterForDrag("LeftButton")
panel:SetScript("OnDragStart", panel.StartMoving)
panel:SetScript("OnDragStop", function(self)
  self:StopMovingOrSizing()
  local p, _, rp, x, y = self:GetPoint()
  DB.panelPoint = { p, "UIParent", rp, x, y }
end)
local DIALOG_BACKDROP = {  -- shared by the config window and the log window
  bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
  edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
  tile = true, tileSize = 16, edgeSize = 16,
  insets = { left = 4, right = 4, top = 4, bottom = 4 },
}
panel:SetBackdrop(DIALOG_BACKDROP)
panel:Hide()
local panelText = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
panelText:SetPoint("TOP", 0, -10)
panelText:SetText("MissingBuffs")
local dragHelp = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
dragHelp:SetPoint("TOP", panel, "TOP", 0, -28)
dragHelp:SetText("Drag spells or items onto the bar to add.\nDrag an icon off the bar to remove.")

-- Every row is: label on the left margin, control on the right margin.

-- Slider settings: label on the left, slider then its current number on the right.
--   y: vertical center of the row; range(): returns min, max; get/set: read and write the (integer) setting.
local refreshing = false  -- true while the window is syncing sliders, so that doesn't count as a user change
local sliders = {}
local function MakeSlider(name, text, y, range, get, set)
  local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  label:SetPoint("TOPLEFT", panel, "TOPLEFT", 22, y + 6)
  label:SetText(text)
  local s = CreateFrame("Slider", name, panel, "OptionsSliderTemplate")
  s:SetSize(110, 17)
  s:SetPoint("RIGHT", panel, "TOPRIGHT", -46, y)  -- ends just left of the number
  s:SetValueStep(1)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  for _, part in ipairs({ "Low", "High", "Text" }) do
    local fs = s[part] or _G[name .. part]
    if fs then fs:SetText("") end
  end
  local value = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  value:SetPoint("RIGHT", panel, "TOPRIGHT", -22, y)  -- right margin, same edge as the checkboxes
  s:SetScript("OnValueChanged", function(_, v)
    if refreshing then return end
    set(math.floor(v + 0.5))
    Layout()
  end)
  sliders[#sliders + 1] = function()
    local lo, hi = range()
    s:SetMinMaxValues(lo, hi)
    local v = get()
    s:SetValue(v)
    value:SetText(v)
  end
  return label
end

-- Number of icon slots. Can't go below the number of tracked buffs.
MakeSlider("MissingBuffsCountSlider", "Icons", -104,
  function() return math.max(1, #DB.buffs), MAX_SLOTS end,
  function() return math.min(MAX_SLOTS, math.max(DB.count, #DB.buffs)) end,
  function(v) DB.count = v end)

-- Number of lines the icons wrap into: rows when the bar is horizontal (extra rows grow down),
-- columns when it's vertical (extra columns grow right). The label switches to match.
local rowsLabel = MakeSlider("MissingBuffsRowsSlider", "Rows", -128,
  function() return 1, MAX_ROWS end,
  function() return DB.rows end,
  function(v) DB.rows = v end)

-- Gap in pixels between icons.
MakeSlider("MissingBuffsSpacingSlider", "Spacing", -152,
  function() return MIN_SPACING, MAX_SPACING end,
  function() return DB.spacing end,
  function(v) DB.spacing = v end)

-- Dropdown settings: label on the left margin, dropdown on the right.
--   top: y of the dropdown's top edge; keys/labels: option ids and their display text;
--   get/set: read and write the setting.
local dropdowns = {}
local function MakeDropdown(name, text, top, keys, labels, get, set)
  local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  label:SetPoint("TOPLEFT", panel, "TOPLEFT", 22, top - 10)
  label:SetText(text)
  local dd = CreateFrame("Frame", name, panel, "UIDropDownMenuTemplate")
  dd:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -6, top)  -- the template has ~16px of built-in side padding
  UIDropDownMenu_SetWidth(dd, 80)  -- slim: the open list shows full option names, the closed box can clip
  UIDropDownMenu_Initialize(dd, function()
    for _, key in ipairs(keys) do
      local info = UIDropDownMenu_CreateInfo()
      info.text = labels[key]
      -- this initializer can run at file load, before saved variables exist
      info.checked = (DB ~= nil and get() == key)
      info.func = function()
        set(key)
        UIDropDownMenu_SetText(dd, labels[key])
        Layout()
        Update()
      end
      UIDropDownMenu_AddButton(info)
    end
  end)
  dropdowns[#dropdowns + 1] = function() UIDropDownMenu_SetText(dd, labels[get()] or "") end
  return dd
end

-- Bar orientation.
MakeDropdown("MissingBuffsDirDropdown", "Direction", -56,
  { "HORIZONTAL", "VERTICAL" }, { HORIZONTAL = "Horizontal", VERTICAL = "Vertical" },
  function() return DB.vertical and "VERTICAL" or "HORIZONTAL" end,
  function(key) DB.vertical = (key == "VERTICAL") end)

-- Where collapsed icons gather (only used while "Collapse icons" is on).
local alignLabels = { LEFT = "Left", CENTER = "Center", RIGHT = "Right" }
local alignDrop = MakeDropdown("MissingBuffsAlignDropdown", "Collapse to", -252,
  { "LEFT", "CENTER", "RIGHT" }, alignLabels,
  function() return DB.collapseAlign end,
  function(key) DB.collapseAlign = key end)

-- Border style.
local styleLabels = {}
for key, st in pairs(STYLES) do styleLabels[key] = st.label end
MakeDropdown("MissingBuffsStyleDropdown", "Border", -164, STYLE_ORDER, styleLabels,
  function() return DB.style end,
  function(key) DB.style = key end)

-- Visual alert: how a missing buff is highlighted (same name the built-in Cooldown Manager uses).
local highlightLabels = {}
for key, h in pairs(HIGHLIGHTS) do highlightLabels[key] = h.label end
MakeDropdown("MissingBuffsHighlightDropdown", "Visual alert", -194, HIGHLIGHT_ORDER, highlightLabels,
  function() return DB.highlight end,
  function(key) DB.highlight = key end)

-- Checkbox settings: text on the left, box on the right.
-- Each one reads and writes DB[key].
local checks = {}
local function MakeCheck(key, text, y, onClick)
  local c = CreateFrame("CheckButton", "MissingBuffsCheck_" .. key, panel, "UICheckButtonTemplate")
  c:SetSize(24, 24)
  local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  label:SetText(text)
  -- text on the left margin (22px), checkbox on the right margin (22px)
  label:SetPoint("TOPLEFT", panel, "TOPLEFT", 22, y)
  c:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -22, y + 6)  -- +6 centers the 24px box on the 12px text line
  c:SetScript("OnClick", function(self)
    DB[key] = self:GetChecked() and true or false
    if onClick then onClick() end
  end)
  checks[key] = c
end
-- Window order, top to bottom. Looks: Direction, Icons, Rows, Spacing, Border, Visual alert, Collapse icons,
-- Collapse to, Show active icons. Alerts: Sound alert, Text alert.
-- (The y values passed to MakeSlider, MakeDropdown and MakeCheck set the order.)
MakeCheck("collapse", "Collapse icons", -232, function() Layout(); Update() end)  -- visible icons pack together
MakeCheck("showActive", "Show active icons", -290, function() Update() end)  -- gray icons when config is closed
MakeCheck("sound", "Sound alert", -314)
MakeCheck("text", "Text alert", -338)  -- on-screen message + chat line

function panel.Refresh()
  local db = DB
  refreshing = true
  for key, c in pairs(checks) do c:SetChecked(db[key]) end
  for _, refreshDropdown in ipairs(dropdowns) do refreshDropdown() end
  -- alignment only matters while collapsing
  if db.collapse then UIDropDownMenu_EnableDropDown(alignDrop) else UIDropDownMenu_DisableDropDown(alignDrop) end
  for _, refreshSlider in ipairs(sliders) do refreshSlider() end
  rowsLabel:SetText(db.vertical and "Columns" or "Rows")
  refreshing = false
end

local doneBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
doneBtn:SetSize(80, 22)
-- Centered vertically between the last row's bottom edge (~-358) and the window's bottom (-410):
-- (52px gap - 22px button) / 2 = 15px above and below.
doneBtn:SetPoint("TOP", panel, "TOP", 0, -373)
doneBtn:SetText("Done")
doneBtn:SetScript("OnClick", function()
  DB.locked = true
  Layout()
  Update()
  msg("Config closed.")
end)

local function FindIndex(name)
  for i, b in ipairs(DB.buffs) do if b:lower() == name:lower() then return i end end
end

-- Remove the tracked buff at index i, and everything remembered about it.
local function RemoveBuffAt(i)
  local name = table.remove(DB.buffs, i)
  local key = name:lower()
  wasMissing[key] = nil
  expireAt[key] = nil
  DB.pinned[key] = nil
  DB.combatOnly[key] = nil
  DB.durations[key] = nil
  DB.ids[key] = nil
  DB.weaponBuffs[key] = nil
  msg("Removed " .. name)
end

-- pinIcon: keep the given icon (e.g. the item's icon) instead of replacing it with the buff's icon.
-- spellID: optional; if missing we try to look it up from the name.
-- weapon: true for a weapon enchant (poison, imbue, stone, oil), which is tracked on the weapons, not as an aura.
function AddBuff(name, icon, pinIcon, spellID, weapon)
  if FindIndex(name) then return msg(name .. " is already tracked.") end
  if #DB.buffs >= MAX_SLOTS then return msg("The bar is full (" .. MAX_SLOTS .. " icons).") end
  table.insert(DB.buffs, name)
  DB.count = math.max(DB.count, #DB.buffs)
  if icon then DB.icons[name:lower()] = icon end
  if pinIcon then DB.pinned[name:lower()] = true end
  if weapon then DB.weaponBuffs[name:lower()] = true end
  spellID = spellID or ResolveSpellID(name)
  if spellID then DB.ids[name:lower()] = spellID end
  msg("Tracking " .. name)
  Layout()
  Update()
end

-- Accept an item dragged from the bags. We track the buff the item applies, found through the
-- spell the item casts when used (for most potions, elixirs and flasks this has the same name as the buff).
local function AddItemFromCursor(itemID)
  local spellName, spellID
  if C_Item and C_Item.GetItemSpell then spellName, spellID = C_Item.GetItemSpell(itemID)
  elseif GetItemSpell then spellName, spellID = GetItemSpell(itemID) end
  local icon
  if C_Item and C_Item.GetItemIconByID then icon = C_Item.GetItemIconByID(itemID)
  elseif GetItemIcon then icon = GetItemIcon(itemID) end
  if not spellName then
    return msg("That item has no use effect to track. Use /mb add <buff name> instead.")
  end
  ClearCursor()
  PlayDragSound("drop")
  -- pinned: the bar shows the item's icon, not the buff's. A weapon enchant item is tracked on the weapons.
  AddBuff(spellName, icon, true, spellID, IsWeaponEnchant(spellID, spellName))
end

-- Accept a spell (spellbook) or item (bags) dragged onto the bar.
local function AddFromCursor()
  local kind, a, b, c = GetCursorInfo()
  if kind == "item" then return AddItemFromCursor(a) end
  if kind ~= "spell" then return end
  local spellID = type(c) == "number" and c or nil
  local name, icon
  if spellID then name, icon = SpellInfoByID(spellID) end
  if not name and a and b then
    name = GetSpellBookItemName and GetSpellBookItemName(a, b) or (GetSpellName and GetSpellName(a, b))
    icon = icon or (GetSpellBookItemTexture and GetSpellBookItemTexture(a, b)) or (GetSpellTexture and GetSpellTexture(a, b))
  end
  if not name then return msg("Couldn't read that spell. Use /mb add <name> instead.") end
  ClearCursor()
  PlayDragSound("drop")
  AddBuff(name, icon, false, spellID, IsWeaponEnchant(spellID, name))
end

local AnchorTopLeftFn  -- set below; keeps the bar anchored by its top-left corner
local function SavePosition()
  bar:StopMovingOrSizing()
  AnchorTopLeftFn()
end

-- Dragging an icon: drop on another slot to reorder, drop off the bar to remove.
local dragIcon = CreateFrame("Frame", nil, UIParent)
dragIcon:SetFrameStrata("TOOLTIP")
dragIcon:Hide()
dragIcon.tex = dragIcon:CreateTexture(nil, "ARTWORK")
dragIcon.tex:SetAllPoints()
dragIcon.tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
local dragging

local function StartIconDrag(b)
  dragging = b
  PlayDragSound("pickup")
  dragIcon:SetSize(DB.size, DB.size)
  dragIcon.tex:SetTexture(b.tex:GetTexture())
  dragIcon:SetScript("OnUpdate", function(self)
    local x, y = GetCursorPosition()
    local s = UIParent:GetEffectiveScale()
    self:ClearAllPoints()
    self:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / s, y / s)
  end)
  dragIcon:Show()
end

local function EndIconDrag()
  if not dragging then return end
  local db = DB
  local from = FindIndex(dragging.buff)
  local target
  for i, b in ipairs(buttons) do
    if b:IsShown() and b:IsMouseOver() then target = i end
  end
  if target and from then
    target = math.min(target, #db.buffs)  -- dropping on an empty slot moves it to the end
    if target ~= from then
      local name = table.remove(db.buffs, from)
      table.insert(db.buffs, target, name)
    end
    PlayDragSound("drop")
  elseif from and not bar:IsMouseOver() then
    RemoveBuffAt(from)
    PlayDragSound("drop")
  end
  dragging = nil
  dragIcon:SetScript("OnUpdate", nil)
  dragIcon:Hide()
  Layout()
  Update()
end

local inCombat = UnitAffectingCombat("player") and true or false

-- Small window above an icon (right-click it while configuring): per-icon options.
local iconMenu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
iconMenu:SetSize(138, 34)
iconMenu:SetFrameStrata("DIALOG")
iconMenu:SetFrameLevel(50)
iconMenu:SetBackdrop({
  bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
  edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
  tile = true, tileSize = 16, edgeSize = 12,
  insets = { left = 3, right = 3, top = 3, bottom = 3 },
})
iconMenu:EnableMouse(true)
iconMenu:Hide()
iconMenu.btn = CreateFrame("Button", nil, iconMenu, "UIPanelButtonTemplate")
iconMenu.btn:SetSize(124, 22)
iconMenu.btn:SetPoint("CENTER")
iconMenu.btn:SetText("Combat Only")

-- Crossed-swords badge in an icon's corner: marks combat-only icons while the config is open.
local function RefreshBadge(b)
  if not b.badgeFrame then return end
  local s = math.max(10, math.floor(DB.size * 0.4))
  b.badgeFrame:SetSize(s, s)
  b.badgeFrame:SetShown(not DB.locked and b.key ~= nil and DB.combatOnly[b.key] and true or false)
end
iconMenu.btn:SetScript("OnClick", function()
  local b = iconMenu.button
  if b and b.key then DB.combatOnly[b.key] = (not DB.combatOnly[b.key]) or nil end
  RefreshBadge(b)
  Update()
end)

local function ShowIconMenu(b)
  if iconMenu:IsShown() and iconMenu.button == b then return iconMenu:Hide() end
  iconMenu.button = b
  iconMenu:ClearAllPoints()
  iconMenu:SetPoint("BOTTOM", b, "TOP", 0, 6)
  iconMenu:Show()
end

local function MakeButton()
  local b = CreateFrame("Frame", nil, bar)
  b:EnableMouse(true)
  b:SetScript("OnReceiveDrag", AddFromCursor)
  b:SetScript("OnMouseDown", function(self, btn)
    if btn == "RightButton" then
      if not DB.locked and self.buff and not dragging then ShowIconMenu(self) end
      return
    end
    if btn ~= "LeftButton" then return end
    iconMenu:Hide()
    if GetCursorInfo() then AddFromCursor()
    elseif not DB.locked and self.buff then StartIconDrag(self) end
  end)
  b:SetScript("OnMouseUp", EndIconDrag)
  b:SetScript("OnEnter", function(self)
    if not self.buff or dragging then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(DisplayName(self.buff), 1, 1, 1)
    if DB.combatOnly[self.key] then GameTooltip:AddLine("Only shows in combat", 0.7, 0.7, 0.7) end
    if not DB.locked then GameTooltip:AddLine("Right-click for options", 0.5, 0.5, 0.5) end
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b.tex = b:CreateTexture(nil, "ARTWORK")
  b.tex:SetAllPoints()
  b.tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  -- Border frame drawn over the icon, and the "buff is missing" highlight. Both are styled in ApplyStyle().
  b.frameTex = b:CreateTexture(nil, "OVERLAY", nil, 1)
  -- "Flash" visual alert: a tint over the icon, drawn UNDER the border frame (OVERLAY) so the border
  -- stays on top and the flash can't spill outside it.
  b.flash = b:CreateTexture(nil, "ARTWORK", nil, 1)
  b.flash:SetAllPoints(b.tex)
  b.flash:Hide()
  if b.CreateMaskTexture then b.mask = b:CreateMaskTexture() end
  -- The badge lives on its own frame (child of the bar, not of the icon) so it stays at full brightness
  -- even when the icon itself is dimmed.
  b.badgeFrame = CreateFrame("Frame", nil, bar)
  b.badgeFrame:SetFrameLevel(b:GetFrameLevel() + 5)
  b.badgeFrame:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -2, 2)
  b.badgeFrame:Hide()
  local badge = b.badgeFrame:CreateTexture(nil, "OVERLAY")
  badge:SetAllPoints()
  badge:SetTexture("Interface\\Icons\\Ability_DualWield")
  badge:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  return b
end

local function AtlasExists(name)
  return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(name) ~= nil
end

-- Apply the selected border style to one button. Safe to call repeatedly.
local function ApplyStyle(b)
  local db = DB
  local key = db.style
  -- skip the work if this button already has this style at this size (Layout runs every frame while resizing)
  local sig = tostring(key) .. ":" .. db.size .. ":" .. tostring(db.highlight)
  if b.styleSig == sig then return end
  b.styleSig = sig
  local st = STYLES[key] or STYLES.actionbar
  if st.frameAtlas and not AtlasExists(st.frameAtlas) then
    if not warnedStyle[key] then
      warnedStyle[key] = true
      msg("Border style '" .. st.label .. "' isn't available on this client; using Action bar instead.")
    end
    st = STYLES.actionbar
  end
  local size = db.size

  -- frame over the icon
  b.frameTex:ClearAllPoints()
  b.frameTex:SetPoint("CENTER")
  if st.frameAtlas then
    b.frameTex:SetAtlas(st.frameAtlas)
  elseif st.frameTexture then
    b.frameTex:SetTexture(st.frameTexture)
  end
  b.frameTex:SetShown(st.frameAtlas ~= nil or st.frameTexture ~= nil)
  b.frameTex:SetSize(size * (st.frameScale or 1), size * (st.frameScale or 1))
  local tint = st.frameTint or 1
  b.frameTex:SetVertexColor(tint, tint, tint)

  -- Keep the Flash tint inside the border: pull it in from the icon edge by a fraction of the icon size,
  -- so it stays clear of the border art's inner rim.
  local inset = math.floor(size * (st.flashInset or 0) + 0.5)
  b.flash:ClearAllPoints()
  b.flash:SetPoint("TOPLEFT", b, "TOPLEFT", inset, -inset)
  b.flash:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -inset, inset)

  -- icon corner mask
  if b.mask then
    b.tex:RemoveMaskTexture(b.mask)
    b.flash:RemoveMaskTexture(b.mask)
    if st.mask and AtlasExists(st.mask) then
      b.mask:SetAtlas(st.mask)
      b.mask:SetAllPoints(b.tex)
      b.tex:AddMaskTexture(b.mask)
      b.flash:AddMaskTexture(b.mask)  -- the flash gets the icon's rounded corners too
    end
  end

  -- visual alert for a missing buff. SetHighlightShown starts or stops the one in use.
  local hl = HIGHLIGHTS[db.highlight] or HIGHLIGHTS[DEFAULT_HIGHLIGHT]
  if b.antsOn then  -- the colour or kind may have changed: stop the old glow, SetHighlightShown restarts it
    LCG.ButtonGlow_Stop(b)
    b.antsOn = false
  end
  b.hlKind = hl.kind
  b.hlColor = hl.color and { hl.color[1], hl.color[2], hl.color[3], 1 } or nil  -- nil = the game's default gold
  local fr, fg, fb = unpack(hl.color or FLASH_DEFAULT_COLOR)
  b.flash:SetColorTexture(fr, fg, fb, 1)  -- solid colour; its strength is the pulsing alpha
end

-- Show or hide whichever visual alert the current setting uses.
local function SetHighlightShown(b, shown)
  local ants = shown and b.hlKind == "ants" and LCG ~= nil
  if ants and not b.antsOn then
    LCG.ButtonGlow_Start(b, b.hlColor)
    b.antsOn = true
  elseif not ants and b.antsOn then
    LCG.ButtonGlow_Stop(b)
    b.antsOn = false
  end
  b.flash:SetShown(shown and b.hlKind == "flash")
end

-- Animate the flash. One shared clock fades every flashing icon in and out. It only runs while the Flash
-- alert is selected (Layout switches it on and off). The marching ants animate themselves, inside
-- LibCustomGlow.
local alertClock = CreateFrame("Frame")
local alertTime = 0
local function FlashTick(_, elapsed)
  alertTime = (alertTime + elapsed) % FLASH_PERIOD
  local alpha = FLASH_MIN + (FLASH_MAX - FLASH_MIN) * (0.5 - 0.5 * math.cos(alertTime / FLASH_PERIOD * 2 * math.pi))
  for _, b in ipairs(buttons) do
    if b.flash:IsShown() then b.flash:SetAlpha(alpha) end
  end
end

-- Re-anchor the bar by its top-left corner so the first icon stays put when the bar grows or shrinks.
function AnchorTopLeftFn()
  local l, t = bar:GetLeft(), bar:GetTop()
  if not l or not t then return end
  bar:ClearAllPoints()
  bar:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
  DB.point = { "TOPLEFT", "UIParent", "BOTTOMLEFT", l, t }
end

-- How the slots are laid out: total slots, icons per line, and number of lines. Lines are rows when the
-- bar is horizontal and columns when it's vertical.
local function GridDims()
  local slots = math.min(MAX_SLOTS, math.max(DB.count, #DB.buffs))
  local lines = math.max(1, math.min(DB.rows, slots))
  local perLine = math.ceil(slots / lines)
  return slots, perLine, math.ceil(slots / perLine)
end

-- Which icons are visible right now, as one number (bit i set = button i visible). In collapse mode the
-- layout only changes when this changes, so Update() compares it to lastVisible to skip needless re-layouts.
local lastVisible
local function VisibleMask()
  local mask, bit = 0, 1
  for _, b in ipairs(buttons) do
    if b:IsShown() and b:GetAlpha() > 0 then mask = mask + bit end
    bit = bit * 2
  end
  return mask
end

-- Position the icons and size the bar.
-- Icons fill a line first, then wrap: horizontal bars fill left to right and add rows downward,
-- vertical bars fill top to bottom and add columns to the right.
-- Collapse mode (config closed): only visible icons count, and they pack together, so when A is hidden, B
-- takes A's place until A shows again. Each line packs toward the left, center or right (top / center /
-- bottom when vertical). Otherwise every icon keeps its own slot.
local function Reposition()
  local db = DB
  local slots, perLine, lines = GridDims()
  local collapse = db.collapse and db.locked
  local gap = db.spacing
  local step = db.size + gap
  local lineLength = perLine * step - gap

  local list = {}  -- slot indexes of the icons to place
  for i, b in ipairs(buttons) do
    if i <= slots and b:IsShown() and (not collapse or (b.buff and b:GetAlpha() > 0)) then
      list[#list + 1] = i
    end
  end

  -- position of each icon (its own slot, or its rank among the visible ones when collapsing),
  -- and how many icons share each line
  local pos, perLineCount = {}, {}
  for rank, i in ipairs(list) do
    local p = collapse and rank or i
    pos[i] = p
    local line = math.floor((p - 1) / perLine)
    perLineCount[line] = (perLineCount[line] or 0) + 1
  end

  for _, i in ipairs(list) do
    local line = math.floor((pos[i] - 1) / perLine)
    local along = ((pos[i] - 1) % perLine) * step
    if collapse then
      local free = lineLength - (perLineCount[line] * step - gap)
      if db.collapseAlign == "CENTER" then along = along + math.floor(free / 2)
      elseif db.collapseAlign == "RIGHT" then along = along + free end
    end
    local across = line * step
    local b = buttons[i]
    b:ClearAllPoints()
    if db.vertical then b:SetPoint("TOPLEFT", bar, "TOPLEFT", across, -along)
    else b:SetPoint("TOPLEFT", bar, "TOPLEFT", along, -across) end
  end

  local crossLength = lines * step - gap
  if db.vertical then bar:SetSize(crossLength, lineLength) else bar:SetSize(lineLength, crossLength) end
  lastVisible = VisibleMask()
end

-- Is this entry's icon hidden right now? Combat Only icons are hidden out of combat, except while configuring.
local function IsHidden(key)
  return DB.locked and DB.combatOnly[key] and not inCombat
end

-- One place that decides how an icon looks: "missing" (bright + glow), "active" (gray), or "empty" (placeholder).
local function SetVisual(b, state)
  local db = DB
  if state == "missing" then
    b.tex:SetDesaturated(false)
    b:SetAlpha(1)
    SetHighlightShown(b, true)
  elseif state == "hidden" then  -- "only show in combat" icon, out of combat
    b:SetAlpha(0)
    SetHighlightShown(b, false)
  else
    b.tex:SetDesaturated(true)
    SetHighlightShown(b, false)
    if state == "empty" then
      b:SetAlpha(0.25)
    else
      -- active (gray) icons show while config is open, or always if the "show active" setting is on
      b:SetAlpha((db.locked and not db.showActive) and 0 or 0.35)
    end
  end
  -- an invisible icon must not swallow clicks meant for whatever is behind it
  b:EnableMouse(b:GetAlpha() > 0)
end

-- noPanelRefresh: skip re-syncing the config window (e.g. while dragging the resize grip, which changes
-- nothing the window shows).
function Layout(noPanelRefresh)
  local db = DB
  local slots = math.min(MAX_SLOTS, math.max(db.count, #db.buffs))
  for i = 1, math.max(slots, #buttons) do
    local b = buttons[i]
    if i <= slots then
      if not b then b = MakeButton(); buttons[i] = b end
      b:SetSize(db.size, db.size)
      ApplyStyle(b)
      local buff = db.buffs[i]
      b.buff = buff
      b.key = buff and buff:lower()  -- stable key for everything we save, computed once here
      b.matchName = nil              -- recomputed on demand (see MatchName)
      RefreshBadge(b)
      if buff then
        b.tex:SetTexture(db.icons[buff:lower()] or "Interface\\Icons\\INV_Misc_QuestionMark")
        SetVisual(b, IsHidden(b.key) and "hidden" or (wasMissing[b.key] and "missing" or "active"))  -- Update() refines this from live auras
        b:Show()
      elseif db.locked then
        b:Hide()  -- empty slots only show while configuring
      else
        -- empty slot: dim placeholder you can drop a spell onto
        b.tex:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
        SetVisual(b, "empty")
        b:Show()
      end
    elseif b then
      b.buff, b.key, b.matchName = nil, nil, nil
      RefreshBadge(b)
      b:Hide()
    end
  end
  Reposition()
  if db.locked or (iconMenu.button and not iconMenu.button.buff) then iconMenu:Hide() end
  alertClock:SetScript("OnUpdate", (HIGHLIGHTS[db.highlight] or HIGHLIGHTS[DEFAULT_HIGHLIGHT]).kind == "flash" and FlashTick or nil)
  bg:SetShown(not db.locked)
  handle:SetShown(not db.locked)
  panel:SetShown(not db.locked)
  if not db.locked and not noPanelRefresh then panel.Refresh() end
  grip:SetShown(not db.locked)
  -- Only while configuring: in collapse mode the bar keeps its full length, and an always-on bar
  -- would block clicks on whatever is under the empty part of it.
  bar:EnableMouse(not db.locked)
end

---------------------------------------------------------------- update
local function Alert(buff)
  if DB.text then
    UIErrorsFrame:AddMessage("Missing buff: " .. buff, 1, 0.2, 0.2, 1)
    msg("|cffff4040" .. buff .. "|r is missing!")
  end
  if DB.sound then PlaySound(SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959) end
end

-- What state is a buff in when the aura list can't be read (combat)? If its expiry timer ran out it's missing;
-- otherwise whatever it was before (a cast of it in combat marks it active, see CombatCast).
-- The second value is only a label for /mb log.
local function CombatGuess(key)
  local exp = expireAt[key]
  if exp and GetTime() >= exp then
    expireAt[key] = nil
    return true, "expired"
  end
  return wasMissing[key], exp and "timer" or "kept"
end
-- Re-check every tracked entry against the player's auras / weapon enchants and update the icons.
-- weaponOnly: only re-check the weapon-enchant entries and skip the aura scan (the once-a-second check).
function Update(weaponOnly)
  if not ready then return end
  local db = DB
  local found, icons, ids, partial
  local scanned = false
  if not weaponOnly then
    found, icons, ids, partial = ScanPlayerBuffs()
    scanned = found ~= nil  -- false when the client won't let us read auras (combat): keep last known state
  end
  local dead = UnitIsDeadOrGhost("player")
  local trace = (inCombat and not weaponOnly) and {} or nil  -- for /mb log: what we saw during combat
  for _, b in ipairs(buttons) do
    local key = b.key
    if key and b:IsShown() then
      local isWeapon = db.weaponBuffs[key]
      if isWeapon or not weaponOnly then
        local missing
        local why = ""  -- for /mb log
        if isWeapon then
          -- weapon enchant entry: keeps its own icon, and is missing when neither hand has an enchant
          local ok, m = pcall(WeaponEnchantMissing)
          if ok then missing = m else missing = wasMissing[key] end  -- unreadable: keep last known
        elseif not scanned then
          -- the whole aura list is blocked (combat): go by casts, expiry timers, or the last known state
          missing, why = CombatGuess(key)
        else
          local match = MatchName(b)  -- the name to look for among current auras (client language)
          local id = db.ids[key]
          local exp, dur = scanExpire[match], scanDur[match]
          if exp or not partial then
            -- a complete read (or a hit) replaces any combat guess; remember when this buff runs out
            expireAt[key] = (exp and exp > 0) and exp or nil
          end
          -- how long it lasts, for restarting the timer on a cast (saved only when it changes)
          if dur and dur > 0 and db.durations[key] ~= dur then db.durations[key] = dur end
          local icon = icons[match]
          if icon and not db.pinned[key] and db.icons[key] ~= icon then
            db.icons[key] = icon
            b.tex:SetTexture(icon)
          end
          -- active if an aura has this name, or this exact spell ID
          if found[match] or (id and ids[id]) then
            missing = false
          elseif partial then
            -- some auras were unreadable, so absence from the list proves nothing
            missing, why = CombatGuess(key)
          else
            missing = true
          end
        end
        -- "only show in combat" icons stay hidden (and silent) outside combat, except while configuring
        local hidden = IsHidden(key)
        SetVisual(b, hidden and "hidden" or (missing and "missing" or "active"))
        if missing and not hidden and not wasMissing[key] and not dead and wasMissing[key] ~= nil then Alert(b.buff) end
        wasMissing[key] = missing
        if trace then trace[#trace + 1] = key .. "=" .. (missing and "MISSING" or "ok") .. (why ~= "" and (" [" .. why .. "]") or "") end
      end
    end
  end
  if trace and #trace > 0 then
    -- one line per change, newest last, capped so it can't grow
    local line = (scanned and (partial and "partial list" or "full list") or "BLOCKED") .. ": " .. table.concat(trace, ", ")
    if line ~= combatLog.last then
      combatLog.last = line
      LogNote(line)
    end
  end
  -- Icons only move around in collapse mode, and only when the set of visible ones changed.
  if db.collapse and db.locked and VisibleMask() ~= lastVisible then Reposition() end
end

---------------------------------------------------------------- move / resize
bar:SetScript("OnReceiveDrag", AddFromCursor)
bar:SetScript("OnMouseDown", function(self, btn)
  if btn ~= "LeftButton" then return end
  if GetCursorInfo() then AddFromCursor()
  elseif not DB.locked then self:StartMoving() end
end)
bar:SetScript("OnMouseUp", SavePosition)

handle:SetScript("OnMouseDown", function(_, btn) if btn == "LeftButton" then bar:StartMoving() end end)
handle:SetScript("OnMouseUp", SavePosition)

grip:SetScript("OnMouseDown", function(self)
  local scale = bar:GetEffectiveScale()
  self.startX = GetCursorPosition() / scale
  self.startSize = DB.size
  self:SetScript("OnUpdate", function(s)
    local x = GetCursorPosition() / scale
    local _, perLine, lines = GridDims()
    local n = DB.vertical and lines or perLine  -- icons across the bar's width
    DB.size = math.max(MIN_SIZE, math.min(MAX_SIZE, math.floor(s.startSize + (x - s.startX) / n)))
    Layout(true)  -- true: the config window shows nothing that resizing changes, so don't refresh it every frame
  end)
end)
grip:SetScript("OnMouseUp", function(self) self:SetScript("OnUpdate", nil) end)

---------------------------------------------------------------- saved settings
-- Settings are per character (MissingBuffsCharDB). The old account-wide table (MissingBuffsDB) is only read
-- once, to import it into the first character that logs in; after that it's marked as migrated.
local function LoadSettings()
  local legacy = _G["MissingBuffsDB"]
  if MissingBuffsCharDB then
    DB = MissingBuffsCharDB
  elseif legacy and legacy.buffs and not legacy.migrated then
    DB = CopyDefault(legacy)
    DB.migrated = nil
    legacy.migrated = true
    msg("Imported your old account-wide settings into this character. Other characters start fresh.")
  else
    DB = {}
  end
  MissingBuffsCharDB = DB

  -- upgrade older saved data, then fill in anything still missing from the defaults
  for v = (DB.version or 0) + 1, SETTINGS_VERSION do MIGRATIONS[v](DB) end
  DB.version = SETTINGS_VERSION
  for k, v in pairs(DEFAULTS) do if DB[k] == nil then DB[k] = CopyDefault(v) end end
  -- buffs saved before spell IDs existed: pick up an ID now if the client can look one up from the name
  for _, name in ipairs(DB.buffs) do
    if not DB.ids[name:lower()] then
      local id = ResolveSpellID(name)
      if id then DB.ids[name:lower()] = id end
    end
  end
  DB.locked = true  -- config always starts closed, even if it was left open last session
end

---------------------------------------------------------------- events
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
-- Unit events registered for the player only, so the game doesn't wake us for every other unit's auras.
ev:RegisterUnitEvent("UNIT_AURA", "player")
ev:RegisterUnitEvent("UNIT_INVENTORY_CHANGED", "player")   -- a weapon enchant being applied or running out
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED") -- swapping weapons
ev:RegisterEvent("PLAYER_REGEN_DISABLED")     -- entering combat
ev:RegisterEvent("PLAYER_REGEN_ENABLED")      -- leaving combat
ev:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")  -- your own casts (used only in combat)

-- Combat stand-in for the blocked aura read: your own cast of a tracked spell counts as applying it, and
-- restarts its expiry timer. Runs under pcall: the spell ID may be a secret value.
local function CombatCast(spellID)
  if not spellID or (secret and secret(spellID)) then return end
  for key, id in pairs(DB.ids) do
    if id == spellID and not DB.weaponBuffs[key] and FindIndex(key) then
      wasMissing[key] = false          -- you cast it: treat it as applied
      local dur = DB.durations[key]
      expireAt[key] = dur and (GetTime() + dur) or nil
      LogNote(("cast of %s; timer %s"):format(key, dur and (math.floor(dur) .. "s") or "unknown (no timer)"))
    end
  end
end

-- Once a second in combat: light any icon whose expiry timer has run out. No aura read is involved.
local function CheckExpiries()
  local now = GetTime()
  for _, exp in pairs(expireAt) do
    if now >= exp then Update() return end
  end
end

local welcomed = false  -- the login message has been shown
ev:SetScript("OnEvent", function(_, event, arg1, arg2, arg3)
  if event == "PLAYER_REGEN_DISABLED" then
    inCombat = true
  elseif event == "PLAYER_REGEN_ENABLED" then inCombat = false
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    if not (ready and inCombat) then return end  -- out of combat the normal read already sees it
    pcall(CombatCast, arg3)
  end
  if event == "ADDON_LOADED" and arg1 == ADDON then
    LoadSettings()
    local p = DB.point
    bar:ClearAllPoints()
    bar:SetPoint(p[1], UIParent, p[3], p[4], p[5])
    local pp = DB.panelPoint
    panel:ClearAllPoints()
    panel:SetPoint(pp[1], UIParent, pp[3], pp[4], pp[5])
    ready = true
    Layout()
    AnchorTopLeftFn()
    UpdateMinimapButton()
    -- Safety net: an enchant expiring doesn't always raise an event, so while any weapon entry is on the
    -- bar, re-check once a second. Costs nothing when none is tracked.
    -- (Auras are only re-scanned from game events, never from this timer: reads started from a timer are
    -- blocked in combat on this client.)
    C_Timer.NewTicker(1, function()
      if inCombat then CheckExpiries() end           -- combat: only checks timers, never reads auras
      if next(DB.weaponBuffs) then Update(true) end  -- weapon entries only: no aura scan needed
    end)
  elseif event == "PLAYER_ENTERING_WORLD" then
    if not welcomed then  -- once per login, not on every loading screen
      welcomed = true
      if DB.welcome then
        local getMeta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
        local version = getMeta and getMeta(ADDON, "Version") or "?"
        msg("v" .. version .. " loaded. Type |cffffd100/mb config|r or click the minimap button to open the settings; |cffffd100/mb|r lists all commands; |cffffd100/mb welcome|r hides this message.")
      end
    end
    wasMissing = {}  -- don't alert on login/zoning, only on a real drop
    Update()
  elseif event ~= "ADDON_LOADED" then  -- (ADDON_LOADED also fires for every other addon; ignore those)
    -- UNIT_AURA, UNIT_INVENTORY_CHANGED (both player-only, see above) or PLAYER_EQUIPMENT_CHANGED
    Update()
  end
end)

---------------------------------------------------------------- log window
-- A small window with the log in a selectable text box: Ctrl+C copies it, Escape closes it.
local logWindow
function ShowLogWindow(text)
  if not logWindow then
    logWindow = CreateFrame("Frame", "MissingBuffsLogWindow", UIParent, "BackdropTemplate")
    logWindow:SetSize(460, 220)
    logWindow:SetPoint("CENTER")
    logWindow:SetFrameStrata("DIALOG")
    logWindow:SetBackdrop(DIALOG_BACKDROP)
    logWindow:EnableMouse(true)
    logWindow:SetMovable(true)
    logWindow:RegisterForDrag("LeftButton")
    logWindow:SetScript("OnDragStart", logWindow.StartMoving)
    logWindow:SetScript("OnDragStop", logWindow.StopMovingOrSizing)
    local title = logWindow:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOP", 0, -10)
    title:SetText("MissingBuffs log - Ctrl+C to copy")
    local close = CreateFrame("Button", nil, logWindow, "UIPanelButtonTemplate")
    close:SetSize(80, 22)
    close:SetPoint("BOTTOM", 0, 10)
    close:SetText("Close")
    close:SetScript("OnClick", function() logWindow:Hide() end)
    local scroll = CreateFrame("ScrollFrame", "MissingBuffsLogScroll", logWindow, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 14, -32)
    scroll:SetPoint("BOTTOMRIGHT", -34, 40)
    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetFontObject("ChatFontNormal")
    edit:SetWidth(400)
    edit:SetScript("OnEscapePressed", function() logWindow:Hide() end)
    scroll:SetScrollChild(edit)
    logWindow.edit = edit
  end
  logWindow.edit:SetText(text)
  logWindow:Show()
  logWindow.edit:SetFocus()
  logWindow.edit:HighlightText()
end

---------------------------------------------------------------- minimap button
-- A round button on the minimap's edge. Left-click toggles the config (same as /mb config); drag it to move
-- it around the minimap. /mb minimap hides or shows it. Position and visibility are saved per character.
local minimapBtn

local function PlaceMinimapButton()
  local angle = math.rad(DB.minimap.angle)
  local radius = Minimap:GetWidth() / 2 + 5  -- assumes the usual round minimap
  minimapBtn:ClearAllPoints()
  minimapBtn:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function DragMinimapButton()
  local cx, cy = Minimap:GetCenter()
  local px, py = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  DB.minimap.angle = math.deg(math.atan2(py / scale - cy, px / scale - cx)) % 360
  PlaceMinimapButton()
end

local function CreateMinimapButton()
  local b = CreateFrame("Button", "MissingBuffsMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp")
  b:RegisterForDrag("LeftButton")
  local bgTex = b:CreateTexture(nil, "BACKGROUND")
  bgTex:SetSize(24, 24)
  bgTex:SetPoint("TOPLEFT", 4, -4)
  bgTex:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  local icon = b:CreateTexture(nil, "ARTWORK")
  icon:SetSize(19, 19)
  icon:SetPoint("TOPLEFT", 6, -6)
  icon:SetTexture("Interface\\Icons\\Spell_Nature_Regeneration")
  icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  b:SetScript("OnClick", function() SlashCmdList.MISSINGBUFFS("config") end)
  b:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", DragMinimapButton) end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("Missing Buffs", 1, 1, 1)
    GameTooltip:AddLine("Click: open or close the config", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("Drag: move this button", 0.8, 0.8, 0.8)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  return b
end

-- Create (once), place and show or hide the button according to the saved settings.
function UpdateMinimapButton()
  if DB.minimap.hidden then
    if minimapBtn then minimapBtn:Hide() end
    return
  end
  minimapBtn = minimapBtn or CreateMinimapButton()
  PlaceMinimapButton()
  minimapBtn:Show()
end

---------------------------------------------------------------- slash commands
SLASH_MISSINGBUFFS1, SLASH_MISSINGBUFFS2 = "/mb", "/missingbuffs"
SlashCmdList.MISSINGBUFFS = function(input)
  local db = DB
  local cmd, rest = input:match("^(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  if cmd == "add" and rest ~= "" then
    AddBuff(rest)
  elseif cmd == "remove" and rest ~= "" then
    local i = FindIndex(rest)
    if not i then return msg(rest .. " isn't tracked.") end
    RemoveBuffAt(i)
  elseif cmd == "list" then
    msg(#db.buffs == 0 and "Nothing tracked." or table.concat(db.buffs, ", "))
  elseif cmd == "config" then
    db.locked = not db.locked
    msg(db.locked and "Config closed." or "Config open: drag spells onto the bar, drag an icon off the bar to remove it, drag the handle above the bar to move it, drag the corner grip to resize. /mb config again to close.")
  elseif cmd == "unlock" then db.locked = false; msg("Config open.")
  elseif cmd == "lock" then db.locked = true; msg("Config closed.")
  elseif cmd == "size" and tonumber(rest) then db.size = math.max(MIN_SIZE, math.min(MAX_SIZE, tonumber(rest)))
  elseif cmd == "sound" then db.sound = not db.sound; msg("Sound " .. (db.sound and "on" or "off"))
  elseif cmd == "debug" then
    -- Reports what the addon sees for every tracked entry, to diagnose icons that don't match reality.
    -- The lines go to the copyable log window instead of the chat (this shadows msg for this branch).
    local lines = {}
    local function msg(s) lines[#lines + 1] = s end
    local found, _, auraIDs = ScanPlayerBuffs()
    msg("in combat: " .. tostring(inCombat) .. ", aura list readable: " .. tostring(found ~= nil))
    if not found then
      msg("The client won't let addons read your auras right now (combat restriction).")
      found, auraIDs = {}, {}
    end
    local names = {}
    for n in pairs(found) do names[#names + 1] = n end
    table.sort(names)
    msg("auras on you: " .. (#names > 0 and table.concat(names, ", ") or "(none)"))
    local hasMain, mainExp, mainCharges, mainID, hasOff, offExp, offCharges, offID
    if GetWeaponEnchantInfo then hasMain, mainExp, mainCharges, mainID, hasOff, offExp, offCharges, offID = GetWeaponEnchantInfo() end
    local okW = pcall(function()
      msg(("weapon enchants: main=%s (id %s, %s ms left) off=%s (id %s, %s ms left)"):format(
        tostring(hasMain), tostring(mainID), tostring(mainExp), tostring(hasOff), tostring(offID), tostring(offExp)))
    end)
    if not okW then msg("weapon enchants: unreadable right now (combat restriction)") end
    for i, name in ipairs(db.buffs) do
      local key = name:lower()
      local id = db.ids[key]
      local isWeapon = db.weaponBuffs[key] and true or false
      local state = isWeapon and ("weapon, missing=" .. tostring(select(2, pcall(WeaponEnchantMissing))))
        or ("aura, id=" .. tostring(id) .. ", matched by name=" .. tostring(found[DisplayName(name):lower()] or false)
            .. ", by id=" .. tostring((id and auraIDs[id]) or false))
      msg(("%d. %s -> %s (last state: missing=%s)"):format(i, name, state, tostring(wasMissing[key])))
    end
    ShowLogWindow(table.concat(lines, "\n"))
  elseif cmd == "log" then
    -- what the addon saw during combat (recorded automatically); prints it and clears it
    if #combatLog == 0 then return msg("Combat log is empty.") end
    local text = table.concat(combatLog, "\n")
    wipe(combatLog)
    ShowLogWindow(text)
  elseif cmd == "text" then db.text = not db.text; msg("Text alerts " .. (db.text and "on" or "off"))
  elseif cmd == "welcome" then db.welcome = not db.welcome; msg("Login message " .. (db.welcome and "on" or "off"))
  elseif cmd == "minimap" then
    db.minimap.hidden = not db.minimap.hidden
    UpdateMinimapButton()
    msg("Minimap button " .. (db.minimap.hidden and "hidden" or "shown"))
  else
    msg("/mb config (toggle edit mode)  |  add <buff name>  |  remove <name>  |  list  |  size <16-128>  |  sound  |  text  |  minimap  |  welcome  |  debug  |  log")
    msg("Names must match the buff exactly (e.g. 'Power Word: Fortitude'). Case doesn't matter.")
  end
  Layout()
  Update()
end
