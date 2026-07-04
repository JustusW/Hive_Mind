local shared = require("shared")

local subgroup_pheromones = "production-machine"
local subgroup_other = "intermediate-product"

-- All hive-tier recipes are zero-ingredient cursor stamps. The pollution cost
-- is charged from the hive network at placement time (script/main.lua →
-- consume_network_pollution), not from the player. See design.md §
-- "Cost charging".

local recipes =
{
  -- Hive: free starter. Always available.
  {
    type = "recipe",
    name = shared.recipes.hive,
    localised_name = {"recipe-name." .. shared.recipes.hive},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.hive, amount = 1}}
  },
  -- Hive Node: gated by hm-hive-spawners (auto-completed on first hive placement).
  {
    type = "recipe",
    name = shared.recipes.hive_node,
    localised_name = {"recipe-name." .. shared.recipes.hive_node},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.hive_node, amount = 1}}
  },
  -- Hive Lab: gated by hm-hive-labs (auto-completed when creep first spreads).
  {
    type = "recipe",
    name = shared.recipes.hive_lab,
    localised_name = {"recipe-name." .. shared.recipes.hive_lab},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.hive_lab, amount = 1}}
  },
  -- Biter spawner: gated by hm-hive-spawners. Player item places a proxy ghost;
  -- the worker dispatcher materialises the proxy and Build.on_built swaps it
  -- for a real biter-spawner.
  {
    type = "recipe",
    name = shared.recipes.hive_spawner,
    localised_name = {"recipe-name." .. shared.recipes.hive_spawner},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.hive_spawner, amount = 1}}
  },
  -- Spitter spawner: gated by hm-hive-spawners alongside the biter version.
  {
    type = "recipe",
    name = shared.recipes.hive_spitter_spawner,
    localised_name = {"recipe-name." .. shared.recipes.hive_spitter_spawner},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.hive_spitter_spawner, amount = 1}}
  },
  -- Pheromone Vent (0.9.0): gated by hm-pheromone-vent tech (prereq Small Worms).
  -- Free to place; intermediate-product subgroup, alongside the other hive buildings.
  {
    type = "recipe",
    name = shared.recipes.pheromone_vent,
    localised_name = {"recipe-name." .. shared.recipes.pheromone_vent},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.pheromone_vent, amount = 1}}
  },
  -- Debug pollution generator: free, prototype-disabled. Force.configure on
  -- the hive force re-enables it via the always-enabled set when the
  -- hm-debug-vent startup setting is on; every non-hive force inherits the
  -- disabled default. Previously enabled = true at the prototype, which
  -- leaked the recipe to the engineer's player force regardless of the
  -- setting (see design.md "Debug fixtures").
  {
    type = "recipe",
    name = shared.recipes.pollution_generator,
    localised_name = {"recipe-name." .. shared.recipes.pollution_generator},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.pollution_generator, amount = 1}}
  },
  -- Promote Node: zero-ingredient marker recipe. Like Release Pheromones,
  -- the result item is consumed on craft (Promote.on_crafted). The actual
  -- pollution cost is charged from the network at use time, not as a
  -- recipe ingredient — this lets the cost be a single tunable
  -- (shared.promotion.cost) and lets us refund it if no eligible target is
  -- found near the player. Auto-unlocks alongside hive_spawners on first
  -- anchor completion.
  {
    type = "recipe",
    name = shared.recipes.promote_node,
    localised_name = {"recipe-name." .. shared.recipes.promote_node},
    subgroup = subgroup_pheromones,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.promote_node, amount = 1}}
  },
  -- Release Pheromones: one-shot burst trigger. Crafting this recipe locks
  -- a temporary attractor at the player's position; the resulting
  -- hm-pheromones item is consumed on receipt by Pheromone.on_crafted.
  -- The item only exists because Factorio recipes need a result.
  {
    type = "recipe",
    name = shared.recipes.pheromones_on,
    localised_name = {"recipe-name." .. shared.recipes.pheromones_on},
    subgroup = subgroup_pheromones,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.items.pheromones, amount = 1}}
  }
}

-- Worm tier recipes: one per tier, gated by the matching tech.
for _, tier in pairs(shared.worm_tiers) do
  local w = shared.worm[tier]
  recipes[#recipes + 1] =
  {
    type = "recipe",
    name = w.recipe,
    localised_name = {"recipe-name." .. w.recipe},
    subgroup = subgroup_other,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = w.item, amount = 1}}
  }
end

-- Pheromone Vent mode markers (0.12.0): zero-ingredient marker recipes,
-- consumed on craft (Vent.on_mode_crafted). Production tab alongside
-- Release Pheromones / Promote Node per the crafting-menu rule. Unlocked
-- with the hm-pheromone-vent tech.
for _, mode in pairs(shared.vent_modes) do
  recipes[#recipes + 1] =
  {
    type = "recipe",
    name = shared.vent_mode_marker[mode],
    localised_name = {"recipe-name." .. shared.vent_mode_marker[mode]},
    subgroup = subgroup_pheromones,
    enabled = false,
    energy_required = 0.5,
    ingredients = {},
    results = {{type = "item", name = shared.vent_mode_marker[mode], amount = 1}}
  }
end

data:extend(recipes)
