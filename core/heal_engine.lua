--[[
  Heal Engine v2.0 - Safety-Critical Healing System
  
  This is the core healing decision engine for HealBot and FriendHealer.
  CRITICAL MODULE: Player death can occur if this fails!
  
  Design Principles:
    - SRP: Single responsibility for each function
    - DRY: No duplicate logic, shared utilities
    - KISS: Simple, readable, predictable logic
    - SOLID: Open for extension, closed for modification
    - Safety-First: Player self-healing ALWAYS has priority
  
  Cooldown Integration:
    - Uses BotCore.Cooldown as single source of truth
    - Shares exhaustion state with FriendHealer
    - Falls back to local tracking if BotCore unavailable
  
  v2.0 Changes:
    - Fixed spell eligibility logic (mana cost was not checked!)
    - Fixed HP threshold comparison bugs
    - Added emergency fallback healing
    - Unified cooldown management with BotCore
    - Reduced event debounce for faster reaction
    - Added detailed logging for debugging
]]

-- MODULE INITIALIZATION

HealEngine = HealEngine or {}

local conditionChecker = BotCore and BotCore.Condition or require("core.bot_core.conditions")

-- PRIVATE STATE (Encapsulated)

-- Local cooldown tracking (shared across sessions)
local cooldowns = {}

-- Feature toggles (controlled by HealBot UI)
local options = {
  selfSpells = false,
  potions = false,
  friendHeals = false,
}

-- Spell/Potion lists (populated by HealBot)
local selfSpells = {}
local selfPotions = {}

-- Friend healing spells (default config, ordered by priority)
local friendSpells = {
  { name = "exura gran sio", key = "exura gran sio", hp = 50, mpCost = 140, cd = 1100, prio = 1 },
  { name = "exura tio sio",  key = "exura tio sio",  hp = 65, mpCost = 120, cd = 1100, prio = 2 },
  { name = "exura sio",      key = "exura sio",      hp = 80, mpCost = 100, cd = 1100, prio = 3 },
}

-- LOGGING

local VERBOSE = (type(nExBotVerbose) == "boolean" and nExBotVerbose) or false

local function logDebug(msg)
  if VERBOSE then warn("[HealEngine] " .. msg) end
end

local function logWarn(msg)
  warn("[HealEngine] " .. msg)
end

-- TIME UTILITIES (DRY via Shared)

local nowMs = nExBot.Shared.nowMs

-- COOLDOWN MANAGEMENT (Unified with BotCore.Cooldown)
-- Local cooldown tracking is kept as fallback; primary path delegates to BotCore.Cooldown

-- Check individual action cooldown
local function ready(key, cd)
  if not key then return true end
  local last = cooldowns[key]
  if last and nowMs() - last < (cd or 1000) then return false end
  return true
end

-- Mark action as used
local function stamp(key)
  if key then
    cooldowns[key] = nowMs()
  end
end

-- Healing group readiness (delegates to BotCore.Cooldown)
local function healingGroupReady()
  if BotCore and BotCore.Cooldown and BotCore.Cooldown.isHealingOnCooldown then
    local cooldown = BotCore.Cooldown
    return not cooldown.isHealingOnCooldown()
      and not (cooldown.isHealingExhausted and cooldown.isHealingExhausted())
  end
  if modules and modules.game_cooldown and modules.game_cooldown.isGroupCooldownIconActive then
    return not modules.game_cooldown.isGroupCooldownIconActive(2)
  end
  return true
end

-- Potion readiness (delegates to BotCore.Cooldown)
local function potionReady()
  if BotCore and BotCore.Cooldown and BotCore.Cooldown.canUsePotion then
    return BotCore.Cooldown.canUsePotion()
  end
  if nExBot and nExBot.isUsingPotion then return false end
  if modules and modules.game_cooldown and modules.game_cooldown.isGroupCooldownIconActive then
    return not modules.game_cooldown.isGroupCooldownIconActive(6)
  end
  return true
end

-- Mark healing action used (notify BotCore.Cooldown for FriendHealer sync)
local function markHealingUsed(cd)
  if BotCore and BotCore.Cooldown and BotCore.Cooldown.markHealingUsed then
    BotCore.Cooldown.markHealingUsed(cd or 1100)
  end
end

-- Mark potion used
local function markPotionUsed()
  if BotCore and BotCore.Cooldown and BotCore.Cooldown.markPotionUsed then
    BotCore.Cooldown.markPotionUsed()
  end
end

-- STAT ACCESSORS (delegate to BotCore.Stats)

local function getHpPercent()
  if BotCore and BotCore.Stats and BotCore.Stats.getHpPercent then
    return BotCore.Stats.getHpPercent()
  end
  if hppercent then return hppercent() or 0 end
  if player and player.getHealthPercent then return player:getHealthPercent() or 0 end
  return 100
end

local function getMpPercent()
  if BotCore and BotCore.Stats and BotCore.Stats.getMpPercent then
    return BotCore.Stats.getMpPercent()
  end
  if manapercent then return manapercent() or 0 end
  if player and player.getManaPercent then return player:getManaPercent() or 0 end
  return 100
end

local function getCurrentMana()
  if BotCore and BotCore.Stats and BotCore.Stats.getMp then
    return BotCore.Stats.getMp()
  end
  if mana then return mana() or 0 end
  if player and player.getMana then return player:getMana() or 0 end
  return 0
end

local function getInPz()
  if isInPz then return isInPz() end
  return false
end

local function canUseItem()
  return potionReady()
end

-- LIST MANAGEMENT

local function sortByPrio(list)
  if not list or #list <= 1 then return end
  table.sort(list, function(a, b)
    return (a.prio or 999) < (b.prio or 999)
  end)
end
sortByPrio(friendSpells)

-- PUBLIC API: Configuration

-- Configure feature usage; accepts partial table {selfSpells?, potions?, friendHeals?}
function HealEngine.configure(opts)
  if not opts then return end
  if opts.selfSpells ~= nil then options.selfSpells = opts.selfSpells end
  if opts.potions ~= nil then options.potions = opts.potions end
  if opts.friendHeals ~= nil then options.friendHeals = opts.friendHeals end
  logDebug(string.format("configure: selfSpells=%s potions=%s friendHeals=%s",
    tostring(options.selfSpells), tostring(options.potions), tostring(options.friendHeals)))
end

-- Set custom spell list (from HealBot configuration)
function HealEngine.setCustomSpells(spellList)
  if spellList and type(spellList) == "table" then
    local normalized = {}
    for i, s in ipairs(spellList) do
      if s and s.name then
        table.insert(normalized, {
          name = s.name,
          key = (s.key or s.name):lower(),
          hp = s.hp,
          mp = s.mp,
          op = s.op or s.sign or "<",
          mana = s.mana or s.cost or s.mpCost or 0,
          condition = s.condition,
          cd = s.cd or 1100,
          prio = s.prio or i
        })
      end
    end
    selfSpells = normalized
    sortByPrio(selfSpells)
    logDebug(string.format("setCustomSpells: loaded %d spells", #selfSpells))
  end
  -- Clear pending flag
  HealEngine._pendingSpells = nil
end

-- Set custom potion list (from HealBot configuration)  
function HealEngine.setCustomPotions(potionList)
  if potionList and type(potionList) == "table" then
    local normalized = {}
    for i, p in ipairs(potionList) do
      if p then
        table.insert(normalized, {
          id = p.id,
          name = p.name,
          condition = p.condition,
          hp = p.hp,
          mp = p.mp,
          key = p.key or (p.id and tostring(p.id)) or ("potion_" .. i),
          cd = p.cd or 1000,
          prio = p.prio or i
        })
      end
    end
    selfPotions = normalized
    sortByPrio(selfPotions)
    logDebug(string.format("setCustomPotions: loaded %d potions", #selfPotions))
  end
  -- Clear pending flag
  HealEngine._pendingPotions = nil
end

-- Debug helper: attempt to use a potion by id (returns true on success)
function HealEngine.setFriendHealingEnabled(flag)
  options.friendHeals = not not flag
end

-- Public status for debugging: returns current toggles and counts
-- Get loaded spells for debugging
-- Get loaded potions for debugging
local function potionAction(pot, potionType)
  -- Get the actual potion name - prefer pot.name, then try to look up by ID
  local potionName = pot.name
  if not potionName and pot.id then
    -- Try to get item name from game data
    if g_things and g_things.getThingType then
      local thing = g_things.getThingType(pot.id, ThingCategoryItem)
      if thing then
        if thing.getName then
          local name = thing:getName()
          if name and name ~= "" then potionName = name:lower() end
        elseif thing.getMarketData then
          local marketData = thing:getMarketData()
          if marketData and marketData.name and marketData.name ~= "" then
            potionName = marketData.name:lower()
          end
        end
      end
    end
  end
  potionName = potionName or ("potion #" .. (pot.id or 0))
  return {kind = "potion", id = pot.id, key = pot.key, cd = pot.cd, name = potionName, potionType = potionType}
end

local function spellAction(spell)
  return {kind = "spell", name = spell.name, key = spell.key, cd = spell.cd, mana = spell.mana or 0}
end

local function matches(entry, stats, potion)
  local trigger = entry.condition
  if trigger then
    return conditionChecker.check(trigger.origin, trigger.sign, trigger.value, stats)
  end

  local sign = potion and "<" or entry.op
  return conditionChecker.check("HP%", sign, entry.hp, stats)
    or ((potion or not entry.hp) and conditionChecker.check("MP%", sign, entry.mp, stats))
end

local function potionType(entry, stats)
  if entry.condition then
    local origin = entry.condition.origin
    return (origin == "MP" or origin == "MP%") and "mana" or "heal"
  end
  return conditionChecker.check("HP%", "<", entry.hp, stats) and "heal" or "mana"
end

local function eligible(spell, entry, groupReady)
  return groupReady and ready(entry.key, entry.cd)
    and (not spell or (entry.name ~= "" and not (getSpellCoolDown and getSpellCoolDown(entry.key))))
end

local function planSelfWithRust(stats, inPz, spellsReady, potionsReady)
  if not nExBotRuntime or not nExBotRuntime.decide then return false end

  local rows = {}
  local function collect(entries, spell, groupReady)
    for _, entry in ipairs(entries) do
      rows[#rows + 1] = {
        hp = entry.hp, mp = entry.mp, condition = entry.condition,
        above = spell and (entry.op == ">" or entry.op == ">="),
        potion = not spell, cost = entry.mana or 0, ready = not not eligible(spell, entry, groupReady)
      }
    end
  end

  if spellsReady then collect(selfSpells, true, true) end
  local spellCount = #rows
  if potionsReady then collect(selfPotions, false, true) end
  if #rows == 0 then return true end

  local selected = nExBotRuntime.decide("self_heal", {
    hp = stats.hpPercent, mp = stats.mpPercent, mana = stats.mp, in_pz = inPz,
    health = stats.hp, burst = stats.burst, rules = rows
  })
  if selected == 0 then return true end
  if not rows[selected] then return false end
  if selected <= spellCount then return true, spellAction(selfSpells[selected]) end

  local potion = selfPotions[selected - spellCount]
  return true, potionAction(potion, potionType(potion, stats))
end

function HealEngine.planSelf(snap)
  local hp = snap.hp or getHpPercent()
  if hp <= 0 then return end

  if HealEngine._pendingSpells then HealEngine.setCustomSpells(HealEngine._pendingSpells) end
  if HealEngine._pendingPotions then HealEngine.setCustomPotions(HealEngine._pendingPotions) end

  local inPz = snap.inPz
  if inPz == nil then inPz = getInPz() end
  local botStats = BotCore and BotCore.Stats
  local stats = {
    hpPercent = hp, mpPercent = snap.mp or getMpPercent(),
    mp = snap.currentMana or getCurrentMana(),
    hp = snap.currentHealth or (player and player.getHealth and player:getHealth())
      or (botStats and botStats.getHp and botStats.getHp()),
    burst = snap.burst or (botStats and botStats.getBurst and botStats.getBurst())
      or (burstDamageValue and burstDamageValue()),
  }
  local spellsReady = options.selfSpells and #selfSpells > 0 and healingGroupReady()
  local potionsReady = options.potions and #selfPotions > 0 and (not inPz or hp <= 30) and canUseItem()
  local decided, action = planSelfWithRust(stats, inPz, spellsReady, potionsReady)
  if decided then return action end

  if spellsReady then
    for _, spell in ipairs(selfSpells) do
      if stats.mp >= spell.mana and matches(spell, stats) and eligible(true, spell, true) then
        return spellAction(spell)
      end
    end
  end
  if potionsReady then
    for _, potion in ipairs(selfPotions) do
      if matches(potion, stats, true) and eligible(false, potion, true) then
        return potionAction(potion, potionType(potion, stats))
      end
    end
  end
end

-- Batch evaluate all spells for an ally and return the best action
function HealEngine.evaluateAlly(ally, allyHp, spellList)
  if not ally or not allyHp then return nil end
  local list = spellList or friendSpells
  if #list == 0 then return nil end

  local currentMana = getCurrentMana()
  local bestAction = nil
  local bestPrio = 999

  for _, spell in ipairs(list) do
    local hpThreshold = spell.hp or 0
    if allyHp <= hpThreshold then
      local mpCost = spell.mpCost or spell.mana or spell.mp or 0
      if currentMana >= mpCost and healingGroupReady() and ready(spell.key, spell.cd or 1100) then
        local prio = spell.prio or 999
        if prio < bestPrio then
          bestPrio = prio
          bestAction = spell
        end
      end
    end
  end

  if bestAction then
    local targetName = ally.getName and ally:getName() or ally.name or "target"
    return {
      kind = "spell",
      name = string.format('%s "%s"', bestAction.name, targetName),
      spell = bestAction.name,
      key = bestAction.key,
      cd = bestAction.cd or 1100,
      mana = bestAction.mpCost or bestAction.mana or 0,
      targetName = targetName,
      targetHp = allyHp
    }
  end

  return nil
end

-- Set friend healing spells (allows customization from UI)
function HealEngine.setFriendSpells(spellList)
  if spellList and type(spellList) == "table" and #spellList > 0 then
    friendSpells = {}
    for i, s in ipairs(spellList) do
      if s and s.name then
        table.insert(friendSpells, {
          name = s.name,
          key = s.key or s.name:lower():gsub(" ", "_"),
          hp = s.hp or 80,
          mpCost = s.mpCost or s.mana or 100,
          cd = s.cd or 1100,
          prio = s.prio or i
        })
      end
    end
    sortByPrio(friendSpells)
    logDebug(string.format("setFriendSpells: loaded %d friend spells", #friendSpells))
  end
end

function HealEngine.execute(action)
  if not action then return false end
  
  if action.kind == "spell" then
    if type(action.name) ~= "string" or action.name == "" then
      logWarn("execute: action.name is not a valid string: " .. tostring(action.name))
      return false
    end
    -- Cast the spell (prefer cast() for proper cooldown integration, fallback to say())
    local cdMs = action.cd or 1100
    if type(cast) == "function" then
      if cast(action.name, cdMs) == false then return false end
    elseif type(say) == "function" then
      say(action.name)
    else
      logWarn("execute: neither cast() nor say() available!")
      return false
    end
    
    -- Mark cooldowns
    stamp(action.key)
    markHealingUsed(action.cd or 1100)
    
    -- Track for analytics
    if HuntAnalytics and HuntAnalytics.trackHealSpell then
      HuntAnalytics.trackHealSpell(action.name, action.mana or 0)
    end
    
    logDebug(string.format("execute: cast spell '%s'", action.name))
    return true
    
  elseif action.kind == "potion" then
    -- Use the potion (simplified like vBot for better OTCv8 compatibility)
    if useWith and player then
      if useWith(action.id, player) == false then return false end
      -- Mark cooldowns
      stamp(action.key)
      markPotionUsed()
      
      -- Track for analytics
      if HuntAnalytics and HuntAnalytics.trackPotion then
        local potionType = action.potionType or "other"
        HuntAnalytics.trackPotion(action.name or "potion", potionType)
      end
      
      logDebug(string.format("execute: used potion '%s' (id=%d)", action.name or "?", action.id))
      return true
    else
      logWarn("execute: useWith or player not available for potion")
      return false
    end
  end
  
  return false
end

local function comparisonFrame(snap, action)
  local rows, selected = {}, nil
  if #selfSpells + #selfPotions > 24 or snap.hp < 0 or snap.hp > 100
      or snap.mp < 0 or snap.mp > 100 or snap.currentMana < 0 or snap.currentMana > 4294967295 then return end
  local function add(entry, available, kind)
    local trigger = entry.condition
    if trigger and (trigger.sign == "=" or (trigger.origin ~= "HP%" and trigger.origin ~= "MP%")) then return false end
    local threshold = trigger and trigger.value or entry.hp or entry.mp
    if type(threshold) ~= "number" or threshold < 0 or threshold > 100 or threshold % 1 ~= 0 then return false end
    local cost = entry.mana or 0
    if type(cost) ~= "number" or cost < 0 or cost > 4294967295 or cost % 1 ~= 0 then return false end
    rows[#rows + 1] = {
      mana_cost = cost, threshold = threshold, mana_trigger = trigger and trigger.origin == "MP%" or (not trigger and not entry.hp),
      above = (trigger and trigger.sign or entry.op) == ">" or entry.op == ">=", ready = available and ready(entry.key, entry.cd)
        and not (kind == "spell" and getSpellCoolDown and getSpellCoolDown(entry.key)) or false,
    }
    if not selected and action and action.kind == kind and action.key == entry.key then selected = #rows end
    return true
  end
  if options.selfSpells then
    local available = healingGroupReady()
    for _, entry in ipairs(selfSpells) do
      if not add(entry, available, "spell") then return end
    end
  end
  if options.potions then
    local available = (not snap.inPz or snap.hp <= 30) and canUseItem()
    for _, entry in ipairs(selfPotions) do
      if not add(entry, available, "potion") then return end
    end
  end
  if #rows == 0 then return end
  return { type = "heal_comparison", hp = math.floor(snap.hp * 100 + 0.5),
    mp = math.floor(snap.mp * 100 + 0.5), mana = snap.currentMana, rules = rows, selected = selected }
end

-- Event-driven fast-heal watcher: listen to player health/mana changes
-- CRITICAL: This provides instant reaction to damage for player safety!
do
  local function handleSnapshot(hp, health, currentMana, mpPercent)
    local measure = RustBridge and RustBridge.measureHeal and RustBridge.measureHeal()
    local started = measure and g_clock.realMillis()
    hp = hp or getHpPercent()
    if hp <= 0 then return end
    local snap = {
      hp = hp, mp = mpPercent or (manapercent and manapercent()) or getMpPercent(),
      currentHealth = health, currentMana = currentMana or (mana and mana()) or getCurrentMana(), inPz = getInPz(),
    }
    local action = HealEngine.planSelf(snap)
    local sample = RustBridge and RustBridge.sampleHeal and RustBridge.sampleHeal()
    local frame = sample and comparisonFrame(snap, action)
    local sent = action and HealEngine.execute(action)
    if started and sent then RustBridge.healDispatch(math.max(0, g_clock.realMillis() - started), action) end
    if frame then RustBridge.observeHeal(frame) end

  end

  if EventBus and onHealthChange then
    EventBus.on("player:health", function(health, maxHealth, oldHealth)
      if maxHealth > 0 and oldHealth and health < oldHealth then
        handleSnapshot(health * 100 / maxHealth, health)
      end
    end)
  elseif onPlayerHealthChange then
    onPlayerHealthChange(handleSnapshot)
  end

  if EventBus then
    EventBus.on("player:mana", function(mp, maxMp, oldMp)
      if oldMp and mp < oldMp then handleSnapshot(nil, nil, mp, maxMp and maxMp > 0 and mp * 100 / maxMp) end
    end)
  elseif onPlayerManaChange then
    onPlayerManaChange(function() handleSnapshot() end)
  end
end

logDebug("HealEngine v2.0 loaded - Safety-critical healing system")

return HealEngine

