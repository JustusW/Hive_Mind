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
--   Vent.tick(tick)                      → arrival scan + dispatch (work-spread)
--   (removal is handled inline by Death.on_removed)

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

-- Removal is handled inline by Death.on_removed (state record cleared
-- there); stale records also self-clean at the top of M.tick.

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

-- Engine-side target selection for dispatched attack groups (also used by
-- the pheromone burst dispatch). Three tiers:
--   1. find_nearest_enemy within target_search_radius — nearest military
--      presence; the normal case, best routing.
--   2. Any military-target engineer entity anywhere on the surface
--      (limit-1 filtered scan) — distance must not strand a full vent;
--      the hive smells the engineer from anywhere.
--   3. Any engineer entity at all (crash-site wreckage, a lone pipe).
-- Returns a position or nil — nil means the surface truly has no engineer
-- presence and there is no war to feed.
function M.find_dispatch_target(surface, position, hive_force)
  local target = surface.find_nearest_enemy{
    position     = position,
    max_distance = shared.pheromone_vent.target_search_radius or 2000,
    force        = hive_force
  }
  if target and target.valid then return target.position end

  local player_force = game.forces.player
  if not player_force then return nil end
  local found = surface.find_entities_filtered{
    force = player_force, is_military_target = true, limit = 1
  }
  if found and found[1] and found[1].valid then return found[1].position end
  found = surface.find_entities_filtered{force = player_force, limit = 1}
  if found and found[1] and found[1].valid then return found[1].position end
  return nil
end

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

  -- Target first (0.12.0). Field telemetry proved set_autonomous is a
  -- successful no-op here: autonomous=true on every dispatch while the
  -- group idled at the vent forever — a script force has no pollution
  -- context for the engine's attack-group AI to route by. The engine
  -- still picks the destination (find_dispatch_target); the player still
  -- has no aim (requirements → Pheromone Vent non-goals). No engineer
  -- presence anywhere on the surface → hold the full batch (badge stays
  -- red) and retry after the cooldown, instead of minting doomed groups.
  local target_pos = M.find_dispatch_target(surface, entity.position, hive_force)
  if not target_pos then
    log_vent(("dispatch_hold vent=%d no_engineer_presence_on_surface")
             :format(entity.unit_number))
    record.last_dispatch_tick = game.tick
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

  record.dispatched_units = record.dispatched_units or {}
  local added = 0
  for _, unit in pairs(in_radius) do
    if unit.valid and unit.name ~= shared.entities.hive_worker then
      local id = unit.unit_number
      -- Dispatch-once: a unit that marched in an earlier group but still
      -- lingers in the ring must not be re-conscripted — add_member rips
      -- it out of its current group, destroying that group's momentum.
      if not (id and record.dispatched_units[id]) then
        -- add_member raises if the unit already belongs to another script
        -- group (e.g. a pheromone burst gathering nearby). One contested
        -- straggler must not abort the whole dispatch; raw pcall because
        -- the success bit feeds the member count.
        local ok = pcall(group.add_member, unit)
        if ok then
          added = added + 1
          if id then record.dispatched_units[id] = true end
        end
      end
    end
  end
  if added == 0 then
    -- Everyone in the ring already belongs to an earlier group; nothing
    -- new to send. Reset the count (those arrivals are spoken for) and
    -- wait for fresh recruits.
    log_vent(("dispatch_skip vent=%d all_units_already_dispatched")
             :format(entity.unit_number))
    record.gather_count       = 0
    record.last_dispatch_tick = game.tick
    return
  end

  -- Order chain: attack-move to the engine-picked target (distraction
  -- by_enemy so the group fights whatever it meets on the way);
  -- set_autonomous only as fallback if the command API ever shifts; bare
  -- start_moving as last resort. Raw pcalls — the chain is control flow.
  local mode = "command"
  local commanded = pcall(group.set_command, {
    type        = defines.command.attack_area,
    destination = target_pos,
    radius      = 32,
    distraction = defines.distraction.by_enemy
  })
  if commanded then
    pcall(group.start_moving)
  elseif pcall(group.set_autonomous) then
    mode = "autonomous"
  else
    mode = "moving"
    group.start_moving()
  end
  Telemetry.bump_op("dispatch")
  log_vent(("dispatch vent=%d added=%d mode=%s target=(%.1f,%.1f) pos=(%.1f,%.1f)")
           :format(entity.unit_number, added, mode,
                   target_pos.x, target_pos.y,
                   entity.position.x, entity.position.y))

  -- Reset the COUNT but KEEP seen_units. Dispatched units linger inside
  -- the arrival ring for a few ticks while their group computes a path;
  -- the pre-fix wholesale reset re-counted that standing crowd as fresh
  -- arrivals on the very next scan pass, re-conscripted them into a new
  -- group (add_member pulls a unit out of its previous group, destroying
  -- it before it could move), and looped forever — observed in the field
  -- as gather=105/3 with a dispatch every tick. Only never-seen units
  -- count toward the next batch now; the cooldown in scan_one_vent is the
  -- second half of the fix.
  record.gather_count       = 0
  record.last_dispatch_tick = game.tick

  -- Bound seen_units / dispatched_units: ids accumulate for the vent's
  -- lifetime (dead units cannot be looked up by id to prune). Past 1000
  -- entries wipe and accept the one-time recount risk — harmless now that
  -- the cooldown exists.
  local n = 0
  for _ in pairs(record.seen_units or {}) do n = n + 1 end
  if n > 1000 then record.seen_units = {} end
  n = 0
  for _ in pairs(record.dispatched_units or {}) do n = n + 1 end
  if n > 1000 then record.dispatched_units = {} end
end

-- On-vent readiness badge: "gathered/size" floating above the vent, red
-- when the batch is full. THE player-facing answer to "is this vent about
-- to dispatch?". Render objects are world state (synced to every client),
-- so writes are dirty-checked on (gather, size) — a quiet vent costs
-- nothing. The object is attached to the entity and dies with it.
local BADGE_FILLING = {r = 0.85, g = 0.85, b = 0.85, a = 0.9}
local BADGE_FULL    = {r = 1.00, g = 0.30, b = 0.30, a = 1.0}

local function update_gather_badge(record, size)
  local entity = record.entity
  if not (entity and entity.valid) then return end
  local gather = math.min(record.gather_count or 0, size)

  if record.badge_gather == gather and record.badge_size == size
     and record.badge_id then
    local existing = rendering.get_object_by_id(record.badge_id)
    if existing and existing.valid then return end
  end
  if record.badge_id then
    local old = rendering.get_object_by_id(record.badge_id)
    if old and old.valid then old.destroy() end
    record.badge_id = nil
  end

  local full = gather >= size
  -- Two target shapes: 2.0 prefers {entity=..., offset=...}; older builds
  -- took target + target_offset. Raw pcall — a render quirk must not take
  -- down the scan.
  local ok, obj = pcall(rendering.draw_text, {
    text      = gather .. "/" .. size,
    surface   = entity.surface,
    target    = {entity = entity, offset = {0, -2.2}},
    color     = full and BADGE_FULL or BADGE_FILLING,
    scale     = 1.4,
    alignment = "center"
  })
  if not ok then
    ok, obj = pcall(rendering.draw_text, {
      text          = gather .. "/" .. size,
      surface       = entity.surface,
      target        = entity,
      target_offset = {0, -2.2},
      color         = full and BADGE_FULL or BADGE_FILLING,
      scale         = 1.4,
      alignment     = "center"
    })
  end
  if ok and obj then
    record.badge_id     = obj.id
    record.badge_gather = gather
    record.badge_size   = size
  end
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
  update_gather_badge(record, size)
  log_vent(("scan vent=%d gather=%d/%d radius=%d")
           :format(entity.unit_number, record.gather_count or 0, size,
                   shared.pheromone_vent.arrival_radius))
  if (record.gather_count or 0) >= size then
    -- Dispatch cooldown: the second half of the churn fix (see dispatch's
    -- reset comment) — a fired group gets at least this long to path away
    -- before the vent may fire again.
    local cd   = shared.pheromone_vent.dispatch_cooldown_ticks or (5 * 60)
    local last = record.last_dispatch_tick
    if not last or (game.tick - last) >= cd then
      dispatch(record)
      update_gather_badge(record, size)
    end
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
