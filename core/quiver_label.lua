local function getQuiverLabel()
  local inventory = modules and modules.game_inventory
  if not inventory then return end

  local quiverSlot
  if inventory.inventoryWindow then
    quiverSlot = inventory.inventoryWindow:recursiveGetChildById('slot5')
  elseif inventory.getSlot5 then
    quiverSlot = inventory.getSlot5()
  end
  if not quiverSlot then return end

  return quiverSlot:getChildById('count') or g_ui.loadUIFromString([[
Label
  id: count
  color: #bfbfbf
  font: verdana-11px-rounded
  anchors.left: parent.left
  anchors.right: parent.right
  anchors.bottom: parent.bottom
  text-align: right
  margin-right: 3
  margin-left: 3
  text:
]], quiverSlot)
end

function getQuiverAmount()
    -- old tibia
    if g_game.getClientVersion() < 1000 then return end

    local label = getQuiverLabel()
    if not label then return end

    local rightItem = getRight()
    local quiver = rightItem and rightItem:isContainer() and getContainerByItem(rightItem:getId())
    local count = 0

    if quiver then
        for i, item in ipairs(quiver:getItems()) do
            count = count + item:getCount()
        end
    else
        return label:setText("")
    end

    return label:setText(count)
end
getQuiverAmount()

if onInventoryChange then
    onInventoryChange(function(_, slot)
        if slot == 5 then getQuiverAmount() end
    end)
end

onContainerOpen(function(container, previousContainer)
    getQuiverAmount()
end)

onContainerClose(function(container)
    getQuiverAmount()
end)
  
onAddItem(function(container, slot, item, oldItem)
    getQuiverAmount()
end)

onRemoveItem(function(container, slot, item)
    getQuiverAmount()
end)

onContainerUpdateItem(function(container, slot, item, oldItem)
    getQuiverAmount()
end)