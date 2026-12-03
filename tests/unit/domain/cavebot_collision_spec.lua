describe("CaveBot first-step collision", function()
  local original
  local currentPosition
  local emitted
  local advances
  local cursor
  local canWalk
  local receivedCanWalkArgument
  local walkable
  local acceptsWalk
  local field
  local path

  before_each(function()
    original = {}
    for _, name in ipairs({ "CaveBot", "Directions", "East", "nExBot", "now", "onPlayerPositionChange",
      "PathUtils", "g_map", "player", "pos", "walk", "nExBotRuntime" }) do
      original[#original + 1] = { name, _G[name] }
    end

    currentPosition = { x = 100, y = 100, z = 7 }
    emitted, advances = 0, 0
    canWalk, walkable, acceptsWalk = true, true, true
    receivedCanWalkArgument = nil
    field, path = false, { 1 }
    cursor = nil
    _G.CaveBot = {}
    _G.Directions = { DIR_TO_OFFSET = { [1] = { x = 1, y = 0 } } }
    _G.East = 1
    _G.now = 1000
    _G.onPlayerPositionChange = function() end
    _G.pos = function() return currentPosition end
    _G.walk = function() emitted = emitted + 1 end
    _G.player = {
      isWalking = function() return false end,
      canWalk = function(_, argument)
        receivedCanWalkArgument = argument
        return canWalk
      end,
    }
    _G.PathUtils = {
      isFloorChangeTile = function() return false end,
      isFieldTile = function() return field end,
      isTileWalkable = function() return walkable end,
    }
    _G.nExBot = {
      clientName = "OpenTibiaBR",
      Shared = { getClient = function() end },
      PathStrategy = {
        resetDirectionState = function() end,
        isCursorValid = function() return cursor ~= nil end,
        getCursor = function() return cursor end,
        resetCursor = function() cursor = nil end,
        setCursor = function(path) cursor = { path = path, idx = 1 } end,
        findPath = function() return path end,
        smoothPath = function() end,
        smoothDirection = function(direction) return direction end,
        safeStepCount = function() return #path end,
        rawStepDuration = function() return 180 end,
        advanceCursor = function() advances = advances + 1 end,
        walkStep = function()
          emitted = emitted + 1
          return acceptsWalk
        end,
      },
    }

    dofile("cavebot/walking.lua")
  end)

  after_each(function()
    for _, entry in ipairs(original) do _G[entry[1]] = entry[2] end
  end)

  local function walkEast()
    return CaveBot.walkTo({ x = 101, y = 100, z = 7 }, 20, { precision = 0 })
  end

  it("does not walk when the client rejects movement", function()
    canWalk = false
    assert.is_false(walkEast())
    assert.equals(0, emitted)
  end)

  it("does not dispatch the first step of a path through a blocked tile", function()
    walkable = false
    assert.is_false(walkEast())
    assert.equals(0, emitted)
  end)

  it("does not advance the path cursor after dispatch rejects a step", function()
    acceptsWalk = false
    assert.is_false(walkEast())
    assert.equals(0, advances)
    assert.equals(1, emitted)
  end)

  it("dispatches only one checked step through consecutive fields", function()
    field, path = true, { 1, 1, 1 }
    assert.is_true(CaveBot.walkTo({ x = 103, y = 100, z = 7 }, 20, { precision = 0, ignoreFields = true }))
    assert.equals(1, emitted)
    assert.equals(1, advances)
  end)

  it("rejects an unchecked diagonal and follows the corridor detour from Rust", function()
    local offsets = Directions.DIR_TO_OFFSET
    offsets[2] = {x = 0, y = 1}
    offsets[5] = {x = 1, y = 1}
    path = {5}
    local rowReads = {}
    local function item(id)
      return { getId = function() return id end, isItem = function() return true end }
    end
    _G.g_map = {
      getMinimapColor = function(pos) return pos.y == 96 and pos.x == 98 and 210 or 0 end,
      getTile = function(pos)
        local row = pos.y == 96
        if row then rowReads[pos.x] = (rowReads[pos.x] or 0) + 1 end
        if row and pos.x == 96 then return nil end
        return {
          isWalkable = function(_, ignoreCreatures)
            assert.is_false(ignoreCreatures)
            return not (row and pos.x == 97) and not (pos.x == 101 and pos.y == 100)
          end,
          getGround = function()
            if row and pos.x == 99 then return item(414) end
            if row and pos.x == 101 then return item(1487) end
          end,
          getTopThing = function() if row and pos.x == 100 then return item(414) end end,
          getItems = function() return row and pos.x == 102 and {item(1487)} or {} end,
        }
      end,
    }
    dofile("utils/path_utils.lua")
    _G.nExBotRuntime = {decide = function(operation, map)
      assert.equals("corridor_path", operation)
      assert.equals(10, map.width)
      assert.equals("0000000111", map.tiles:sub(1, map.width))
      for x = 96, 105 do assert.equals(1, rowReads[x]) end
      assert.equals("0", map.tiles:sub(map.start + 2, map.start + 2))
      return {2, 1}
    end}
    nExBot.PathStrategy.walkStep = function(dir)
      assert.equals(2, dir)
      emitted = emitted + 1
      return true
    end
    assert.is_true(CaveBot.walkTo({x = 101, y = 101, z = 7}, 20, {precision = 0, corridor = true}))
    assert.equals(1, emitted)
    assert.equals(1, advances)
  end)

  it("rejects a newly visible floor transition before dispatching a cached corridor step", function()
    currentPosition = {x = 884, y = 1403, z = 6}
    local goal = {x = 886, y = 1403, z = 6}
    local nextTile = {x = 885, y = 1403, z = 6}
    local hazard = false
    local tile = {
      isWalkable = function() return true end, getGround = function() end,
      getTopThing = function() end, getItems = function() return {} end,
    }
    _G.g_map = {getTile = function(p)
      if p.x == nextTile.x and p.y == nextTile.y then
        tile.hasFloorChange = function() return hazard end
        return tile
      end
      return {isWalkable = tile.isWalkable, getGround = tile.getGround,
        getTopThing = tile.getTopThing, getItems = tile.getItems}
    end}
    local old = FloorItems
    _G.FloorItems = dofile("constants/floor_items.lua")
    dofile("utils/path_utils.lua")
    _G.FloorItems = old
    assert.is_false(PathUtils.isFloorChangeTile(nextTile))
    hazard = true
    cursor = {path = {1, 1}, idx = 1, dest = goal}
    assert.is_false(CaveBot.walkTo(goal, 20, {precision = 0, corridor = true}))
    assert.equals(0, emitted)
  end)

  it("walks an explicit stair one validated step at a time on the recorded floor", function()
    currentPosition = {x = 883, y = 1404, z = 7}
    local stair = {x = 884, y = 1404, z = 7}
    nExBot.PathStrategy.nativePathIsSafe = function(from, to, options)
      assert.same(currentPosition, from)
      assert.same(stair, to)
      assert.is_true(options.allowGoalFloorChange)
      assert.is_true(options.requireGoal)
      assert.is_true(options.ignoreNonPathable)
      return true, {1}
    end
    currentPosition.z = 6
    assert.is_false(CaveBot.walkTo(stair, 20, {precision = 0, allowFloorChange = true}))
    currentPosition.z = 7
    assert.is_true(CaveBot.walkTo(stair, 20, {precision = 0, allowFloorChange = true}))
    assert.equals(1, emitted)
  end)

  it("widens the Rust search after the smaller corridor does not contain a detour", function()
    path = nil
    PathUtils.getTile = function()
      return {isWalkable = function() return true end}
    end
    local widths = {}
    _G.nExBotRuntime = {decide = function(operation, map)
      assert.equals("corridor_path", operation)
      widths[#widths + 1] = map.width
      if #widths == 1 then return {} end
      return {1}
    end}
    assert.is_true(CaveBot.walkTo({x = 101, y = 100, z = 7}, 20, {precision = 0, corridor = true}))
    assert.same({10, 18}, widths)
    assert.equals(1, emitted)
  end)

  it("checks walking distance before accepting proximity to a waypoint behind a wall", function()
    nExBot.PathStrategy.nativePathIsSafe = function() return true, {2, 1, 0} end
    assert.is_false(CaveBot.isAtWaypoint(currentPosition, {x = 101, y = 100, z = 7}, 1))
  end)

  it("dispatches the segment selected by Rust without skipping native validation", function()
    path = { 1, 1, 1, 1 }
    local strategy = nExBot.PathStrategy
    local destination = { x = 103, y = 100, z = 7 }
    strategy.chunkDestination = function(_, _, _, steps)
      assert.equals(3, steps)
      return destination
    end
    strategy.nativePathIsSafe = function(_, target)
      assert.same(destination, target)
      return true
    end
    strategy.autoWalk = function(target)
      assert.same(destination, target)
      emitted = emitted + 1
      return true
    end
    _G.nExBotRuntime = { decide = function(operation, observation)
      assert.equals("movement_dispatch", operation)
      assert.same({ safe_steps = 4, field_ahead = false, allow_segment = true }, observation)
      return 3
    end }

    assert.is_true(CaveBot.walkTo({ x = 104, y = 100, z = 7 }, 20, { precision = 0 }))
    assert.equals(1, emitted)
    assert.equals(1, advances)
  end)

  it("rejects a Rust segment crossing a checked field", function()
    field, path = true, { 1, 1, 1 }
    _G.nExBotRuntime = { decide = function() return 3 end }
    assert.is_false(CaveBot.walkTo({ x = 103, y = 100, z = 7 }, 20, { precision = 0, ignoreFields = true }))
    assert.equals(0, emitted)
    assert.equals(0, advances)
  end)

  it("dispatches an allowed step", function()
    assert.is_true(walkEast())
    assert.equals(1, emitted)
    assert.equals(1, advances)
  end)

  it("calls the client-specific movement API without bypassing locks", function()
    assert.is_true(walkEast())
    assert.is_false(receivedCanWalkArgument)

    nExBot.clientName = "OTCv8"
    assert.is_true(walkEast())
    assert.equals(1, receivedCanWalkArgument)
  end)
end)

describe("PathStrategy recovery flags", function()
  it("recomputes flags when a retry changes the collision options", function()
    local oldDirections, oldBot, oldMap, oldFindPath = Directions, nExBot, g_map, findPath
    local strategy
    local flagsUsed = {}
    _G.Directions, _G.nExBot, _G.findPath = {}, {}, nil
    _G.g_map = {
      findPath = function(_, _, _, flags)
        flagsUsed[#flagsUsed + 1] = flags
      end,
    }
    strategy = dofile("utils/path_strategy.lua")

    local options = { ignoreCreatures = false }
    local start, goal = { x = 100, y = 100, z = 7 }, { x = 105, y = 100, z = 7 }
    strategy.findPath(start, goal, options)
    options.ignoreCreatures = true
    strategy.findPath(start, goal, options)
    _G.Directions, _G.nExBot, _G.g_map, _G.findPath = oldDirections, oldBot, oldMap, oldFindPath

    assert.same({ 0, 16 }, flagsUsed)
  end)
end)
