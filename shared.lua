local shared = {}

shared.force_name = "hivemind"
shared.permission_group = "hm-hive-director"
-- Transient permission group: same as the default director group but with
-- begin_mining allowed. Players are moved here for the duration of an
-- anchor's 30-second construction window so they can mine to cancel.
shared.permission_group_unlocked = "hm-hive-director-unlocked"
shared.creature_item_prefix = "hm-creature-"

shared.gui =
{
  join_button   = "hm-join-hive-button",
  reject_button = "hm-reject-hive-button"
}

-- Worm tier list, ordered small -> behemoth. Each tier produces a player item,
-- a ghost-proxy entity, and a tech that unlocks the recipe.
shared.worm_tiers = {"small", "medium", "big", "behemoth"}

local function worm_real(tier)  return tier .. "-worm-turret" end
local function worm_item(tier)  return "hm-" .. tier .. "-worm" end
local function worm_ghost(tier) return "hm-" .. tier .. "-worm-ghost" end
local function worm_recipe(tier) return "hm-" .. tier .. "-worm" end
local function worm_tech(tier)  return "hm-worms-" .. tier end

shared.entities =
{
  hive = "hm-hive",
  hive_node = "hm-hive-node",
  hive_lab = "hm-hive-lab",
  hive_storage = "hm-hive-storage",
  hive_worker = "hm-hive-worker",
  pollution_generator = "hm-pollution-generator",
  spawner_ghost = "hm-spawner-ghost",
  spitter_spawner_ghost = "hm-spitter-spawner-ghost",
  pheromone_vent = "hm-pheromone-vent"
}

shared.items =
{
  hive = "hm-hive",
  hive_node = "hm-hive-node",
  hive_lab = "hm-hive-lab",
  hive_spawner = "hm-biter-spawner",
  hive_spitter_spawner = "hm-spitter-spawner",
  pheromones = "hm-pheromones",
  pollution = "hm-pollution",
  pollution_science_pack = "hm-pollution-science-pack",
  pollution_generator = "hm-pollution-generator",
  pheromone_vent = "hm-pheromone-vent",
  promote_node = "hm-promote-node"
}

shared.recipes =
{
  hive = "hm-hive",
  hive_node = "hm-hive-node",
  hive_lab = "hm-hive-lab",
  hive_spawner = "hm-biter-spawner",
  hive_spitter_spawner = "hm-spitter-spawner",
  pheromones_on = "hm-pheromones-on",
  pollution_generator = "hm-pollution-generator",
  pheromone_vent = "hm-pheromone-vent",
  promote_node = "hm-promote-node"
}

shared.technologies =
{
  hive_spawners = "hm-hive-spawners",
  hive_labs = "hm-hive-labs",
  worms_small = "hm-worms-small",
  worms_medium = "hm-worms-medium",
  worms_big = "hm-worms-big",
  worms_behemoth = "hm-worms-behemoth",
  attraction_reach = "hm-attraction-reach",
  hive_supremacy = "hm-hive-supremacy",
  pheromone_vent = "hm-pheromone-vent",
  attack_group_size = "hm-attack-group-size"
}

-- Infinite attraction-reach tech: each level adds this fraction to the
-- recruitment radius, applied additively (level N => radius * (1 + N * step)).
shared.attraction_reach_step = 0.1

-- Helpers + per-tier name lookups for worms.
shared.worm = {}
for _, tier in pairs(shared.worm_tiers) do
  shared.worm[tier] =
  {
    real   = worm_real(tier),
    item   = worm_item(tier),
    ghost  = worm_ghost(tier),
    recipe = worm_recipe(tier),
    tech   = worm_tech(tier)
  }
end

-- Construction radius and recruitment radius are now distinct concepts.
-- `hive` and `hive_node` are construction / visibility radii (used by roboport
-- prototype + chart_area). `recruit` is the long-range scan for absorbable units.
-- All values are radii (half-extents). A radius of 50 gives a 100x100 box.
-- Each hive and each hive node also recruits within its own range, scaled
-- by the hm-attraction-reach tech (see script/creatures.lua).
shared.ranges =
{
  hive      = 50,    -- 100x100 build / visibility / recruit box
  hive_node = 25     -- 50x50  build / visibility / recruit box
}

shared.intervals =
{
  -- Note: intervals.recruit and intervals.absorb were removed in 0.9.0. The
  -- unified scan (intervals.scan) replaces both — recruit and absorb fire
  -- from inside Scan.tick on a work-spread rotation.
  supply         = 60,
  workers        = 6,    -- ghost-fulfilment dispatcher
  creep          = 3,
  labels         = 30,   -- pollution-display refresh on each hive
  loadout        = 60,   -- inventory + quickbar watchdog for hive directors
  supremacy      = 1,    -- creep-damage tick every frame (60 Hz). Anything slower lets vanilla tree regen partially restore between writes and the bar barely moves.
  scan           = 60,   -- unified per-hive scan + telemetry flush cadence (0.9.0)
  reconcile      = 600,  -- reconciler watchdog cadence (per-cache round-robin)
  forbidden_zone = 30    -- forbidden-zone enforcement per joined player
}

-- Maximum simultaneously-in-flight workers per hive. Workers are spawned on
-- demand by the dispatcher; exceeding this would queue jobs. There is no
-- "stocked" worker pool — workers don't exist until the dispatcher needs one.
shared.hive_workers_per_hive = 5
-- Distance (tiles) at which a worker is considered to have arrived at its
-- target ghost.
shared.workers_arrival_radius = 2
-- Ticks before a worker that hasn't reached its target is abandoned and the
-- job is requeued. ~60s at 60 UPS.
shared.workers_timeout_ticks = 60 * 60
-- Maximum requeue attempts before we give up on a ghost (its cost stays
-- charged; the ghost is destroyed silently so the queue doesn't spin).
shared.workers_max_attempts = 3

-- Pollution cost to build hive-tier structures via ghost placement.
-- Anything not listed here uses the recipe-derived formula in script/main.lua.
shared.build_costs =
{
  [shared.entities.hive_node]            = 100,
  [shared.entities.hive_lab]             = 150,
  [shared.entities.spawner_ghost]        = 500,
  [shared.entities.spitter_spawner_ghost] = 500
}
for _, tier in pairs(shared.worm_tiers) do
  -- Cost ramps small -> behemoth. Tunable.
  local tier_cost = ({small = 200, medium = 350, big = 600, behemoth = 1000})[tier]
  shared.build_costs[shared.worm[tier].ghost] = tier_cost
end

-- Maps ghost / proxy entity name -> player-facing item name when they differ.
shared.ghost_items =
{
  [shared.entities.spawner_ghost]         = shared.items.hive_spawner,
  [shared.entities.spitter_spawner_ghost] = shared.items.hive_spitter_spawner
}
for _, tier in pairs(shared.worm_tiers) do
  shared.ghost_items[shared.worm[tier].ghost] = shared.worm[tier].item
end

-- Per-item pollution factor used by the recipe-derived cost formula.
-- Unknown items fall through to `default_item_pollution_factor`.
shared.item_pollution_factors =
{
  ["wood"]                      = 1,
  ["coal"]                      = 1,
  ["stone"]                     = 1,
  ["iron-ore"]                  = 1,
  ["copper-ore"]                = 1,
  ["iron-plate"]                = 1,
  ["copper-plate"]              = 1,
  ["steel-plate"]               = 5,
  ["iron-stick"]                = 1,
  ["iron-gear-wheel"]           = 2,
  ["copper-cable"]              = 1,
  ["electronic-circuit"]        = 5,
  ["advanced-circuit"]          = 15,
  ["processing-unit"]           = 50,
  ["plastic-bar"]               = 3,
  ["sulfur"]                    = 2,
  ["battery"]                   = 5,
  ["explosives"]                = 5,
  ["pipe"]                      = 1,
  ["engine-unit"]               = 10,
  ["electric-engine-unit"]      = 25,
  ["flying-robot-frame"]        = 50,
  ["low-density-structure"]     = 30,
  ["lubricant"]                 = 1,
  ["water"]                     = 0,
  ["concrete"]                  = 1,
  ["refined-concrete"]          = 2,
  ["stone-brick"]               = 1
}
shared.default_item_pollution_factor = 2
shared.fallback_build_cost = 100

-- Debug pollution generator: emits equivalent of 1000 active coal miners.
shared.pollution_generator_per_tick = 10000 / 3600

shared.science =
{
  pollution_per_pack = 25
}

-- Recruitment throttling (0.9.0). The hive vacuums up biters at a rate that
-- scales with how many spawners (any force, hive-placed or wild) sit inside
-- the network's recruit-box union. Attack-group biters bypass the bucket.
shared.recruit =
{
  -- Trickle rate per spawner per second.
  per_spawner_per_second = 0.05,
  -- Token bucket cap = factor × R, where R = spawner_count × per_spawner_per_second.
  bucket_cap_factor = 10,
  -- When true, attack-group biters also consume tokens. Default false:
  -- pollution-driven biters bypass the throttle.
  gate_attack_groups = false,
  -- Max set_command calls per recruiter per scan pass for units the hive
  -- already owns (idle stragglers being sent home, redirects to a vent or
  -- burst). Units already walking somewhere hive-side are never
  -- re-commanded. Every command is a pathfinder request; the unbudgeted
  -- first 0.12.1 build issued ~4,300/s on a crowded save and froze every
  -- unit on the map. 40 per recruiter per second drains a crowd of
  -- thousands in a few minutes without starving the workers' paths.
  own_commands_per_pass = 40
}

-- How long a biter dispatched to war by a pheromone vent or burst stays a
-- "soldier": never absorbed, never walked home by a recruiter. The engine
-- disbands an attack group within seconds of dispatch (measured on 2.0.77),
-- so live group membership protects a unit for far too short a window — the
-- released members were being eaten by the nearest hive on the next scan.
-- See script/units.lua. 15 minutes is long enough to reach any reasonable
-- target and die trying; expired entries are pruned on the reconcile tick.
shared.soldier_ttl_ticks = 15 * 60 * 60

-- Anchor placement tunables. Construction time gives the player a window to
-- mine the in-progress hive and refund the item if they picked the wrong
-- spot. The anchor is permanent once construction completes.
shared.anchor =
{
  construction_ticks = 30 * 60   -- 30 seconds at 60 UPS
}

-- Promotion (multi-hive expansion) tunables.
shared.promotion =
{
  cost          = 1000,   -- pollution charged from the network on use
  search_radius = 20      -- tiles around the player to find the target node
}

-- Evolution-gated node count, exponential curve.
--   threshold(1)   = 0          (first node always free)
--   threshold(N>1) = evolution_step × growth_base ^ (N - 2)
--   growth_base    = (uncap_at_evolution / evolution_step) ^ (1 / (uncap_at_node - 2))
--
-- Defaults: node 2 needs evolution 0.05, node 50 needs ~0.90, growth_base
-- ≈ 1.0617. Above uncap_at_evolution (0.90) the gate lifts entirely so the
-- late-game curve can't demand thresholds beyond what evolution can ever
-- reach.
shared.network =
{
  evolution_step      = 0.05,
  uncap_at_node       = 50,
  uncap_at_evolution  = 0.90
}

-- Pheromone unlock. The hm-pheromones-on recipe is locked until the
-- world's enemy evolution crosses unlock_evolution. Default tracks the
-- first node-gate threshold so the hunting instinct arrives in step
-- with the player's first non-trivial expansion gate.
shared.pheromones =
{
  unlock_evolution = 0.05
}

-- Forbidden zone defaults. The runtime-global settings
-- (hm-forbidden-zone-chunk-radius, hm-forbidden-zone-scout-radius) override
-- these at runtime; these constants are the prototype defaults and the
-- fallback when settings aren't yet readable.
shared.forbidden_zone =
{
  chunk_radius = 2,
  scout_radius = 32
}

-- Player pheromone burst tunables. The arrival radius matches the
-- attack_area radius used to command recruited biters (see
-- script/creatures.lua command_unit_to_position) so any biter that engaged
-- the burst counts as "arrived" — a tighter radius would never converge
-- because attack_area lets units roam within it. The timeout is a hard cap
-- so a burst that never reaches X clears itself instead of permanently
-- diverting recruitment.
shared.pheromone_burst =
{
  arrival_radius     = 16,
  timeout_ticks      = 30 * 60,   -- 30 seconds at 60 UPS
  -- Multiplier on burst.target_size used to cap a single disgorge: the
  -- disgorge releases up to (target_size * factor) creatures from the
  -- network's primary chest, then stops, leaving the rest in storage.
  -- Without a cap, a chest with thousands of stored creatures locks the
  -- game on the find_non_colliding_position loop. 3× target_size is
  -- enough to fill the burst with margin for arrival losses.
  disgorge_cap_factor = 3
}

-- Pheromone Vent tunables (0.9.0). The vent attracts biters anchored to the
-- placing player's network, gathers them, and dispatches as an autonomous
-- attack group when the threshold is met.
shared.pheromone_vent =
{
  -- Base attack-group size before tech / mode multipliers.
  base_size      = 5,
  -- hm-attack-group-size infinite tech adds this much to base_size per level.
  tech_increment = 2,
  -- Per-vent mode multiplier on the tech-adjusted base size.
  mode_factor    = { small = 0.5, default = 1.0, large = 2.0 },
  -- Tile radius of the vent's gather ring: every groupless hive-force unit
  -- inside it counts toward the batch and is eligible for the next one.
  -- Must be >= the go_to_location radius biters walk in with (5, see
  -- script/creatures.lua command_unit_to_entity) or arrivals never
  -- register. Widened from 6 to 8 in 0.12.1 so a knot of biters parked at
  -- its own edge still counts; a 16-tile ring was tried first and reached
  -- far enough to scoop up biters merely walking past toward a nearby hive.
  arrival_radius = 8,
  -- A dispatch sends exactly attack_group_size_for(vent) biters — the batch
  -- size the mode markers and the Attack Group Size tech exist to tune. An
  -- interim 0.12.1 build sent the whole standing crowd (capped at 200) every
  -- cooldown, which on a nine-vent network was ~360 biters a second marching
  -- on the engineer. Surplus standing at a vent waits for the next wave.
  --
  -- Unless the crowd passes this multiple of the batch size, at which point
  -- the excess is walked home to be absorbed. Without the valve a vent fed
  -- faster than it fires grows an unbounded standing crowd.
  release_surplus_factor = 3,
  -- A vent will not order more creatures out of storage while a previous
  -- request is still walking in. This is how long it waits before writing
  -- that request off — a walker blocked by terrain, or spawned at a hive
  -- across a lake, must not stall the vent forever. Long enough for a
  -- genuinely distant hive to deliver; shorter and the vent double-orders.
  feed_timeout_ticks = 60 * 60,
  -- Upper bound on surplus units walked home per cooldown. Each is a
  -- pathfinder request; a 300-crowd drains in ~30 s at 50 per 5-second
  -- cooldown instead of flooding the pathfinder in one tick.
  max_release_per_wave = 50,
  -- Minimum ticks between dispatches per vent (5 s). Gives a dispatched
  -- group time to path away before the next batch may fire; without it a
  -- slow-to-move group was re-conscripted by the very next scan pass.
  dispatch_cooldown_ticks = 5 * 60,
  -- Tile radius for the engine's find_nearest_enemy search at dispatch
  -- time. No enemy presence within this range -> the vent holds its full
  -- batch (dormant, badge stays red) instead of minting idle groups.
  target_search_radius = 2000,
  -- Tile radius around the crafting player searched for the target vent
  -- when a vent-mode marker is crafted (mirrors shared.promotion.search_radius).
  mode_search_radius = 20
}

-- Pheromone Vent mode markers (0.12.0). Crafting one consumes the marker and
-- retunes the closest vent on the player's network (Vent.on_mode_crafted).
-- Names and mechanics follow the original 0.9.0 plan ("Mode markers deferred
-- to a follow-up" — this is the follow-up).
shared.vent_modes = {"small", "default", "large"}
shared.vent_mode_marker = {}
for _, mode in pairs(shared.vent_modes) do
  shared.vent_mode_marker[mode] = "hm-pheromone-mode-" .. mode
end

-- Hive Supremacy: damage applied to non-hive entities standing on creep,
-- once researched. Lifetimes in seconds (the scan runs every
-- shared.intervals.supremacy ticks); damage per tick is computed from each
-- entity's max_health so a tree dies in ~tree_lifetime seconds and a building
-- in ~building_lifetime seconds regardless of prototype hp.
shared.supremacy =
{
  tree_lifetime         = 30,
  building_lifetime     = 60,
  -- Pollution burst released into the world when a tree dies on creep, used
  -- as a fallback when the tree prototype lacks emissions / pollution data.
  tree_pollution_default = 50,
  -- Tech research cost (Pollution Science Packs).
  research_packs        = 200,
  -- Candidate cache rebuild cadence (ticks per hive). Damage tick still runs
  -- every shared.intervals.supremacy ticks, but the candidate find is amortised
  -- across this much wider window — most ticks are pure cache walk + damage.
  candidate_scan        = 600
}

shared.creep_tile = "hm-creep"

-- Creep matches build/visibility: hive 100x100 box, hive_node 50x50.
shared.creep_radius =
{
  hive      = 50,
  hive_node = 25
}

-- Placement attempts per creep call (every shared.intervals.creep ticks).
-- Each attempt picks a random direction + radius; failed attempts (already
-- creep, water, void) are silently dropped.
shared.creep_tiles_per_call =
{
  hive      = 12,
  hive_node = 4
}

-- Creep recede settings. When a hive or hive_node is removed, the creep it
-- placed must revert to the underlying terrain unless another surviving
-- source still covers the tile. A naive synchronous walk of the bounding
-- box would be ~10K get_tile calls per hive death; instead we queue jobs
-- and drain them on the creep tick. recede_tiles_per_call is the budget
-- per drain (every shared.intervals.creep ticks); raise for faster visual
-- recede at the cost of per-tick budget.
shared.creep =
{
  recede_tiles_per_call = 500
}

shared.creature_roles =
{
  attract = "attract",
  store = "store",
  consume = "consume"
}

function shared.creature_item_name(unit_name)
  return shared.creature_item_prefix .. unit_name
end

-- Read a boolean setting. Tries startup first, then runtime-global. The
-- caller doesn't need to know the setting_type; this function returns
-- false either if the setting isn't declared at all or if it's off.
-- Cheap; no caching needed (one or two table lookups per call).
function shared.feature_enabled(name)
  if not settings then return false end
  if settings.startup and settings.startup[name] then
    return settings.startup[name].value == true
  end
  if settings.global and settings.global[name] then
    return settings.global[name].value == true
  end
  return false
end

function shared.creature_unit_name(item_name)
  if type(item_name) ~= "string" then return nil end
  if item_name:sub(1, #shared.creature_item_prefix) ~= shared.creature_item_prefix then return nil end
  return item_name:sub(#shared.creature_item_prefix + 1)
end

-- True if the given tile name is the mod's creep tile.
function shared.is_creep_tile(tile_name)
  return tile_name == shared.creep_tile
end

-- Read a runtime-global int setting with a default fallback. Used by the
-- forbidden-zone tunables — players can flip them mid-save via Mod
-- settings → Runtime and the next tick picks up the change.
function shared.setting_int(name, default_value)
  if not (settings and settings.global and settings.global[name]) then
    return default_value
  end
  local v = settings.global[name].value
  if type(v) ~= "number" then return default_value end
  return v
end

return shared
