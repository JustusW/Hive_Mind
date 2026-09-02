-- Disgorge: turn stored creatures back into living units.
--
-- The hive's economy is a loop. Recruited biters walk to a hive and are
-- absorbed into the network's chest as `hm-creature-<unit>` items; spending
-- that stock is how the hive pays for everything, war included. Requirements
-- → Player flow: "hives disgorge stored creatures back into the world and
-- send them toward the pheromone carrier instead of absorbing them."
--
-- Two callers release stock:
--   * the player's Release Pheromones burst (creatures.lua, on the recruit
--     tick) — units spawn at the hive and attack-move to the burst;
--   * a pheromone vent that needs bodies for its next batch (vent.lua) —
--     units spawn at the hive and walk to the vent.
--
-- Both spawn at the HIVE, not at the destination. That is the point: the
-- player should see the swarm pour out of the hive and travel, and the cost
-- should land on the pool. Until 0.12.1 vents never touched storage — they
-- diverted freshly recruited wild biters instead, so attacking was free and
-- the creatures visibly came from nests rather than from the hive.
--
-- This module lives apart from creatures.lua because creatures.lua requires
-- vent.lua, so vent.lua cannot require it back.

local shared  = require("shared")
local Network = require("script.network")
local Units   = require("script.units")

local M = {}

-- Release up to `count` stored creatures from the network chest that serves
-- `hive`, spawning them beside the hive.
--
-- `mode` picks how each released unit is sent:
--   "walk"   → go_to_location at `destination` (vent feed; radius 5 lands
--              them inside the vent's gather ring)
--   "attack" → attack_area at `destination` (burst feed; they engage
--              engineer works around the lure)
--
-- Released units are flagged soldiers: they were spent on war the moment
-- they left the chest, so no hive or node may absorb them on the way out —
-- without that the nearest recruiter simply ate them and refunded the stock
-- in an endless loop.
--
-- Returns the number released and the list of released units, so a caller
-- can track its outstanding request (the vent uses this to refuse to order
-- more while the last batch is still walking in).
function M.release(hive, destination, count, hive_force, mode)
  if not (hive and hive.valid and destination and hive_force) then return 0 end
  if not count or count <= 0 then return 0 end

  local chest = Network.primary_chest(hive)
  if not chest then return 0 end
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then return 0 end

  local surface  = hive.surface
  local walk     = mode ~= "attack"
  local total    = 0
  local released = {}

  for i = 1, #inv do
    if total >= count then break end
    local stack = inv[i]
    if stack and stack.valid_for_read then
      local item_name = stack.name
      local unit_name = shared.creature_unit_name(item_name)
      if unit_name and prototypes.entity[unit_name] then
        local want    = math.min(stack.count, count - total)
        local spawned = 0
        for _ = 1, want do
          local pos = surface.find_non_colliding_position(
            unit_name, hive.position, 12, 0.5)
          if pos then
            local unit = surface.create_entity{
              name        = unit_name,
              position    = pos,
              force       = hive_force,
              raise_built = false
            }
            if unit and unit.valid then
              spawned = spawned + 1
              total   = total + 1
              released[#released + 1] = unit
              Units.mark_soldier(unit)
              local commandable = unit.commandable
              if commandable then
                if walk then
                  commandable.set_command{
                    type        = defines.command.go_to_location,
                    destination = destination,
                    distraction = defines.distraction.none,
                    radius      = 5
                  }
                else
                  commandable.set_command{
                    type        = defines.command.attack_area,
                    destination = destination,
                    radius      = 16,
                    distraction = defines.distraction.none
                  }
                end
              end
            end
          end
        end
        -- Charge the chest only for bodies that actually made it into the
        -- world; a failed find_non_colliding_position must not eat stock.
        if spawned > 0 then inv.remove{name = item_name, count = spawned} end
      end
    end
  end

  return total, released
end

-- How many creatures the network serving `hive` still holds. Used by the
-- vent to decide whether it can afford a batch before releasing anything.
function M.available(hive)
  if not (hive and hive.valid) then return 0 end
  local chest = Network.primary_chest(hive)
  if not chest then return 0 end
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then return 0 end
  local total = 0
  for i = 1, #inv do
    local stack = inv[i]
    if stack and stack.valid_for_read
       and shared.creature_unit_name(stack.name) then
      total = total + stack.count
    end
  end
  return total
end

return M
