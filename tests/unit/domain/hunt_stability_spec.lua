describe("Hunt stability", function()
  it("loads OpenTibiaBR ACL when the executor discards script return values", function()
    local messages = {}
    local env = {
      assert = assert, ipairs = ipairs, pairs = pairs, pcall = pcall,
      setmetatable = setmetatable, string = string, table = table,
      tonumber = tonumber, tostring = tostring, type = type,
      nExBot = {},
      g_resources = {fileExists = function() return true end},
      g_game = {isOnline = function() return true end},
      warn = function(message) messages[#messages + 1] = message end,
      print = function() end,
    }
    env.dofile = function(path)
      assert(loadfile(path:sub(2), "t", env))()
    end

    env.dofile("/core/acl/init.lua")
    env.dofile("/core/client_service.lua")

    assert.is_true(env.ClientService.isOpenTibiaBR())
    assert.equals("OpenTibiaBR", env.nExBot.acl.getClientName())
    assert.is_true(env.ClientService.isOnline())
    assert.same({}, messages)
  end)

  it("uses the current inventory slot when the inventory widget is replaced", function()
    local rendered
    local label = {setText = function(_, text) rendered = text end}
    local slot
    local updates = {}
    local quiver = {getItems = function() return {{getCount = function() return 17 end}} end}
    local env = setmetatable({
      modules = {game_inventory = {getSlot5 = function() return slot end}},
      g_game = {getClientVersion = function() return 1300 end},
      getRight = function() return {getId = function() return 1 end, isContainer = function() return true end} end,
      getContainerByItem = function() return quiver end,
      onInventoryChange = function(callback) updates[#updates + 1] = callback end,
      onContainerOpen = function() end,
      onContainerClose = function() end,
      onAddItem = function() end,
      onRemoveItem = function() end,
      onContainerUpdateItem = function() end,
    }, {__index = _G})
    assert(loadfile("core/quiver_label.lua", "t", env))()
    assert.is_nil(rendered)

    slot = {getChildById = function(_, id)
      assert.equals("count", id)
      return label
    end}
    updates[1](nil, 5)
    assert.equals(17, rendered)
  end)

  it("uses the fork minimap getter and preserves the native left-click handler", function()
    local widget, buttonSeen = {}, nil
    widget.onMouseRelease = function(_, _, button) buttonSeen = button; return true end
    local env = setmetatable({
      modules = {game_minimap = {getMiniMapUi = function() return widget end}},
      warn = function(message) error(message) end,
    }, {__index = _G})

    assert(loadfile("cavebot/minimap.lua", "t", env))()
    assert(loadfile("cavebot/minimap.lua", "t", env))()

    assert.is_true(widget:onMouseRelease({}, 1))
    assert.equals(1, buttonSeen)
  end)

  it("tracks valid supplies and consolidates a burst into one UI refresh", function()
    local file = assert(io.open("core/analyzer.lua", "r"))
    local analyzer = file:read("*a")
    file:close()

    local callbacks, scheduled, warnings = {}, {}, {}
    local refreshes = 0
    local env = setmetatable({
      usedItems = {},
      useData = {},
      onTextMessage = function(callback) callbacks[#callbacks + 1] = callback end,
      print = function(message) warnings[#warnings + 1] = message end,
      schedule = function(_, callback) scheduled[#scheduled + 1] = callback end,
      refreshWaste = function() refreshes = refreshes + 1 end,
    }, {__index = _G})
    assert(loadfile("core/items.lua", "t", env))()
    local refresh = assert(analyzer:match("(local wasteRefreshPending.-)%-%- loot analyzer"))
    local parser = assert(analyzer:match("(%-%- waste\nlocal lackOfData.-)function bottingStats"))
    assert(load(refresh .. parser, nil, "t", env))()
    local supplyText = callbacks[1]

    supplyText(0, "Using one of my potions.")
    supplyText(0, "Using one of 10 unknown potions...")
    supplyText(0, "Using one of 9 unknown potions...")
    supplyText(0, "Using one of 10 brown mushrooms...")
    supplyText(0, "Using one of 9 brown mushrooms...")
    supplyText(0, "Using one of 10 brown mushrooms...")
    supplyText(0, "Using one of 9 brown mushrooms...")

    assert.equals(1, #warnings)
    assert.equals(2, env.usedItems[3725].count)
    assert.equals(1, #scheduled)
    scheduled[1]()
    assert.equals(1, refreshes)
  end)
end)
