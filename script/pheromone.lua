-- Player pheromone burst — per-player, network-scoped.
--
-- Each player on the hive force can have at most one live burst, keyed by
-- their player_index. A burst only diverts recruitment / disgorge in the
-- caster's own network — other players' networks are untouched.
--
-- State at `state.active_pheromones[player_index] = {
--   caster_player_index, surface_index, position = {x,y}, target_size,
--   gather_count, seen_units = {}, started_tick, disgorged
-- }` (absent if no live burst for that player). Replaces the earlier
-- singleton `state.active_pheromone` — see design.md "Player pheromone
-- burst" for the MP rationale and migration.
--
-- Hard timeout (`shared.pheromone_burst.timeout_ticks`) clears any burst
-- that has been live too long without reaching its target_size. Per-burst,
-- not global, so one stuck burst doesn't affect the rest.

local shared    = require("shared")
local State     = require("script.state")
local Force     = require("script.force")
local Telemetry = require("script.telemetry")
local Safe      = require("script.safe")
-- For find_dispatch_target (shared dispatch-target selection). No cycle:
-- vent.lua does not require pheromone.
local Vent      = require("script.vent")
local Units     = require("script.units")

local M = {}

-- Diagnostic logger — flips on with the hm-debug-telemetry runtime setting.
local function log_pheromone(msg)
  if not shared.feature_enabled("hm-debug-telemetry") then return end
  log("[hm-pheromone] tick=" .. tostring(game.tick) .. " " .. msg)
end

-- ── Sizing ─────────────────────────────────────────────────────────────────

-- X = same as a default-mode Pheromone Vent's attack_group_size, scaled by
-- the Attack Group Size tech.
local function target_size_now()
  local force = Force.get_hive()
  local base  = shared.pheromone_vent.base_size
  if not force then return math.max(1, base) end
  local tech = force.technologies[shared.technologies.attack_group_size]
  if not tech then return math.max(1, base) end
  local levels = tech.level - 1
  if levels < 0 then levels = 0 end
  return math.max(1, base + shared.pheromone_vent.tech_increment * levels)
end

-- ── Public lookups ─────────────────────────────────────────────────────────

-- Active burst for a specific player, or nil. Used by callers that already
-- know which player they're asking about.
function M.for_player(s, player_index)
  s = s or State.get()
  return s.active_pheromones and s.active_pheromones[player_index] or nil
end

-- All live bursts as a map keyed by caster_player_index. Used by callers
-- that need to iterate (the recruit setup tick builds bursts_by_network
-- from this).
function M.all(s)
  s = s or State.get()
  return s.active_pheromones or {}
end

-- ── Lifecycle ──────────────────────────────────────────────────────────────

-- Strip every hm-pheromones item from a player. The item exists only as the
-- recipe's result and has no in-world function — the recipe completion event
-- is what triggers the burst, not "carrying the item".
--
-- All API touches on the player route through Safe because hive directors
-- run on the god controller, where a few inventory accessors behave
-- differently than character-controller players and have raised in past
-- versions.
local function strip_pheromone_items(player)
  if not (player and player.valid) then return end
  Safe.call("pheromone.cursor_strip", function()
    local cursor = player.cursor_stack
    if cursor and cursor.valid_for_read and cursor.name == shared.items.pheromones then
      cursor.clear()
    end
  end)
  Safe.call("pheromone.inventory_strip", function()
    local inv = player.get_main_inventory()
    if inv then
      local n = inv.get_item_count(shared.items.pheromones)
      if n and n > 0 then
        inv.remove({name = shared.items.pheromones, count = n})
      end
    end
  end)
end

local function start(s, player_index, surface_index, position)
  s.active_pheromones = s.active_pheromones or {}
  s.active_pheromones[player_index] = {
    caster_player_index = player_index,
    surface_index       = surface_index,
    position            = {x = position.x, y = position.y},
    target_size         = target_size_now(),
    gather_count        = 0,
    seen_units          = {},
    started_tick        = game.tick,
    disgorged           = false
  }
  log_pheromone(("start player=%d surface=%d pos=(%.1f,%.1f) target=%d")
                :format(player_index, surface_index, position.x, position.y,
                        s.active_pheromones[player_index].target_size))
end

-- on_player_crafted_item handler. Only `hm-pheromones` matters; other crafts
-- are ignored. Cancels this player's prior burst (if any), starts a fresh
-- one at the player's current position, and consumes the produced item via
-- the event's stack handle.
function M.on_crafted(event)
  if not event or not event.item_stack then return end
  if not event.item_stack.valid_for_read then return end
  if event.item_stack.name ~= shared.items.pheromones then return end
  local player = game.get_player(event.player_index)
  if not (player and player.valid and player.surface and player.surface.valid) then return end

  -- Wipe the just-crafted stack before it ever lands in inventory, and
  -- sweep any leftovers from earlier broken builds.
  if event.item_stack.valid_for_read then event.item_stack.clear() end
  strip_pheromone_items(player)

  local s = State.get()
  start(s, event.player_index, player.surface.index, player.position)
end

-- Cleanup hook: clear every active burst and strip leftover items from
-- joined players. Called from on_init / on_configuration_changed so
-- save/load and mod updates leave the world in a clean state. Also drops
-- the legacy singleton `state.active_pheromone` if a save predates the
-- per-player rewrite — state.lua's backfill also handles this, but
-- calling here is belt-and-braces.
function M.reset()
  local s = State.get()
  s.active_pheromone  = nil
  s.active_pheromones = {}
  for player_index in pairs(s.joined_players) do
    strip_pheromone_items(game.get_player(player_index))
  end
end

-- ── Unlock gate ────────────────────────────────────────────────────────────
--
-- The hm-pheromones-on recipe is locked at game start. It becomes
-- craftable when the surface's enemy evolution crosses the first node-gate
-- threshold (shared.pheromones.unlock_evolution, default 0.05). At that
-- moment the recipe enables and a chat message fires once. Saves loaded
-- already past the threshold flip the flag silently (no migrated-save
-- spam).

local function current_max_evolution()
  local max_evo = 0
  if game.surfaces then
    for _, surface in pairs(game.surfaces) do
      if surface and surface.valid then
        -- Use Force.read_evolution (which tries multiple API shapes) so
        -- this stays in sync with the evolution-gate reader and benefits
        -- from the same diagnostic logging when telemetry is on.
        local evo = Force.read_evolution(surface)
        if type(evo) == "number" and evo > max_evo then
          max_evo = evo
        end
      end
    end
  end
  return max_evo
end

local function unlock_threshold()
  return (shared.pheromones and shared.pheromones.unlock_evolution) or 0.05
end

-- Apply the unlock side-effects: set the state flag, re-run Force.configure
-- to flip the recipe on, broadcast the awaken message to joined players
-- (unless silent = true).
local function apply_unlock(s, silent)
  if s.pheromones_unlocked then return end
  s.pheromones_unlocked = true
  -- Force is required at the top of this module; calling require() here
  -- inside an event-driven path raises "Require can't be used outside of
  -- control.lua parsing" in Factorio 2.0. Use the top-level binding.
  Force.configure(Force.get_hive())
  -- Belt-and-braces direct enable, matching the other gameplay-event
  -- unlocks (anchor completion, first creep): if the always-enabled set
  -- ever regresses, the recipe still flips on here.
  local force = Force.get_hive()
  if force then
    local recipe = force.recipes[shared.recipes.pheromones_on]
    if recipe then recipe.enabled = true end
  end
  log_pheromone("unlocked silent=" .. tostring(silent and true or false))
  if silent then return end
  for player_index in pairs(s.joined_players) do
    local p = game.get_player(player_index)
    if p and p.valid then p.print({"message.hm-pheromones-awaken"}) end
  end
end

-- Public: live unlock check. Runs on the labels cadence. If evolution has
-- crossed the threshold, fire the awaken message and enable the recipe.
function M.check_unlock()
  local s = State.get()
  if s.pheromones_unlocked then return end
  if current_max_evolution() >= unlock_threshold() then
    apply_unlock(s, false)
  end
end

-- Public: silent unlock check. Used on save load (on_configuration_changed)
-- to handle migrated saves whose evolution is already past the threshold
-- without spamming the awaken message.
function M.check_unlock_silent()
  local s = State.get()
  if s.pheromones_unlocked then return end
  if current_max_evolution() >= unlock_threshold() then
    apply_unlock(s, true)
  end
end

-- ── Disgorge integration ───────────────────────────────────────────────────

-- Returns true the first time it's called for a given burst. Used by
-- creatures.lua to disgorge once per burst across the caster's network,
-- instead of repeating every recruitment scan tick.
function M.consume_disgorge_flag(burst)
  if not burst then return false end
  if burst.disgorged then return false end
  burst.disgorged = true
  return true
end

-- ── Arrival scan + dispatch ────────────────────────────────────────────────

local function dispatch(s, burst)
  if not burst then return end
  local surface = game.surfaces and game.surfaces[burst.surface_index]
  if not (surface and surface.valid) then
    s.active_pheromones[burst.caster_player_index] = nil
    return
  end

  local hive_force = Force.get_hive()
  if not hive_force then
    s.active_pheromones[burst.caster_player_index] = nil
    return
  end

  Telemetry.bump_op("find")
  local in_radius = surface.find_entities_filtered{
    position = burst.position,
    radius   = shared.pheromone_burst.arrival_radius,
    force    = hive_force,
    type     = "unit"
  }

  local group = surface.create_unit_group{
    position = burst.position,
    force    = hive_force
  }
  local member_count = 0
  if group then
    if in_radius then
      for _, unit in pairs(in_radius) do
        if unit.valid and unit.name ~= shared.entities.hive_worker then
          -- add_member raises if the unit already belongs to another script
          -- group (e.g. a vent gathering nearby); one contested unit must
          -- not abort the dispatch. Raw pcall — the success bit feeds the
          -- member count.
          local ok = pcall(group.add_member, unit)
          if ok then
            -- Spent on war, same rule as a vent dispatch: the engine
            -- disbands the group within seconds and the released members
            -- must not be eaten by the nearest hive (script/units.lua).
            Units.mark_soldier(unit)
            member_count = member_count + 1
          end
        end
      end
    end
    -- Order chain, same rationale as Vent.dispatch (0.12.0): field
    -- telemetry proved set_autonomous is a successful no-op for a script
    -- force (no pollution context to route by). Vent.find_dispatch_target
    -- picks the destination (nearest first, then surface-wide fallback);
    -- attack-move there, autonomous only as API-shift fallback. A burst
    -- with no engineer presence anywhere simply releases the group in
    -- place — the burst record clears either way, so there is no churn to
    -- guard against here.
    local target_pos = Vent.find_dispatch_target(surface, burst.position, hive_force)
    local commanded = false
    if target_pos then
      commanded = pcall(group.set_command, {
        type        = defines.command.attack_area,
        destination = target_pos,
        radius      = 32,
        distraction = defines.distraction.by_enemy
      })
      if commanded then pcall(group.start_moving) end
    end
    if not commanded then
      local autonomous = pcall(group.set_autonomous)
      if not autonomous then group.start_moving() end
    end
    Telemetry.bump_op("dispatch")
  end

  log_pheromone(("dispatch player=%d members=%d pos=(%.1f,%.1f)")
                :format(burst.caster_player_index, member_count,
                        burst.position.x, burst.position.y))

  s.active_pheromones[burst.caster_player_index] = nil
end

function M.tick()
  local s = State.get()

  -- One-shot migration: saves made under earlier broken builds may have
  -- stranded hm-pheromones items in joined players' inventories. Runs
  -- exactly once after the fix loads (gated on a storage flag) so it
  -- doesn't re-scan every tick. Routed through Safe so a controller-
  -- specific inventory quirk can't bring the mod down.
  if not s.pheromone_v2_migrated then
    Safe.call("pheromone.v2_migration", function()
      for player_index in pairs(s.joined_players) do
        strip_pheromone_items(game.get_player(player_index))
      end
    end)
    s.pheromone_v2_migrated = true
  end

  local bursts = s.active_pheromones
  if not bursts or not next(bursts) then return end

  local hive_force = Force.get_hive()
  if not hive_force then return end
  local timeout = shared.pheromone_burst.timeout_ticks or (30 * 60)

  -- Iterate a snapshot of player_indexes so dispatch can clear entries
  -- without disrupting iteration.
  local players = {}
  for pi in pairs(bursts) do players[#players + 1] = pi end

  for _, pi in ipairs(players) do
    local burst = bursts[pi]
    if burst then
      -- Hard timeout. Catches stale records (post-load with corrupt timer
      -- or a spot with no biters in attack range).
      if (game.tick - (burst.started_tick or 0)) > timeout then
        log_pheromone(("timeout player=%d gather=%d/%d")
                      :format(pi, burst.gather_count or 0, burst.target_size or 0))
        bursts[pi] = nil
      else
        local surface = game.surfaces and game.surfaces[burst.surface_index]
        if not (surface and surface.valid) then
          bursts[pi] = nil
        else
          local found = surface.find_entities_filtered{
            position = burst.position,
            radius   = shared.pheromone_burst.arrival_radius,
            force    = hive_force,
            type     = "unit"
          }
          if found then
            burst.seen_units = burst.seen_units or {}
            for _, unit in pairs(found) do
              if unit.valid then
                local id = unit.unit_number
                if id and not burst.seen_units[id]
                   and unit.name ~= shared.entities.hive_worker then
                  burst.seen_units[id] = true
                  burst.gather_count = (burst.gather_count or 0) + 1
                end
              end
            end
          end

          if (burst.gather_count or 0) >= (burst.target_size or 1) then
            dispatch(s, burst)
          end
        end
      end
    end
  end
end

return M
