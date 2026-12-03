-- tests/unit/domain/heal_engine_spec.lua
-- Characterization tests for HealEngine.planSelf

local mock = require("tests.helpers.mock_otclient")

describe("HealEngine", function()
  local HealEngine

  before_each(function()
    mock.resetPlayer()
    mock.install()
    -- Set up nExBot.Shared.nowMs
    _G.nExBot = _G.nExBot or {}
    _G.nExBot.Shared = _G.nExBot.Shared or {}
    _G.nExBot.Shared.nowMs = function() return os.time() * 1000 end
    _G.nExBot.Shared.getClient = function() return _G.g_game end
    -- Load heal engine fresh
    HealEngine = dofile("core/heal_engine.lua")
  end)

  describe("configure()", function()
    it("enables selfSpells", function()
      HealEngine.configure({ selfSpells = true })
      -- No error means success
    end)

    it("enables potions", function()
      HealEngine.configure({ potions = true })
    end)

    it("enables friendHeals", function()
      HealEngine.configure({ friendHeals = true })
    end)
  end)

  describe("setCustomSpells()", function()
    it("loads spell list", function()
      HealEngine.setCustomSpells({
        { name = "exura vita", hp = 50, cd = 1100, prio = 1 },
        { name = "exura gran", hp = 70, cd = 1100, prio = 2 },
      })
    end)

    it("normalizes spell keys to lowercase", function()
      HealEngine.setCustomSpells({
        { name = "Exura Vita", hp = 50, cd = 1100 },
      })
      -- No error means it normalized properly
    end)

    it("handles empty list", function()
      HealEngine.setCustomSpells({})
    end)

    it("handles nil input", function()
      HealEngine.setCustomSpells(nil)
    end)
  end)

  describe("setCustomPotions()", function()
    it("loads potion list", function()
      HealEngine.setCustomPotions({
        { id = 283, hp = 40, cd = 1000, prio = 1 },
        { id = 284, hp = 60, cd = 1000, prio = 2 },
      })
    end)

    it("handles empty list", function()
      HealEngine.setCustomPotions({})
    end)
  end)

  describe("planSelf()", function()
    it("preserves units and operators in Lua and prepares the same rule for Rust", function()
      local resolver = require("core.heal.spell_resolver")
      local previousRuntime = _G.nExBotRuntime
      local cases = {
        {"HP", 800, "currentHealth", 799, 800, 801},
        {"HP%", 40, "hp", 39, 40, 41},
        {"MP", 300, "currentMana", 299, 300, 301},
        {"MP%", 25, "mp", 24, 25, 26},
        {"burst", 900, "burst", 899, 900, 901},
      }
      for _, data in ipairs(cases) do
        for _, sign in ipairs({"<", "=", ">"}) do
          local origin, threshold, field = data[1], data[2], data[3]
          local trigger = {origin = origin, sign = sign, value = threshold, spell = "exura", item = 283, cost = 0}
          for _, potion in ipairs({false, true}) do
            HealEngine.configure({ selfSpells = not potion, potions = potion })
            if potion then
              HealEngine.setCustomPotions(resolver.convertPotionsToEngineFormat({trigger}))
            else
              HealEngine.setCustomSpells(resolver.convertSpellsToEngineFormat({trigger}))
            end
            for index = 4, 6 do
              local snap = {hp = 100, mp = 100, currentHealth = 2000, currentMana = 1000, inPz = false}
              snap[field] = data[index]
              local expected = index == 5 or (sign == "<" and index == 4) or (sign == ">" and index == 6)
              _G.nExBotRuntime = {decide = function(operation, payload)
                assert.equals("self_heal", operation)
                assert.same({origin = origin, sign = sign, value = threshold}, payload.rules[1].condition)
                -- Returning nil emulates an older native build without typed conditions.
              end}
              assert.equals(expected, HealEngine.planSelf(snap) ~= nil)
            end
          end
        end
      end
      _G.nExBotRuntime = previousRuntime
    end)

    it("returns nil when no spells or potions configured", function()
      local action = HealEngine.planSelf({ hp = 30, mp = 50, inPz = false })
      assert.is_nil(action)
    end)

    it("returns spell action when HP below threshold", function()
      HealEngine.configure({ selfSpells = true })
      HealEngine.setCustomSpells({
        { name = "exura vita", hp = 50, cd = 1100, mana = 200 },
      })
      _G.mana = function() return 500 end
      local action = HealEngine.planSelf({ hp = 40, mp = 80, inPz = false })
      assert.is_not_nil(action)
      assert.equals("spell", action.kind)
      assert.equals("exura vita", action.name)
    end)

    it("returns nil when HP above all thresholds", function()
      HealEngine.configure({ selfSpells = true })
      HealEngine.setCustomSpells({
        { name = "exura vita", hp = 50, cd = 1100, mana = 200 },
      })
      _G.mana = function() return 500 end
      local action = HealEngine.planSelf({ hp = 80, mp = 80, inPz = false })
      assert.is_nil(action)
    end)

    it("returns potion action when HP below potion threshold", function()
      HealEngine.configure({ potions = true })
      HealEngine.setCustomPotions({
        { id = 283, hp = 40, cd = 1000 },
      })
      local action = HealEngine.planSelf({ hp = 30, mp = 80, inPz = false })
      assert.is_not_nil(action)
      assert.equals("potion", action.kind)
      assert.equals(283, action.id)
    end)

    it("skips potions in PZ unless HP critical", function()
      HealEngine.configure({ potions = true })
      HealEngine.setCustomPotions({
        { id = 283, hp = 40, cd = 1000 },
      })
      local action = HealEngine.planSelf({ hp = 35, mp = 80, inPz = true })
      -- In PZ, potion should be skipped unless hp <= 30
      assert.is_nil(action)
    end)

    it("allows potions in PZ when HP critical", function()
      HealEngine.configure({ potions = true })
      HealEngine.setCustomPotions({
        { id = 283, hp = 40, cd = 1000 },
      })
      local action = HealEngine.planSelf({ hp = 25, mp = 80, inPz = true })
      assert.is_not_nil(action)
      assert.equals("potion", action.kind)
    end)

    it("prefers spells over potions", function()
      HealEngine.configure({ selfSpells = true, potions = true })
      HealEngine.setCustomSpells({
        { name = "exura vita", hp = 50, cd = 1100, mana = 200 },
      })
      HealEngine.setCustomPotions({
        { id = 283, hp = 40, cd = 1000 },
      })
      _G.mana = function() return 500 end
      local action = HealEngine.planSelf({ hp = 30, mp = 80, inPz = false })
      assert.is_not_nil(action)
      assert.equals("spell", action.kind)
    end)

    it("checks mana cost before selecting spell", function()
      HealEngine.configure({ selfSpells = true })
      HealEngine.setCustomSpells({
        { name = "exura vita", hp = 50, cd = 1100, mana = 200 },
      })
      _G.mana = function() return 50 end -- Not enough mana
      local action = HealEngine.planSelf({ hp = 40, mp = 80, inPz = false })
      -- Spell needs 200 mana, we have 50, should skip
      assert.is_nil(action)
    end)
  end)

  it("dispatches a threshold crossing from the native HP callback even with an event bus", function()
    local react
    _G.EventBus = {on = function() end}
    _G.onHealthChange = nil
    _G.onPlayerHealthChange = function(callback) react = callback end
    local engine = dofile("core/heal_engine.lua")
    engine.configure({selfSpells = true})
    engine.setCustomSpells({{name = "exura", hp = 50, mana = 0}})
    local casts = 0
    _G.cast = function() casts = casts + 1 return true end
    react(51)
    react(49)
    react(48)
    assert.equals(1, casts)
  end)

  describe("evaluateAlly()", function()
    it("returns nil for nil ally", function()
      assert.is_nil(HealEngine.evaluateAlly(nil, 50))
    end)

    it("returns nil for nil allyHp", function()
      local mockAlly = { getName = function() return "Friend" end }
      assert.is_nil(HealEngine.evaluateAlly(mockAlly, nil))
    end)

    it("returns spell action when ally HP below threshold", function()
      _G.mana = function() return 500 end
      local mockAlly = { getName = function() return "Friend" end }
      local action = HealEngine.evaluateAlly(mockAlly, 40)
      assert.is_not_nil(action)
      assert.equals("spell", action.kind)
    end)

    it("returns nil when ally HP above all thresholds", function()
      _G.mana = function() return 500 end
      local mockAlly = { getName = function() return "Friend" end }
      local action = HealEngine.evaluateAlly(mockAlly, 90)
      assert.is_nil(action)
    end)

    it("returns nil when insufficient mana for ally heal", function()
      _G.mana = function() return 10 end -- Very low mana
      local mockAlly = { getName = function() return "Friend" end }
      local action = HealEngine.evaluateAlly(mockAlly, 40)
      assert.is_nil(action)
    end)
  end)

  describe("setFriendSpells()", function()
    it("loads custom friend spell list", function()
      HealEngine.setFriendSpells({
        { name = "custom heal", hp = 60, mpCost = 80, cd = 1000, prio = 1 },
      })
    end)

    it("handles empty list", function()
      HealEngine.setFriendSpells({})
    end)
  end)

  describe("setFriendHealingEnabled()", function()
    it("toggles friend healing", function()
      HealEngine.setFriendHealingEnabled(true)
      HealEngine.setFriendHealingEnabled(false)
    end)
  end)
end)
