describe("CaveBot recovery path proofs", function()
  local env, actions, playerPos, checked, focused, reachable

  before_each(function()
    actions, checked, focused, reachable = {}, {}, nil, nil
    playerPos = {x = 100, y = 100, z = 7}
    local list = {
      getChildren = function() return actions end,
      getFocusedChild = function() return focused end,
      focusChild = function(_, child) focused = child end,
    }
    local panel = {listPanel = {list = list}, showEditor = {}, showConfig = {},
      getParent = function() return nil end}
    env = setmetatable({
      CaveBot = {Extensions = {}},
      UI = {createWidget = function() return panel end},
      Config = {setup = function() return {} end},
      macro = function() return {} end,
      now = 10000, BotConfigName = "test",
      player = {getPosition = function() return playerPos end},
      nExBot = {PathStrategy = {nativePathIsSafe = function(_, waypoint, options)
        assert.is_true(options.requireGoal)
        checked[#checked + 1] = waypoint.x
        return waypoint.x == reachable
      end}},
      regexMatch = function(text)
        return {{text, text:match(":(%d+),(%d+),(%d+)")}}
      end,
      Directions = {chebyshevDistance = function(from, to)
        return math.max(math.abs(from.x - to.x), math.abs(from.y - to.y))
      end},
    }, {__index = _G})
    assert(loadfile("utils/waypoint_navigator.lua", "t", env))()
    env.WaypointNavigator.getNextWaypoint = function() return nil end
    assert(loadfile("cavebot/cavebot.lua", "t", env))()
  end)

  local function addWaypoint(x, z)
    actions[#actions + 1] = {
      action = "goto",
      getText = function() return ("goto:%d,100,%d"):format(x, z or 7) end,
    }
  end

  it("only executes the stair waypoint on its recorded floor", function()
    addWaypoint(101)
    env.onTextMessage = function() end
    env.nExBot.Shared = {getClient = function() end, getClientVersion = function() return 1200 end}
    env.CaveBot.isFloorChangeTile = function() return true end
    env.FloorItems = assert(loadfile("constants/floor_items.lua", "t", env))()
    env.CaveBot.getMaxGotoDistance = function() return 20 end
    env.CaveBot.isAtWaypoint = function() return false end
    env.player.isWalking = function() return false end
    env.CaveBot.Config = {get = function() return false end}
    env.CaveBot.walkTo = function() error("unexpected stair step") end
    env.regexMatch = function() return {{"", "101", "100", "7"}} end
    assert(loadfile("cavebot/actions.lua", "t", env))()
    local gotoAction = env.CaveBot.Actions["goto"].callback
    playerPos.z = 6
    local result, skip = gotoAction("101,100,7", 0)
    assert.is_false(result)
    assert.is_true(skip)
    playerPos.z = 7
    env.nExBotRuntime = {decide = function(operation, observation)
      assert.equals("floor_waypoint", operation)
      assert.same({player_z = 7, waypoint_z = 7}, observation)
      return true
    end}
    local authorized
    env.CaveBot.walkTo = function(_, _, params) authorized = params.allowFloorChange end
    gotoAction("101,100,7", 0)
    assert.is_true(authorized)
  end)

  it("rejects all six blocked waypoints and checks the sixth in the next batch", function()
    for x = 101, 106 do addWaypoint(x) end
    addWaypoint(100, 8)

    assert.is_false(env.CaveBot.requestWaypointRecovery())
    assert.same({101, 102, 103, 104, 105}, checked)
    assert.is_nil(focused)

    env.now = env.now + 1500
    assert.is_false(env.CaveBot.requestWaypointRecovery())
    assert.same({101, 102, 103, 104, 105, 106}, checked)

    reachable = 106
    env.now = env.now + 1500
    assert.is_false(env.CaveBot.requestWaypointRecovery())
    env.now = env.now + 1500
    assert.is_true(env.CaveBot.requestWaypointRecovery())
    assert.same(actions[6], focused)
  end)

  it("accepts the current tile and rejects an unproved geometric route suggestion", function()
    addWaypoint(101)
    addWaypoint(100)
    env.WaypointNavigator.getNextWaypoint = function() return 1 end

    assert.is_true(env.CaveBot.requestWaypointRecovery())
    assert.same({101}, checked)
    assert.same(actions[2], focused)
  end)
end)

describe("recovery path validation", function()
  it("requires arrival and accepts a floor change only at the requested waypoint", function()
    local path = {1}
    local env = setmetatable({
      Directions = {DIR_TO_OFFSET = {[1] = {x = 1, y = 0}}},
      nExBot = {},
      findPath = function() return path end,
      PathUtils = {
        isTileWalkable = function() return true end,
        isFloorChangeTile = function(position) return position.x == 102 end,
      },
    }, {__index = _G})
    assert(loadfile("utils/path_strategy.lua", "t", env))()
    local strategy = env.nExBot.PathStrategy
    local from = {x = 100, y = 100, z = 7}
    local goal = {x = 102, y = 100, z = 7}

    assert.is_false(strategy.nativePathIsSafe(from, goal, {requireGoal = true, allowGoalFloorChange = true}))
    path = {1, 1}
    assert.is_false(strategy.nativePathIsSafe(from, goal, {requireGoal = true}))
    assert.is_true(strategy.nativePathIsSafe(from, goal, {requireGoal = true, allowGoalFloorChange = true}))
    path = {1, 1, 1}
    assert.is_false(strategy.nativePathIsSafe(from, goal, {requireGoal = true, allowGoalFloorChange = true}))
  end)
end)
