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
local Network   = require("script.network")
local Telemetry = require("script.telemetry")
local Units     = require("script.units")
local Disgorge  = require("script.disgorge")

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
    mode                = "default"
  }
end

-- Removal is handled inline by Death.on_removed (state record cleared
-- there); stale records also self-clean at the top of M.tick.

-- 0.12.1 migration, called from on_configuration_changed: drop the
-- seen_units / dispatched_units id lists from every vent record. The
-- gather count is recomputed live on the next scan pass (see
-- scan_one_vent), so nothing needs converting — the lists are just dead
-- weight in the save, and on a crowded vent they were the reason the
-- crowd could never leave.
function M.migrate_gather_state()
  local s = State.get()
  for _, record in pairs(s.pheromone_vents or {}) do
    record.seen_units       = nil
    record.dispatched_units = nil
    -- Interim 0.12.1 field: the storage feed was cooldown-gated before it
    -- was gated on the outstanding request (record.inbound) instead.
    record.last_feed_tick   = nil
  end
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

-- ── Feeding from storage ────────────────────────────────────────────────────
--
-- A vent is fed by the hive, not by the wilderness (0.12.1). When it is short
-- of a batch it asks the network to disgorge stored creatures: they spawn at
-- the hive and walk to the vent, so the swarm visibly pours out of the hive
-- and every attack is paid for out of the same stock that pays for building.
--
-- Until 0.12.1 vents were fed the other way round — `resolve_destination` in
-- creatures.lua handed each freshly recruited wild biter to the nearest
-- non-full vent, so vents never touched storage, war was free, and with a
-- handful of vents almost nothing reached the hive to be absorbed at all.
-- That routing is gone; recruits now always walk to a hive or node.
--
-- The feed is rate-limited to the dispatch cooldown, so a vent draws at most
-- one batch per cycle, and it is skipped when the surface has no engineer to
-- send them at — otherwise stock would be spent minting batches that can only
-- be walked home again.
-- The hive a vent draws from: the NEAREST hive of the vent's own network on
-- the vent's surface. Stock always comes out of the network's single shared
-- chest, so the choice is purely about where the bodies appear and how far
-- they then have to walk — which should be the shortest trip available.
-- `placer_hive` only yields the placer's first tracked hive, which on a
-- promoted, multi-hive network can be the far side of the map.
local function nearest_network_hive(record)
  local vent = record.entity
  if not (vent and vent.valid) then return nil end
  local anchor = placer_hive(record.placer_player_index)
  if not (anchor and anchor.valid) then return nil end
  local network = Network.cached_for_member(anchor)
  local candidates = (network and network.hives) or {anchor}
  local best, best_d2
  for _, hive in pairs(candidates) do
    if hive and hive.valid and hive.surface == vent.surface then
      local dx = hive.position.x - vent.position.x
      local dy = hive.position.y - vent.position.y
      local d2 = dx * dx + dy * dy
      if not best_d2 or d2 < best_d2 then best_d2, best = d2, hive end
    end
  end
  return best
end

-- Units still walking in to fill the vent's outstanding request. Drops the
-- ones that died and the ones that have arrived (they turn up in `standing`,
-- so the ring scan is the arrival test — no second distance check needed).
-- Returns how many are still on the road.
--
-- A whole request is abandoned once `feed_timeout_ticks` passes, so a walker
-- that can never reach the vent — blocked terrain, a hive on the far side of
-- a lake — cannot stall the vent forever.
local function pending_inbound(record, standing)
  local inbound = record.inbound
  if not inbound then return 0 end

  if record.inbound_deadline and game.tick > record.inbound_deadline then
    record.inbound          = nil
    record.inbound_deadline = nil
    log_vent(("feed_timeout vent=%d request_abandoned")
             :format(record.entity.unit_number))
    return 0
  end

  local arrived = {}
  for _, unit in ipairs(standing) do
    local id = unit.unit_number
    if id then arrived[id] = true end
  end

  local remaining = 0
  for id, unit in pairs(inbound) do
    if not (unit and unit.valid) or arrived[id] then
      inbound[id] = nil
    else
      remaining = remaining + 1
    end
  end

  if remaining == 0 then
    record.inbound          = nil
    record.inbound_deadline = nil
  end
  return remaining
end

local function feed_from_storage(record, standing_count, size, hive_force)
  local entity = record.entity
  local needed = size - standing_count
  if needed <= 0 then return 0 end

  local hive = nearest_network_hive(record)
  if not (hive and hive.valid and hive.surface == entity.surface) then return 0 end

  local stock = Disgorge.available(hive)
  if stock <= 0 then
    log_vent(("feed_skip vent=%d no_stored_creatures"):format(entity.unit_number))
    return 0
  end

  if not M.find_dispatch_target(entity.surface, entity.position, hive_force) then
    log_vent(("feed_skip vent=%d no_engineer_presence_on_surface")
             :format(entity.unit_number))
    return 0
  end

  local released, units = Disgorge.release(
    hive, entity.position, math.min(needed, stock), hive_force, "walk")
  if released > 0 then
    -- Register the request so nothing more is asked for until these arrive
    -- (or die, or time out). Without it the vent re-ordered every scan pass
    -- while the first batch was still walking and drained the whole chest.
    record.inbound = record.inbound or {}
    for _, unit in ipairs(units or {}) do
      if unit.valid and unit.unit_number then
        record.inbound[unit.unit_number] = unit
      end
    end
    record.inbound_deadline =
      game.tick + (shared.pheromone_vent.feed_timeout_ticks or (60 * 60))
    log_vent(("feed vent=%d released=%d needed=%d stock=%d from_hive=(%.1f,%.1f) dist=%.0f")
             :format(entity.unit_number, released, needed, stock,
                     hive.position.x, hive.position.y,
                     math.sqrt((hive.position.x - entity.position.x) ^ 2
                             + (hive.position.y - entity.position.y) ^ 2)))
  end
  return released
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

-- Hold with a surplus: keep exactly one batch on standby and walk the rest
-- home to be absorbed. A holding vent reads as "full" to the destination
-- resolver (gather_count >= size) so recruiters stop feeding it, but units
-- already en route still arrive, and a save carrying a pre-0.12.1 crowd
-- has hundreds standing. Without this the surplus idled forever on any
-- surface with no engineer to dispatch at. Returns how many were sent.
local function release_excess(record, standing, size)
  if #standing <= size then return 0 end
  local home = nearest_network_hive(record)
  if not (home and home.valid) then return 0 end
  local cap = shared.pheromone_vent.max_release_per_wave or 50
  local released = 0
  for i = size + 1, #standing do
    if released >= cap then break end
    local unit = standing[i]
    if unit and unit.valid and unit.commandable then
      -- Deliberate recall: the surplus becomes food again, so the soldier
      -- flag has to come off or the hive will refuse to absorb them on
      -- arrival and they would walk back into the same standing crowd.
      Units.clear_soldier(unit)
      unit.commandable.set_command{
        type        = defines.command.go_to_location,
        destination = home.position,
        distraction = defines.distraction.none,
        radius      = 5
      }
      released = released + 1
    end
  end
  return released
end

-- Dispatch ONE batch. `standing` is the list of groupless, non-worker
-- hive-force units inside the gather ring, collected by scan_one_vent this
-- pass (#standing >= size, cooldown elapsed).
--
-- Exactly `attack_group_size_for(vent)` units go to war, however many are
-- standing — requirements → Pheromone Vent: "gathers biters until the vent's
-- attack_group_size are standing at it, then dispatches them as an attack
-- group". An interim 0.12.1 build sent the entire standing crowd (capped at
-- 200) every cooldown; with nine vents on one network that was up to ~360
-- biters a second marching on the engineer, an endless swarm no player asked
-- for. Batch size is the whole knob the mode markers and the Attack Group
-- Size tech turn, so the dispatch must respect it.
--
-- Anything left over stays for the next wave, and only a crowd that grows
-- past `release_surplus_factor × size` is walked home (release_excess) —
-- that valve is what stops a vent fed faster than it fires from becoming
-- the standing crowd again.
--
-- Membership is read from LuaCommandable.parent_group at scan time, so a
-- unit still in an earlier group is invisible here. That replaced the
-- 0.12.0 seen_units / dispatched_units id lists, which were half of the
-- stuck-crowd bug: a biter a recruiter had peeled out of its group and
-- walked back to the vent was already in both lists, so it was neither
-- counted nor ever dispatched again, and hundreds piled up at a vent
-- showing 10/10.
local function dispatch(record, standing)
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
  local size = attack_group_size_for(record)

  -- Target first (0.12.0). Field telemetry proved set_autonomous is a
  -- successful no-op here: autonomous=true on every dispatch while the
  -- group idled at the vent forever — a script force has no pollution
  -- context for the engine's attack-group AI to route by. The engine
  -- still picks the destination (find_dispatch_target); the player still
  -- has no aim (requirements → Pheromone Vent non-goals). No engineer
  -- presence anywhere on the surface → hold one batch (badge stays red),
  -- send any surplus home, and retry after the cooldown instead of
  -- minting doomed groups.
  local target_pos = M.find_dispatch_target(surface, entity.position, hive_force)
  if not target_pos then
    local released = release_excess(record, standing, size)
    log_vent(("dispatch_hold vent=%d no_engineer_presence_on_surface standing=%d released_home=%d")
             :format(entity.unit_number, #standing, released))
    record.last_dispatch_tick = game.tick
    return
  end

  if #standing == 0 then
    log_vent(("dispatch_skip vent=%d nothing_standing"):format(entity.unit_number))
    return
  end

  local group = surface.create_unit_group{
    position = entity.position,
    force    = hive_force
  }
  if not group then
    log_vent("dispatch_skip create_unit_group_returned_nil")
    record.last_dispatch_tick = game.tick
    return
  end

  local added = 0
  for _, unit in ipairs(standing) do
    if added >= size then break end
    -- add_member raises if the unit joined another script group since the
    -- scan (e.g. a pheromone burst gathering nearby). One contested
    -- straggler must not abort the whole dispatch; raw pcall because the
    -- success bit feeds the member count.
    if unit.valid and pcall(group.add_member, unit) then
      -- Spent on war: never absorbed or walked home again, however soon the
      -- engine disbands this group (script/units.lua → Soldiers).
      Units.mark_soldier(unit)
      added = added + 1
    end
  end
  if added == 0 then
    log_vent(("dispatch_skip vent=%d no_member_accepted"):format(entity.unit_number))
    pcall(group.destroy)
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
  log_vent(("dispatch vent=%d added=%d standing=%d size=%d mode=%s target=(%.1f,%.1f) pos=(%.1f,%.1f)")
           :format(entity.unit_number, added, #standing, size, mode,
                   target_pos.x, target_pos.y,
                   entity.position.x, entity.position.y))

  -- The members are grouped and flagged as soldiers now, so the next scan
  -- will not count them; reflect that immediately for the badge and the
  -- destination resolver. The cooldown (scan_one_vent) still spaces waves.
  record.gather_count       = math.max(0, #standing - added)
  record.last_dispatch_tick = game.tick

  -- Pressure valve. A vent fed faster than one batch per cooldown would
  -- otherwise grow the standing crowd without limit — the exact failure in
  -- the field screenshot. Past `release_surplus_factor × size` the excess is
  -- walked home and becomes food again, which is the vent's stated
  -- trade-off read backwards: what the hive cannot send, it eats.
  local factor  = shared.pheromone_vent.release_surplus_factor or 3
  local keep    = math.max(size, math.floor(size * factor + 0.5))
  local leftover = {}
  for i = added + 1, #standing do leftover[#leftover + 1] = standing[i] end
  if #leftover > keep then
    local sent = release_excess(record, leftover, keep)
    if sent > 0 then
      log_vent(("release_surplus vent=%d leftover=%d keep=%d sent_home=%d")
               :format(entity.unit_number, #leftover, keep, sent))
    end
  end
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

  Telemetry.bump_op("find")
  local found = surface.find_entities_filtered{
    position = entity.position,
    radius   = shared.pheromone_vent.arrival_radius,
    force    = hive_force,
    type     = "unit"
  }

  -- Live count (0.12.1): every groupless, non-worker unit of ours in the
  -- ring is "gathered". Grouped units belong to a group already on its way
  -- (this vent's last dispatch, a burst, another vent) and are invisible
  -- here — that is what lets a fresh group linger in the ring while it
  -- paths without being recounted or re-conscripted (the 0.12.0 churn),
  -- and what lets a biter that idles at the vent for any reason always be
  -- part of the next dispatch instead of standing there forever.
  local standing = {}
  for _, unit in pairs(found or {}) do
    if unit.valid
       and unit.name ~= shared.entities.hive_worker
       and not Units.parent_group_of(unit) then
      standing[#standing + 1] = unit
    end
  end
  record.gather_count = #standing

  local size = attack_group_size_for(record)

  -- Short of a batch? Ask the nearest hive of the network for bodies out of
  -- storage rather than waiting on the wilderness — but only when the last
  -- request has finished arriving. See feed_from_storage / pending_inbound.
  local inbound = pending_inbound(record, standing)
  if #standing < size and inbound == 0 then
    feed_from_storage(record, #standing, size, hive_force)
  end

  update_gather_badge(record, size)
  log_vent(("scan vent=%d gather=%d/%d radius=%d")
           :format(entity.unit_number, #standing, size,
                   shared.pheromone_vent.arrival_radius))
  if #standing >= size then
    -- Dispatch cooldown: a fired group gets at least this long to path
    -- away before the vent may fire again. Membership is what keeps the
    -- fresh group out of the count; the cooldown just spaces the waves.
    local cd   = shared.pheromone_vent.dispatch_cooldown_ticks or (5 * 60)
    local last = record.last_dispatch_tick
    if not last or (game.tick - last) >= cd then
      dispatch(record, standing)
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

  -- Fractional work-spread (0.12.1). The contract is "each vent is visited
  -- once per T ticks", but `ceil(V / T)` rounds up to 1 for every V < T and
  -- the cursor then advances a whole vent per tick, so the rotation
  -- completes in V ticks instead of T. A nine-vent network was visiting
  -- each vent every 9 ticks — 6.7x the intended rate, confirmed in a field
  -- log by consecutive scans of the same vent exactly 9 ticks apart. That
  -- multiplied the per-vent find_entities_filtered cost and repainted the
  -- readiness badge (a render object, so world state synced to every
  -- client) seven times a second off a live count that swings as biters
  -- mill about — the "counts up and resets in an insanely quick loop" the
  -- player saw. Accumulate V/T per tick and process only the whole part, so
  -- a sub-T population is visited on a fraction of ticks instead.
  s.vent_scan_accum = (s.vent_scan_accum or 0) + V / T
  local per_tick = math.floor(s.vent_scan_accum)
  if per_tick < 1 then return end
  s.vent_scan_accum = s.vent_scan_accum - per_tick

  s.vent_cursor = s.vent_cursor or 0
  for i = 0, per_tick - 1 do
    local idx = (s.vent_cursor + i) % V + 1
    local record = vents[idx]
    if record then scan_one_vent(record) end
  end
  s.vent_cursor = (s.vent_cursor + per_tick) % V
end

return M
