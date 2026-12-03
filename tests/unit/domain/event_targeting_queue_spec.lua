describe("EventTargeting creature queue", function()
  local env, tick, positionChanged, processed, warnings, inspected, enabled, playerPosition

  local function enqueue(id, options)
    options = options or {}
    env.EventBus.emit("monster:appear", {
      priority = options.priority,
      getPosition = function() return {x = playerPosition.x + 7, y = playerPosition.y, z = playerPosition.z} end,
      getId = function() return id end,
      isDead = function()
        inspected = inspected + 1
        return options.dead == true
      end,
    })
  end

  local function runTick()
    env.now = env.now + 100
    tick()
  end

  before_each(function()
    processed, warnings, inspected, enabled = {}, {}, 0, true
    playerPosition = {x = 100, y = 100, z = 7}
    local player = {getPosition = function() return playerPosition end}
    local noop = function() end
    env = setmetatable({
      now = 10000,
      warn = function(message) warnings[#warnings + 1] = message end,
      nExBot = {
        paths = {core = "/bot/nExBot/core"},
        Shared = {getClient = function() return {getLocalPlayer = function() return player end} end},
        target_pathfinding = {chebyshev = function(first, second) return math.abs(first.x - second.x) end},
      },
      g_resources = {readFileContents = function(path)
        assert.equals("/bot/nExBot/core/containers/queue.lua", path)
        local file = assert(io.open("core/containers/queue.lua", "r"))
        local contents = file:read("*a")
        file:close()
        return contents
      end},
      ClientService = {getAttackingCreature = function() return nil end},
      SafeCall = {},
      PathUtils = {},
      ChaseController = {},
      FloorItems = {},
      BotCore = {Creatures = {getNearby = function() return {} end}},
      TargetBot = {
        isOn = function() return enabled end,
        Creature = {getConfigs = function(creature) return {{priority = creature.priority}} end},
      },
      onPlayerPositionChange = function(callback) positionChanged = callback end,
      schedule = noop,
      macro = function(interval, callback)
        if interval == 100 then tick = callback end
      end,
    }, {__index = _G})
    assert(loadfile("core/event_bus.lua", "t", env))()
    assert(loadfile("targetbot/event_targeting.lua", "t", env))()
    env.EventTargeting.TargetAcquisition.processCreature = function(creature)
      processed[#processed + 1] = creature:getId()
    end
    env.EventTargeting.TargetAcquisition.processPending = noop
    env.EventTargeting.CombatCoordinator.checkCombatStatus = noop
  end)

  after_each(function()
    assert.same({}, warnings)
  end)

  it("drains more than 100 arrivals in FIFO order within each tick budget", function()
    local expected = {}
    for id = 1, 150 do
      enqueue(id)
      expected[id] = id
    end
    local budget = env.EventTargeting.CONSTANTS.MAX_PROCESS_PER_TICK
    for round = 1, math.ceil(#expected / budget) do
      runTick()
      assert.equals(math.min(#expected, round * budget), #processed)
    end
    assert.same(expected, processed)
  end)

  it("counts dead arrivals against the budget and keeps urgent arrivals immediate", function()
    local budget = env.EventTargeting.CONSTANTS.MAX_PROCESS_PER_TICK
    for id = 1, budget * 2 do enqueue(id, {dead = true}) end
    enqueue(100)
    enqueue(200, {priority = 1})
    assert.same({200}, processed)
    runTick()
    assert.equals(budget, inspected)
    runTick()
    assert.equals(budget * 2, inspected)
    assert.same({200}, processed)
    runTick()
    assert.same({200, 100}, processed)
  end)

  it("discards pending arrivals across disable, floor change and relogin", function()
    enqueue(1)
    enabled = false
    runTick()
    enabled = true
    runTick()
    assert.same({}, processed)

    enqueue(2)
    local oldPosition = playerPosition
    playerPosition = {x = 100, y = 100, z = 6}
    positionChanged(oldPosition, oldPosition)
    positionChanged(playerPosition, oldPosition)
    runTick()
    assert.same({}, processed)

    enqueue(3)
    env.EventBus.emit("player:health", 100, 100, 0, 100)
    runTick()
    assert.same({}, processed)

    enqueue(4)
    env.EventTargeting.clearState()

    enqueue(5)
    runTick()
    assert.same({5}, processed)
  end)
end)
