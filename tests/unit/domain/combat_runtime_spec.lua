describe("native combat decisions", function()
  local function loadIn(path, env)
    return assert(loadfile(path, "t", setmetatable(env, {__index = _G})))()
  end

  it("uses the Rust self-heal decision without also applying a local rule", function()
    local selected = 0
    local heal = loadIn("core/heal_engine.lua", {
      nExBot = {Shared = {nowMs = function() return 1000 end}},
      nExBotRuntime = {decide = function(operation, input)
        assert.equals("self_heal", operation)
        assert.equals(49.999, input.hp)
        assert.is_true(input.rules[1].ready)
        return selected
      end},
    })
    heal.configure({selfSpells = true})
    heal.setCustomSpells({{name = "exura", hp = 50, mana = 10}})

    local snapshot = {hp = 49.999, mp = 50, currentMana = 10, inPz = false}
    assert.is_nil(heal.planSelf(snapshot))
    selected = 1
    assert.equals("exura", heal.planSelf(snapshot).name)
  end)

  it("uses the newly selected profile on the next damage event before the tick", function()
    local function widget()
      return setmetatable({}, {__index = function(self, key)
        if type(key) == "string" and (key:match("^set[A-Z]") or key == "hide" or key == "destroyChildren") then
          return function() end
        end
        local child = widget()
        rawset(self, key, child)
        return child
      end})
    end

    local roots, callbacks, casts = 0, {}, {}
    local profiles = require("core.heal.heal_config").createDefaults()
    for index, spell in ipairs({"exura first", "exura second"}) do
      profiles[index].enabled = true
      profiles[index].spellTable = {{spell = spell, origin = "HP", value = 800, sign = "<", cost = 0, enabled = true}}
    end
    local env = {
      nExBot = {Shared = {nowMs = function() return 1000 end}},
      HealBotConfig = {healbot = profiles, currentHealBotProfile = 1},
      HealContext = {get = function() error("tick must not be required") end},
      storage = {},
      getCharacterProfile = function() end,
      setCharacterProfile = function() end,
      nExBotConfigSave = function() return true end,
      setDefaultTab = function() end,
      setupUI = widget,
      g_ui = {getRootWidget = function() roots = roots + 1; return roots == 1 and widget() end},
      UI = {createWindow = widget, createWidget = widget, Separator = function() end},
      schedule = function() end,
      macro = widget,
      onHealthChange = function() end,
      manapercent = function() return 100 end,
      mana = function() return 500 end,
      EventBus = {on = function(name, callback) callbacks[name] = callback end},
      cast = function(name) casts[#casts + 1] = name end,
    }
    local function load(path) return assert(loadfile(path, "t", setmetatable(env, {__index = _G})))() end
    load("core/heal_engine.lua")
    load("core/HealBot.lua")

    env.HealBot.setActiveProfile(2)
    callbacks["player:health"](800, 2000, 1000)
    env.HealBot.setActiveProfile(3)
    callbacks["player:health"](799, 2000, 800)
    assert.same({"exura second"}, casts)
  end)

  it("reacts synchronously to allied damage and dispatches one named spell", function()
    local callbacks, messages = {}, {}
    local ally = {
      getName = function() return "Friend" end,
      getPosition = function() return {z = 7} end,
      canShoot = function() return true end,
      isPlayer = function() return true end,
      isLocalPlayer = function() return false end,
    }
    local env = {
      BotCore = {Stats = {
        getHpPercent = function() return 100 end,
        getMpPercent = function() return 100 end,
        getMp = function() return 500 end,
      }},
      SafeCreature = {getName = ally.getName, getPosition = ally.getPosition, isPlayer = ally.isPlayer},
      distanceFromPlayer = function() return 1 end,
      say = function(text) messages[#messages + 1] = text end,
      EventBus = {
        on = function(event, callback)
          callbacks[event] = callbacks[event] or {}
          callbacks[event][#callbacks[event] + 1] = callback
          return function() end
        end,
        emit = function() end,
      },
      nExBotRuntime = {decide = function(operation, input)
        assert.equals("ally_heal", operation)
        assert.equals(39, input.hp)
        assert.equals("spell", input.rules[1].action)
        return 1
      end},
    }

    local healer = loadIn("core/bot_core/friend_healer.lua", env)
    healer.init({enabled = true, useSio = true, customPlayers = {Friend = 80}})
    healer.setEnabled(true)
    for _, callback in ipairs(callbacks["creature:health"]) do callback(ally, 39, 41) end
    for _, callback in ipairs(callbacks["friend:health"]) do callback(ally, 39, 41) end

    assert.same({'exura sio "Friend"'}, messages)
  end)
  it("keeps custom ally priorities for Lua and native adapters", function()
    local friend = {canShoot = function() return true end}
    local env = {
      BotCore = {Stats = {
        getHpPercent = function() return 100 end,
        getMpPercent = function() return 100 end,
        getMp = function() return 250 end,
      }},
      SafeCreature = {
        getName = function() return "Friend" end,
        getPosition = function() return {z = 7} end,
      },
      distanceFromPlayer = function() return 1 end,
    }
    local healer = loadIn("core/bot_core/friend_healer.lua", env)
    local first = {kind = "customSpell", name = "ally first"}
    local second = {kind = "customSpell", name = "ally second"}
    local config = {priorities = {first, second}}

    assert.equals(first.name, healer.planHealAction(friend, 30, config).spell)
    config.priorities = {second, first}
    assert.equals(second.name, healer.planHealAction(friend, 30, config).spell)
    env.nExBotRuntime = {decide = function(operation, observation)
      assert.equals("ally_heal", operation)
      assert.equals(2, #observation.rules)
      return 2
    end}
    assert.equals(first.name, healer.planHealAction(friend, 30, config).spell)

    env.nExBotRuntime.decide = function() return 99 end
    assert.equals(second.name, healer.planHealAction(friend, 30, config).spell)
  end)

  it("uses one spectator observation for target selection and area healing", function()
    local scans, casts = 0, {}
    local ally = {name = "Friend", hp = 30, position = {z = 7}, canShoot = function() return true end}
    local other = {name = "Other", hp = 40, position = {z = 7}, canShoot = function() return true end}
    local upstairs = {name = "Upstairs", hp = 1, position = {z = 6}, canShoot = function() return true end}
    local healer = loadIn("core/bot_core/friend_healer.lua", {
      now = 10000,
      player = {getPosition = function() return {z = 7} end},
      BotCore = {Stats = {
        getHpPercent = function() return 100 end,
        getMpPercent = function() return 100 end,
        getMp = function() return 250 end,
      }},
      SafeCreature = {
        isPlayer = function() return true end,
        getName = function(creature) return creature.name end,
        getHealthPercent = function(creature) return creature.hp end,
        getPosition = function(creature) return creature.position end,
      },
      getSpectators = function() scans = scans + 1; return {ally, other, upstairs} end,
      distanceFromPlayer = function() return 1 end,
      say = function(text) casts[#casts + 1] = text end,
      nExBotRuntime = {decide = function(_, input)
        if input.candidates then
          assert.equals(2, #input.candidates)
        else
          assert.equals(2, input.friends_needing_heal)
        end
        return 1
      end},
    })
    healer.init({useMasRes = true, customPlayers = {Friend = 80, Other = 80, Upstairs = 80}})
    assert.is_true(healer.tick())
    assert.equals(1, scans)
    assert.same({"exura gran mas res"}, casts)
  end)

end)
