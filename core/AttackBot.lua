-- Safe function calls to prevent "attempt to call global function (a nil value)" errors
-- SafeCall is loaded globally in Phase 4 by _Loader.lua; pcall-guarded fallback for safety.
local SafeCall = SafeCall
if not SafeCall then
  local ok, mod = pcall(dofile, "/core/safe_call.lua")
  SafeCall = ok and mod or {}
end

local getClient = nExBot.Shared.getClient
local getClientVersion = nExBot.Shared.getClientVersion

setDefaultTab("Main")
-- locales
local panelName = "AttackBot"
local currentSettings
local showSettings = false
local showItem = false
local category = 1
local patternCategory = 1
local pattern = 1
local mainWindow

local attack_analytics = AttackAnalytics or require("core.attack.attack_analytics")
local combat_executor = CombatExecutor or require("core.attack.combat_executor")

-- Record an attack action (delegates to BotCore.Analytics if available)
local function recordAttackAction(cat, idOrFormula)
  if BotCore and BotCore.Analytics then
    BotCore.Analytics.recordAttack(cat, idOrFormula)
    return
  end

  if cat == 1 or cat == 4 or cat == 5 then
    attack_analytics.recordSpellUse(idOrFormula)
    if cat == 4 then
      attack_analytics.recordBuffUse(idOrFormula)
    end
  elseif cat == 2 or cat == 3 then
    attack_analytics.recordRuneUse(idOrFormula)
  end
end

-- Public API for SmartHunt
AttackBot = AttackBot or {}
AttackBot.getAnalytics = function()
  if BotCore and BotCore.Analytics then
    return BotCore.Analytics.AttackBot.getAnalytics()
  end
  return attack_analytics.getAnalytics()
end
AttackBot.resetAnalytics = function()
  if BotCore and BotCore.Analytics then
    BotCore.Analytics.AttackBot.resetAnalytics()
    return
  end
  attack_analytics.resetAnalytics()
end

local attack_data = AttackData or require("core.attack.attack_data")
local categories = attack_data.categories
local patterns = attack_data.patterns
local spellPatterns = attack_data.spellShapes

-- direction patterns
local ek = (voc() == 1 or voc() == 11) and true

local posN = ek and [[
  111
  000
  000
]] or [[
  00011111000
  00011111000
  00011111000
  00011111000
  00000100000
  00000000000
  00000000000
  00000000000
  00000000000
  00000000000
  00000000000
]]

local posE = ek and [[
  001
  001
  001
]] or   [[
  00000000000
  00000000000
  00000000000
  00000001111
  00000001111
  00000011111
  00000001111
  00000001111
  00000000000
  00000000000
  00000000000
]]
local posS = ek and [[
  000
  000
  111
]] or   [[
  00000000000
  00000000000
  00000000000
  00000000000
  00000000000
  00000000000
  00000100000
  00011111000
  00011111000
  00011111000
  00011111000
]]
local posW = ek and [[
  100
  100
  100
]] or   [[
  00000000000
  00000000000
  00000000000
  11110000000
  11110000000
  11111000000
  11110000000
  11110000000
  00000000000
  00000000000
  00000000000
]]

local attack_config = AttackConfig or require("core.attack.attack_config")

attack_config.ensureDefaults(AttackBotConfig, panelName)

-- Load character-specific profile if available
local charProfile = getCharacterProfile("attackProfile")
if charProfile and charProfile >= 1 and charProfile <= 5 then
  AttackBotConfig.currentBotProfile = charProfile
elseif not AttackBotConfig.currentBotProfile or AttackBotConfig.currentBotProfile == 0 or AttackBotConfig.currentBotProfile > 5 then
  AttackBotConfig.currentBotProfile = 1
end

-- create panel UI
ui = UI.createWidget("AttackBotBotPanel")
if not ui then
  warn("[AttackBot] Failed to create UI widget AttackBotBotPanel")
  return
end

-- finding correct table, manual unfortunately
local setActiveProfile = function()
  currentSettings = attack_config.getActiveProfile(AttackBotConfig, panelName)
  setCharacterProfile("attackProfile", AttackBotConfig.currentBotProfile)
end
setActiveProfile()

-- Ensure currentSettings is initialized (fallback if profile is nil)
if not currentSettings then
  AttackBotConfig.currentBotProfile = 1
  setActiveProfile()
end

if not currentSettings.AntiRsRange then
  currentSettings.AntiRsRange = 5 
end

local setProfileName = function()
  if ui.name then
    ui.name:setText(currentSettings.name)
    ui.name:setTooltip(currentSettings.name)
  end
end

-- small UI elements
if ui.title then
  ui.title.onClick = function(widget)
    currentSettings.enabled = not currentSettings.enabled
    widget:setOn(currentSettings.enabled)
    nExBotConfigSave("atk")
  end
end
  
if ui.settings then
  ui.settings.onClick = function(widget)
    mainWindow:show()
    mainWindow:raise()
    mainWindow:focus()
  end
end

  mainWindow = UI.createWindow("AttackBotWindow")
  if not mainWindow then
    warn("[AttackBot] Failed to create main window AttackBotWindow")
    return
  end
  mainWindow:hide()

  local panel = mainWindow.mainPanel
  local settingsUI = mainWindow.settingsPanel

  mainWindow.onVisibilityChange = function(widget, visible)
    if not visible then
      currentSettings.attackTable = {}
      for i, child in ipairs(panel.entryList:getChildren()) do
        table.insert(currentSettings.attackTable, child.params)
      end
      nExBotConfigSave("atk")
    end
  end

  -- main panel

    -- functions
    function toggleSettings()
      panel:setVisible(not showSettings)
      mainWindow.shooterLabel:setVisible(not showSettings)
      settingsUI:setVisible(showSettings)
      mainWindow.settingsLabel:setVisible(showSettings)
      mainWindow.settings:setText(showSettings and "Back" or "Settings")
    end
    toggleSettings()

    mainWindow.settings.onClick = function()
      showSettings = not showSettings
      toggleSettings()
    end

    function toggleItem()
      panel.monsters:setWidth(showItem and 405 or 341)
      panel.itemId:setVisible(showItem)
      panel.spellName:setVisible(not showItem)
    end
    toggleItem()

    function setCategoryText()
      panel.category.description:setText(categories[category])
    end
    setCategoryText()

    function setPatternText()
      panel.range.description:setText(patterns[patternCategory][pattern])
    end
    setPatternText()

    -- in/de/crementation buttons
    panel.previousCategory.onClick = function()
      if category == 1 then
        category = #categories
      else
        category = category - 1
      end

      showItem = (category == 2 or category == 3) and true or false
      patternCategory = category == 4 and 3 or category == 5 and 4 or category
      pattern = 1
      toggleItem()
      setPatternText()
      setCategoryText()
    end
    panel.nextCategory.onClick = function()
      if category == #categories then
        category = 1 
      else
        category = category + 1
      end

      showItem = (category == 2 or category == 3) and true or false
      patternCategory = category == 4 and 3 or category == 5 and 4 or category
      pattern = 1
      toggleItem()
      setPatternText()
      setCategoryText()
    end
    panel.previousSource.onClick = function() end
    panel.nextSource.onClick = function() end
    panel.previousRange.onClick = function()
      local t = patterns[patternCategory]
      if pattern == 1 then
        pattern = #t 
      else
        pattern = pattern - 1
      end
      setPatternText()
    end
    panel.nextRange.onClick = function()
      local t = patterns[patternCategory]
      if pattern == #t then
        pattern = 1 
      else
        pattern = pattern + 1
      end
      setPatternText()
    end
    -- eo in/de/crementation

  ------- [[core table function]] -------
    function setupWidget(widget)
      local params = widget.params

      widget:setText(params.description)
      if params.itemId > 0 then
        widget.spell:setVisible(false)
        widget.id:setVisible(true)
        widget.id:setItemId(params.itemId)
      end
      widget:setTooltip(params.tooltip)
      widget.remove.onClick = function()
        panel.up:setEnabled(false)
        panel.down:setEnabled(false)
        widget:destroy()
      end
      widget.enabled:setChecked(params.enabled)
      widget.enabled.onClick = function()
        params.enabled = not params.enabled
        widget.enabled:setChecked(params.enabled)
      end
      -- will serve as edit
      widget.onDoubleClick = function(widget)
        panel.manaPercent:setValue(params.mana)
        panel.creatures:setValue(params.count)
        panel.minHp:setValue(params.minHp)
        panel.maxHp:setValue(params.maxHp)
        panel.cooldown:setValue(params.cooldown)
        showItem = params.itemId > 100 and true or false
        panel.itemId:setItemId(params.itemId)
        panel.spellName:setText(params.spell or "")
        panel.orMore:setChecked(params.orMore)
        toggleItem()
        category = params.category
        patternCategory = params.patternCategory
        pattern = params.pattern
        setPatternText()
        setCategoryText()
        widget:destroy()
      end
      widget.onClick = function(widget)
        if #panel.entryList:getChildren() == 1 then
          panel.up:setEnabled(false)
          panel.down:setEnabled(false)
        elseif panel.entryList:getChildIndex(widget) == 1 then
          panel.up:setEnabled(false)
          panel.down:setEnabled(true)
        elseif panel.entryList:getChildIndex(widget) == panel.entryList:getChildCount() then
          panel.up:setEnabled(true)
          panel.down:setEnabled(false)
        else
          panel.up:setEnabled(true)
          panel.down:setEnabled(true)
        end
      end
    end

    -- refreshing values
    function refreshAttacks()
      if not currentSettings.attackTable then return end

      panel.entryList:destroyChildren()
      for i, entry in pairs(currentSettings.attackTable) do
        local label = UI.createWidget("AttackEntry", panel.entryList)
        label.params = entry
        setupWidget(label)
      end
    end
    refreshAttacks()
    panel.up:setEnabled(false)
    panel.down:setEnabled(false)

    -- adding values
    panel.addEntry.onClick = function(wdiget)
      -- first variables
      local creatures = panel.monsters:getText():lower()
      local monsters = (creatures:len() == 0 or creatures == "*" or creatures == "monster names") and true or string.split(creatures, ",")
      local mana = panel.manaPercent:getValue()
      local count = panel.creatures:getValue()
      local minHp = panel.minHp:getValue()
      local maxHp = panel.maxHp:getValue()
      local cooldown = panel.cooldown:getValue()
      local itemId = panel.itemId:getItemId()
      local spell = panel.spellName:getText()
      local tooltip = monsters ~= true and creatures
      local orMore = panel.orMore:isChecked()

      -- validation
      if showItem and itemId < 100 then
        return warn("[AttackBot]: please fill item ID!")
      elseif not showItem and (spell:lower() == "spell name" or spell:len() == 0) then
        return warn("[AttackBot]: please fill spell name!")
      end

      local regex = patternCategory ~= 1 and [[^[^\(]+]] or [[^[^R]+]]
      local matchResult = SafeCall.regexMatch(patterns[patternCategory][pattern], regex)
      local type = matchResult and matchResult[1] and matchResult[1][1]:trim() or ""
      regex = [[^[^ ]+]]
      local categoryMatch = SafeCall.regexMatch(categories[category], regex)
      local categoryName = categoryMatch and categoryMatch[1] and categoryMatch[1][1]:trim():lower() or ""
      local specificMonsters = monsters == true and "Any Creatures" or "Creatures"
      local attackType = showItem and "rune "..itemId or spell

      local countDescription = orMore and count.."+" or count

      local params = {
        creatures = creatures,
        monsters = monsters,
        mana = mana,
        count = count,
        minHp = minHp,
        maxHp = maxHp,
        cooldown = cooldown,
        itemId = itemId,
        spell = showItem and nil or spell,
        enabled = true,
        category = category,
        patternCategory = patternCategory,
        pattern = pattern,
        tooltip = tooltip,
        orMore = orMore,
        description = '['..type..'] '..countDescription.. ' '..specificMonsters..': '..attackType..', '..categoryName..' ('..minHp..'%-'..maxHp..'%)'
      }

      local label = UI.createWidget("AttackEntry", panel.entryList)
      label.params = params
      setupWidget(label)
      resetFields()
    end

    -- moving values
    -- up
    panel.up.onClick = function(widget)
      local focused = panel.entryList:getFocusedChild()
      local n = panel.entryList:getChildIndex(focused)

      if n-1 == 1 then
        widget:setEnabled(false)
      end
      panel.down:setEnabled(true)
      panel.entryList:moveChildToIndex(focused, n-1)
      panel.entryList:ensureChildVisible(focused)
    end
    -- down
    panel.down.onClick = function(widget)
      local focused = panel.entryList:getFocusedChild()
      local n = panel.entryList:getChildIndex(focused)

      if n + 1 == panel.entryList:getChildCount() then
        widget:setEnabled(false)
      end
      panel.up:setEnabled(true)
      panel.entryList:moveChildToIndex(focused, n+1)
      panel.entryList:ensureChildVisible(focused)
    end

  -- [[settings panel]] --
  settingsUI.profileName.onTextChange = function(widget, text)
    currentSettings.name = text
    setProfileName()
  end
  settingsUI.IgnoreMana.onClick = function(widget)
    currentSettings.ignoreMana = not currentSettings.ignoreMana
    settingsUI.IgnoreMana:setChecked(currentSettings.ignoreMana)
  end
  settingsUI.Rotate.onClick = function(widget)
    currentSettings.Rotate = not currentSettings.Rotate
    settingsUI.Rotate:setChecked(currentSettings.Rotate)
  end
  settingsUI.Kills.onClick = function(widget)
    currentSettings.Kills = not currentSettings.Kills
    settingsUI.Kills:setChecked(currentSettings.Kills)
  end
  settingsUI.Cooldown.onClick = function(widget)
    currentSettings.Cooldown = not currentSettings.Cooldown
    settingsUI.Cooldown:setChecked(currentSettings.Cooldown)
  end
  settingsUI.Visible.onClick = function(widget)
    currentSettings.Visible = not currentSettings.Visible
    settingsUI.Visible:setChecked(currentSettings.Visible)
  end
  settingsUI.PvpMode.onClick = function(widget)
    currentSettings.pvpMode = not currentSettings.pvpMode
    settingsUI.PvpMode:setChecked(currentSettings.pvpMode)
  end
  settingsUI.PvpSafe.onClick = function(widget)
    currentSettings.PvpSafe = not currentSettings.PvpSafe
    settingsUI.PvpSafe:setChecked(currentSettings.PvpSafe)
  end
  settingsUI.Training.onClick = function(widget)
    currentSettings.Training = not currentSettings.Training
    settingsUI.Training:setChecked(currentSettings.Training)
  end
  settingsUI.BlackListSafe.onClick = function(widget)
    currentSettings.BlackListSafe = not currentSettings.BlackListSafe
    settingsUI.BlackListSafe:setChecked(currentSettings.BlackListSafe)
  end
  settingsUI.KillsAmount.onValueChange = function(widget, value)
    currentSettings.KillsAmount = value
  end
  settingsUI.AntiRsRange.onValueChange = function(widget, value)
    currentSettings.AntiRsRange = value
  end

   -- window elements
  mainWindow.closeButton.onClick = function()
    showSettings = false
    toggleSettings()
    resetFields()
    mainWindow:hide()
  end

  -- core functions
  function resetFields()
    showItem = false
    toggleItem()
    pattern = 1
    patternCategory = 1
    category = 1
    setPatternText()
    setCategoryText()
    panel.manaPercent:setText(1)
    panel.creatures:setText(1)
    panel.minHp:setValue(0)
    panel.maxHp:setValue(100)
    panel.cooldown:setText(1)
    panel.monsters:setText("monster names")
    panel.itemId:setItemId(0)
    panel.spellName:setText("spell name")
    panel.orMore:setChecked(false)
  end
  resetFields()

  function loadSettings()
    -- BOT panel
    ui.title:setOn(currentSettings.enabled)
    setProfileName()
    -- main panel
    refreshAttacks()
    -- settings
    settingsUI.profileName:setText(currentSettings.name)
    settingsUI.Visible:setChecked(currentSettings.Visible)
    settingsUI.Cooldown:setChecked(currentSettings.Cooldown)
    settingsUI.PvpMode:setChecked(currentSettings.pvpMode)
    settingsUI.PvpSafe:setChecked(currentSettings.PvpSafe)
    settingsUI.BlackListSafe:setChecked(currentSettings.BlackListSafe)
    settingsUI.AntiRsRange:setValue(currentSettings.AntiRsRange)
    settingsUI.IgnoreMana:setChecked(currentSettings.ignoreMana)
    settingsUI.Rotate:setChecked(currentSettings.Rotate)
    settingsUI.Kills:setChecked(currentSettings.Kills)
    settingsUI.KillsAmount:setValue(currentSettings.KillsAmount)
    settingsUI.Training:setChecked(currentSettings.Training)
  end
  loadSettings()

  local activeProfileColor = function()
    for i=1,5 do
      if i == AttackBotConfig.currentBotProfile then
        ui[i]:setColor("green")
      else
        ui[i]:setColor("white")
      end
    end
  end
  activeProfileColor()

  local profileChange = function()
    setActiveProfile()
    activeProfileColor()
    loadSettings()
    resetFields()
    nExBotConfigSave("atk")
  end

  for i=1,5 do
    local button = ui[i]
      button.onClick = function()
      AttackBotConfig.currentBotProfile = i
      profileChange()
    end
  end

    -- public functions (preserve existing analytics API)
    AttackBot = AttackBot or {}
  
    AttackBot.isOn = function()
      return currentSettings.enabled
    end
    
    AttackBot.isOff = function()
      return not currentSettings.enabled
    end
    
    AttackBot.setOff = function()
      currentSettings.enabled = false
      ui.title:setOn(currentSettings.enabled)
      nExBotConfigSave("atk")
    end
    
    AttackBot.setOn = function()
      currentSettings.enabled = true
      ui.title:setOn(currentSettings.enabled)
      nExBotConfigSave("atk")
    end
    
    AttackBot.getActiveProfile = function()
      return AttackBotConfig.currentBotProfile -- returns number 1-5
    end
  
    AttackBot.setActiveProfile = function(n)
      if not n or not tonumber(n) or n < 1 or n > 5 then
        return error("[AttackBot] wrong profile parameter! should be 1 to 5 is " .. n)
      else
        AttackBotConfig.currentBotProfile = n
        profileChange()
      end
    end

    AttackBot.show = function()
      mainWindow:show()
      mainWindow:raise()
      mainWindow:focus()
    end

-- COOLDOWN MANAGEMENT (use ClientHelper for DRY)

local cooldowns = {}

local nowMs = ClientHelper and ClientHelper.nowMs or function()
  if now then return now end
  if g_clock and g_clock.millis then return g_clock.millis() end
  return os.time() * 1000
end

local function toCooldownMs(cd)
  local value = tonumber(cd) or 0
  if value <= 0 then return 0 end
  -- Backward compatibility: treat large values as already in ms
  if value >= 1000 then return value end
  return value * 1000
end

local spellState = {}
local globalCastBackoffUntil = 0
local GLOBAL_CAST_BACKOFF = 250
local FAILED_CAST_BACKOFF = 350

local function isSpellCategory(category)
  return category == 1 or category == 4 or category == 5
end

local function getSpellKey(entry)
  return (entry and entry.spell or ""):lower()
end

local function getSpellState(key)
  if not key or key == "" then return nil end
  local state = spellState[key]
  if not state then
    state = { nextReadyAt = 0 }
    spellState[key] = state
  end
  return state
end

local function applyGlobalBackoff(ms)
  if not ms or ms <= 0 then return end
  local untilTs = nowMs() + ms
  if untilTs > globalCastBackoffUntil then
    globalCastBackoffUntil = untilTs
  end
end

local function isGlobalBackoffActive()
  return nowMs() < globalCastBackoffUntil
end

local pendingCast
onTalk(function(name, _, _, text)
  if pendingCast and player and name == player:getName() and text:lower() == pendingCast.key then
    local pending = pendingCast
    pendingCast = nil
    pending.success()
  end
end)

local function confirmSpellCast(spellKey, onSuccess, onFail)
  local pending = { key = spellKey, success = onSuccess }
  pendingCast = pending
  local ping = g_game.getPing and g_game.getPing() or 0
  schedule(math.max(500, ping * 2 + 150), function()
    if pendingCast ~= pending then return end
    pendingCast = nil
    onFail()
  end)
end

-- Check individual action cooldown
local function ready(key, cd)
  if not key then return true end
  local last = cooldowns[key]
  return last == nil or (nowMs() - last) >= (cd or 1000)
end

-- Mark action as used
local function stamp(key)
  if key then
    cooldowns[key] = nowMs()
  end
end

-- otui covered, now support functions
function getPattern(category, pattern, safe)
  safe = safe and 2 or 1

  return spellPatterns[category][pattern][safe]
end

local function compileMonsterFilter(names)
  if type(names) ~= "table" or #names == 0 then return nil end
  local filter = {}
  for _, name in ipairs(names) do
    if type(name) == "string" then filter[name:lower()] = true end
  end
  return filter
end

local function countMonstersInArea(category, anchor, pattern, minHp, maxHp, safePattern, filter)
  if safePattern then
    for _, spec in pairs(getSpectators(anchor, safePattern) or {}) do
      if spec ~= player and spec:isPlayer() and not spec:isPartyMember() then return 0 end
    end
  end

  local origin
  local targeted = category == 1 or category == 3
  if targeted then
    local target = anchor or SafeCall.getTarget()
    if filter and target and target.getName and not filter[target:getName():lower()] then return 0 end
  end
  if anchor and type(pattern) == "number" then
    origin = anchor.getPosition and anchor:getPosition() or anchor
  end

  local spectators
  if category == 2 or category == 5 or origin then
    spectators = getSpectators(anchor, pattern)
  else
    spectators = SafeCall.global("getSpectators")
  end

  local legacyClient = getClientVersion() < 960
  local count = 0
  for _, spec in pairs(spectators or {}) do
    if spec ~= player and spec:isMonster() and (legacyClient or spec:getType() < 3) then
      local hp = spec:getHealthPercent()
      if hp >= minHp and hp <= maxHp and (not filter or filter[spec:getName():lower()]) then
        local visible = true
        if origin then
          local position = spec:getPosition()
          visible = math.max(math.abs(position.x - origin.x), math.abs(position.y - origin.y),
            math.abs((position.z or 0) - (origin.z or 0))) <= pattern
        end
        if visible then count = count + 1 end
      end
    end
  end
  return count
end

function getMonstersInArea(category, anchor, pattern, minHp, maxHp, safePattern, names)
  return countMonstersInArea(category, anchor, pattern, minHp, maxHp, safePattern, compileMonsterFilter(names))
end

-- Candidate centers share the same shooting constraints for all area rune rules.
local function shootableTileCenters(playerPos)
  local client = getClient()
  local centers = {}
  for dx = -3, 3 do
    for dy = -3, 3 do
      local position = {x = playerPos.x + dx, y = playerPos.y + dy, z = playerPos.z}
      local tile = (client and client.getTile) and client.getTile(position) or (g_map and g_map.getTile(position))
      if tile and tile:canShoot() and tile:isWalkable() then
        centers[#centers + 1] = position
      end
    end
  end
  return centers
end

local function bestTileByPattern(centers, pattern, minHp, maxHp, safePattern, filter)
  local bestCount, bestPosition = 0, nil
  for _, position in ipairs(centers) do
    local count = countMonstersInArea(2, position, pattern, minHp, maxHp, safePattern, filter)
    if count > bestCount then bestCount, bestPosition = count, position end
  end
  return bestPosition and {amount = bestCount, pos = bestPosition} or false
end

function getBestTileByPattern(pattern, minHp, maxHp, safePattern, names)
  return bestTileByPattern(shootableTileCenters(pos()), pattern, minHp, maxHp, safePattern, compileMonsterFilter(names))
end

local observeRuneDispatch
if EventBus and EventBus.on and type(onUseWith) == "function" then
  local pending
  EventBus.on("item:useWith", function(_, itemId, target)
    if pending and pending.itemId == itemId and pending.target == target then
      pending.sent = true
    end
  end)

  observeRuneDispatch = function(itemId, target)
    local previous = pending
    local request = {itemId = itemId, target = target}
    pending = request
    return function()
      pending = previous
      return request.sent == true
    end
  end
end

local function runeDependencies()
  return {
    useWith = useWith,
    g_game = g_game,
    SafeCall = SafeCall,
    Client = getClient(),
    stamp = stamp,
    observeRuneDispatch = observeRuneDispatch,
    applyGlobalBackoff = applyGlobalBackoff,
    GLOBAL_CAST_BACKOFF = GLOBAL_CAST_BACKOFF,
    recordAttackAction = recordAttackAction,
  }
end

function executeAttackBotAction(categoryOrPos, idOrFormula, cooldown)
  if categoryOrPos == 3 then
    return combat_executor.dispatchRune(categoryOrPos, idOrFormula, SafeCall.target(), runeDependencies())
  end
  if isSpellCategory(categoryOrPos) and cast(idOrFormula, cooldown or 0) ~= false then
    recordAttackAction(categoryOrPos, idOrFormula)
    return true
  end
  return false
end

-- Use UnifiedTick if available for reduced macro overhead
if UnifiedTick and UnifiedTick.register then
  UnifiedTick.register("attackbot_main", {
    interval = 100,
    priority = UnifiedTick.Priority and UnifiedTick.Priority.HIGH or 75,
    handler = function() attackBotMain() end,
    group = "attackbot"
  })
else
  macro(100, function()
    attackBotMain()
  end)
end

-- SIMPLIFIED ATTACKBOT - HIGH PERFORMANCE & ACCURACY

local pendingRotation
local ROTATION_TIMEOUT_MS = 500
local sweepPatterns = {[0] = posN, posE, posS, posW}

local function newAttackCache()
  return {
    monstersInArea = {}, -- key -> number
    bestTileByPattern = {}, -- key -> best tile or false
    species = {},
  }
end

local function speciesKey(names)
  return type(names) == "table" and tostring(names) or "any"
end

local function cacheKeyForArea(category, anchor, pattern, minHp, maxHp, safePattern, names)
  local positionKey = anchor and anchor.x and (anchor.x..":"..anchor.y..":"..anchor.z) or tostring(anchor)
  return table.concat({category, positionKey, tostring(pattern), minHp, maxHp, tostring(safePattern), speciesKey(names)}, "|")
end

local function buildPatternKey(entry, pvpSafe)
  return cacheKeyForArea(entry.patternCategory, "area rune", entry.pattern, entry.minHp, entry.maxHp, pvpSafe, entry.monsters)
end

local function meetsCreatureCount(entry, count)
  if entry.orMore then return count >= entry.count end
  return count == entry.count
end

local function attackMatches(entry, context, count, playersNearby, protectPlayers)
  if nExBotRuntime and nExBotRuntime.decide then
    local approved = nExBotRuntime.decide("attack", {
      observed = count, required = entry.count, at_least = not not entry.orMore,
      mana = context.mana, required_mana = entry.mana, target_hp = context.targetHp,
      min_hp = entry.minHp, max_hp = entry.maxHp, distance = context.targetDist,
      max_distance = (entry.category == 1 or entry.category == 3) and entry.pattern or nil,
      players_nearby = not not playersNearby, protect_players = not not protectPlayers
    })
    if approved ~= nil then return approved == true end
  end

  if protectPlayers and playersNearby then return false end
  return meetsCreatureCount(entry, count)
end

-- Evaluator using caching and vBot semantics
local function evaluateEntry(entry, context, cache)
  -- Mana check
  if context.mana < entry.mana then return false end

  -- Cooldown check
  local cdMs = toCooldownMs(entry.cooldown)
  if context.settings.Cooldown then
    -- Categories 1, 4, 5 are spell-based; categories 2, 3 are rune-based
    if isSpellCategory(entry.category) then
      local state = getSpellState(getSpellKey(entry))
      if state and nowMs() < state.nextReadyAt then return false end
    else
      if not ready(combat_executor.runeCooldownKey(entry.itemId), cdMs) then return false end
    end
  end

  -- Target checks
  if not context.target then return false end
  local targetHp = context.targetHp
  local targetDist = context.targetDist

  -- Safety checks (context-wide, already computed once per tick)
  if context.blacklisted or context.killsBlocked then return false end

  -- PVP mode: disallow area runes in pvp situations
  if context.settings.pvpMode and entry.category == 2 and targetHp >= entry.minHp and targetHp <= entry.maxHp and context.target:canShoot() then
    return false
  end

  -- HP condition for attack entries
  if targetHp < entry.minHp or targetHp > entry.maxHp then return false end

  if type(entry.monsters) == "table" and cache.species[entry.monsters] == nil then
    cache.species[entry.monsters] = compileMonsterFilter(entry.monsters) or false
  end
  local filter = cache.species[entry.monsters]

  -- Category-specific checks
  if entry.category == 2 then
    -- Area rune: use pattern-based search
    local pat = getPattern(entry.patternCategory, entry.pattern, context.settings.PvpSafe)
    local pvpSafe = context.settings.PvpSafe
    local pKey = buildPatternKey(entry, pvpSafe)
    local data = cache.bestTileByPattern[pKey]
    if data == nil then
      cache.tileCenters = cache.tileCenters or shootableTileCenters(context.position)
      data = bestTileByPattern(cache.tileCenters, pat, entry.minHp, entry.maxHp, pvpSafe, filter)
      cache.bestTileByPattern[pKey] = data
    end
    local monsterAmount = data and data.amount or 0

    return attackMatches(entry, context, monsterAmount)
  end

  -- For targeted/empowerment/absolute entries
  if entry.category == 1 or entry.category == 3 or entry.category == 4 or entry.category == 5 then
    -- Special-case: Absolute category
    if entry.category == 5 then
      if entry.pattern == 8 then
        local current = player:getDirection()
        local bestCount, bestDirection = -1, nil
        local names = entry.monsters

        for direction = 0, 3 do
          if context.settings.Rotate or direction == current then
            local shape = sweepPatterns[direction]
            local key = cacheKeyForArea(2, "self", shape, entry.minHp, entry.maxHp, false, names)
            local count = cache.monstersInArea[key]
            if count == nil then
              count = countMonstersInArea(2, context.position, shape, entry.minHp, entry.maxHp, false,
                filter)
              cache.monstersInArea[key] = count
            end
            if meetsCreatureCount(entry, count) and (count > bestCount or (count == bestCount and direction == current)) then
              bestCount, bestDirection = count, direction
            end
          end
        end

        if bestDirection == nil then return false end
        local playersNearby = false
        if context.settings.PvpSafe then
          local players = SafeCall.getPlayers and SafeCall.getPlayers(2)
          if type(players) == "number" then
            playersNearby = players > 0
          else
            playersNearby = type(players) ~= "table" or next(players) ~= nil
          end
        end
        if not attackMatches(entry, context, bestCount, playersNearby, context.settings.PvpSafe) then return false end
        return true, bestDirection
      end

      -- For other absolute patterns, follow vBot behavior and use pattern shapes
      local pCat = entry.patternCategory
      local pattern = entry.pattern
      local anchorParam = (pattern == 2 or pattern == 6 or pattern == 7 or pattern > 9) and player or pos()
      local safe = context.settings.PvpSafe and spellPatterns[pCat][entry.pattern][2] or false
      local patternShape = spellPatterns[pCat][entry.pattern][1]
      local cacheKey = cacheKeyForArea(entry.category, anchorParam, patternShape, entry.minHp, entry.maxHp, safe, entry.monsters)
      local monsterAmount = cache.monstersInArea[cacheKey]
      if monsterAmount == nil then
        monsterAmount = countMonstersInArea(entry.category, anchorParam, patternShape, entry.minHp, entry.maxHp, safe, filter)
        cache.monstersInArea[cacheKey] = monsterAmount
      end

      return attackMatches(entry, context, monsterAmount)
    end

    -- Fallback for targeted/empowerment entries
    -- Anchor targeted/emp entries to the current target and respect numeric pattern as a radius
    local posArg = (entry.category == 1 or entry.category == 3) and context.target or nil
    local patternArg = (entry.category == 1 or entry.category == 3) and entry.pattern or nil
    local key = cacheKeyForArea(entry.category, posArg, patternArg, entry.minHp, entry.maxHp, false, entry.monsters)
    local monsterAmount = cache.monstersInArea[key]
    if monsterAmount == nil then
      monsterAmount = countMonstersInArea(entry.category, posArg, patternArg, entry.minHp, entry.maxHp, false, filter)
      cache.monstersInArea[key] = monsterAmount
    end

    -- For targeted categories, also ensure target is within configured range
    if entry.category == 1 or entry.category == 3 then
      if targetDist > entry.pattern then return false end
    end
    return attackMatches(entry, context, monsterAmount)
  end

  return true
end

local function executeAttack(entry, context)
  local deps = runeDependencies()
  deps.isSpellCategory = isSpellCategory
  deps.getSpellKey = getSpellKey
  deps.getSpellState = getSpellState
  deps.toCooldownMs = toCooldownMs
  deps.nowMs = nowMs
  deps.cast = cast
  deps.confirmSpellCast = confirmSpellCast
  deps.FAILED_CAST_BACKOFF = FAILED_CAST_BACKOFF
  deps.spellPatterns = spellPatterns
  deps.buildPatternKey = buildPatternKey
  deps.getBestTileByPattern = getBestTileByPattern
  return combat_executor.executeAttack(entry, context, deps)
end

function attackBotMain()
  -- Global guards (cannot attack at all)
  if not currentSettings or not currentSettings.enabled then
    pendingRotation = nil
    return
  end
  if not panel or not panel.entryList then return end
  local targetCreature = target()
  if not targetCreature then
    pendingRotation = nil
    return
  end
  if SafeCall.isInPz() then return end
  if pendingCast or isGlobalBackoffActive() then return end
  if BotCore and BotCore.Cooldown and BotCore.Cooldown.isAttackOnCooldown() then return end
  if modules.game_cooldown.isGroupCooldownIconActive(1) then return end
  if BotCore and BotCore.Priority and not BotCore.Priority.canAttack() then return end
  if currentSettings.Training and targetCreature:getName():lower():find("training") then return end

  local position = pos()
  if not position then return end

  local context = {
    target = targetCreature,
    position = position,
    targetHp = targetCreature:getHealthPercent(),
    targetDist = distanceFromPlayer(targetCreature:getPosition()),
    mana = manapercent(),
    settings = currentSettings,
    -- Pre-compute context-wide safety flags (avoids per-entry recalc)
    blacklisted = currentSettings.BlackListSafe and isBlackListedPlayerInRange(currentSettings.AntiRsRange),
    killsBlocked = currentSettings.Kills and killsToRs() <= currentSettings.KillsAmount,
    _attackCache = newAttackCache(),
  }

  -- Early-exit if context-wide safety blocks all attacks
  if context.blacklisted or context.killsBlocked then return end

  -- Resource availability cache (items/spells checked once per item/spell key)
  local availableItems = {}
  local canCastCaller = SafeCall.getCachedCaller("canCast")
  local entries = panel.entryList:getChildren()

  for _, child in ipairs(entries) do
    local entry = child.params
    if not entry or not entry.enabled then goto continue end

    -- Resource check (item in inventory / spell castable)
    local available = false
    if entry.itemId and entry.itemId > 100 then
      if availableItems[entry.itemId] == nil then
        availableItems[entry.itemId] = not currentSettings.Visible or not not SafeCall.findItem(entry.itemId)
      end
      available = availableItems[entry.itemId]
    else
      local spellKey = (entry.spell or ""):lower()
      local ok = true
      if canCastCaller then
        ok = canCastCaller(spellKey, not currentSettings.ignoreMana, not currentSettings.Cooldown)
      end
      if ok == nil then ok = true end
      available = ok
    end

    if not available then goto continue end

    -- Recheck the group cooldown after earlier dispatch attempts.
    if BotCore and BotCore.Cooldown and BotCore.Cooldown.isAttackOnCooldown() then break end
    if modules.game_cooldown.isGroupCooldownIconActive(1) then break end

    local valid, direction = evaluateEntry(entry, context, context._attackCache)
    if valid then
      if direction ~= nil and direction ~= player:getDirection() then
        local timestamp = nowMs()
        local pending = pendingRotation
        if not pending or pending.target ~= targetCreature or pending.entry ~= entry
            or pending.direction ~= direction or timestamp >= pending.deadline then
          if not turn or turn(direction) == false then goto continue end
          pendingRotation = {target = targetCreature, entry = entry, direction = direction,
            deadline = timestamp + ROTATION_TIMEOUT_MS}
        end
        return
      end
      pendingRotation = nil
      if executeAttack(entry, context) then return end
    end
    ::continue::
  end
end
