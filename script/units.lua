-- Unit-level helpers shared by the recruiters (creatures.lua) and the
-- pheromone vent (vent.lua). Lives apart from both because creatures
-- requires vent, so vent cannot require creatures back.

local shared    = require("shared")
local State     = require("script.state")
local Telemetry = require("script.telemetry")

local M = {}

-- The unit group `unit` currently belongs to, or nil. Factorio 2.0 exposes
-- this as LuaCommandable.parent_group ("The unit group this commandable is
-- a member of, if any"). Earlier 0.9.x probed commandable.unit_group /
-- commandable.group, neither of which exists on this engine (0.9.3
-- telemetry: ag_err > 800/sec), so the attack-group bypass sat dormant
-- until 0.12.1.
--
-- Raw pcall, not Safe.call: this runs per candidate per scan pass, and an
-- API shift must degrade to "not grouped" plus one probe count — not one
-- [safe] log line per unit per second.
function M.parent_group_of(unit)
  if not (unit and unit.valid) then return nil end
  local commandable = unit.commandable
  if not commandable then return nil end
  local ok, group = pcall(function() return commandable.parent_group end)
  if not ok then
    Telemetry.bump_probe("ag_err")
    return nil
  end
  if group and group.valid then return group end
  return nil
end

-- True if `unit` is one of ours already marching in a script-dispatched
-- attack group (vent or burst). Recruiters and absorbers must leave these
-- alone: set_command on a member replaces its group command (add_member is
-- documented as "the same effect as setting a group command"), so every
-- hive or node along a group's path used to peel members off one by one,
-- walk them home, and eat them — reported in the field as biters
-- "vacuumed into the node infinitely".
function M.in_dispatched_group(unit, hive_force)
  return unit.force == hive_force and M.parent_group_of(unit) ~= nil
end

-- ── Soldiers ────────────────────────────────────────────────────────────────
--
-- Group membership alone is not enough to protect a dispatched biter, because
-- the engine tears the group down fast. Measured on 2.0.77 with a probe mod:
-- a script-created group given `attack_area` reaches `group_state.finished`
-- about 3 seconds after `start_moving`, and the LuaCommandable is invalid
-- (group destroyed) a couple of seconds later. Its members survive — they are
-- simply released as ordinary groupless units, standing wherever they were.
--
-- Vents sit inside the network's own recruit boxes, so those released units
-- were instantly re-claimed by the nearest hive or node and eaten. From the
-- player's chair that reads as "biters are absorbed despite being in attack
-- groups": the group they were watching had already evaporated.
--
-- So dispatch marks each member a **soldier**. A soldier is never absorbed and
-- never walked home by a recruiter for `shared.soldier_ttl_ticks`, whatever
-- the engine does with its group in the meantime. Left standing in a vent's
-- ring it is groupless, so the vent counts it and sends it out again on the
-- next cooldown — biters spent on war stay at war (requirements → Pheromone
-- Vent: "every biter diverted is one the hive doesn't absorb"). The one way
-- back into the food pool is a deliberate recall: `release_excess` on a
-- holding vent clears the flag as it walks the surplus home.
--
-- State is `state.soldiers[unit_number] = expiry_tick` — plain numbers, no
-- LuaEntity references, so it costs little and never dangles. unit_numbers
-- are never reused, so a dead soldier's entry is inert until pruned.

local function soldiers()
  local s = State.get()
  s.soldiers = s.soldiers or {}
  return s.soldiers
end

-- Mark `unit` a soldier for the TTL. Called for every member a vent or burst
-- actually gets into a group.
function M.mark_soldier(unit)
  if not (unit and unit.valid and unit.unit_number) then return end
  soldiers()[unit.unit_number] =
    game.tick + (shared.soldier_ttl_ticks or (15 * 60 * 60))
end

-- Drop the flag: the unit is food again. Only a deliberate recall does this.
function M.clear_soldier(unit)
  if not (unit and unit.unit_number) then return end
  soldiers()[unit.unit_number] = nil
end

function M.is_soldier(unit)
  if not (unit and unit.valid and unit.unit_number) then return false end
  local expiry = soldiers()[unit.unit_number]
  if not expiry then return false end
  if game.tick >= expiry then
    soldiers()[unit.unit_number] = nil
    return false
  end
  return true
end

-- Why a recruiter or absorber must leave `unit` alone: "group" (marching in a
-- live group), "soldier" (dispatched, group may already be gone), or nil.
-- Hive-force units only — enemy-force units are fair game by definition.
function M.protection(unit, hive_force)
  if unit.force ~= hive_force then return nil end
  if M.parent_group_of(unit) then return "group" end
  if M.is_soldier(unit) then return "soldier" end
  return nil
end

-- Drop expired entries. Called on the reconciler cadence from main.on_tick;
-- a full walk of a few thousand integer keys every 10 s is nothing, and the
-- table is the only thing keeping dead soldiers' unit_numbers alive.
function M.prune_soldiers()
  local list = soldiers()
  local now, dropped = game.tick, 0
  for unit_number, expiry in pairs(list) do
    if now >= expiry then
      list[unit_number] = nil
      dropped = dropped + 1
    end
  end
  return dropped
end

return M
