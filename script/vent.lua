-- Pheromone Vent (0.9.0).
--
-- A vent is a destination in the recruitment system, not a recruiter. It has
-- no recruitment range of its own. When a vent exists on the network and
-- isn't yet at threshold, it diverts the network's incoming biter stream to
-- itself — same way a pheromone player would, but anchored to the vent.
--
-- Each vent is owned by the player who placed it. Network membership is
-- resolved dynamically from the placer's current hive: hiveless placement
-- destroys the vent on the spot; placer-hive-loss orphans the vent (handled
-- by the network-collapse pass).
--
-- Modes (small / default / large) ship as marker recipes
-- `hm-pheromone-mode-{small,default,large}`. Crafting one consumes the
-- marker and writes the player's chosen mode onto the targeted vent.
-- The mode multiplies `attack_group_size_for(vent)` via
-- `pheromone_vent.mode_factor` (see shared.lua).
--
-- Lifecycle:
--   Vent.on_built(entity, player_index)  → register or kill on hiveless
--   Vent.on_destroyed(entity)            → clear state + cleanup
--   Vent.tick(tick)                      → arrival scan + dispatch (work-spread)

local shared    = require("shared")
local State     = require("script.state")
local Force     = require("script.force")
local Hive      = require("script.hive")
local Network   = require("script.network")
local Telemetry = require("script.telemetry")

local M = {}

-- Diagnostic logger — flips on with hm-debug-telemetry. Used when chasing
-- "vent never dispatches" reports: the gather + dispatch lines show
-- exactly which vent is at what fill level and whether dispatch fires.
local function log_vent(msg)
  if not shared.feature_enabled("hm-debug-telemetry") then return end
  log("[hm-vent] tick=" .. tostring(game.tick) .. " " .. msg)
end

-- ── Network resolution ──────────────────────────────────────────────────────

-- Resolve the placer's current hive (if any). Returns nil if the placer is
-- gone or has no hive. Used both at placement time and at recruitment-
-- destination time.
local function placer_hive(player_index)
  if not player_index then return nil end
  local s = State.get()
  local bucket = s.hives_by_player[player_index]
  if not bucket then return nil end
  for _, hive_data in pairs(bucket) do
    if hive_data.entity and hive_data.entity.valid then
      return hive_data.entity
    end
  end
  return nil
end

function M.placer_hive(player_index)
  return placer_hive(player_index)
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────

function M.on_built(entity, player_index)
  if not (entity and entity.valid) then return end
  if entity.name ~= shared.entities.pheromone_vent then return end

  if not player_index then
    -- Script-driven creation (worker materialisation): just register, no
    -- hiveless check (a worker cannot build a vent for a player who has no
    -- hive — there'd be no worker).
    local s = State.get()
    s.pheromone_vents[entity.unit_number] = {
      entity              = entity,
      placer_player_index = nil,
      gather_count        = 0,
      seen_units          = {},
      mode                = "default"
    }
    return
  end

  local hive = placer_hive(player_index)
  if not hive then
    local player = game.get_player(player_index)
    if player and player.valid then
      player.print({"message.hm-pheromone-vent-no-hive"})
    end
    entity.destroy({raise_destroy = false})
    return
  end

  local s = State.get()
  s.pheromone_vents[entity.unit_number] = {
    entity              = entity,
    placer_player_index = player_index,
    gather_count        = 0,
    seen_units          = {},
    mode                = "default"
  }
end

function M.on_destroyed(entity)
  if not (entity and entity.valid) then return end
  if entity.name ~= shared.entities.pheromone_vent then return end
  local s = State.get()
  s.pheromone_vents[entity.unit_number] = nil
end

-- ── Sizing ──────────────────────────────────────────────────────────────────

local function tech_adjusted_base()
  local force = Force.get_hive()
  local base  = shared.pheromone_vent.base_size
  if not force then return base end
  local tech = force.technologies[shared.technologies.attack_group_size]
  if not tech then return base end
  local levels = tech.level - 1
  if levels < 0 then levels = 0 end
  return base + shared.pheromone_vent.tech_increment * levels
end

local function attack_group_size_for(record)
  local mode_factor = shared.pheromone_vent.mode_factor[record.mode or "default"] or 1.0
  return math.max(1, math.floor(tech_adjusted_base() * mode_factor + 0.5))
end

M.attack_group_size_for = attack_group_size_for

-- ── Destination resolution ─────────────────────────────────────────────────

-- Closest non-full vent on `network` to `unit`. Returns the vent entity
-- or nil. `network` is a Network.resolve_at result (or nil).
function M.closest_non_full_for_unit(unit, network)
  if not (unit and unit.valid and network and network.key) then return nil end
  local s = State.get()
  local best, best_d
  for _, record in pairs(s.pheromone_vents) do
    local entity = record.entity
    -- The vent itself must share the unit's surface — placement is free and
    -- unrestricted, so a vent can legally sit on a different surface than
    -- the placer's hive, and a cross-surface position is meaningless as a
    -- walk destination.
    if entity and entity.valid and entity.surface == unit.surface then
      -- Only consider vents whose placer's hive resolves into THIS network.
      local hive = placer_hive(record.placer_player_index)
      if hive and hive.valid and hive.surface == unit.surface then
        -- Cached per-member resolution. This runs per recruited unit per
        -- vent; the previous uncached resolve_at here was an
        -- O(units × vents × members²) hot path.
        local placer_net = Network.cached_for_member(hive)
        if placer_net and placer_net.key == network.key then
          local size = attack_group_size_for(record)
          if (record.gather_count or 0) < size then
            local dx = entity.position.x - unit.position.x
            local dy = entity.position.y - unit.position.y
            local d2 = dx * dx + dy * dy
            if not best_d or d2 < best_d then
              best_d = d2
              best   = entity
            end
          end
        end
      end
    end
  end
  return best
end

-- ── Mode markers ────────────────────────────────────────────────────────────
--
-- Crafting hm-pheromone-mode-{small,default,large} consumes the marker and
-- writes the mode onto the closest vent within mode_search_radius of the
-- player, provided the vent answers to the player's network (same placer is
-- accepted directly). Same craft-consumed UX as Release Pheromones and
-- Promote Node. Deferred in the 0.9.0 implementation commit; landed 0.12.0.

-- Reverse lookup: marker item name → mode string.
local marker_modes = {}
for _, mode in pairs(shared.vent_modes) do
  marker_modes[shared.vent_mode_marker[mode]] = mode
end

-- Closest tracked, valid vent to `position` on `surface` within the mode
-- search radius. Returns the state record or nil.
local function closest_vent_record(surface, position)
  local s = State.get()
  local r = shared.pheromone_vent.mode_search_radius
  local best, best_d2
  for _, record in pairs(s.pheromone_vents) do
    local entity = record.entity
    if entity and entity.valid and entity.surface == surface then
      local dx = entity.position.x - position.x
      local dy = entity.position.y - position.y
      local d2 = dx * dx + dy * dy
      if d2 <= r * r and (not best_d2 or d2 < best_d2) then
        best_d2, best = d2, record
      end
    end
  end
  return best
end

-- on_player_crafted_item handler for the three mode markers. Fanned out from
-- main.lua's on_crafted_dispatch; non-marker crafts fall through untouched.
function M.on_mode_crafted(event)
  if not event or not event.item_stack then return end
  -- An earlier handler in the dispatch chain may have cleared the stack;
  -- reading .name on an invalid stack raises.
  if not event.item_stack.valid_for_read then return end
  local mode = marker_modes[event.item_stack.name]
  if not mode then return end
  local player = game.get_player(event.player_index)
  if not (player and player.valid and player.surface and player.surface.valid) then return end

  -- Always consume the marker first; it has no in-world function.
  event.item_stack.clear()

  local record = closest_vent_record(player.surface, player.position)
  if not record then
    player.print({"message.hm-vent-mode-no-target",
                  tostring(shared.pheromone_vent.mode_search_radius)})
    return
  end

  -- Ownership: the crafting player must share the vent's network. Same
  -- placer is accepted without resolution so a player whose network is
  -- mid-collapse can still retune their own vents.
  if record.placer_player_index ~= event.player_index then
    local player_hive = placer_hive(event.player_index)
    local vent_hive   = placer_hive(record.placer_player_index)
    local player_net  = player_hive and Network.cached_for_member(player_hive) or nil
    local vent_net    = vent_hive   and Network.cached_for_member(vent_hive)   or nil
    if not (player_net and vent_net and player_net.key == vent_net.key) then
      player.print({"message.hm-vent-mode-wrong-network"})
      return
    end
  end

  record.mode = mode
  log_vent(("mode_set vent=%d mode=%s by player=%d")
           :format(record.entity.unit_number, mode, event.player_index))
  player.print({"message.hm-vent-mode-set", {"vent-mode." .. mode},
                tostring(attack_group_size_for(record))})
end

-- ── Arrival scan + dispatch (work-spread) ───────────────────────────────────

local function dispatch(record)
  local entity = record.entity
  if not (entity and entity.valid) then
    log_vent("dispatch_skip entity_invalid")
    return
  end
  local surface = entity.surface
  local hive_force = Force.get_hive()
  if not hive_force then
    log_vent("dispatch_skip no_hive_force")
    return
  end

  Telemetry.bump_op("find")
  local in_radius = surface.find_entities_filtered{
    position = entity.position,
    radius   = shared.pheromone_vent.arrival_radius,
    force    = hive_force,
    type     = "unit"
  }
  if not in_radius or #in_radius == 0 then
    log_vent(("dispatch_reset vent=%d no_units_in_radius=%d")
             :format(entity.unit_number, shared.pheromone_vent.arrival_radius))
    record.gather_count = 0
    record.seen_units   = {}
    return
  end

  local group = surface.create_unit_group{
    position = entity.position,
    force    = hive_force
  }
  if not group then
    log_vent("dispatch_skip create_unit_group_returned_nil")
    -- Reset anyway. Leaving the gather state intact would retry the failed
    -- dispatch on every scan pass forever.
    record.gather_count = 0
    record.seen_units   = {}
    return
  end

  local added = 0
  for _, unit in pairs(in_radius) do
    if unit.valid and unit.name ~= shared.entities.hive_worker then
      -- add_member raises if the unit already belongs to another script
      -- group (e.g. a pheromone burst gathering nearby). One contested
      -- straggler must not abort the whole dispatch; raw pcall because the
      -- success bit feeds the member count.
      local ok = pcall(group.add_member, unit)
      if ok then added = added + 1 end
    end
  end
  -- Autonomous hand-off — the intended behaviour since the 0.9.0 plan
  -- ("engine routes via attack-group AI"). set_autonomous is the 2.0 API
  -- for exactly that: autonomous groups seek polluted chunks / player
  -- structures on their own. start_moving() alone only executes a group's
  -- EXISTING command, and this group is created without one — a
  -- command-less group never left the vent. Raw pcall (not Safe.call)
  -- because the fallback is control flow.
  local autonomous = pcall(group.set_autonomous)
  if not autonomous then group.start_moving() end
  Telemetry.bump_op("dispatch")
  log_vent(("dispatch vent=%d added=%d pos=(%.1f,%.1f)")
           :format(entity.unit_number, added,
                   entity.position.x, entity.position.y))

  record.gather_count = 0
  record.seen_units   = {}
end

local function scan_one_vent(record)
  local entity = record.entity
  if not (entity and entity.valid) then return end
  local surface = entity.surface
  local hive_force = Force.get_hive()
  if not hive_force then return end

  local found = surface.find_entities_filtered{
    position = entity.position,
    radius   = shared.pheromone_vent.arrival_radius,
    force    = hive_force,
    type     = "unit"
  }
  if not found then return end

  record.seen_units = record.seen_units or {}
  for _, unit in pairs(found) do
    if unit.valid then
      local id = unit.unit_number
      if id and not record.seen_units[id] and unit.name ~= shared.entities.hive_worker then
        record.seen_units[id] = true
        record.gather_count = (record.gather_count or 0) + 1
      end
    end
  end

  local size = attack_group_size_for(record)
  log_vent(("scan vent=%d gather=%d/%d radius=%d")
           :format(entity.unit_number, record.gather_count or 0, size,
                   shared.pheromone_vent.arrival_radius))
  if (record.gather_count or 0) >= size then
    dispatch(record)
  end
end

function M.tick(tick)
  local s = State.get()
  -- Clear stale records (entity died externally).
  for unit_number, record in pairs(s.pheromone_vents) do
    if not (record.entity and record.entity.valid) then
      s.pheromone_vents[unit_number] = nil
    end
  end

  -- Build the deterministic list of vents.
  local vents = {}
  for _, record in pairs(s.pheromone_vents) do
    vents[#vents + 1] = record
  end
  if #vents == 0 then return end
  table.sort(vents, function(a, b)
    return (a.entity.unit_number or 0) < (b.entity.unit_number or 0)
  end)

  local V = #vents
  local T = shared.intervals.scan
  if T <= 0 then T = 1 end
  local per_tick = math.ceil(V / T)

  s.vent_cursor = s.vent_cursor or 0
  for i = 0, per_tick - 1 do
    local idx = (s.vent_cursor + i) % V + 1
    local record = vents[idx]
    if record then scan_one_vent(record) end
  end
  s.vent_cursor = (s.vent_cursor + per_tick) % V
end

return M
