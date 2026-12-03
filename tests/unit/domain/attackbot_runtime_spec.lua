local function loadAttackBot(settings, api)
  local function widget()
    local children = {}
    return setmetatable({}, { __index = function(self, key)
      if key == "getChildren" then return function() return children end end
      if key == "destroyChildren" then return function() children = {} end end
      if key == "append" then return function(_, child) children[#children + 1] = child end end
      if (type(key) == "string" and key:match("^set[A-Z]")) or key == "hide" then return function() end end
      local child = widget()
      self[key] = child
      return child
    end })
  end

  local env = setmetatable({
    AttackBot = {},
    AttackBotConfig = { AttackBot = { settings }, currentBotProfile = 1 },
    CombatExecutor = require("core.attack.combat_executor"),
    SafeCall = {
      getCachedCaller = function() end,
      isInPz = function() return false end,
      getPlayers = function() return api.players end,
      findItem = function() return api.inventory end,
    },
    UI = {
      createWidget = function(_, parent)
        local child = widget()
        if parent then parent:append(child) end
        return child
      end,
      createWindow = widget,
    },
    nExBot = { Shared = {
      getClient = function()
        if not api.area then return end
        return { getTile = function()
          api.tiles = api.tiles + 1
          return {
            canShoot = function() return true end,
            isWalkable = function() return true end,
            getTopUseThing = function() return "tile" end,
          }
        end }
      end,
      getClientVersion = function() return 1200 end,
    } },
    nExBotConfigSave = function() end,
    dofile = function() end,
    voc = function() return 1 end,
    setDefaultTab = function() end,
    getCharacterProfile = function() end,
    setCharacterProfile = function() end,
    onTalk = function(fn) api.talk = fn end,
    schedule = function() end,
    macro = function() end,
    modules = { game_cooldown = { isGroupCooldownIconActive = function() return false end } },
    BotCore = { Analytics = { recordAttack = function(_, id) api.recorded[#api.recorded + 1] = id end } },
    ClientHelper = { nowMs = function() return api.now end },
    g_game = {},
    pos = function() return { x = 1, y = 1, z = 7 } end,
    player = { getDirection = function() return api.direction end, getName = function() return "Player" end },
    turn = function(direction) api.turns[#api.turns + 1] = direction end,
    useWith = function(id, target)
      api.uses[#api.uses + 1] = id
      if api.emitUse then api.useObservation(nil, id, target) end
      return api.accepts
    end,
    cast = function(spell) api.casts[#api.casts + 1] = spell end,
    manapercent = function() return 100 end,
    distanceFromPlayer = function() return 1 end,
    getSpectators = function(_, pattern)
      if api.area then return api.monsters end
      if type(pattern) == "number" then return { api.monsters[1] } end
      if pattern and pattern:match("^%s*111") then return { api.monsters[1] } end
      if pattern and pattern:match("^%s*001") then return { api.monsters[2] } end
      return {}
    end,
  }, { __index = _G })
  env.target = function() return api.monsters[1] end
  -- Prevent unrelated mocked globals from other spec files leaking into the bot.
  env.EventBus, env.onUseWith = false, false
  if api.observeUse then
    env.EventBus = { on = function(event, fn)
      if event == "item:useWith" then api.useObservation = fn end
    end }
    env.onUseWith = function() end
  end
  env.UnifiedTick = false
  env.nExBotRuntime = false

  local path = "core/AttackBot.lua"
  local chunk = setfenv and setfenv(assert(loadfile(path)), env) or assert(loadfile(path, "t", env))
  chunk()
  return env.attackBotMain
end

local function monster(name)
  return {
    getName = function() return name end,
    getPosition = function() return { x = 1, y = 1, z = 7 } end,
    getHealthPercent = function() return 100 end,
    isMonster = function() return true end,
    getType = function() return 1 end,
  }
end

local function rule(category, id, count, names)
  return {
    enabled = true, category = category, patternCategory = category == 5 and 4 or category == 2 and 2 or 3,
    pattern = category == 5 and 8 or category == 2 and 1 or 2,
    itemId = (category == 2 or category == 3) and id or 0, spell = category == 5 and id or "",
    cooldown = 1, mana = 0, minHp = 0, maxHp = 100, count = count, orMore = true, monsters = names or true,
  }
end

describe("AttackBot runtime", function()
  local api
  before_each(function()
    api = { now = 1000, direction = 0, players = 0, uses = {}, turns = {}, casts = {}, recorded = {},
      monsters = { monster("Hydra"), monster("Medusa") } }
  end)

  it("credits an accepted void rune dispatch and suppresses retries in the cooldown window", function()
    local tick = loadAttackBot({ enabled = true, Cooldown = true, attackTable = { rule(3, 3160, 1) } }, api)
    tick()
    api.now = 1600
    tick()
    assert.same({3160}, api.uses)
    assert.same({3160}, api.recorded)
  end)

  it("does not credit a refusal and can retry when the client becomes available", function()
    api.accepts = false
    local tick = loadAttackBot({ enabled = true, Cooldown = true, attackTable = { rule(3, 3160, 1) } }, api)
    tick()
    assert.same({}, api.recorded)
    api.now, api.accepts = 1100, true
    tick()
    assert.same({3160, 3160}, api.uses)
    assert.same({3160}, api.recorded)
  end)

  it("requires the local use event when a void API supports dispatch observation", function()
    api.observeUse = true
    local tick = loadAttackBot({ enabled = true, Cooldown = true, attackTable = { rule(3, 3160, 1) } }, api)
    tick()
    assert.same({}, api.recorded)
    api.emitUse = true
    tick()
    assert.same({3160}, api.recorded)
  end)

  it("uses the inventory visibility rule before attempting a rune", function()
    local tick = loadAttackBot({ enabled = true, Visible = true, attackTable = { rule(3, 3160, 1) } }, api)
    tick()
    assert.same({}, api.uses)
    api.inventory = {}
    tick()
    assert.same({3160}, api.uses)
  end)

  it("shares shootable tile discovery across rules and reopens only the winning tile", function()
    api.area, api.tiles = true, 0
    local tick = loadAttackBot({ enabled = true, attackTable = {
      rule(2, 3160, 2, {"hydra"}),
      rule(2, 3161, 1, {"medusa"}),
    } }, api)
    tick()
    assert.same({3161}, api.uses)
    assert.equals(50, api.tiles)
  end)

  it("waits for the direction chosen by this species filter and rechecks PvP before casting", function()
    local tick = loadAttackBot({ enabled = true, Rotate = true, PvpSafe = true, attackTable = {
      rule(5, "exori hydra", 2, {"hydra"}),
      rule(5, "exori medusa", 1, {"medusa"}),
    } }, api)
    tick()
    tick()
    assert.same({1}, api.turns)
    assert.same({}, api.casts)

    api.direction, api.players = 1, 1
    tick()
    assert.same({}, api.casts)
    api.players = 0
    tick()
    assert.same({"exori medusa"}, api.casts)
    assert.same({}, api.recorded)
    api.talk("Player", nil, nil, "exori medusa")
    assert.same({"exori medusa"}, api.recorded)
  end)

  it("evaluates the actual facing when auto-rotate is disabled", function()
    local tick = loadAttackBot({ enabled = true, Rotate = false, attackTable = {
      rule(5, "exori medusa", 1, {"medusa"}),
    } }, api)
    tick()
    assert.same({}, api.turns)
    assert.same({}, api.casts)

    api.direction = 1
    tick()
    assert.same({"exori medusa"}, api.casts)
  end)

end)
