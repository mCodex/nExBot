local M = {}

local origins = {HP = true, ["HP%"] = true, MP = true, ["MP%"] = true, burst = true}
local signs = {["<"] = "<", ["<="] = "<", [">"] = ">", [">="] = ">", ["="] = "=", ["=="] = "="}

local function condition(entry)
  local sign = signs[entry.sign or "<"]
  local threshold = entry.value
  if threshold == nil then threshold = 50 end

  if entry.enabled == false or not origins[entry.origin] or not sign then return end
  if type(threshold) ~= "number" or threshold ~= threshold or threshold < 0 or threshold == math.huge then return end
  if entry.origin:sub(-1) == "%" and threshold > 100 then return end
  return {origin = entry.origin, sign = sign, value = threshold}
end

function M.convertSpellsToEngineFormat(spellTable)
  local converted = {}
  for _, spell in ipairs(spellTable or {}) do
    local trigger = condition(spell)
    if trigger and type(spell.spell) == "string" and spell.spell ~= "" then
      converted[#converted + 1] = {
        name = spell.spell, key = spell.spell:lower(), condition = trigger,
        mana = spell.cost or spell.mana or 0, cd = 1100, prio = #converted + 1
      }
    end
  end
  return converted
end

function M.convertPotionsToEngineFormat(itemTable, getItemName)
  local converted = {}
  for _, item in ipairs(itemTable or {}) do
    local trigger = condition(item)
    if trigger and type(item.item) == "number" and item.item > 0 then
      converted[#converted + 1] = {
        id = item.item, key = "potion_" .. item.item, condition = trigger,
        cd = 1000, prio = #converted + 1,
        name = getItemName and getItemName(item.item) or "potion #" .. item.item
      }
    end
  end
  return converted
end

SpellResolver = M
return M
