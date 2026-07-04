-- Hive force, permission group, and recipe/tech enable matrix.

local shared = require("shared")
-- State is imported at module top on purpose: build_always_enabled used to
-- require() it lazily at call time, and Factorio 2.0 raises "Require can't
-- be used outside of control.lua parsing" on every runtime require — the
-- surrounding pcall swallowed the raise, so the pheromones unlock flag was
-- never read and the recipe never enabled. Same crash class as the 0.9.2 /
-- 0.11.2 fixes; this one hid behind the pcall. No cycle: state.lua imports
-- nothing.
local State  = require("script.state")

local M = {}

-- Recipes always available to anyone on the hive force, independent of
-- any tech.
--   * hm-hive is NEVER in this set — anchor binding is permanent, so the
--     hive item is only ever handed out once per player by
--     Anchor.ensure_hive_available (initial grant + post-collapse re-grant).
--   * hm-pheromones-on is gated on state.pheromones_unlocked — the recipe
--     unlocks once evolution crosses shared.pheromones.unlock_evolution.
--   * hm-pollution-generator is gated on the hm-debug-vent startup setting.
local function build_always_enabled()
  local list = {}
  -- Pheromones unlock is stateful; see the State import note at the top of
  -- this file for why the previous lazy require silently broke this branch.
  local s = State.get()
  if s and s.pheromones_unlocked then
    list[#list + 1] = shared.recipes.pheromones_on
  end
  -- Debug pollution vent is off by default; only expose the recipe when
  -- the startup setting flips it on.
  if shared.feature_enabled("hm-debug-vent") then
    list[#list + 1] = shared.recipes.pollution_generator
  end
  return list
end

-- Get or create the hivemind force. New forces are mutually friend +
-- cease-fired with `enemy` (so recruited biters mingle with vanilla biters
-- without fighting) and with `spectator` if it exists.
function M.get_hive()
  local force = game.forces[shared.force_name]
  if force then return force end
  force = game.create_force(shared.force_name)
  local enemy = game.forces.enemy
  force.set_cease_fire(enemy, true)
  force.set_friend(enemy, true)
  enemy.set_cease_fire(force, true)
  enemy.set_friend(force, true)
  if game.forces.spectator then
    force.set_cease_fire(game.forces.spectator, true)
    force.set_friend(game.forces.spectator, true)
    game.forces.spectator.set_cease_fire(force, true)
    game.forces.spectator.set_friend(force, true)
  end
  return force
end

function M.get_enemy()
  return game.forces.enemy
end

-- Read the enemy force's evolution factor for `surface`. Centralised
-- because the Factorio 2.0 binding requires dot syntax with `surface` as
-- the only argument — Lua's colon syntax expands to two args, which the
-- binding rejects with "Expected 0 or 1 arguments but 2 were given". The
-- 0.11.0 release shipped the colon form and silently returned 0 from the
-- pcall, locking the evolution gate at threshold-of-zero everywhere; this
-- is the fix. pcall remains as a safety net against future API shifts.
function M.read_evolution(surface)
  local enemy = game.forces.enemy
  if not (enemy and surface) then return 0 end
  local ok, value = pcall(enemy.get_evolution_factor, surface)
  if ok and type(value) == "number" then return value end
  return 0
end

-- Default permission group used by hive directors. Blocks every action a
-- god-controller could take to mine, drop, or transfer items. Players are
-- moved to the "unlocked" group below for the duration of an anchor
-- construction window (see anchor.lua) so they can mine to cancel; outside
-- that window they live here.
function M.get_permission_group()
  local group = game.permissions.get_group(shared.permission_group)
  if group then
    -- Migrate older saves: re-assert the begin_mining block in case a
    -- previous build (briefly, in error) flipped it off.
    group.set_allows_action(defines.input_action.begin_mining, false)
    group.set_allows_action(defines.input_action.begin_mining_terrain, false)
    return group
  end
  group = game.permissions.create_group(shared.permission_group)
  group.set_allows_action(defines.input_action.begin_mining, false)
  group.set_allows_action(defines.input_action.begin_mining_terrain, false)
  group.set_allows_action(defines.input_action.drop_item, false)
  group.set_allows_action(defines.input_action.fast_entity_transfer, false)
  group.set_allows_action(defines.input_action.inventory_transfer, false)
  group.set_allows_action(defines.input_action.stack_transfer, false)
  group.set_allows_action(defines.input_action.cursor_transfer, false)
  return group
end

-- Transient permission group used ONLY during a player's 30-second anchor
-- construction window. Same restrictions as the default director group
-- EXCEPT begin_mining / begin_mining_terrain are allowed so the player can
-- mine their in-progress anchor to cancel + refund. Anchor lifecycle code
-- moves players between the two groups; outside the construction window
-- nobody is in this group.
function M.get_permission_group_unlocked()
  local group = game.permissions.get_group(shared.permission_group_unlocked)
  if group then return group end
  group = game.permissions.create_group(shared.permission_group_unlocked)
  group.set_allows_action(defines.input_action.drop_item, false)
  group.set_allows_action(defines.input_action.fast_entity_transfer, false)
  group.set_allows_action(defines.input_action.inventory_transfer, false)
  group.set_allows_action(defines.input_action.stack_transfer, false)
  group.set_allows_action(defines.input_action.cursor_transfer, false)
  -- begin_mining + begin_mining_terrain intentionally left allowed.
  return group
end

local function is_hive_tech(name)
  -- All techs added by this mod are namespaced "hm-"; vanilla and other
  -- mods' techs are not. The hive directorate's tree shows only hive
  -- research, so we disable everything else on the hive force. Disabled
  -- techs are hidden from the tech-tree GUI in 2.0 (their default
  -- visible_when_disabled is false).
  return name:sub(1, 3) == "hm-"
end

-- Disable every recipe and every non-hive tech, then re-enable the always-on
-- recipes plus anything whose tech is already researched. Idempotent — safe
-- to call from on_init, on_configuration_changed, and after force creation.
function M.configure(force)
  if not (force and force.valid) then return end
  for _, recipe in pairs(force.recipes)      do recipe.enabled = false end
  for _, tech   in pairs(force.technologies) do
    tech.enabled = is_hive_tech(tech.name)
  end

  for _, name in pairs(build_always_enabled()) do
    if force.recipes[name] then force.recipes[name].enabled = true end
  end

  local function on_tech(tech_name, recipe_names)
    local tech = force.technologies[tech_name]
    if tech and tech.researched then
      for _, rname in pairs(recipe_names) do
        if force.recipes[rname] then force.recipes[rname].enabled = true end
      end
    end
  end
  on_tech(shared.technologies.hive_spawners,
          {shared.recipes.hive_node, shared.recipes.hive_spawner, shared.recipes.hive_spitter_spawner, shared.recipes.promote_node})
  on_tech(shared.technologies.hive_labs,     {shared.recipes.hive_lab})
  on_tech(shared.technologies.pheromone_vent,
          {shared.recipes.pheromone_vent,
           shared.vent_mode_marker.small,
           shared.vent_mode_marker.default,
           shared.vent_mode_marker.large})
  for _, tier in pairs(shared.worm_tiers) do
    on_tech(shared.worm[tier].tech, {shared.worm[tier].recipe})
  end
end

return M
