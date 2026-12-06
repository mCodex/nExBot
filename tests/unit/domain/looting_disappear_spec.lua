describe("Looting on disappearance", function()
  it("scores only overlapping configs for nearby corpses and honors the winning config", function()
    local position = {x = 100, y = 100, z = 7}
    local selected, disappear, delayed
    local lookups, scores, queued = 0, 0, 0
    local env = setmetatable({
      now = 1000,
      player = {getPosition = function() return position end},
      TargetBot = {isOn = function() return true end, EatFood = {isEnabled = function() return true end}, Creature = {
        getConfigs = function(c)
          lookups = lookups + 1
          return c.configs
        end,
        calculateParams = function(c, path, configs)
          scores = scores + 1
          assert.same({}, path)
          assert.are.equal(c.configs, configs)
          return {config = selected}
        end,
      }},
      nExBot = {Shared = {getClient = function() end}},
      SafeCall = {isInPz = function() return false end},
      onTextMessage = function() end,
      onContainerOpen = function() end,
      onCreatureDisappear = function(cb) disappear = cb end,
      schedule = function(_, cb) queued = queued + 1; delayed = cb end,
    }, {__index = _G})
    assert(loadfile("targetbot/looting.lua", "t", env))()
    local yes, no = {}, {dontLoot = true}
    local corpsePos = {x = 106, y = 100, z = 8}
    local creature = {
      isMonster = function() return true end,
      getPosition = function() return corpsePos end,
      getName = function() return "Hydra" end,
      configs = {yes},
    }
    disappear(creature)
    corpsePos.x, corpsePos.z = 107, 7
    disappear(creature)
    assert.equals(0, lookups)
    corpsePos.x = 106
    for _, configs in ipairs({{}, {no}, {yes}}) do
      creature.configs = configs
      disappear(creature)
    end
    assert.equals(3, lookups)
    assert.equals(0, scores)
    assert.equals(1, queued)
    creature.configs = {no, yes}
    for _, winner in ipairs({no, yes}) do
      selected = winner
      disappear(creature)
    end
    assert.equals(2, scores)
    assert.equals(2, queued)
    local marked, paths = 0, 0
    local corpse = {
      isContainer = function() return true end,
      getId = function() return 123 end,
      setMarked = function() marked = marked + 1 end,
    }
    env.g_map = {getTile = function() return {getTopUseThing = function() return corpse end} end}
    env.findPath = function() paths = paths + 1; return {} end
    position.z = 8
    delayed()
    assert.equals(0, paths)
    position.z = 7
    delayed()
    assert.equals(1, marked)
    assert.equals("Hydra", env.TargetBot.Looting.list[1].creature)
    position = nil
    disappear(creature)
    assert.equals(5, lookups)
  end)
end)
