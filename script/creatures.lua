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
local Pheromone = require("script.pheromone")
local Units     = require("script.units")
local Disgorge  = require("script.disgorge")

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

-- ── Group membership ─────────────────────────────────────────────────────────
-- See script/units.lua: parent_group_of reads LuaCommandable.parent_group,
-- in_dispatched_group is the hive-force "one of our marching groups" test
-- that recruiters, absorbers, and the vent all share.

local parent_group_of = Units.parent_group_of
-- Why a hive-force unit must be left alone: "group" | "soldier" | nil.
local protection      = Units.protection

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
       and M.is_for_role(unit, shared.creature_roles.store)
       -- Soldiers and live group members are not food (script/units.lua).
       and not protection(unit, hive_force) then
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
       and M.is_for_role(unit, shared.creature_roles.store)
       -- Soldiers and live group members are not food (script/units.lua).
       and not protection(unit, hive_force) then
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

-- True if an enemy-force `unit` is currently part of an engine attack group
-- (pollution-driven). These bypass the trickle bucket — recruiting them
-- feels proportional to the player's pollution emission. Backed by
-- parent_group_of; the probe counters show up on the [recruit] line.
local function is_attack_group_member(unit)
  local group = parent_group_of(unit)
  Telemetry.bump_probe(group and "ag_hit" or "ag_miss")
  return group ~= nil
end

-- Recruit-box union scaled by the Attraction Reach factor. `network.bbox`
-- is the unscaled construction union — network identity must not move
-- with research — but the trickle counts nests inside the *recruit* reach,
-- which the tech extends. Before 0.12.1 the count read the unscaled box,
-- so Reach levels widened the pull circle without adding a single nest to
-- the income; the tech looked like it did nothing. Computed from the
-- members each refresh: cheap, and it needs no cache invalidation when a
-- Reach level completes.
local function recruit_bbox(network, factor)
  if not factor or factor == 1 then return network.bbox end
  local x_min, y_min, x_max, y_max
  for _, m in ipairs(network.members or {}) do
    local e = m.entity
    if e and e.valid then
      local px, py = e.position.x, e.position.y
      local r = (m.range or 0) * factor
      if not x_min then
        x_min, y_min, x_max, y_max = px - r, py - r, px + r, py + r
      else
        if px - r < x_min then x_min = px - r end
        if py - r < y_min then y_min = py - r end
        if px + r > x_max then x_max = px + r end
        if py + r > y_max then y_max = py + r end
      end
    end
  end
  if not x_min then return network.bbox end
  return {{x_min, y_min}, {x_max, y_max}}
end

-- Number of nests that actually feed this network: spawners inside SOME
-- member's own reach box, not merely inside the network's enclosing
-- rectangle.
--
-- `network.bbox` (and the scaled union above) is one axis-aligned rectangle
-- spanning min→max over every member. For a sprawling network — 60 members
-- chained across the map — that rectangle covers enormous territory no hive
-- or node comes near, and every wild nest in the gaps was counted as income.
-- A field save reported `spawners=136`, R=6.8/s (~400 biters/minute) from a
-- network whose members could not possibly reach that many nests. The
-- requirements are explicit ("wild nests inside a Hive's or Node's box"), so
-- the rectangle is only a query hint; membership is decided per member.
--
-- One engine call over the union, then a Chebyshev containment test per
-- spawner against each member — the same test Network.covers uses, so the
-- count matches the boxes the player sees charted. O(spawners × members) in
-- Lua once per network per refresh; a few thousand comparisons a second at
-- the scale above, against an engine query that was happening anyway.
local function count_nests(network, factor, surface)
  local found = surface.find_entities_filtered{
    area = recruit_bbox(network, factor),
    type = "unit-spawner"
  }
  if not found or #found == 0 then return 0 end
  local members, total = network.members or {}, 0
  for _, spawner in ipairs(found) do
    local p = spawner.position
    for _, m in ipairs(members) do
      local e = m.entity
      if e and e.valid then
        local r = (m.range or 0) * (factor or 1)
        local dx = e.position.x - p.x
        local dy = e.position.y - p.y
        if (dx < 0 and -dx or dx) <= r and (dy < 0 and -dy or dy) <= r then
          total = total + 1
          break
        end
      end
    end
  end
  return total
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
  -- (smallest unit_number). One unit-spawner scan over the reach-scaled
  -- bbox union per network per refresh cycle — cheap relative to
  -- per-member scans.
  if member.unit_number == network.key and network.bbox then
    bucket.spawner_count = count_nests(network, ctx.factor, member.surface)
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
--   2. The recruiter's default `target` (the recruiter itself or a fallback).
--
-- Pheromone vents are deliberately NOT a destination here (0.12.1). They
-- used to be: any freshly recruited biter was handed to the nearest non-full
-- vent on its network. That made vents feed off wild spawners instead of the
-- hive — war cost the pool nothing, the creatures visibly came from nests
-- rather than from the hive, and a handful of vents intercepted nearly the
-- whole recruitment stream, so little was ever absorbed. Vents now pull the
-- bodies they need out of storage instead (vent.lua → feed_from_storage), so
-- a recruit's only destination is a hive or node, and attacking is paid for
-- out of the same stock that pays for building.
local function resolve_destination(unit, default_target, ctx, network)
  if ctx.bursts_by_network and network and network.key then
    local burst = ctx.bursts_by_network[network.key]
    if burst and unit and unit.valid
       and unit.surface and unit.surface.index == burst.surface_index then
      return {position = burst.position}
    end
  end
  return default_target
end

-- Recruit (and reassign) any eligible units inside `radius` of `recruiter`,
-- commanding each toward `target`. `target` is either an entity (walked to
-- via go_to_location with radius 5) or a position table {position = {...}}
-- (walked to via go_to_location with radius 1, used for pheromone players).
--
-- The unit's current command table, or nil when it has none / is idling.
-- A finished go_to_location leaves the unit with no command (or a wander),
-- which is the "standing around" state we want to detect. pcall'd like
-- parent_group_of: per-candidate hot path, must degrade to "unknown".
local IDLE_COMMAND = {
  [defines.command.wander] = true,
  [defines.command.stop]   = true
}
local function current_command(unit)
  local commandable = unit.commandable
  if not commandable then return nil end
  local ok, cmd = pcall(function() return commandable.command end)
  if not ok or not cmd or IDLE_COMMAND[cmd.type] then return nil end
  return cmd
end

-- Squared distance from `unit` to a target ({entity=} or {position=}).
local function target_dist2(unit, target)
  local p = target.position or (target.entity and target.entity.valid and target.entity.position)
  if not p then return math.huge end
  local dx = unit.position.x - p.x
  local dy = unit.position.y - p.y
  return dx * dx + dy * dy
end

-- True if `cmd` (a Command table) already walks the unit to `target`.
local function heading_to(cmd, target)
  if not (cmd and cmd.destination) then return false end
  local p = target.position or (target.entity and target.entity.valid and target.entity.position)
  if not p then return false end
  local dx = cmd.destination.x - p.x
  local dy = cmd.destination.y - p.y
  return dx * dx + dy * dy <= 4
end

-- Per-candidate gate (0.9.0, reworked 0.12.1). Outcomes, in order:
--   held     — one of ours already marching in a dispatched attack group
--              (vent / burst). Untouched: no token, no command. Re-commanding
--              it would pull it out of its group; see in_dispatched_group.
--   settled  — one of ours, not grouped, and either already walking
--              somewhere hive-side or already standing at its target.
--              Left alone. The first 0.12.1 build re-commanded every own
--              unit on every scan pass: 4,340 set_command calls per second
--              in the field, each of which restarts the unit's path, so
--              nothing ever moved and the flooded pathfinder starved the
--              hive workers too ("can't build, everything is frozen").
--   own      — one of ours, not grouped, idle (no command) or in need of a
--              redirect because a burst / non-full vent now claims it.
--              Re-commanded without a token — that was paid on the original
--              flip — but under a per-pass budget (recruit.own_commands_per_pass)
--              so a crowd of thousands drains at a pathfinder-friendly rate.
--   deferred — own unit that would have been commanded, but the budget for
--              this pass is spent. Picked up on a later pass.
--   group    — enemy-force member of an engine attack group. Bypasses the
--              bucket (pollution-driven recruitment, requirements →
--              Recruitment) unless shared.recruit.gate_attack_groups is set.
--   trickle  — any other enemy-force unit: costs one token, or is skipped.
-- Per-candidate destination resolution considers pheromone vents on the
-- recruiter's network.
local function recruit_around(recruiter, radius, default_target, ctx, bucket, network)
  local enemy_force = ctx.enemy_force
  local hive_force  = ctx.hive_force
  local own_budget  = shared.recruit.own_commands_per_pass or 40
  Telemetry.bump_op("find")
  local units = recruiter.surface.find_entities_filtered{
    position = recruiter.position, radius = radius, type = "unit"
  }
  for _, unit in pairs(units) do
    if unit.valid
       and (unit.force == enemy_force or unit.force == hive_force)
       and M.is_for_role(unit, shared.creature_roles.attract) then
      local kind, target
      if unit.force == hive_force then
        -- "group" = marching in a live group; "soldier" = dispatched to war,
        -- whose group the engine may already have torn down. Both are off
        -- limits to recruiters and absorbers alike (script/units.lua).
        local why = protection(unit, hive_force)
        if why then
          kind = (why == "group") and "held" or "soldier"
        else
          target = resolve_destination(unit, default_target, ctx, network)
          local diverted = target ~= default_target
          local cmd      = current_command(unit)
          if target_dist2(unit, target) <= 25 then
            kind = "settled"                       -- already there
          elseif cmd and (not diverted or heading_to(cmd, target)) then
            kind = "settled"                       -- already walking hive-side
          elseif own_budget <= 0 then
            kind = "deferred"
          else
            own_budget = own_budget - 1
            kind = "own"
          end
        end
      elseif (not shared.recruit.gate_attack_groups) and is_attack_group_member(unit) then
        kind = "group"
      elseif bucket and bucket.tokens >= 1 then
        bucket.tokens = bucket.tokens - 1
        kind = "trickle"
      end

      if kind == nil then
        Telemetry.bump_recruit("skipped")
      elseif kind == "held" or kind == "soldier"
          or kind == "settled" or kind == "deferred" then
        Telemetry.bump_recruit(kind)
      else
        if unit.force == enemy_force then unit.force = hive_force end
        target = target or resolve_destination(unit, default_target, ctx, network)
        if target.position then
          command_unit_to_position(unit, target.position)
        else
          command_unit_to_entity(unit, target.entity)
        end
        Telemetry.bump_recruit(kind)
        Telemetry.bump_op("recruit")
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
      -- Disgorge.release flags each released creature a soldier, so the
      -- hive that just spat them out cannot absorb them again on the next
      -- scan pass — the burst equivalent of the vent feed.
      for _, hive in pairs(network.hives or {}) do
        if hive and hive.valid and hive.surface
           and hive.surface.index == burst.surface_index then
          Disgorge.release(hive, burst.position, cap, ctx.hive_force, "attack")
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

return M
