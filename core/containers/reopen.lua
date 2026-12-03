-- One outstanding use or page request: OTClient assigns the first free window
-- number at send time and only reserves it when the server replies.
local Queue = ...
local Reopen = {}
local active
local advance
local OPEN_INTERVAL = 200
local ACK_TIMEOUT = 2000

local function firstIndex(container)
  return container.getFirstIndex and container:getFirstIndex() or 0
end

local function finish(run, reason)
  active = nil
  if RustBridge and RustBridge.observeReopen then
    run.metrics.elapsed_ms = g_clock.millis() - run.started
    RustBridge.observeReopen(run.metrics)
  end
  if reason then warn("[Container Panel] " .. reason) end
  if run.failed > 0 then
    warn("[Container Panel] Reopen All: " .. run.failed .. " bag or page request(s) could not be completed.")
  end
  local complete = not reason and run.failed == 0
  for _, callback in ipairs(run.callbacks) do callback(complete) end
  if EventBus and EventBus.emit then
    EventBus.emit(complete and "containers:open_all_complete" or "containers:open_all_incomplete")
  end
end

local function enqueueItem(node, item, slot, page)
  local job = {node = node, item = item, slot = slot, page = page}
  node.items[#node.items + 1] = job
  node.queue:enqueue(job)
end

local function findJob(node, item)
  -- Separate Lua userdata can refer to the same native item. Compare with __eq.
  for _, job in ipairs(node.items) do
    if not job.removed and job.item == item then return job end
  end
end

local function scan(run, container, node, purse)
  node = node or {pages = {}, purse = purse}
  if run.exclude(container:getName(), node.purse) then return end
  local rule = run.rule(container:getContainerItem():getId())
  node.queue = rule and rule.openNested and run.priority or run.queue
  node.container = container
  node.items = {}
  run.nodes[container:getId()] = node
  local page = firstIndex(container)
  node.pages[page] = true
  for slot, item in ipairs(container:getItems()) do
    if item:isContainer() then enqueueItem(node, item, slot, page) end
  end

  if container.hasPages and container:hasPages() then
    run.pages:enqueue({node = node, seek = true})
  end
end

local function resolveItem(job)
  if job.root then return job.root() end
  local parent = job.node.container
  if g_game.getContainer(parent:getId()) ~= parent or firstIndex(parent) ~= job.page then return end
  -- An inventory update may shift two identical backpacks into different slots.
  if parent:getItem(job.slot - 1) == job.item then return job.item end
  local position = job.item.getPosition and job.item:getPosition()
  if position and position.z ~= nil and position.z ~= job.slot - 1 then
    local item = parent:getItem(position.z)
    if item == job.item then return item end
  end
  for _, item in ipairs(parent:getItems()) do
    if item == job.item then return item end
  end
end

local function wake(run)
  if run.scheduled then return end
  run.scheduled = true
  schedule(math.max(1, run.nextSend - g_clock.millis()), function()
    if active ~= run then return end
    run.scheduled = false
    advance(run)
  end)
end

local function watchAcknowledgement(run)
  if run.watchScheduled or not run.pending then return end
  run.watchScheduled = true
  local delay = run.pending.sent + ACK_TIMEOUT - g_clock.millis()
  schedule(math.max(1, delay), function()
    if active ~= run then return end
    run.watchScheduled = false
    local pending = run.pending
    if not pending then return end
    if g_clock.millis() < pending.sent + ACK_TIMEOUT then
      watchAcknowledgement(run)
      return
    end

    local job = pending.job
    run.pending = nil
    run.metrics.timeouts = run.metrics.timeouts + 1
    if not job.retried then
      job.retried = true
      run.retry = job
    else
      run.failed = run.failed + 1
    end
    wake(run)
  end)
end

local function send(run, job, item)
  local pending = {job = job, sent = g_clock.millis()}
  run.metrics.requests = run.metrics.requests + 1
  run.pending = pending
  run.nextSend = pending.sent + OPEN_INTERVAL
  if job.seek then
    g_game.seekInContainer(job.node.container:getId(), job.target)
  else
    job.sent = true
    pending.itemId = item:getId()
    pending.window = g_game.open(item)
  end
  watchAcknowledgement(run)
end

local function pageTarget(run, job)
  local node = job.node
  local parent = node.container
  if g_game.getContainer(parent:getId()) ~= parent then
    run.failed = run.failed + 1
    return
  end

  local size = parent:getSize()
  if size == 0 then return end

  local capacity = parent:getCapacity()
  if capacity <= 0 then
    run.failed = run.failed + 1
    return
  end

  local target = firstIndex(parent) + capacity
  if target >= size then target = 0 end
  if node.pages[target] then return end
  if g_game.seekInContainer then return target end
  run.failed = run.failed + 1
end

advance = function(run)
  if run.pending or run.closing then return end
  while true do
    -- Drain visible bags before seeking away from their page.
    local job = run.retry or run.priority:dequeue() or run.queue:dequeue() or run.pages:dequeue()
    run.retry = nil
    if not job then
      finish(run)
      return
    end
    if job.seek then
      job.target = pageTarget(run, job)
      if job.target then
        send(run, job)
        return
      end
    elseif not job.removed then
      local item = resolveItem(job)
      if item then
        send(run, job, item)
        return
      end
      run.failed = run.failed + 1
    end
  end
end

function Reopen.onOpen(container, previous)
  local run = active
  local pending = run and run.pending
  if not pending then return end
  local job = pending.job
  if job.seek then
    if job.node.container:getId() ~= container:getId() or firstIndex(container) ~= job.target
        or (previous and previous ~= job.node.container) then return end
    scan(run, container, job.node)
  else
    local item = container:getContainerItem()
    if previous or not item or item:getId() ~= pending.itemId then return end
    if pending.window ~= nil and pending.window ~= container:getId() then return end
    scan(run, container, nil, job.purse)
  end
  if not job.retried then
    local ms = g_clock.millis() - pending.sent
    run.metrics.samples = run.metrics.samples + 1
    run.metrics.ack_ms = run.metrics.ack_ms + ms
    run.metrics.max_ack_ms = math.max(run.metrics.max_ack_ms, ms)
  end
  run.pending = nil
  wake(run)
end

function Reopen.onClose(container)
  local run = active
  if not run then return end
  local id = container:getId()
  if run.closing and run.closing[id] == container then
    run.closing[id] = nil
    run.closeCount = run.closeCount - 1
    if run.closeCount == 0 then
      run.closing = nil
      wake(run)
    end
  end
  local node = run.nodes[id]
  if node and node.container == container then run.nodes[id] = nil end
end

function Reopen.onAdd(container, item, slot)
  local run = active
  local node = run and run.nodes[container:getId()]
  if node and node.container == container and item:isContainer() and not findJob(node, item) then
    enqueueItem(node, item, slot + 1, firstIndex(container))
  end
end

function Reopen.onUpdate(container, item, slot, oldItem)
  local run = active
  local node = run and run.nodes[container:getId()]
  if not node or node.container ~= container then return end

  local job = oldItem and oldItem:isContainer() and findJob(node, oldItem)
  if not item:isContainer() then
    if job and not job.sent then job.removed = true end
  elseif job and (not job.sent or oldItem:getId() == item:getId()) then
    job.item, job.slot = item, slot + 1
  else
    Reopen.onAdd(container, item, slot)
  end
end

function Reopen.onRemove(container, item)
  local run = active
  local node = run and run.nodes[container:getId()]
  if node and node.container == container and item:isContainer() then
    local job = findJob(node, item)
    if job and not job.sent then job.removed = true end
  end
end

function Reopen.isActive()
  return active ~= nil
end

function Reopen.cancel()
  if active then finish(active, "Reopen All cancelled.") end
end

function Reopen.start(roots, exclude, rule, callback)
  if active then
    if callback then active.callbacks[#active.callbacks + 1] = callback end
    return
  end
  local run = {
    queue = Queue.new(math.huge), priority = Queue.new(math.huge), pages = Queue.new(math.huge),
    started = g_clock.millis(),
    metrics = {requests = 0, timeouts = 0, samples = 0, ack_ms = 0, max_ack_ms = 0},
    nodes = {}, nextSend = 0, failed = 0, callbacks = {callback}, exclude = exclude, rule = rule,
  }
  for _, root in ipairs(roots) do run.queue:enqueue(root) end
  active = run
  if EventBus and EventBus.emit then EventBus.emit("containers:close_all") end
  local open = g_game.getContainers()
  local closing = {}
  run.closeCount = 0
  for _, container in pairs(open) do
    closing[container:getId()] = container
    run.closeCount = run.closeCount + 1
  end
  if run.closeCount == 0 then
    wake(run)
    return
  end
  run.closing = closing
  for _, container in pairs(open) do g_game.close(container) end
  schedule(ACK_TIMEOUT, function()
    if active == run and run.closing then finish(run, "Timed out waiting for open containers to close.") end
  end)
end

return Reopen
