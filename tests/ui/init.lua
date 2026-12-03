-- From tests/ui, launch the OTClient binary with NEXBOT_CLIENT_ROOT pointing
-- to its source tree and --user-dir pointing to a temporary profile directory.
local client = assert(os.getenv("NEXBOT_CLIENT_ROOT"), "Set NEXBOT_CLIENT_ROOT")
local bot = g_resources.getWorkDir() .. "../../"
g_app.setCompactName("nexbot-ui-test")
for _, path in ipairs({client, client .. "/data", client .. "/modules", client .. "/mods", bot}) do
  assert(g_resources.addSearchPath(path, true), path)
end
g_resources.setupUserWriteDir("nexbot-ui-test/")
g_configs.loadSettings("/config.otml")
g_modules.discoverModules()
for _, module in ipairs({"corelib", "gamelib", "client_styles"}) do
  g_modules.ensureModuleLoaded(module)
end
tr = function(text) return text end
for _, file in ipairs({"basic", "panels", "config", "icons", "container"}) do
  assert(g_ui.importStyle("/game_bot/ui/" .. file .. ".otui"))
end
local controls = "/core/controls.otui"
assert(g_ui.importStyle(controls))
for _, directory in ipairs({"/core", "/cavebot", "/targetbot"}) do
  for _, file in ipairs(g_resources.listDirectoryFiles(directory, true, false)) do
    if file:match("%.otui$") and file ~= controls then assert(g_ui.importStyle(file), file) end
  end
end
g_window.resize({width = 900, height = 650})
g_window.show()
scheduleEvent(function()
  local ok, err = xpcall(function()
    dofile("/tests/ui/native_layout.lua")(g_ui.getRootWidget())
    if os.getenv("NEXBOT_TEST_NATIVE_RUNTIME") == "1" then
      assert(type(nexbotDecide) == "function", "native Rust binding is required")
      dofile("/bridge/native_runtime.lua")
      local decide = assert(nExBotRuntime).decide
      local heal = {
        hp = 49, mp = 90, mana = 200, in_pz = false,
        rules = {{hp = 50, above = false, potion = false, cost = 100, ready = true}},
      }
      assert(decide("self_heal", heal) == 1)
      local absoluteHeal = {
        hp = 40, health = 800, mp = 90, mana = 200, in_pz = false,
        rules = {{condition = {origin = "HP", sign = "=", value = 800},
          above = false, potion = false, cost = 100, ready = true}},
      }
      assert(decide("self_heal", absoluteHeal) == 1)
      absoluteHeal.health = 799
      assert(decide("self_heal", absoluteHeal) == 0)
      assert(decide("floor_waypoint", {player_z = 6, waypoint_z = 7}) == false)
      assert(decide("floor_waypoint", {player_z = 7, waypoint_z = 7}) == true)
      assert(decide("movement_dispatch", {
        safe_steps = 5, field_ahead = false, allow_segment = true,
      }) == 5)
      assert(decide("npc_conversation", {count = 3, interval_ms = 150}).delays[3] == 300)
      assert(decide("reopen_page", {page = 0, capacity = 8, size = 10, visited = {0}}).page == 8)
      assert(decide("reopen_page", {page = 0, capacity = 8, size = 10,
        continuation_visited = false, first_visited = true}).page == 8)
      assert(decide("reopen_page", {page = 8, capacity = 8, size = 10,
        continuation_visited = false, first_visited = true}).page == nil)
      local position = {x = 100, y = 100, z = 7}
      local targets = {
        {id = 1, position = position, priority = 100, hp = 100, cost = 1, sight = false},
        {id = 2, position = position, priority = 100, hp = 100, cost = 1, sight = true},
      }
      assert(decide("target_rank", {player = position, candidates = targets}) == 2)
      local detour = decide("corridor_path", {width = 3, height = 3, start = 0, goal = 2, tiles = "101101111"})
      assert(table.concat(detour, ",") == "2,2,1,1,0,0")
      local rows = {}
      for y = 0, 32 do
        if y % 2 == 0 then
          rows[#rows + 1] = string.rep("1", 33)
        elseif y % 4 == 1 then
          rows[#rows + 1] = string.rep("0", 32) .. "1"
        else
          rows[#rows + 1] = "1" .. string.rep("0", 32)
        end
      end
      local longPath = decide("corridor_path", {width = 33, height = 33, start = 0, goal = 1088,
        tiles = table.concat(rows)})
      assert(#longPath == 576, "incomplete native corridor path")
      assert(decide("unknown", {}) == nil)
      local samples = {}
      for i = 1, 10000 do
        local start = g_clock.realMicros()
        local result = decide("self_heal", heal)
        samples[i] = g_clock.realMicros() - start
        assert(result == 1)
      end
      table.sort(samples)
      print(string.format("Rust self-heal adapter (10000 samples): p50=%d us p95=%d us p99=%d us",
        samples[5000], samples[9500], samples[9900]))

      print("nExBot native Rust runtime tests passed")
    end
  end, debug.traceback)
  if not ok then g_logger.fatal(err) end
  print("nExBot native UI tests passed")
  scheduleEvent(g_app.exit, 200)
end, 350)
