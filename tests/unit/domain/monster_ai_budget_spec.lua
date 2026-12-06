describe("MonsterAI update budget", function()
  local ai, inspected, ids, tracked
  before_each(function()
    local creatures = {}
    for id = 1, 100 do creatures[id] = {id = id} end
    inspected, ids, tracked = 0, 0, {}
    ai = {
      _helpers = {
        isValidAliveMonster = function(creature)
          inspected = inspected + 1
          return creature.id ~= 2
        end,
        safeGetId = function(creature) ids = ids + 1; return creature.id end,
      },
      Tracker = {update = function(creature) tracked[#tracked + 1] = creature.id end},
    }
    local noop = function() end
    local env = setmetatable({
      MonsterAI = ai, now = 1000, nExBot = {Shared = {}}, macro = noop, schedule = noop,
      player = {getPosition = function() return {x = 100, y = 100, z = 7} end},
      BotCore = {Creatures = {getNearby = function() return creatures end}},
    }, {__index = _G})
    assert(loadfile("targetbot/monster_ai.lua", "t", env))()
    ai.RealTime = nil
  end)

  it("stops inspecting spectators after ten valid updates with the default policy", function()
    ai.updateAll()
    assert.same({1,3,4,5,6,7,8,9,10,11}, tracked)
    assert.equals(11, inspected)
    assert.equals(0, ids)
    assert.equals(1000, ai.lastUpdate)
  end)

  it("reports every eligible spectator to an adaptation policy including after its limit", function()
    local calls = 0
    ai.VolumeAdaptation = {
      getParams = function() return {maxTrackedPerCycle = 2} end,
      shouldProcessMonster = function(id) calls = calls + 1; return id % 3 == 0 end,
      metrics = {adaptationsSaved = 3},
    }
    ai.updateAll()
    assert.same({3,6}, tracked)
    assert.equals(99, calls)
    assert.equals(100, ai.VolumeAdaptation.metrics.adaptationsSaved)
  end)
end)
