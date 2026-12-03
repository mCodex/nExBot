-- tests/unit/event_bus_spec.lua
-- Characterization tests for EventBus (core dispatch logic)

describe("EventBus", function()
  local bus

  before_each(function()
    local env = setmetatable({macro = function() end, warn = function() end}, {__index = _G})
    local module
    if setfenv then
      module = setfenv(assert(loadfile("core/event_bus.lua")), env)
    else
      module = assert(loadfile("core/event_bus.lua", "t", env))
    end
    module()
    bus = env.EventBus
  end)

  it("keeps dispatch stable when handlers unsubscribe and subscribe during emission", function()
    local order = {}
    local cancelFirst, cancelSecond
    cancelFirst = bus.on("mutation", function()
      order[#order + 1] = "first"
      cancelFirst()
      cancelFirst()
      cancelSecond()
      bus.on("mutation", function() order[#order + 1] = "new" end, 30)
      bus.queue("mutation")
    end, 20)
    cancelSecond = bus.on("mutation", function() order[#order + 1] = "cancelled" end, 10)
    bus.on("mutation", function() order[#order + 1] = "last" end)
    bus.emit("mutation")
    assert.same({"first", "last"}, order)
    bus.flush()
    assert.same({"first", "last", "new", "last"}, order)
  end)

  it("uses the next set of listeners for nested emissions", function()
    local calls = {}
    local cancel
    cancel = bus.on("nested", function()
      cancel()
      bus.on("nested", function() calls[#calls + 1] = "new" end, 10)
      bus.emit("nested")
    end, 20)
    bus.on("nested", function() calls[#calls + 1] = "original" end)
    bus.emit("nested")
    assert.same({"new", "original", "original"}, calls)
  end)

  describe("on()", function()
    it("registers a listener", function()
      local called = false
      bus.on("test:event", function() called = true end)
      bus.emit("test:event")
      assert.is_true(called)
    end)

    it("returns unsubscribe function", function()
      local called = false
      local unsub = bus.on("test:event", function() called = true end)
      unsub()
      bus.emit("test:event")
      assert.is_false(called)
    end)

    it("passes arguments to handler", function()
      local received = {}
      bus.on("test:event", function(a, b, c) received = { a, b, c } end)
      bus.emit("test:event", 1, "two", true)
      assert.same({ 1, "two", true }, received)
    end)

    it("calls higher priority first", function()
      local order = {}
      bus.on("test:event", function() table.insert(order, "low") end, 1)
      bus.on("test:event", function() table.insert(order, "high") end, 10)
      bus.on("test:event", function() table.insert(order, "mid") end, 5)
      bus.emit("test:event")
      assert.same({ "high", "mid", "low" }, order)
    end)

    it("handles multiple listeners on same event", function()
      local count = 0
      bus.on("test:event", function() count = count + 1 end)
      bus.on("test:event", function() count = count + 1 end)
      bus.on("test:event", function() count = count + 1 end)
      bus.emit("test:event")
      assert.equals(3, count)
    end)

    it("emitting unknown event does not error", function()
      bus.emit("nonexistent:event")
    end)
  end)

  describe("queue() + flush()", function()
    it("processes queued events on flush", function()
      local called = false
      bus.on("test:event", function() called = true end)
      bus.queue("test:event")
      assert.is_false(called)
      bus.flush()
      assert.is_true(called)
    end)

    it("processes multiple queued events in order", function()
      local order = {}
      bus.on("test:a", function() table.insert(order, "a") end)
      bus.on("test:b", function() table.insert(order, "b") end)
      bus.queue("test:a")
      bus.queue("test:b")
      bus.flush()
      assert.same({ "a", "b" }, order)
    end)

    it("passes arguments through queue", function()
      local received = {}
      bus.on("test:event", function(a, b) received = { a, b } end)
      bus.queue("test:event", 42, "hello")
      bus.flush()
      assert.same({ 42, "hello" }, received)
    end)

    it("prevents re-entrant flush", function()
      local innerCalled = false
      local reentered
      bus.on("test:outer", function()
        bus.queue("test:inner")
        bus.flush()
        reentered = innerCalled
      end)
      bus.on("test:inner", function() innerCalled = true end)
      bus.queue("test:outer")
      bus.flush()
      assert.is_false(reentered)
      assert.is_true(innerCalled)
    end)
  end)

  describe("error handling", function()
    it("handler error does not crash emit", function()
      bus.on("test:event", function() error("boom") end)
      assert.has_no.errors(function()
        bus.emit("test:event")
      end)
    end)
  end)
end)
