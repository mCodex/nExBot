describe("Rust bridge", function()
  local state, env, position
  local clientToken = string.rep("a", 64)
  local serverProof = string.rep("b", 64)

  before_each(function()
    state = { sent = {}, pending = {}, logs = {}, closed = false }
    position = { x = 100, y = 100, z = 7 }
    local player = { getPosition = function() return position end }

    env = setmetatable({
      print = function(message) table.insert(state.logs, message) end,
      configDir = "/bot/rust-probe",
      g_resources = {
        fileExists = function() return true end,
        readFileContents = function()
          return "19140\n" .. clientToken .. "\n" .. serverProof .. "\n"
        end,
      },
      g_game = {
        getLocalPlayer = function() return player end,
        isOnline = function() return true end,
      },
      g_map = {
        findPath = function(_, _, budget, flags)
          assert.equals(16, budget)
          assert.equals(0, flags)
          return { 1 }, 0
        end,
      },
      HTTP = {
        WebSocket = function(url, handlers)
          assert.equals("ws://127.0.0.1:19140/", url)
          state.handlers = handlers
          return {
            id = 1,
            send = function(frame) table.insert(state.sent, frame) end,
            close = function() state.closed = true end,
          }
        end,
      },
      json = { decode = function() return state.serverFrame end },
      _websockets = {},
      g_clock = { millis = function() return state.clock or 0 end },
      UI = { Label = function() error("the bridge must only report status in the console") end },
      onPlayerPositionChange = function(callback) state.move = callback end,
      onCreaturePositionChange = function(callback) state.creatureMove = callback end,
      schedule = function(_, callback) table.insert(state.pending, callback) end,
    }, { __index = _G })
  end)

  local function loadProfile()
    assert(loadfile("bridge/_Loader.lua", "t", env))()
  end

  it("loads the normal bot controls and the diagnostic bridge from the default profile", function()
    local loaded = {}
    env.modules = { game_bot = { contentsPanel = { config = {
      getCurrentOption = function() return { text = "nExBot" } end,
    } } } }
    env.g_resources.listDirectoryFiles = function() return {} end
    env.warn = function() end
    env.info = function() end
    env.setDefaultTab = function(tab) state.tab = tab end
    env.dofile = function(path)
      loaded[path] = (loaded[path] or 0) + 1
    end
    assert(loadfile("_Loader.lua", "t", env))()
    assert.equals(1, loaded["/core/main.lua"])
    assert.equals(1, loaded["/core/cavebot.lua"])
    assert.equals(1, loaded["/core/cavebot_control_panel.lua"])
    assert.equals("Main", state.tab)
    assert.equals(1, loaded["bridge/_Loader.lua"])
  end)

  local function start()
    loadProfile()
    state.handlers.onOpen()
  end

  local function receive(frame)
    state.serverFrame = frame
    state.handlers.onMessage("{}")
  end

  it("negotiates optional advice and discards unmatched, expired and offline replies", function()
    env.modules = {game_bot = {}}
    env.g_clock.realMillis = function() return state.clock or 0 end
    local selected
    local observation = {candidates = {{id = 1, score = 8}, {id = 2, score = 1}}}
    local callback = function(id) selected = id end
    start()
    local bot = env.modules.game_bot
    assert.is_false(bot.autonomyRustAvailable())
    receive({type = "ready", protocol = 1, proof = serverProof, autonomy_advice = true})
    assert.is_true(bot.autonomyRustAvailable())
    assert.is_true(bot.requestAutonomyRustAdvice("regroup", observation, callback))
    local healSelected, skillSelected
    assert.is_false(bot.autonomyRustAvailable("regroup"))
    assert.is_true(bot.requestAutonomyRustAdvice("heal", observation, function(id) healSelected = id end))
    assert.is_true(bot.requestAutonomyRustAdvice("skills", observation, function(id) skillSelected = id end))
    assert.is_false(bot.requestAutonomyRustAdvice("skills", observation, callback))
    receive({type = "autonomy_suggestion", observation = 4, selected = 1})
    receive({type = "autonomy_suggestion", observation = 3, selected = 2})
    assert.equals(1, skillSelected)
    assert.equals(2, healSelected)
    assert.same({type = "autonomy_advice", sequence = 2, candidates = {{1, 8}, {2, 1}}}, state.sent[3])
    receive({type = "autonomy_suggestion", observation = 3, selected = 2})
    assert.is_nil(selected)
    receive({type = "autonomy_suggestion", observation = 2, selected = 2})
    assert.equals(2, selected)

    selected, state.clock = nil, 350
    assert.is_true(bot.requestAutonomyRustAdvice("heal", observation, callback))
    state.clock = 700
    receive({type = "autonomy_suggestion", observation = 5, selected = 1})
    assert.is_nil(selected)
    env.storage = {rustAutonomyAssist = false}
    assert.is_false(bot.requestAutonomyRustAdvice("heal", observation, callback))
    state.handlers.onClose()
    assert.is_false(bot.autonomyRustAvailable())
  end)

  it("shows the authenticated worker version below the bot version and clears it on disconnect", function()
    local labels = {}
    local readFileContents = env.g_resources.readFileContents
    local installedVersion = "5.0.0-alpha.1\n"
    env.g_resources.readFileContents = function(path)
      if path == env.configDir .. "/rust-worker-version" then return installedVersion end
      return readFileContents(path)
    end
    env.nExBot = {version = "5.0.0"}
    env.UI = {
      Label = function(text)
        local label = {
          text = text,
          setText = function(self, value) self.text = value end,
          setTooltip = function(self, value) self.tooltip = value end,
        }
        labels[#labels + 1] = label
        return label
      end,
      Button = function() end,
      Separator = function() end,
    }
    assert(loadfile("core/main.lua", "t", env))()
    assert.equals("nExBot v5.0.0", labels[1].text)
    assert.equals("Rust worker v5.0.0-alpha.1", labels[2].text)
    assert.matches("not connected", labels[2].tooltip)
    start()
    receive({type = "ready", protocol = 1, proof = serverProof, worker_version = "5.1.2-beta.3"})
    assert.equals("Rust worker v5.1.2-beta.3", labels[2].text)
    state.handlers.onClose()
    assert.equals("Rust worker v5.0.0-alpha.1", labels[2].text)
    table.remove(state.pending, 1)()
    state.handlers.onOpen()
    receive({type = "ready", protocol = 1, proof = serverProof})
    assert.equals("Rust worker version unknown", labels[2].text)
    installedVersion = "invalid version\n"
    state.handlers.onClose()
    assert.equals("Rust worker offline", labels[2].text)
  end)

  it("reports local heal dispatch and the matching player's spell echo separately", function()
    env.storage = {rustHealTiming = true}
    env.player = {getName = function() return "Healer" end}
    env.g_clock.realMillis = function() return state.clock end
    env.onTalk = function(callback) state.talk = callback end
    start()
    receive({type = "ready", protocol = 1, proof = serverProof, heal_timing = true})
    state.clock = 100
    env.RustBridge.healDispatch(2, {kind = "spell", name = "Exura"})
    state.clock = 280
    state.talk("Else", 1, 1, "exura")
    state.talk("Healer", 1, 1, "exura")
    state.talk("Healer", 1, 1, "exura")
    for _, callback in ipairs(state.pending) do callback() end
    assert.equals(4, #state.sent)
    assert.equals(2, state.sent[3].elapsed_ms)
    assert.equals(180, state.sent[4].elapsed_ms)
    assert.is_true(state.sent[4].echo)
  end)

  it("connects when the engine starts after the bot without reloading the profile", function()
    local available = false
    env.g_resources.fileExists = function(path)
      if path == env.configDir .. "/rust-service-session" then return false end
      assert.equals(env.configDir .. "/rust-session", path)
      return available
    end
    loadProfile()
    assert.is_nil(state.handlers)
    for _ = 1, 3 do
      assert.equals(1, #state.pending)
      table.remove(state.pending, 1)()
    end
    assert.same({ "[nExBot] Rust bridge v5.0.0-alpha.1 - waiting for the local Rust engine" }, state.logs)
    available = true
    table.remove(state.pending, 1)()
    assert.equals(0, #state.pending)
    state.handlers.onOpen()
    receive({ type = "ready", protocol = 1, proof = serverProof })
    assert.equals("snapshot", state.sent[2].type)
  end)

  it("reauthenticates after a disconnect and ignores callbacks from the old socket", function()
    start()
    receive({ type = "ready", protocol = 1, proof = serverProof })
    local old = state.handlers
    old.onClose()
    table.remove(state.pending, 1)()
    state.handlers.onOpen()
    old.onClose()
    receive({ type = "ready", protocol = 1, proof = serverProof })
    assert.equals("snapshot", state.sent[4].type)
    assert.equals(1, state.sent[4].sequence)
    assert.equals(0, #state.pending)
  end)

  it("authenticates before emitting snapshots and reports native query results", function()
    start()
    assert.equals("hello", state.sent[1].type)
    assert.equals(clientToken, state.sent[1].token)
    assert.equals(1, #state.sent)
    assert.same({ "[nExBot] Rust bridge v5.0.0-alpha.1 - connecting" }, state.logs)

    receive({ type = "ready", protocol = 1, proof = serverProof })
    assert.equals("[nExBot] Rust bridge v5.0.0-alpha.1 - connected and authenticated (diagnostic mode)", state.logs[2])
    assert.equals("snapshot", state.sent[2].type)
    assert.equals(1, state.sent[2].sequence)

    receive({
      type = "probe", id = 1, origin = position,
      destination = { x = 101, y = 100, z = 7 },
    })
    state.pending[1]()
    assert.same({ type = "ack", sequence = 2, id = 1, path_result = 0 }, state.sent[3])

    state.move({ x = 101, y = 100, z = 7 })
    assert.equals("move", state.sent[4].type)
  end)

  it("closes on bad proof and rejects a stale command without reading the map", function()
    start()
    receive({ type = "ready", protocol = 1, proof = clientToken })
    assert.is_true(state.closed)
    assert.equals(1, #state.sent)
    assert.equals("[nExBot] Rust bridge v5.0.0-alpha.1 - authentication failed", state.logs[2])

    state.sent = {}
    table.remove(state.pending, 1)()
    state.handlers.onOpen()
    receive({ type = "ready", protocol = 1, proof = serverProof })
    receive({
      type = "probe", id = 1, origin = position,
      destination = { x = 101, y = 100, z = 7 },
    })
    position = { x = 101, y = 100, z = 7 }
    state.pending[1]()
    assert.same({ type = "ack", sequence = 2, id = 1 }, state.sent[3])
  end)
  it("collects negotiated loot reports only after opt-in", function()
    env.EventBus = { on = function(event, callback)
      if event == "loot:received" then state.loot = callback end
    end }
    env.storage = {}
    start()
    receive({type = "ready", protocol = 1, proof = serverProof, loot_analytics = true})
    state.loot("Dragon", "nothing")
    assert.equals(2, #state.sent)
    env.storage.rustLootAnalytics = true
    state.loot(" Dragon ", " Nothing ")
    assert.same({type = "loot_report", sequence = 2, monster = "dragon", nonempty = false}, state.sent[3])
    state.loot("Dragon", "12 gold coins")
    assert.same({type = "loot_report", sequence = 3, monster = "dragon", nonempty = true}, state.sent[4])
    local totals = {reports = 2, nonempty = 1}
    receive({type = "loot_summary", total = totals, monster = "dragon", monster_total = totals})
    assert.same({total = totals, byMonster = {dragon = totals}}, env.RustBridge.lootStats)
  end)

  it("compares shadow targets and rejects a reply after a candidate moves", function()
    start()
    receive({ type = "ready", protocol = 1, proof = serverProof, target_shadow = true, creature_moves = false })
    local candidates = {
      { id = 10, position = { x = 101, y = 100, z = 7 }, priority = 1200, hp = 40, cost = 2, sight = true },
    }
    env.RustBridge.targetShadow(candidates, 10, 10)
    assert.equals("target_shadow", state.sent[3].type)
    state.clock = 15
    receive({ type = "target_comparison", observation = 2, selected = 10, suggested = 10 })
    assert.same({ samples = 1, matches = 1, stale = 0, lastRoundTripMs = 15 }, env.RustBridge.targetStats)

    state.clock = 201
    env.RustBridge.targetShadow(candidates, 10, 10)
    local creature = { getId = function() return 10 end }
    state.creatureMove(creature, { x = 102, y = 100, z = 7 })
    assert.equals(0, #state.pending)
    receive({ type = "target_comparison", observation = 3, selected = 10, suggested = 10 })
    assert.same({ samples = 1, matches = 1, stale = 1, lastRoundTripMs = 15 }, env.RustBridge.targetStats)
  end)

  it("uses Rust ranking only for a fresh, identical, opt-in snapshot", function()
    env.storage = {rustTargetRanking = true}
    start()
    receive({type = "ready", protocol = 1, proof = serverProof, target_shadow = true, creature_moves = false})
    local first = {id = 10, position = {x = 101, y = 100, z = 7}, priority = 1200, hp = 40, cost = 2, sight = true}
    local second = {id = 11, position = {x = 100, y = 101, z = 7}, priority = 1200, hp = 40, cost = 1, sight = true}
    env.RustBridge.targetShadow({first, second}, 10, 10)
    state.clock = 15
    receive({type = "target_comparison", observation = 2, selected = 10, suggested = 11})
    assert.equals(11, env.RustBridge.rankedTarget({second, first}, 10))
    assert.is_nil(env.RustBridge.rankedTarget({second, first}, 11))
    assert.is_nil(env.RustBridge.rankedTarget({second}, 10))
    env.storage.rustTargetRanking = false
    assert.is_nil(env.RustBridge.rankedTarget({second, first}, 10))
    env.storage.rustTargetRanking = true
    assert.is_nil(env.RustBridge.rankedTarget({
      {id = 11, position = second.position, priority = 1200, hp = 39, cost = 1, sight = true},
      first,
    }, 10))
    state.clock = 200
    assert.is_nil(env.RustBridge.rankedTarget({second, first}, 10))
    state.clock = 201
    env.RustBridge.targetShadow({first, second}, 10, 10)
    receive({type = "target_comparison", observation = 3, selected = 10, suggested = 11})
    assert.equals(11, env.RustBridge.rankedTarget({first, second}, 10))
    state.creatureMove({getId = function() return 11 end}, first.position)
    assert.is_nil(env.RustBridge.rankedTarget({first, second}, 10))
    assert.equals(0, #state.pending)
  end)

  it("samples native firing positions at most once per second", function()
    start()
    receive({ type = "ready", protocol = 1, proof = serverProof, target_shadow = true })
    assert.is_true(env.RustBridge.beginFiringSample())
    assert.is_false(env.RustBridge.beginFiringSample())
    local target = { x = 102, y = 100, z = 7 }
    env.RustBridge.firingShadow(target, 1, 4, position, { { position, 0 } })
    assert.equals("firing_shadow", state.sent[3].type)
    receive({ type = "firing_comparison", observation = 2, matches = true })
    assert.same({ samples = 1, matches = 1 }, env.RustBridge.firingStats)
    state.clock = 1000
    assert.is_true(env.RustBridge.beginFiringSample())
  end)

  it("coalesces creature movement and discards scheduled data after disconnect", function()
    start()
    receive({ type = "ready", protocol = 1, proof = serverProof })
    local creature = { getId = function() return 10 end }
    state.creatureMove(creature, { x = 105, y = 100, z = 7 })
    state.creatureMove(creature, { x = 106, y = 100, z = 7 })
    assert.equals(1, #state.pending)
    state.pending[1]()
    assert.same({
      type = "creature_move", sequence = 2, id = 10, position = { x = 106, y = 100, z = 7 },
    }, state.sent[3])

    state.creatureMove(creature, { x = 107, y = 100, z = 7 })
    state.handlers.onClose()
    state.pending[2]()
    assert.equals(3, #state.sent)
  end)
  it("skips unused creature movement and renegotiates it after reconnect", function()
    start()
    receive({type = "ready", protocol = 1, proof = serverProof, creature_moves = false})
    local creature = {getId = function() return 10 end}
    state.creatureMove(creature, position)
    assert.equals(0, #state.pending)
    state.move(position)
    assert.equals(2, state.sent[3].sequence)
    state.handlers.onClose()
    table.remove(state.pending, 1)()
    state.handlers.onOpen()
    receive({type = "ready", protocol = 1, proof = serverProof})
    state.creatureMove(creature, position)
    table.remove(state.pending, 1)()
    assert.equals("creature_move", state.sent[6].type)
    assert.equals(2, state.sent[6].sequence)
  end)
  it("keeps the newest move for each creature within the same batch", function()
    start()
    receive({ type = "ready", protocol = 1, proof = serverProof })
    local first = { getId = function() return 10 end }
    local second = { getId = function() return 11 end }
    state.creatureMove(first, { x = 101, y = 100, z = 7 })
    state.creatureMove(second, { x = 104, y = 100, z = 7 })
    state.creatureMove(first, { x = 102, y = 100, z = 7 })
    assert.equals(1, #state.pending)
    state.pending[1]()
    local byId = { [state.sent[3].id] = state.sent[3].position.x, [state.sent[4].id] = state.sent[4].position.x }
    assert.same({ [10] = 102, [11] = 104 }, byId)
  end)

  it("queries a bounded route and reports changes to the watched tile", function()
    local blocked = false
    local nextTile = { x = 101, y = 100, z = 7 }
    local tile = {
      getPosition = function() return nextTile end,
      isWalkable = function(_, ignoreCreatures) return ignoreCreatures or not blocked end,
    }
    env.g_map.findPath = function(_, _, budget, flags)
      assert.equals(512, budget)
      assert.equals(0, flags)
      return { 1, 1 }, 0
    end
    env.g_map.getTile = function() return tile end
    env.onAddThing = function(callback) state.changed = callback end
    env.onRemoveThing = env.onAddThing

    start()
    receive({ type = "ready", protocol = 1, proof = serverProof, creature_moves = false })
    receive({ type = "route_probe", id = 1, origin = position, destination = { x = 102, y = 100, z = 7 } })
    state.pending[1]()
    assert.same({ type = "route_ack", sequence = 2, id = 1, directions = { 1, 1 } }, state.sent[3])

    receive({ type = "watch_tile", position = nextTile })
    state.pending[2]()
    assert.same({ type = "tile", sequence = 3, position = nextTile, walkable = true, ignore_creatures = true }, state.sent[4])
    state.changed(tile)
    state.pending[3]()
    assert.equals(4, #state.sent)
    blocked = true
    state.creatureMove({getId = function() return 10 end}, nextTile)
    state.pending[4]()
    assert.equals(4, #state.pending)
    assert.same({ type = "tile", sequence = 4, position = nextTile, walkable = false, ignore_creatures = true }, state.sent[5])
  end)
  it("sends nearby CaveBot goals once when shadow diagnostics are enabled", function()
    env.storage = { rustCaveShadow = true }
    start()
    receive({ type = "ready", protocol = 1, proof = serverProof, cave_shadow = true })
    env.RustBridge.caveGoal({ x = 200, y = 100, z = 7 })
    local goal = { x = 102, y = 101, z = 7 }
    env.RustBridge.caveGoal(goal)
    env.RustBridge.caveGoal(goal)
    env.storage.rustCaveShadow = false
    env.RustBridge.caveGoal({ x = 103, y = 101, z = 7 })
    assert.same({ type = "route_goal", sequence = 2, position = goal }, state.sent[3])
    assert.same({ type = "route_goal", sequence = 3 }, state.sent[4])
    assert.equals(4, #state.sent)
  end)
end)
