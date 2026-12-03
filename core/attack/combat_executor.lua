local M = {}

local function tryUse(deps, method, item, target, runeId)
  if not method then return nil end
  local finishObservation = deps.observeRuneDispatch and deps.observeRuneDispatch(runeId, target)
  local ok, result = pcall(method, item, target)
  local observed = finishObservation and finishObservation()
  if ok and result == false then return false end
  if observed then return true end
  if ok then return result == true or not finishObservation end
end

function M.useRuneOnTarget(runeId, target, deps)
  if not target then return false end

  local accepted = tryUse(deps, deps.useWith, runeId, target, runeId)
  if accepted ~= nil then return accepted end

  local game = deps.g_game
  accepted = tryUse(deps, game and game.useInventoryItemWith, runeId, target, runeId)
  if accepted ~= nil then return accepted end

  local rune = deps.SafeCall and deps.SafeCall.findItem and deps.SafeCall.findItem(runeId)
  if not rune then return false end

  local clientUse = deps.Client and deps.Client.useWith
  accepted = tryUse(deps, clientUse, rune, target, runeId)
  if accepted ~= nil then return accepted end
  return tryUse(deps, game and game.useWith, rune, target, runeId) == true
end

function M.runeCooldownKey(runeId)
  return tostring(runeId)
end

function M.dispatchRune(category, runeId, target, deps)
  if not M.useRuneOnTarget(runeId, target, deps) then return false end

  -- Legacy void APIs acknowledge local dispatch only.
  if deps.stamp then deps.stamp(M.runeCooldownKey(runeId)) end
  if deps.applyGlobalBackoff then deps.applyGlobalBackoff(deps.GLOBAL_CAST_BACKOFF or 250) end
  deps.recordAttackAction(category, runeId)
  return true
end

function M.attemptSpellCast(entry, context, deps)
  local spellKey = deps.getSpellKey(entry)
  if spellKey == "" then return false end

  local state = deps.getSpellState(spellKey)
  local cdMs = deps.toCooldownMs(entry.cooldown)

  if context.settings.Cooldown and state and deps.nowMs() < state.nextReadyAt then
    return false
  end

  local canCastCaller = deps.SafeCall.getCachedCaller("canCast")
  if canCastCaller then
    local ok = canCastCaller(spellKey, not context.settings.ignoreMana, not context.settings.Cooldown)
    if ok == false then return false end
  end

  if deps.cast(spellKey, math.max(cdMs, 100)) == false then return false end

  local globalBackoff = deps.GLOBAL_CAST_BACKOFF or 250
  local failedBackoff = deps.FAILED_CAST_BACKOFF or 350

  deps.confirmSpellCast(spellKey, function()
    if state then
      state.nextReadyAt = deps.nowMs() + cdMs
    end
    deps.applyGlobalBackoff(globalBackoff)
    deps.recordAttackAction(entry.category, entry.spell)
  end, function()
    if context.settings.Cooldown and state then
      state.nextReadyAt = math.max(state.nextReadyAt or 0, deps.nowMs() + failedBackoff)
    end
    deps.applyGlobalBackoff(failedBackoff)
  end)

  return true
end

function M.executeAttack(entry, context, deps)
  if deps.isSpellCategory(entry.category) then
    return M.attemptSpellCast(entry, context, deps)
  end

  if entry.category == 3 then
    return M.dispatchRune(entry.category, entry.itemId, context.target, deps)
  end
  if entry.category ~= 2 then return false end

  local cache = context._attackCache and context._attackCache.bestTileByPattern
  local data = cache and cache[deps.buildPatternKey(entry, context.settings.PvpSafe)]
  if data == nil then
    local patterns = deps.spellPatterns[entry.patternCategory]
    local shapes = patterns and patterns[entry.pattern]
    local pattern = shapes and shapes[context.settings.PvpSafe and 2 or 1]
    if not pattern then return false end
    data = deps.getBestTileByPattern(pattern, entry.minHp, entry.maxHp, context.settings.PvpSafe, entry.monsters)
  end
  if not data or not data.pos then return false end

  local client = deps.Client
  local tile = client and client.getTile and client.getTile(data.pos)
  if not tile or not tile:canShoot() or not tile:isWalkable() then return false end
  return M.dispatchRune(entry.category, entry.itemId, tile:getTopUseThing(), deps)
end

CombatExecutor = M
return M
