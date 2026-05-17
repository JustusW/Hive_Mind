-- Forbidden zone enforcement.
--
-- The hive director must not be able to fly into chunks within
-- `chunk_radius` of player-force entities unless a hive-force unit
-- (biter, hive worker, etc.) is already in scout range.
--
-- Vehicles are NOT triggers — cars / tanks / spider-vehicles / wagons are
-- "fair game" for the director to investigate.
--
-- Tunables are runtime-global so players can experiment mid-save:
--   hm-forbidden-zone-chunk-radius (default 2 chunks)
--   hm-forbidden-zone-scout-radius (default 32 tiles)
--
-- Pre-hive lockdown: a director with no live hive AND no pending anchor
-- construction has no biters to scout for them. The forbidden-zone rule
-- still applies — they can scout the wilderness for their first
-- placement, but they can never enter player territory under any
-- circumstance.
--
-- State at `state.forbidden_zone.last_safe[player_index] = { surface_index, x, y }`.

local shared = require("shared")
local State  = require("script.state")
local Force  = require("script.force")
local Hive   = require("script.hive")
local Safe   = require("script.safe")

local M = {}

local CHUNK_SIZE = 32

local VEHICLE_TYPES =
{
  car            = true,
  ["spider-vehicle"] = true,
  locomotive     = true,
  ["cargo-wagon"]    = true,
  ["fluid-wagon"]    = true,
  ["artillery-wagon"] = true
}

-- Diagnostic logger — flips on with hm-debug-telemetry.
local function log_fz(msg)
  if not shared.feature_enabled("hm-debug-telemetry") then return end
  log("[hm-forbidden-zone] tick=" .. tostring(game.tick) .. " " .. msg)
end

local function chunk_radius()
  return shared.setting_int("hm-forbidden-zone-chunk-radius",
                            shared.forbidden_zone.chunk_radius)
end

local function scout_radius()
  return shared.setting_int("hm-forbidden-zone-scout-radius",
                            shared.forbidden_zone.scout_radius)
end

-- Does `player` currently have any hive entity (live or pending)?
-- Determines whether the pre-hive lockdown applies — directors with no
-- hive have no biters, so the scout exception cannot lift the block on
-- player-force chunks for them.
local function has_any_hive(s, player_index)
  local bucket = s.hives_by_player[player_index]
  if bucket then
    for _, hd in pairs(bucket) do
      if hd.entity and hd.entity.valid then return true end
    end
  end
  for _, record in pairs(s.pending_anchor_constructions or {}) do
    if record.owner_player_index == player_index
       and record.entity and record.entity.valid then
      return true
    end
  end
  return false
end

-- Find the nearest hive on `surface` to `position`. Returns the hive
-- entity or nil. Used as the teleport target when a director crosses
-- into a forbidden chunk.
local function nearest_hive(surface, position, player_index)
  local s = State.get()
  local bucket = s.hives_by_player[player_index]
  local best, best_d
  if bucket then
    for _, hd in pairs(bucket) do
      local e = hd.entity
      if e and e.valid and e.surface == surface then
        local dx = e.position.x - position.x
        local dy = e.position.y - position.y
        local d2 = dx * dx + dy * dy
        if not best_d or d2 < best_d then best_d = d2; best = e end
      end
    end
  end
  return best
end

-- Test: are there any non-vehicle player-force entities inside the
-- bounding box `area`? Vehicles are explicitly filtered at the script
-- side because the engine's force-only filter cannot exclude by type
-- AND-with-force in a single call.
local function player_buildings_in(surface, area, player_force)
  if not player_force then return false end
  local found = surface.find_entities_filtered{
    area  = area,
    force = player_force
  }
  for _, e in pairs(found) do
    if e.valid and not VEHICLE_TYPES[e.type] then
      return true
    end
  end
  return false
end

-- Test: any hive-force entity within `scout_radius` tiles of `position`?
--
-- "Scout" is broader than just biter-type units: the director's own hive
-- (a unit-spawner), hive nodes, hive labs, workers, recruited biters,
-- spitter spawners, and worm turrets all count as hive-force presence.
-- The intent of the rule is "you need a foothold in this area before you
-- can stand here" — a hive IS a foothold, so a director should be able to
-- stand next to their own hive even if that hive happens to be in the
-- middle of the engineer's base (a placement the player explicitly chose
-- during pre-hive scouting).
--
-- Without this broadening, a director who plants a hive inside player
-- territory gets teleport-spammed every forbidden-zone tick after the
-- 30-second construction completes (`type = "unit"` filter excludes the
-- hive itself, no biters are around yet, so scout_present returns false
-- and the rollback teleport bounces them back to the same hive).
local function scout_present(surface, position, hive_force, radius)
  if not (hive_force and radius and radius > 0) then return false end
  local found = surface.find_entities_filtered{
    position = position,
    radius   = radius,
    force    = hive_force
  }
  return found and #found > 0 or false
end

-- Build the chunk-aligned bounding box centred on `position` extending
-- `chunks` chunks in each direction. Returns {{x_min, y_min}, {x_max, y_max}}.
local function chunk_box(position, chunks)
  local cx = math.floor(position.x / CHUNK_SIZE)
  local cy = math.floor(position.y / CHUNK_SIZE)
  local x_min = (cx - chunks) * CHUNK_SIZE
  local y_min = (cy - chunks) * CHUNK_SIZE
  local x_max = (cx + chunks + 1) * CHUNK_SIZE
  local y_max = (cy + chunks + 1) * CHUNK_SIZE
  return {{x_min, y_min}, {x_max, y_max}}
end

-- Teleport the player back. Priority: nearest surviving hive, else last
-- known safe position. If neither resolves, leave them and log — the
-- next tick may have better state.
local function teleport_back(player, last_safe)
  local pi = player.index
  local nh = nearest_hive(player.surface, player.position, pi)
  Safe.call("forbidden_zone.teleport", function()
    if nh and nh.valid then
      player.teleport(nh.position, nh.surface)
      log_fz(("kick player=%d -> hive at (%.1f,%.1f)")
             :format(pi, nh.position.x, nh.position.y))
    elseif last_safe and last_safe.surface_index then
      local surface = game.surfaces and game.surfaces[last_safe.surface_index]
      if surface and surface.valid then
        player.teleport({x = last_safe.x, y = last_safe.y}, surface)
        log_fz(("kick player=%d -> last_safe (%.1f,%.1f)")
               :format(pi, last_safe.x, last_safe.y))
      end
    else
      log_fz("kick player=" .. tostring(pi) .. " — no hive and no last_safe")
    end
  end)
  player.print({"message.hm-forbidden-zone"})
end

function M.tick()
  local s = State.get()
  if not s.joined_players or not next(s.joined_players) then return end

  local player_force = game.forces.player
  local hive_force   = Force.get_hive()
  if not (player_force and hive_force) then return end

  s.forbidden_zone = s.forbidden_zone or { last_safe = {} }
  local last_safe_table = s.forbidden_zone.last_safe

  local cr = chunk_radius()
  local sr = scout_radius()

  for pi in pairs(s.joined_players) do
    local player = game.get_player(pi)
    -- Offline players (disconnected in MP) are skipped: their position
    -- is frozen at the disconnect point and any teleport would just
    -- relocate them without their input. Their last_safe stays whatever
    -- it was before they left. When they reconnect, the next tick picks
    -- them up and the regular violation / teleport logic kicks in.
    if player and player.valid and player.connected
       and player.force == hive_force
       and player.surface and player.surface.valid then

      -- Pre-hive exemption: a director with no live hive and no pending
      -- anchor construction may scout anywhere, including over player
      -- territory, to pick a placement spot. Their loadout already
      -- contains only the Hive item so the inventory shape enforces
      -- "place a hive, do nothing else" without a movement gate on top.
      -- The restriction activates the moment they have a live hive or
      -- start construction.
      if has_any_hive(s, pi) then
        local box = chunk_box(player.position, cr)
        local has_player_infra = player_buildings_in(player.surface, box, player_force)

        local permitted = not has_player_infra
        if not permitted then
          permitted = scout_present(player.surface, player.position, hive_force, sr)
        end

        if permitted then
          -- Record the current spot so future violations can rollback here.
          last_safe_table[pi] = {
            surface_index = player.surface.index,
            x             = player.position.x,
            y             = player.position.y
          }
        else
          teleport_back(player, last_safe_table[pi])
        end
      end
    end
  end
end

return M
