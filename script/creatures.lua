-- Creature classification, absorption, and recruitment.
--
-- The remote interface lets other mods register/unregister specific entity
-- names against the `attract`, `store`, `consume` roles so modded biters can
-- participate in the hive economy. By default any entity with type == "unit"
-- is eligible.

local shared    = require("shared")
local State     = require("script.state")
local Force     = require("script.force")
local Hive      = require("script.hive")
local Network   = require("script.network")
local Telemetry = require("script.telemetry")
local Vent      = require("script.vent")
local Pheromone = require("script.pheromone")

local M = {}

-- ── Role registry ────────────────────────────────────────────────────────────

function M.register_role(entity_name, role)
  local s = State.get()
  s.hive_roles[entity_name] = s.hive_roles[entity_name] or {}
  s.hive_roles[entity_name][role] = true
end

function M.unregister_role(entity_name, role)
  local s = State.get()
  if s.hive_roles[entity_name] then
    s.hive_roles[entity_name][role] = nil
  end
end

local function has_registered_role(entity_name, role)
  local s = State.get()
  local entry = s.hive_roles[entity_name]
  return entry and entry[role] == true
end

function M.is_for_role(entity, role)
  if not (entity and entity.valid) then return false end
  -- Hive-side internal units (workers in particular) are not part of the
  -- creature economy. Excluding them here keeps absorption from trying to
  -- file a worker as `hm-creature-hm-hive-worker` (no such item exists,
  -- non-recoverable engine error) and keeps recruitment from overriding
  -- a worker's go_to_location command mid-route.
  if entity.name == shared.entities.hive_worker then return false end
  if has_registered_role(entity.name, role) then return true end
  return entity.type == "unit"
end

-- ── Unit commands ────────────────────────────────────────────────────────────

local function command_unit_to_entity(unit, target_entity)
  if not (unit and unit.valid and target_entity and target_entity.valid) then return end
  local commandable = unit.commandable
  if not commandable then return end
  commandable.set_command{
    type        = defines.command.go_to_location,
    destination = target_entity.position,
    distraction = defines.distraction.none,
    radius      = 5
  }
end

-- Used for pheromone-driven targeting: biters converge on the carrier and
-- attack engineer-aligned (player-force) entities at that position. The hive
-- force isn't friend with the `player` force, so attack_area picks up any
-- player-built buildings, vehicles, or surviving engineer stuff near the
-- carrier as legitimate targets. distraction.none keeps them on-task on the
-- way there; the radius is wide enough to engage anything inside the
-- carrier's immediate footprint.
local function command_unit_to_position(unit, position)
  if not (unit and unit.valid and position) then return end
  local commandable = unit.commandable
  if not commandable then return end
  commandable.set_command{
    type        = defines.command.attack_area,
    destination = position,
    radius      = 16,
    distraction = defines.distraction.none
  }
end

-- Build a `bursts_by_network[network_key] = burst` map for the current
-- tick. Bursts are per-player (state.active_pheromones[caster_player_index])
-- and we resolve each caster's current network here. A burst whose caster
-- has no surviving hive at this moment maps to no key — it stays "live"
-- in storage and continues to tick toward timeout / arrival, but recruit
-- destination resolution and disgorge silently skip it.
local function resolve_bursts_by_network(s)
  local result = {}
  local bursts = s.active_pheromones
  if not bursts then return result end
  for caster_pi, burst in pairs(bursts) do
    local bucket = s.hives_by_player[caster_pi]
    if bucket then
      for _, hive_data in pairs(bucket) do
        local hive = hive_data.entity
        if hive and hive.valid then
          local network = Network.cached_for_member(hive)
          if network and network.key then
            result[network.key] = burst
            break
          end
        end
      end
    end
  end
  return result
end

-- `cap` (optional) bounds total creatures released across all stacks.
-- When passed, the function stops as soon as the cap is reached and
-- returns; remaining stacks stay untouched in the chest. The 0.9.20 lag
-- spike was caused by this loop calling find_non_colliding_position
-- thousands of times when a stocked-up player hit Release Pheromones.
local function disgorge_hive_units(hive, target_position, hive_force, cap)
  -- Read from the network's primary chest, not the per-hive chest. All
  -- absorbed creatures live in one place at the network level (see
  -- Network.primary_chest); reading the local chest would miss everything
  -- on a non-primary hive (typically the case for promoted hives).
  local chest = Network.primary_chest(hive)
  if not (chest and target_position and hive_force) then return end
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then return end

  local total_spawned = 0
  for i = 1, #inv do
    if cap and total_spawned >= cap then break end
    local stack = inv[i]
    if stack and stack.valid_for_read then
      local item_name = stack.name
      local unit_name = shared.creature_unit_name(item_name)
      if unit_name and prototypes.entity[unit_name] then
        local count = stack.count
        if cap then count = math.min(count, cap - total_spawned) end
        local spawned = 0
        for _ = 1, count do
          local pos = hive.surface.find_non_colliding_position(unit_name, hive.position, 12, 0.5)
          if pos then
            local unit = hive.surface.create_entity{
              name = unit_name,
              position = pos,
              force = hive_force,
              raise_built = false
            }
            if unit and unit.valid then
              spawned = spawned + 1
              total_spawned = total_spawned + 1
              command_unit_to_position(unit, target_position)
            end
          end
        end
        if spawned > 0 then inv.remove{name = item_name, count = spawned} end
      end
    end
  end
end

-- ── Absorption ───────────────────────────────────────────────────────────────

-- Eat any hive-eligible unit standing on the hive into its storage chest.
-- Inserts into the network's shared primary chest so every hive in the
-- network feeds the same pile.
function M.absorb_at_hive(entity)
  local chest = Network.primary_chest(entity)
  if not chest then return end
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then return end

  local hive_force  = Force.get_hive()
  local enemy_force = Force.get_enemy()
  Telemetry.bump_op("find")
  local units = entity.surface.find_entities_filtered{
    position = entity.position, radius = 6, type = "unit"
  }
  for _, unit in pairs(units) do
    if unit.valid
       and (unit.force == enemy_force or unit.force == hive_force)
       and M.is_for_role(unit, shared.creature_roles.store) then
      -- Defensive: only absorb units that actually have a registered
      -- creature item. Without this guard, a unit type with no matching
      -- hm-creature-* item raises a non-recoverable engine error inside
      -- inv.insert and tears down the whole on_tick chain.
      local item_name = shared.creature_item_name(unit.name)
      if prototypes.item[item_name] then
        unit.destroy({raise_destroy = true})
        inv.insert{name = item_name, count = 1}
        Telemetry.bump_op("absorb")
      end
    end
  end
end

function M.tick_absorption()
  local s = State.get()
  -- Per-network: skip absorption only for hives whose network has an
  -- active burst (so disgorged units aren't re-eaten on their way out).
  -- Other networks keep absorbing normally.
  local bursts_by_network = resolve_bursts_by_network(s)
  for _, hive in pairs(Hive.all()) do
    local network = Network.cached_for_member(hive)
    local paused = network and network.key and bursts_by_network[network.key] ~= nil
    if not paused then M.absorb_at_hive(hive) end
  end
  -- Hive nodes also absorb (0.9.0) — they have no chest of their own, so
  -- absorbed creatures route to the chest of the nearest hive.
  local ctx = M.recruit_setup_tick()
  if ctx then
    for _, node_data in pairs(s.hive_nodes) do
      local node = node_data.entity
      if node and node.valid then M.absorb_at_node(node, ctx) end
    end
  end
end

-- Eat any hive-eligible unit standing on the node into the chest of the
-- nearest hive on the surface. Mirrors absorb_at_hive but resolves the
-- chest via the cached_nearest_hive lookup.
function M.absorb_at_node(node, ctx)
  if not (node and node.valid and ctx) then return end
  local hive = M.cached_nearest_hive(node, ctx.hives)
  if not (hive and hive.valid) then return end
  -- Network primary chest, same shared-storage rule as absorb_at_hive.
  local chest = Network.primary_chest(hive)
  if not chest then return end
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then return end

  local hive_force  = ctx.hive_force
  local enemy_force = ctx.enemy_force
  Telemetry.bump_op("find")
  local units = node.surface.find_entities_filtered{
    position = node.position, radius = 6, type = "unit"
  }
  for _, unit in pairs(units) do
    if unit.valid
       and (unit.force == enemy_force or unit.force == hive_force)
       and M.is_for_role(unit, shared.creature_roles.store) then
      local item_name = shared.creature_item_name(unit.name)
      if prototypes.item[item_name] then
        unit.destroy({raise_destroy = true})
        inv.insert{name = item_name, count = 1}
        Telemetry.bump_op("absorb")
      end
    end
  end
end

-- ── Recruitment ──────────────────────────────────────────────────────────────

-- Multiplier on the base recruit radius from completed levels of the
-- infinite hm-attraction-reach tech. `tech.level` is the next level to
-- research, so completed levels = level - 1 (clamped at zero).
local function reach_factor(force)
  if not (force and force.valid) then return 1 end
  local tech = force.technologies[shared.technologies.attraction_reach]
  if not tech then return 1 end
  local completed = tech.level - 1
  if completed < 0 then completed = 0 end
  return 1 + completed * shared.attraction_reach_step
end

-- Closest hive on the same surface as `entity`, or nil if there are none.
-- Used to redirect units recruited from a node (which has no chest) toward
-- a hive where they can actually be absorbed.
local function nearest_hive_on_surface(entity, hives)
  local best, best_dist
  for _, h in pairs(hives) do
    if h.valid and h.surface == entity.surface then
      local dx = h.position.x - entity.position.x
      local dy = h.position.y - entity.position.y
      local d2 = dx * dx + dy * dy
      if not best_dist or d2 < best_dist then
        best_dist = d2
        best = h
      end
    end
  end
  return best
end

-- Cached lookup of nearest_hive_on_surface keyed off the node's storage
-- record. The cache is invalidated lazily (next access) when the cached
-- hive becomes invalid, moves surfaces, or the node has no record yet.
-- Drops the per-tick O(N×M) cost for networks with many nodes.
function M.cached_nearest_hive(node, hives)
  if not (node and node.valid) then return nil end
  local s = State.get()
  local node_data = s.hive_nodes[node.unit_number]
  if not node_data then
    return nearest_hive_on_surface(node, hives)
  end
  local cached = node_data.cached_nearest_hive
  if cached and cached.valid and cached.surface == node.surface then
    return cached
  end
  local h = nearest_hive_on_surface(node, hives)
  node_data.cached_nearest_hive = h
  return h
end

-- True if `unit` is currently part of an engine attack group (pollution-
-- driven). These bypass the trickle bucket — recruiting them feels
-- proportional to the player's pollution emission.
--
-- Earlier 0.9.x tried commandable.unit_group / commandable.group, both of
-- which throw "doesn't contain key" on the running engine for every unit
-- (verified via 0.9.3 telemetry: ag_err > 800/sec, ag_ug + ag_g = 0). Until
-- we find a working property name in this engine version, the bypass is a
-- no-op — every biter routes through the trickle.
local function is_attack_group_member(unit)
  Telemetry.bump_probe("ag_miss")
  return false
end

-- Resolve and refresh the recruit bucket for the network containing
-- `member`. Returns nil if no network resolves (shouldn't happen for hives,
-- can happen for orphaned nodes mid-collapse).
local function bucket_for_member(member, ctx)
  if not (member and member.valid) then return nil end
  -- Use the cached resolution: same input every recruit tick, stable
  -- between topology changes. Falls through to a fresh resolve on cache
  -- miss or when any cached member became invalid.
  local network = Network.cached_for_member(member)
  if not network or not network.key then return nil end

  local s = ctx.state
  s.recruit_buckets = s.recruit_buckets or {}
  local bucket = s.recruit_buckets[network.key]
  local just_created = false
  if not bucket then
    bucket = {
      tokens             = 0,
      last_tick          = ctx.tick,
      spawner_count      = 0,
      spawner_count_tick = nil
    }
    s.recruit_buckets[network.key] = bucket
    just_created = true
  end

  -- Refresh spawner count when we're processing the network's anchor
  -- (smallest unit_number). One unit-spawner scan over the bbox union per
  -- network per refresh cycle — cheap relative to per-member scans.
  if member.unit_number == network.key and network.bbox then
    bucket.spawner_count = #member.surface.find_entities_filtered{
      area = network.bbox,
      type = "unit-spawner"
    }
    bucket.spawner_count_tick = ctx.tick
  end

  -- Refill tokens.
  local R   = bucket.spawner_count * shared.recruit.per_spawner_per_second
  local cap = R * shared.recruit.bucket_cap_factor
  local dt  = (ctx.tick - bucket.last_tick) / 60
  if dt < 0 then dt = 0 end
  bucket.tokens    = math.min(cap, bucket.tokens + R * dt)
  bucket.last_tick = ctx.tick

  -- Newly-formed network whose anchor just got its first spawner_count: prime
  -- the bucket to full cap so the player isn't rate-limited from t=0.
  if just_created and cap > 0 then
    bucket.tokens = cap
  end

  return bucket, network
end

-- Per-unit destination resolver. Priority:
--   1. Active player pheromone burst whose caster's network matches the
--      recruiter's network. Per-player + per-network scoped — a burst from
--      player A does not divert biters being recruited in player B's
--      network. See design.md "Player pheromone burst".
--   2. Closest non-full pheromone vent on `network` to the unit.
--   3. The recruiter's default `target` (the recruiter itself or a fallback).
local function resolve_destination(unit, default_target, ctx, network)
  if ctx.bursts_by_network and network and network.key then
    local burst = ctx.bursts_by_network[network.key]
    if burst and unit and unit.valid
       and unit.surface and unit.surface.index == burst.surface_index then
      return {position = burst.position}
    end
  end
  local vent = Vent.closest_non_full_for_unit(unit, network)
  if vent then return {entity = vent} end
  return default_target
end

-- Recruit (and reassign) any eligible units inside `radius` of `recruiter`,
-- commanding each toward `target`. `target` is either an entity (walked to
-- via go_to_location with radius 5) or a position table {position = {...}}
-- (walked to via go_to_location with radius 1, used for pheromone players).
--
-- 0.9.0: per-candidate gate. Attack-group members bypass; else require a
-- token from the network's bucket. Per-candidate destination resolution
-- considers pheromone vents on the recruiter's network.
local function recruit_around(recruiter, radius, default_target, ctx, bucket, network)
  local enemy_force = ctx.enemy_force
  local hive_force  = ctx.hive_force
  Telemetry.bump_op("find")
  local units = recruiter.surface.find_entities_filtered{
    position = recruiter.position, radius = radius, type = "unit"
  }
  for _, unit in pairs(units) do
    if unit.valid
       and (unit.force == enemy_force or unit.force == hive_force)
       and M.is_for_role(unit, shared.creature_roles.attract) then
      local bypass = (not shared.recruit.gate_attack_groups)
                     and is_attack_group_member(unit)
      local recruit = bypass
      if not bypass and bucket and bucket.tokens >= 1 then
        bucket.tokens = bucket.tokens - 1
        recruit = true
      end
      if recruit then
        if unit.force == enemy_force then unit.force = hive_force end
        local target = resolve_destination(unit, default_target, ctx, network)
        if target.position then
          command_unit_to_position(unit, target.position)
        else
          command_unit_to_entity(unit, target.entity)
        end
        Telemetry.bump_recruit(bypass and "group" or "trickle")
        Telemetry.bump_op("recruit")
      else
        Telemetry.bump_recruit("skipped")
      end
    end
  end
end

-- Recruitment scan: every hive AND every hive node draws eligible units
-- from its construction box (hives 100×100, nodes 50×50, both scaled by
-- the Attraction Reach tech). Units recruited from a hive walk to that
-- hive. Units recruited from a node walk to the nearest hive on the same
-- surface, since nodes have no chest of their own. A player carrying
-- pheromones overrides every target — recruited units converge on them
-- regardless of which recruiter spotted them.

-- Build a per-tick context shared across all members in this scan tick.
-- One bursts-by-network resolution + one Hive.all() per tick, not per
-- member. bursts_by_network[network.key] = burst lets recruit destination
-- resolution and disgorge scope per-network in O(1).
function M.recruit_setup_tick()
  local enemy_force = Force.get_enemy()
  local hive_force  = Force.get_hive()
  if not (enemy_force and hive_force) then return nil end
  local s = State.get()
  return {
    state             = s,
    tick              = game.tick,
    enemy_force       = enemy_force,
    hive_force        = hive_force,
    factor            = reach_factor(hive_force),
    bursts_by_network = resolve_bursts_by_network(s),
    hives             = Hive.all()
  }
end

-- Recruit eligible units around one network member (hive or hive_node) using
-- the shared per-tick context. Used by the unified scan dispatcher.
function M.recruit_at_member(entity, kind, ctx)
  if not (entity and entity.valid and ctx) then return end

  -- Resolve and refresh the network's recruit bucket. Anchor refresh of
  -- spawner_count happens here when `entity.unit_number == network.key`.
  local bucket, network = bucket_for_member(entity, ctx)

  if kind == "hive" then
    -- Per-network disgorge. Each burst's disgorge runs exactly once across
    -- the CASTER'S network's hives — NOT every hive on the surface. This
    -- is the MP fix: a burst by player A no longer dumps player B's
    -- storage chest into the world. The disgorged_flag on the burst gates
    -- re-entry across recruit ticks.
    local burst = (ctx.bursts_by_network and network and network.key)
                  and ctx.bursts_by_network[network.key]
                  or nil
    if burst
       and entity.surface
       and entity.surface.index == burst.surface_index
       and Pheromone.consume_disgorge_flag(burst) then
      local target  = burst.target_size or 1
      local factor  = (shared.pheromone_burst and shared.pheromone_burst.disgorge_cap_factor) or 3
      local cap     = math.max(1, math.floor(target * factor + 0.5))
      -- Scope to the network's own hives, not Hive.all() on the surface.
      for _, hive in pairs(network.hives or {}) do
        if hive and hive.valid and hive.surface
           and hive.surface.index == burst.surface_index then
          disgorge_hive_units(hive, burst.position, ctx.hive_force, cap)
        end
      end
    end
    local default_target = {entity = entity}
    local radius = shared.ranges.hive * ctx.factor
    recruit_around(entity, radius, default_target, ctx, bucket, network)
  elseif kind == "hive_node" then
    -- Default target for a node-recruited unit is the node itself; node-side
    -- absorption picks it up. Pheromone player and pheromone vents override
    -- per unit inside resolve_destination.
    local hive = M.cached_nearest_hive(entity, ctx.hives)
    local default_target = hive and {entity = entity} or nil
    if default_target then
      local radius = shared.ranges.hive_node * ctx.factor
      recruit_around(entity, radius, default_target, ctx, bucket, network)
    end
  end
end

-- Legacy bulk entry — runs over all members in one go. Retained for callers
-- that need a non-spread sweep (none today after the unified scan landed in
-- 0.9.0); the unified scan calls recruit_at_member directly instead.
function M.tick_recruitment()
  local ctx = M.recruit_setup_tick()
  if not ctx then return end

  for _, hive in pairs(ctx.hives) do
    M.recruit_at_member(hive, "hive", ctx)
  end
  for _, node_data in pairs(ctx.state.hive_nodes) do
    local node = node_data.entity
    if node and node.valid then
      M.recruit_at_member(node, "hive_node", ctx)
    end
  end
end

return M
