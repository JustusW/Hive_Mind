# Hive Mind Reworked — Design Notes

Implementation choices and engine-level details that the requirements doc deliberately leaves out. Read [requirements.md](requirements.md) first.

## Forces

- One `hivemind` force. All hive players, all recruited creatures, all script-spawned biters live here.
- Mutual cease-fire and friend with `enemy` and `spectator` forces.
- The friend flag is what lets recruited biters mingle with vanilla biters without fighting.

## Player controller

- `set_controller({type = defines.controllers.god})` on join.
- Inventory is cleared on join, on respawn, and on any change to gun / ammo / armor inventories.
- A custom permission group blocks mining, dropping, and inventory transfer actions.
- Mining attempts queue the entity for re-creation and print a chat message.
- Deconstruction marking is intercepted and cancelled.

## GUI

- Two sibling buttons live in a private `hm-button-flow` under `player.gui.top`: **Join the Hive** and **Reject the Hive**. We avoid `mod_gui`'s shared frame so destroying the flow on commit also destroys the bordered container — no empty box left behind. Both buttons carry tooltips stating the permanence up front, and both are **two-step** (0.12.0): the first click arms the button (caption flips to an explicit confirm line, style turns red), only a second click commits, and arming one disarms the other. No expiry timer — the armed state is itself the warning, and `update_hive_buttons` rebuilds pristine buttons on player-created / config-changed.
- Rejection persists in `state.rejected_players[index]` and prints `gui.hm-hive-rejected` to that player.
- A small per-player read-out lives in `player.gui.top` (a sibling flow alongside the hive buttons) showing `[item=hm-pollution] N` where N is the pollution capacity of the network covering the player's first hive. Refreshed every `shared.intervals.labels` ticks, recoloured green / amber / red by health. Per-player GUI elements only sync to the owning client, so the read-out doesn't generate cross-client packet traffic the way the previous in-world render-object labels did. The earlier per-hive floating label is gone — render-object updates were a measurable MP cost (every label write was broadcast to every client every tick window) and the visible clutter on the hive entity was unwelcome anyway. The read-out carries a tooltip (0.12.0) showing the network's nest count and trickle rate (read from the recruit bucket's `spawner_count`, dirty-checked on the same `tags` mechanism) — the persistent surface for the nests-scale-income rule, distinguishing "earning slowly" from "earning nothing".
- Cap recomputation is dirty-checked: the previous value is stored on the player's GUI state; we only call `Network.hives_for_position` + `Cost.pollution_capacity` when the watchdog ticks. The per-player iteration replaces the old per-hive iteration, so for a single player with one hive the label tick now does one network resolution per cadence instead of one per hive.
- Clicking on a hive opens its hidden storage chest's inventory rather than the (empty) roboport GUI: `Director.on_gui_opened` intercepts `gui_type.entity` for `shared.entities.hive` and reassigns `player.opened` to the chest. The roboport prototype is kept for its construction-zone overlay and dashed connection lines, but the inventory the player cares about is the chest.

## Director loadout

- A watchdog tick every `shared.intervals.loadout` ticks ensures every hive director has at least one of every currently-buildable item in their main inventory and pins them to the quickbar in a stable order.
- "Currently buildable" means the gating recipe is enabled on the hive force. New buildings unlocked by research therefore appear in the loadout within a watchdog tick (or immediately on join / respawn).
- After a successful placement the cursor is auto-refunded (cursor first, main inventory fallback) so the player can keep dropping buildings without re-crafting.

## Building map

| Player item | Built entity | Notes |
|---|---|---|
| `hm-hive` | `hm-hive` | Roboport prototype, 0 robot / 0 material slots (kept for the build-zone overlay and dashed connection lines, not for bots). Storage lives in an adjacent passive-provider chest; clicking the hive routes to that chest's GUI. Visually: scaled-up vendored gleba-spawner ("egg raft") with its original Space Age coloration. Build / visibility: 100×100 box. |
| `hm-hive-node` | `hm-hive-node` | Roboport prototype, 0 robot / 0 material slots. Visual: vendored small gleba-spawner at original scale. Build / visibility: 50×50 box. |
| `hm-hive-lab` | `hm-hive-lab` | Lab prototype. Visual: vendored Biolab at original scale. Only accepts `hm-pollution-science-pack`. |
| `hm-biter-spawner` | vanilla `biter-spawner` | Player places a tinted proxy ghost (`hm-spawner-ghost`); `on_built_entity` swaps it for a real `biter-spawner` on the enemy force. |
| `hm-spitter-spawner` | vanilla `spitter-spawner` | Same proxy mechanic via `hm-spitter-spawner-ghost`. |
| `hm-{tier}-worm` | vanilla `{tier}-worm-turret` | Same proxy mechanic, one ghost per tier. |
| `hm-pollution-generator` | `hm-pollution-generator` | Debug pollution emitter, free to place. |
| `hm-pheromone-vent` | `hm-pheromone-vent` | Recoloured hive-node prototype (deep-red tint). Hive force, no creep growth, no recruitment range, no storage, no construction zone. Buildable anywhere; no placement-zone check. Free to place. **Walk-through**: `collision_mask = {layers = {}}` so gathering biters stand on it instead of being shouldered out of the ring by the inherited roboport box; collision and selection boxes match the rendered small gleba-spawner. See "Pheromone vent" section. |

## Visual style

Every hive-side entity is a sprite swap. The hive itself uses a vendored copy of the Space Age **gleba-spawner** ("egg raft") sprite, scaled up but left in its original colors, so it looks the same whether or not Space Age is enabled. Hive nodes use the vendored small gleba-spawner at original scale and original colors. Hive labs use the vendored Biolab at original scale and original colors. Storage chests, biter/spitter spawner proxies, and worm proxies use the biter-spawner sprite tinted in their respective hues. Hive workers use vendored Space Age small-wiggler run graphics and sounds. No roboport, vanilla lab, or chest sprites should appear.

The vendored helper only exposes `hm-*` prototypes and asset paths under `__Hive_Mind_Reworked__`; it does not register `gleba-spawner` or `small-wriggler-pentapod`, so enabling Space Age alongside the mod does not create duplicate prototype-name conflicts.

Color anchors: hive = orange-red, hive node = teal, hive lab = purple, hive storage = orange-red, biter spawner proxy = orange-red, spitter spawner proxy = lime, worm proxies = purple shades by tier, pheromone vent = deep red.

Hive tracking is backed by runtime state but treats actual `hm-hive` and `hm-hive-node` entities on the hive force as authoritative recovery data. On load/config changes and before network-sensitive scans, the runtime reconciles state from the world: missing hives are linked back to a player bucket, missing nodes are restored to `hive_nodes`, invalid references are removed, and hive storage records are recreated without discarding valid chests. This keeps construction range, recruitment, creep growth, and one-hive replacement working after save/load.

Crafting menu placement: the pheromone burst recipe, the Promote Node recipe (`hm-promote-node`), and the pheromone-vent mode markers (`hm-pheromone-mode-{small,default,large}`) live in the production tab via the `production-machine` subgroup. Every other hive recipe (including `hm-pheromone-vent`) lives in the intermediate products tab via the `intermediate-product` subgroup. Item subgroups (e.g. `hm-hive` item is `defensive-structure`) are not constrained to match their recipes; the director's quickbar is fixed and refilled by the loadout watchdog, so item subgroups affect nothing the player browses.

The `Release Pheromones` recipe (`hm-pheromones-on`) is the player-facing trigger for the single-shot pheromone burst (see "Player pheromone burst"). It still produces an `hm-pheromones` item as a craft result, but the item is consumed immediately on receipt and exists only because Factorio recipes need a result. There is no Withdraw recipe — the burst is bounded and re-crafting cancels.

## Hive workers

The hive worker is a `unit` (real Space Age small wriggler when available, base-game unit fallback otherwise, hive-force) commanded by a script-side dispatcher. There is no roboport-driven build pipeline: the hive prototype keeps `robot_slots_count = 0` and does no native auto-building. Every ghost is fulfilled by a worker that walks from the nearest hive to the build site, calls `surface.create_entity{raise_built = true}` to materialise it, and is removed on arrival. If Space Age is loaded, the matching wiggler corpse is spawned; otherwise the worker simply vanishes rather than showing a biter corpse.

- `hm-hive-worker` is based on `small-wriggler-pentapod` when Space Age is loaded, falling back to `small-biter` otherwise; vendored Space Age small-wiggler run graphics, icon, and sounds are applied in both cases. Visible, ground-bound, friendly with enemy/spectator/hivemind. Health is high but not invulnerable.
- `Workers.queue(ghost)` enqueues a pending materialisation. `fulfill_ghost` calls this after passing the tech / obstruction / consume guards — the chest insert + bot pickup hand-off is gone.
- `Workers.tick()` runs every `shared.intervals.workers` ticks. It validates each pending job (ghost still valid, worker still valid, target still in range), spawns a worker at the closest in-network hive when capacity allows, and checks each in-flight worker's distance to its target. Within `shared.workers_arrival_radius` tiles of the ghost the worker calls `surface.create_entity` for the ghost's entity name (with `raise_built = true`), destroys the ghost, and removes the worker via `Hive.spawn_worker_corpse`.
- A worker that doesn't reach its target inside `shared.workers_timeout_ticks` is abandoned (killed) and its job is requeued so a fresh worker can try.
- Capacity per hive: `shared.hive_workers_per_hive`. State lives at `state.worker_jobs[ghost_unit_number] = {ghost, worker, hive, deadline}`.
- Worker death (gameplay attack, hive destroyed, etc.) cleans up via the existing `on_entity_died` handler, which drops the job back on the queue.

## Storage

- Invariant: **at most one `hm-hive-storage` chest per network**, owned by the network's primary hive (smallest `unit_number` among the network's hives). Non-primary hives do not have chests. Earlier versions kept one chest per hive with all-but-primary always empty by construction; every aggregator (`Network.item_count`, `Network.insert`, `Cost.pollution_capacity`, `Cost.convert_creatures`, `Cost.consume`) walked the full hive list and short-circuited on the empty ones. All aggregators now route through `Network.primary_chest_in(hives)`, which finds the smallest-unit_number hive once and returns its chest — single inventory access, no fan-out.
- The chest holds:
  - `hm-creature-<unit-name>` items — one per absorbed unit, hidden.
  - `hm-pollution` items — hidden currency, stack 10000.
- Chest is `not-blueprintable` and `not-deconstructable`. Inspectable but not meant to be managed.
- Visually a tinted spawner — no chest sprite.
- Chest re-homing on primary change:
  - **New hive added to an existing network**: do NOT create a chest. If the new hive becomes the network's primary (its `unit_number` is smaller than the current primary's), the chest is re-homed by `Network.ensure_chest_at_primary(any_member)`, which is the public entry point for enforcing the invariant. Internally it walks the network's hives, drains every non-primary chest into the primary's via `Hive.move_chest_contents`, and destroys the old chests.
  - **New isolated hive (no network)**: create a chest at it.
  - **Hive death, survivor exists**: if the dying hive was the primary, pick the new primary among survivors and re-home the chest. If the dying hive was non-primary, no chest action — there was none.
  - **Hive death, no survivor**: existing release-and-collapse path (chest contents respawn as live units, chest destroyed).
  - **Promote node → hive**: same as "new hive added"; usually doesn't change the primary because new hives get high unit_numbers, but handle the rare case symmetrically.
- Network split via bridge death: if a `hive_node` death splits the network into disjoint fragments, the fragment containing the existing chest keeps it; any orphaned fragment with hives but no chest is detected and gets a fresh empty chest at its own primary on the next reconciler pass (see "Performance — reconciler watchdog"). The frequency is low enough that an event-driven splitter pass would be more code than it's worth.
- On `on_configuration_changed`, the runtime walks all networks, ensures each has exactly one chest at its current primary, merges and destroys duplicates, and creates one if missing. This is also the migration path for saves that pre-date this invariant (every old hive's chest existing → reduced to per-network primaries).

## Network resolver

- A "network" is the set of hive + hive-node entities whose construction radii overlap, scoped to the hive force and the same surface.
- Cost reads and writes route through the network's primary chest (the only chest in the network — see "Storage").
- `Network.hives_for_position(surface, position, reach)` accepts an optional `reach` parameter: the seed check uses `s.range + reach` instead of `s.range`. With `reach = 0` (default), the position must be inside an existing structure's box. With `reach = shared.ranges.hive_node`, the position only has to be close enough that the new node's own range would overlap the network — used so the player can extend the network outward by chaining nodes without having to rebuild from inside the previous range. `Cost.placement_reach(entity_name)` returns this value: zero for everything except the hive node.

## Anchor placement

Anchor binding is permanent — the `hm-anchor-binding` startup boolean has been removed in this version. All the code paths that used to branch on `shared.feature_enabled("hm-anchor-binding")` (Force.configure's always-enabled list, Build.on_built's hive branch, Director.join's grant call, Death.on_removed's re-grant) now run unconditionally. The legacy `on_legacy_hive_placed` path is gone. The save migration in `on_configuration_changed` strips any in-flight legacy `hm-hive` items and (for saves with multiple hives per player from the legacy path) grandfathers them — they all stay, the player just can't craft more. The `hm-hive` recipe is removed from the always-enabled set entirely.

- The `hm-hive` recipe is removed from the always-enabled set and is not unlockable. Players can never craft a hive item. The only way to obtain one is via `Anchor.ensure_hive_available(player)`, called from `Director.join` and from the network-collapse pass. The function is idempotent: it inserts a single `hm-hive` item into the player's main inventory only if they currently have **no** hive item, **no** hive entity (anchor or promoted), and **no** pending construction. Re-joins, double-calls, or transient states can't produce a duplicate item.
- The hive force is endless. When all of a player's hives die (network collapse), `Anchor.ensure_hive_available(player)` is called from the collapse handler so the player gets a fresh hive item and can re-anchor. Losing the network still costs them everything else (chest contents, creep, position) — only the right to play continues.
- The `hm-hive` entity is locked via `entity.minable = false` (wrapped in `pcall` for forward-compat) when construction completes. The default director permission group blocks mining at the input layer. During the 30-second construction window the placing player is swapped to a sibling "unlocked" permission group so they can mine to cancel; once construction completes (or the pending record is otherwise cleared) they are swapped back. See "Cancellation path" below for the swap mechanism and the mine-handler interaction.
- Placement flow:
  - `Build.on_built` recognises `hm-hive` placements. The hive entity is created normally, its storage chest is created normally, and a record is appended to `state.pending_anchor_constructions[unit_number] = { entity, owner_player_index, deadline_tick = game.tick + shared.anchor.construction_ticks }`.
  - The hive is flagged in its storage record with `building_until_tick = deadline_tick`. While `game.tick < building_until_tick`, the hive is treated as inert: recruitment skips it (Scan.tick checks the flag), creep growth skips it (Creep.tick checks the flag), labels render "Constructing… Ns", and the lab recipe / pheromone-vent unlock auto-completes do not fire from this hive yet.
  - A chat message is printed to the placing player at on_built time: `{"message.hm-anchor-construction-started"}` ("Hive construction started. It is extremely hard to move and will permanently bind your hive to this position. Construction takes 30 seconds.").
  - Cancellation path during the 30-second window: the player may mine the in-progress hive to refund the `hm-hive` item. The mechanism is a transient permission-group swap, not a script-side fallback — directors are blocked from mining at the input layer by default and stay that way for the entire rest of the game.
    - Two permission groups exist: `hm-hive-director` (default; `begin_mining` + `begin_mining_terrain` blocked alongside the drop/transfer blocks) and `hm-hive-director-unlocked` (same blocks except `begin_mining` + `begin_mining_terrain` are allowed). Players are normally in the default group.
    - `Anchor.start_construction` moves the placing player to the unlocked group when the pending record is written. `Anchor.cancel` (called from `Director.on_player_mined_entity` on mine-cancel and from `Death.on_removed` on combat-destroyed pending anchors) and the `complete` branch of `Anchor.tick` move the player back to the default group. `Anchor.reconcile_permission_groups` re-syncs every joined player on `on_configuration_changed` as a belt-and-braces against save/load drift. Group changes route through `Safe.call("anchor.permission_group", …)` because controller-type quirks have historically tripped `LuaPlayer.permission_group` writes.
    - While a player is in the unlocked group, the only minable hive-side entity in their world is their own in-progress anchor (live hives are `minable = false`; nodes/labs/vents only exist after the anchor completes). So the unlocked window is effectively single-target by world state, not by permission-group conditioning.
    - When the player does mine the in-progress anchor, `Director.on_player_mined_entity` checks `state.pending_anchor_constructions[unit_number]` and `building_until_tick > game.tick`. If both hold, it calls `Anchor.cancel(unit_number)` (which restores the default permission group and drops the pending record), destroys the now-orphaned storage chest (recruitment is gated by `building_until_tick` so the chest is empty), calls `Hive.untrack(entity)` to drop the in-memory tracking, leaves `event.buffer` alone so the mined `hm-hive` item flows into the player's main inventory, prints `{"message.hm-anchor-construction-cancelled"}`, and sets a same-tick `anchor_cancel_pending` flag. `Director.on_player_mined_item` consults that flag and skips its usual strip-the-item step so the refund survives.
  - The escape hatch exists so the player gets a warning + a brief decision window before locking in their anchor for the run; without it, the chat warning would be cosmetic. Once `building_until_tick` clears (construction completes, `entity.minable = false` is set), the hive is permanently non-minable as before AND the player is moved back to the default mining-blocked permission group.
  - On each on_tick the runtime scans `state.pending_anchor_constructions` for entries whose `deadline_tick <= game.tick`. For each: clear `building_until_tick`, lock mining via `entity.minable = false` (wrapped in `pcall` for forward-compat against runtime API quirks across Factorio versions), trigger creep auto-research (`hm-hive-spawners` if not already), and remove the entry.
- If the entity dies (combat, etc.) during construction, the pending record is dropped in the existing `on_entity_died` handler and the player gets nothing back — the same as losing a finished anchor (consistent with the "anchor-loss is catastrophic" design).
- `state.pending_anchor_constructions` lives in `storage`, so a 30-second placement survives save/load — the deadline_tick is absolute against `game.tick`.

## Hive promotion (multi-hive expansion)

- New recipe `hm-promote-node` produces an `hm-promote-node` marker item. Recipe is unlocked when the first hive finishes construction (auto-research alongside `hm-hive-spawners`). Pollution cost = `shared.promotion.cost` (initial 1000), charged from the network on craft (the recipe ingredient list reads `hm-pollution × cost`).
- The marker item is consumed via `on_player_used_capsule`-style handling (or the existing item-on-target pattern used by vent mode markers). When the player applies it on a `hm-hive-node` they own (in their network), the script:
  - Validates: target entity is an `hm-hive-node`, on the player's network (resolved via `Network.resolve_at`), not currently in a pending construction.
  - Records the target's position, network membership, and storage record ties (nodes have no storage of their own — promotion gives the new hive a fresh storage chest).
  - Destroys the node, creates an `hm-hive` at the same position, runs the standard chest-attach + storage-record path. Skips the 30-second construction; promoted hives are live immediately. (The 30s timer exists to make the anchor decision deliberate; a promotion is already deliberate by virtue of the pollution cost + targeting action.)
  - Marks the new hive's storage record with `is_promoted = true`. The flag distinguishes promoted hives from the anchor for future code paths (e.g. if demotion is added later) but currently has no behavioural effect — both anchor and promoted hives are non-minable through the director permission group, and storage-merge / collapse semantics treat them identically.
- Promotion is one-way. There is no demote-back-to-node action in the current spec. If the user wants demotion later it can be added as a separate marker recipe; the `is_promoted` flag is already in place to support it.
- Promoted hives **do not** count toward the evolution gate. The gate counts only `hm-hive-node` entities. Promoting a node removes one from the count and replaces it with a hive (which contributes its 100×100 recruit box to spawner_count math but does not occupy a node slot).
- Storage merge on hive death: when a hive dies and another hive on the same network survives, the dead hive's chest contents are transferred to a surviving hive's chest before destruction (existing `release_hive_contents` is replaced by a "merge into surviving network member" path). The network only collapses (orphans destroyed, creatures disgorged) when the **last** hive dies. This makes promoted hives genuine redundancy — the network's loss condition is `forall(hives_in_network).destroyed`, not `anchor.destroyed`.

## Evolution-gated node count

Evolution gating is permanent — the `hm-evolution-gate` startup boolean has been removed. `Build.on_built`'s hive_node branch always runs `pass_node_evolution_gate`. The Promote-Node handler also always runs the check.

- Exponential threshold curve. The Nth node placement requires `enemy_force.evolution_factor >= threshold(N)` where:
  - `threshold(N) = 0` for `N <= 1` (first node is always free).
  - `threshold(N) = evolution_step × growth_base ^ (N - 2)` for `N >= 2`.
  - `growth_base = (uncap_at_evolution / evolution_step) ^ (1 / (uncap_at_node - 2))`, computed at runtime from the tunables (no need to store the literal base).
  - Defaults: `evolution_step = 0.05`, `uncap_at_node = 50`, `uncap_at_evolution = 0.90`.
  - With defaults: `growth_base = (0.90 / 0.05) ^ (1 / 48) = 18^(1/48) ≈ 1.0617`. Threshold for node 2 is 0.05; node 10 is ~0.081; node 25 is ~0.21; node 50 is 0.90.
- **Uncap rule**: when the current per-surface evolution `>= uncap_at_evolution` (0.90), the gate lifts entirely — no further threshold check, the player can place unbounded nodes. Without this, the late-game exponential would demand thresholds above 1.0 for N > 50, which evolution can never reach.
- The count is **only** the number of `hm-hive-node` entities in the network. Hives (anchor and promoted) do not count. Promoting a node converts that node into a hive, removing one from the count.
- Enforcement lives in `Build.on_built` for both `hm-hive-node` placements and the `hm-promote-node` marker handler. When the gate fails:
  - Refund the placement (cancel and return the item to the player's cursor / main inventory).
  - Print `{"message.hm-node-evolution-gated", required_evolution, current_evolution, n}` to the placing player. Existing chat-error helpers in build.lua handle this.
- The cap reads the *post-placement* count (i.e. placing the 4th node requires the threshold for N=4), so the threshold for the 1st is 0 (always passes) and the maximum reachable count is `floor(1 + max_evolution / evolution_step) = 21` at evolution 1.0 with the default step.
- Existing nodes loaded from saves under the old rules: not retroactively destroyed. Only new placements are checked.
- The check is per-network, not per-surface or global — separate networks (e.g. an anchor + a far promoted hive that's no longer node-connected back to the anchor) each have their own count. (In practice the anchor permanence + reach rules keep the network connected, so this distinction rarely matters.)
- **Chain-reach network resolution**: the gate's network resolution must use `Network.hives_for_position(surface, position, shared.ranges.hive_node)` (i.e., pass the node's own range as reach), then resolve the full network via `Network.resolve_at` at one of the returned hive positions. A naked `Network.resolve_at(surface, placement_position)` returns nil whenever the player chains nodes outward — the new node sits just outside the parent network's box, so no existing structure's range covers the placement position, the "existing nodes" count comes back as 0, and the threshold becomes `0 × evolution_step = 0`, which any current evolution passes. That bug let players chain unlimited nodes regardless of the gate.
- A "recruiter" is any hive or hive node. Recruit radius is `shared.ranges.hive * reach_factor` for hives and `shared.ranges.hive_node * reach_factor` for nodes, where `reach_factor = 1 + completed_attraction_reach_levels * shared.attraction_reach_step`.

### Token bucket

- `state.recruit_buckets[network_key] = { tokens, last_tick, spawner_count, spawner_count_tick }`. Network key = smallest `unit_number` among hive + hive-node entities in the network. Pheromone vents are members of the network (resolved via placer) but do not contribute to the key — they have no recruit range and their lifecycle is tied to the placer's hive.
- Trickle rate `R = spawner_count × recruit.per_spawner_per_second`.
  - `spawner_count` = number of `unit-spawner` entities (any force) inside the network's recruit-box union **scaled by the Attraction Reach factor** (hive 100×100 + hive-node 50×50, each half-extent × `reach_factor`; pheromone vents contribute zero box). `recruit_bbox(network, factor)` in `script/creatures.lua` derives the scaled union from `network.members` at refresh time — `network.bbox` itself stays unscaled because network identity must not move with research, and computing from members means no cache invalidation when a Reach level completes. Before 0.12.1 the count read the unscaled `network.bbox`, so Reach levels widened the pull circle without ever adding a nest to the income — the tech was invisible to the player.
  - Refresh on the unified scan tick that owns the network's anchor hive. Cache between refreshes; recompute on `on_configuration_changed`.
- Refill on each scan tick: `tokens = min(cap, tokens + R × dt)`, `dt = (tick - last_tick) / 60`. `cap = recruit.bucket_cap_factor × R` (= 10 × R with the current default). When `R` changes, `tokens` clamps to the new cap.
- Per candidate (0.12.1), first match wins:
  - `grouped = unit.commandable.parent_group ~= nil` — `LuaCommandable.parent_group` is the Factorio 2.0 property ("The unit group this commandable is a member of, if any"). Read through a raw `pcall` in `parent_group_of`; a raise counts `ag_err` and reads as "not grouped". The 0.9.x probes used `commandable.unit_group` / `commandable.group`, which don't exist, so the bypass below was dormant until this rewrite.
  - hive force AND `grouped` → **held**: no token, no command. This is one of our own dispatched attack groups (vent or burst) marching past. `set_command` on a member replaces its group command (the API documents `add_member` as "the same effect as setting a group command"), so re-commanding peeled members off every group that crossed a hive's or node's recruit circle, walked them to the recruiter, and absorbed them — the field report was "biters get vacuumed into the node infinitely". `absorb_at_hive` / `absorb_at_node` apply the same `in_dispatched_group` guard so a group pathing through the 6-tile absorb ring is not eaten either.
  - hive force, not grouped, and either within 5 tiles of its resolved destination or already carrying a command (and, if a burst / non-full vent claims it, already heading there) → **settled**: left alone. The first 0.12.1 build re-commanded every own unit on every pass — 4,340 `set_command` calls per second on a crowded save. Each call restarts the unit's path, so nothing on the map moved, and the flooded pathfinder starved the hive workers ("can't build, everything is frozen").
  - hive force, not grouped, idle or needing a redirect → **own**: re-commanded (to the vent / burst, or home) with no token — the token was paid on the original flip — under a budget of `recruit.own_commands_per_pass` (40) per recruiter per pass. Beyond the budget the unit is **deferred** to a later pass. A crowd of thousands standing outside the 6-tile absorb ring therefore drains at ~40 path requests per second per recruiter instead of all at once. (A `release_excess` wave from a holding vent is capped the same way, `pheromone_vent.max_release_per_wave` = 50 per cooldown.)
  - enemy force AND `grouped` AND `not recruit.gate_attack_groups` → **group**: recruit, no token cost (pollution-driven bypass).
  - else if `tokens >= 1` → decrement, **trickle**.
  - else → **skipped** cleanly (no force flip, no command).
  - A unit released by the engine when its group finishes is groupless again, so it is re-collected the next time it wanders into a recruit circle — the "come home" behaviour is unchanged.
- Force flip + command issue stay atomic per unit.
- Stale keys pruned on `on_configuration_changed`. New networks start at full cap.

### Destination resolution

Priority when picking the destination of a recruited biter:

1. Active player pheromone burst (singleton position; see "Player pheromone burst"). Overrides every other destination on every surface.
2. Hive (recruiter is a hive, target is the hive).
3. Hive node fallback (recruiter is a hive node, target is the nearest hive on the surface — nodes have no chest, so absorption only happens at hives).

Pheromone vents are **not** in this list (0.12.1). They used to sit at priority 2, taking any freshly recruited biter for which they were the nearest non-full vent on the network. That made a vent feed off wild spawners: war cost the pool nothing, the creatures visibly came from nests instead of from the hive, and on a nine-vent network almost the whole recruitment stream was intercepted before anything could be absorbed. Vents now pull their bodies out of storage instead — see "Pheromone vent → Feeding from storage" — so a recruit's only destination is a hive or node.

## Player pheromone burst

Bursts are **per-player and network-scoped**. Each player on the hive force can have at most one live burst, keyed by their `player_index`. A burst only diverts recruitment / disgorge in the caster's own network — other players' networks are untouched.

- State: `state.active_pheromones[player_index] = { caster_player_index, surface_index, position = {x,y}, target_size, gather_count, seen_units = {}, started_tick, disgorged }` or absent. Replaces the earlier singleton `state.active_pheromone` (a 0.10.x bug surfaced in MP — one caster's burst affected every player's recruitment and triggered every hive on the surface to disgorge).
- Trigger: the player crafts the `hm-pheromones-on` recipe. The recipe still produces an `hm-pheromones` item; on `on_player_crafted_item` the script (a) clears the player's prior entry in `state.active_pheromones`, then (b) writes a new entry with `caster_player_index = event.player_index`, `surface_index = player.surface.index`, `position = player.position`, `target_size = pheromone_vent.base_size + tech_increment × completed_levels`, `gather_count = 0`, `seen_units = {}`, `started_tick = game.tick`, `disgorged = false`. The crafted item is consumed in the same tick — it has no in-world function.
- Re-crafting while the same caster's burst is live and gathering simply overwrites their entry. Other players' bursts are unaffected. Re-crafting after dispatch is unrelated to the dispersed group; the new craft starts a clean gather.
- Caster-network resolution: each recruit/setup tick the script walks the active bursts and resolves the network that each burst's `caster_player_index` currently belongs to (via `state.hives_by_player[caster] → first hive → Network.cached_for_member(hive).key`). This map (`bursts_by_network_key[network.key] = burst`) is rebuilt every setup tick — if the caster's hive shifts (legacy re-place, promotion, network split) the burst's target network keeps up. Bursts whose caster has no surviving hive at that moment are inert for recruitment but still tick toward timeout.
- Destination integration: `resolve_destination` in `script/creatures.lua` consults `ctx.bursts_by_network[network.key]` (the network of the recruiter). If a burst is associated with the recruiter's network, the unit is commanded to that burst's position via `attack_area` (radius 16). Other players' bursts in unrelated networks are not seen by this lookup, so a burst from player A never diverts biters being recruited in player B's network.
- Disgorge: when a recruit tick hits a hive whose network has an associated burst (in `ctx.bursts_by_network`), and that burst's `disgorged` flag is still false, the disgorge runs across `network.hives` only — NOT every hive on the surface. Each hive in that network disgorges up to `target_size × shared.pheromone_burst.disgorge_cap_factor` creatures from the network's primary chest, then sets `burst.disgorged = true`. Other networks' chests are untouched.
- Arrival counting: `Pheromone.tick` walks `state.active_pheromones`. For each live burst it does one `find_entities_filtered{ position, radius = shared.pheromone_burst.arrival_radius, force = hive_force, type = "unit" }` at the burst's own position. The burst uses the wider `pheromone_burst.arrival_radius` (default 16 tiles) rather than `pheromone_vent.arrival_radius` (3 tiles) because the burst commands biters via `attack_area` with radius 16 — a 3-tile arrival check would never converge. New `unit_number`s join `seen_units`; `gather_count` increments. When `gather_count >= target_size`: the script creates a hive-force unit group at the burst position, adds every in-radius hive-force unit (excluding `hm-hive-worker`, pcall-guarded per unit), makes the group autonomous via `group.set_autonomous()` (pcall fallback `start_moving()` — see the vent dispatch rationale), and clears that single entry from `state.active_pheromones`. Other players' bursts continue independently.
- Persistence: `state.active_pheromones` lives in `storage`, so save/load preserves in-progress gathers. `surface_index` is stored (not the LuaSurface).
- Hard timeout: each burst tracks its own `started_tick`. `Pheromone.tick` clears any burst whose `game.tick − started_tick > shared.pheromone_burst.timeout_ticks` (default 30 × 60 = 30 seconds) without dispatch. The 30-second cap matches the player-visible duration of the warning chat message; in practice a productive burst reaches `target_size` well inside the window.
- Migration from singleton: `on_configuration_changed` calls `Pheromone.reset`, which clears `state.active_pheromone` (legacy singleton) if present and initialises `state.active_pheromones = {}` via the state backfill. In-flight singleton bursts at the moment of upgrade are dropped — a one-time loss that beats trying to attribute the orphan burst to a specific player.

## Pheromone vent

- Tracked: `state.pheromone_vents[unit_number] = { entity, placer_player_index, gather_count, mode, last_dispatch_tick }` (plus the badge render fields). `gather_count` is recomputed live on every scan pass — see "Gathering and dispatch". The 0.12.0 `seen_units` / `dispatched_units` id lists are gone; `Vent.migrate_gather_state` strips them from old saves in `on_configuration_changed`.
- Ghost placement (0.12.0): an `entity-ghost` of the vent bypasses the cost / worker pipeline entirely — the generic path would charge `fallback_build_cost` for a free building, demand a covering network, and lose the placer through the `player_index = nil` worker re-entry. `fulfill_ghost` special-cases it: tech gate + obstruction guard, then instant materialisation registered with the true placing player (same hiveless-placement rule as direct placement).

### Network membership via placer

- At placement, `placer_player_index` is captured from `event.player_index` and stored. The vent's runtime network is resolved on demand by looking up the placer's current hive: `state.hives_by_player[placer_player_index]` → first hive → its `network_key`.
- If the placer has no hive at placement time, the vent is destroyed on the same tick (`entity.destroy({ raise_destroy = true })` and a chat message). No tracking entry is written.
- If the placer's hive is later destroyed without replacement, the vent is collected as part of the network-collapse pass (its resolved network has no surviving hive → orphaned → destroyed).
- If the placer repositions the hive (mine + place), the vent's resolved network follows the new hive automatically — no per-vent migration step needed because lookup is dynamic.

### Feeding from storage

`script/disgorge.lua` is the shared "turn stored creatures back into living units" path, used by both the vent feed and the player burst (creatures.lua). Units always spawn **at the hive** and travel from there, so the player sees the swarm leave the hive, and the cost lands on the network's stock.

- `feed_from_storage(record, standing, size, hive_force)` runs inside `scan_one_vent` whenever the vent is short of a batch. It resolves the source hive via `nearest_network_hive` — the **nearest** hive of the vent's own network on the vent's surface — checks `Disgorge.available` (creature items in the network's primary chest), and releases `min(size - standing, stock)` creatures with `Disgorge.release(..., "walk")` — `go_to_location` at the vent with radius 5, which lands them inside the 8-tile gather ring. Stock always leaves the network's single shared chest, so the hive choice only decides where the bodies appear and how far they walk; `placer_hive` would have returned the placer's first tracked hive, which on a promoted multi-hive network can be the far side of the map.
- **One outstanding request per vent.** `Disgorge.release` returns the units it created; the vent keeps them in `record.inbound` (a `unit_number → LuaEntity` map) and refuses to order more while any are still on the road. `pending_inbound` prunes entries each scan: dead units drop, and arrivals drop because an arrived unit appears in `standing` (the ring scan is the arrival test, so no second distance check is needed). Without this the vent re-ordered on every scan pass while the first batch walked, emptying the chest for one dispatch.
- `record.inbound_deadline` (`pheromone_vent.feed_timeout_ticks`, 60 s) writes a request off, so a walker blocked by terrain or spawned at a hive across a lake cannot stall the vent forever. Long enough for a genuinely distant hive to deliver; shorter and the vent double-orders.
- Skipped when the surface has no engineer presence (`find_dispatch_target` returns nil) — otherwise stock would be spent minting batches that could only be walked home again — and skipped when the chest is empty. An empty pool therefore means no attacks, which is the intended cost.
- Every released creature is flagged a soldier by `Disgorge.release`, so the hive that just spat it out cannot absorb it again on the next scan pass. Without that the feed was a refund loop.
- The burst path uses the same function with `"attack"` mode (`attack_area`, radius 16), which also fixes burst-disgorged creatures being re-absorbed by their own hive.

### Gathering and dispatch

- Arrival scan runs on the unified-scan cadence (see "Performance — unified scan"). Each tick processes a fraction of vents on a rotating index. Per processed vent: one `find_entities_filtered{ position = vent.position, radius = pheromone_vent.arrival_radius, force = hive_force, type = "unit" }`, filtered in Lua to the **standing** set — units that are not hive workers and have no `parent_group` (see `script/units.lua`). `gather_count = #standing`, recomputed every pass. This is a **live count (0.12.1)**, not the 0.12.0 monotonic arrivals counter: a unit still marching in a group (this vent's last dispatch, a burst, another vent) is invisible to the vent, and a groupless unit idling in the ring for any reason is always counted and always eligible for the next dispatch. The 0.12.0 `seen_units` / `dispatched_units` id lists were the second half of the stuck-crowd bug — a biter a recruiter had peeled out of its group and walked back to the vent was already in both lists, so it was neither counted nor ever dispatched again, and hundreds accumulated around a vent showing `10/10` (the first half, the recruiter peeling, is fixed in "Recruitment → Per candidate").
- When `#standing >= attack_group_size_for(vent)` and the per-vent cooldown (`pheromone_vent.dispatch_cooldown_ticks`, default 300) has elapsed since `last_dispatch_tick`:
  - Target selection is tiered (`Vent.find_dispatch_target`): `find_nearest_enemy` within `pheromone_vent.target_search_radius` (default 2000) for best routing, then a surface-wide limit-1 scan for any military-target engineer entity, then any engineer entity at all — distance never strands a full vent. Only a surface with zero engineer presence produces `dispatch_hold no_engineer_presence_on_surface`: **one batch is kept** (badge stays red; the vent reads as full to the destination resolver so recruiters stop feeding it) and any surplus beyond `size` is walked to the nearest hive via `go_to_location` to be absorbed (`release_excess`). Without the release, a holding vent on an engineer-less surface accumulated every biter that ever reached it. Retry next cooldown.
  - `group = surface.create_unit_group{ position = vent.position, force = hive_force }`, then `add_member` for exactly **`size`** standing units — one batch, however many are standing. An interim 0.12.1 build sent the entire crowd (capped at 200) per cooldown; on a nine-vent network that was ~360 biters a second marching on the engineer, and it made the batch size the mode markers and Attack Group Size tech exist to tune meaningless. `add_member` is pcall-guarded per unit — a unit that joined another script group since the scan must not abort the dispatch. Zero accepted members → the empty group is destroyed and the cooldown still starts.
  - Every accepted member is flagged a **soldier** (`Units.mark_soldier`, see "Soldiers" below). Leftovers stay for the next wave; if the leftover crowd exceeds `pheromone_vent.release_surplus_factor × size` (3×) the excess is walked home by `release_excess` — the valve that stops a vent fed faster than it fires from growing an unbounded standing crowd.
  - Dispatch order chain (0.12.0): the group gets `attack_area` at the engine-picked target (radius 32, `distraction.by_enemy` so it fights whatever it meets en route) plus `start_moving()`. `set_autonomous()` is only the fallback if the command API shifts: field telemetry proved autonomy alone is a successful no-op for a script force (`autonomous=true` on every dispatch, group never moved — no pollution context for the engine's attack-group routing). The burst dispatch in pheromone.lua uses the same chain.
  - After dispatch `gather_count = #standing - added` so the badge and destination resolver reflect the departure immediately; the next scan recomputes it anyway. The members are grouped now, so nothing recounts or re-conscripts them while they path away — the cooldown only spaces the waves. A group that the engine later releases (command finished, group disbanded) leaves its members groupless wherever they stand; if that is inside a recruit box they are collected as "own" units, and if it is inside a vent ring they are simply the next batch.
  - Readiness badge: a render-object text `gathered/size` floats above each vent (red when full) — the player-facing readiness indicator. Dirty-checked on (gather, size), so quiet vents generate no render writes; the object is attached to the entity and dies with it. Dispatch telemetry logs `autonomous=<bool>` so the set_autonomous probe result is visible in the field.

### Modes

- `mode ∈ {small, default, large}`.
- `tech_adjusted_base = pheromone_vent.base_size + pheromone_vent.tech_increment × completed_levels`.
- `attack_group_size_for(vent) = round(tech_adjusted_base × pheromone_vent.mode_factor[vent.mode])`.
- `mode_factor = { small = 0.5, default = 1.0, large = 2.0 }`.
- Set via marker recipes `hm-pheromone-mode-{small,default,large}` (production tab, zero-ingredient, unlocked with the `hm-pheromone-vent` tech). Crafting one consumes the marker and writes the mode onto the closest vent within `pheromone_vent.mode_search_radius` (default 20 tiles) of the player. The vent must answer to the crafting player's network — same placer is accepted directly, otherwise the placer's and crafter's resolved network keys must match. No GUI. (Deferred in the 0.9.0 implementation commit; landed 0.12.0.)

### Pheromone vent risks

- **Friendly fire on dispatch** — resolved via in-game testing on hive-only worlds, with vents placed in the immediate vicinity of the hive and existing spawners. The engine routes the dispatched group toward player infrastructure as intended; vanilla nests and hive-side spawners are not engaged thanks to the hive↔enemy friend flag. No `command.target_filter` override needed.
- **Disconnect**: vent's `placer_player_index` resolves via `state.hives_by_player`; if the player's hive entry persists across disconnect the vent keeps working, otherwise it's orphaned on the next collapse pass.

## Build cost

- `shared.build_costs[entity_name]` is an explicit override table for hive-tier entities.
- `Cost.unit_pollution_value(unit_name)` is memoised by name. Prototype data doesn't change at runtime, so the lookup of `prototypes.entity[name].absorptions_to_join_attack.pollution` runs at most once per unit name per session. Called from `convert_creatures` and `pollution_capacity` — both hot paths during high-throughput recruitment.
- Anything else: `cost = sum(ingredient.amount * shared.item_pollution_factors[ingredient.name])` from the recipe that produces the entity's place-item.
- For spawners and worms, the cost is keyed on the proxy entity. The post-swap real entity does not re-charge.

## Cost charging

- `Cost.pollution_capacity(hives)` reads the network's primary chest (via `Network.primary_chest_in`) and sums its existing pollution items plus the value of every stored creature. Read-only; used as a pre-check before any spend.
- `Cost.consume(surface, position, amount)` resolves the network, computes capacity, and only mutates state on the success path. If capacity is short it returns `false, "insufficient", {need, have}` without converting any biters.
- `Cost.convert_creatures` consumes the minimum number of biters needed to reach the target — no surplus burn.
- **Direct path**: `on_built_entity` for a real entity → charge runs first; failure refunds the item and destroys the entity. On success the cursor item is refunded AND the just-placed entity is destroyed and replaced with an `entity-ghost` of the same name at the same position, then queued in `Workers`. The worker walks over and materialises it via `surface.create_entity{raise_built = true}`. This makes direct and ghost placements behave identically — every build is animated by a worker walking out of the nearest hive. The hive itself is the exception: it stays direct-placed because no workers exist before the first hive lands.
- **Ghost path**: `on_built_entity` for an `entity-ghost` → `fulfill_ghost` runs tech / obstruction / consume guards. On success the ghost is enqueued via `Workers.queue` for a hive worker to walk to and materialise. Any failure destroys the ghost so the world doesn't accumulate dead ghosts.
- Failure messages report the actual gap: `Insufficient pollution: __have__ / __need__ (have / need).`

## Obstruction guard

- The hive does not deconstruct trees, rocks, or cliffs.
- `placement_obstructed(entity)` runs `surface.find_entities_filtered{ area = entity.bounding_box, type = {"tree", "cliff", "simple-entity"} }` and returns true if anything other than the placed entity sits in the box. As a side effect it also calls `cancel_deconstruction` on any obstruction the engine had auto-marked for the hive force, otherwise a hive worker would dispatch to chop the tree we just declined to build over and then hover indefinitely (hive storage is a passive-provider chest and won't accept bot inserts).
- Direct placements are refused before charging (item refunded, entity destroyed, message printed). Ghost placements are refused inside `fulfill_ghost`.
- Hive-side entities carry the `"not-deconstructable"` prototype flag (data/prototypes/entities.lua → `lock_decon`), so the engine refuses any deconstruction mark up front. There is no `on_marked_for_deconstruction` handler — the prototype flag is the single mechanism. Earlier versions had a script-side cancel-on-mark loop; it was removed because Factorio 2.0 raises when `cancel_deconstruction(force)` is called for a force that isn't authorised to cancel the mark on that entity, and because the prototype flag is a simpler, race-free contract anyway.

## Engineer-force interaction

The mod must not interfere with non-joined players (engineers on the vanilla `player` force). Two specific guards exist:

- **Tech visibility**: every `hm-*` technology prototype is shipped with `enabled = false` so the tech defaults to invisible on every force. `Force.configure`'s tech-enable pass re-enables `hm-*` techs only on the hive force, which is also the only force whose Force.configure ever runs. Engineers therefore never see the hive tech tree mixed into their own.
- **Ghost / direct-build pipeline**: `Build.on_built` returns early when the placed entity (or ghost) is not on the hive force. The pollution-charge, worker-dispatch, obstruction, and proxy-swap branches are all hive-force-only by precondition. Engineer placements (their own vanilla builds, including vanilla ghosts handed off to vanilla construction bots) flow through the engine without the mod touching them. The script-raised path inside `on_built` is exempt from this filter only because worker materialisations always produce hive-force entities by construction; the filter at the top of `on_built` is the same check either way.

## Forbidden zone

`script/forbidden_zone.lua` enforces the rule that the hive director cannot fly into chunks within `chunk_radius` of player-force entities unless a hive-force unit is already in scout range.

- **State**: `state.forbidden_zone.last_safe[player_index] = { surface_index, x, y }` — the last position the player was at when the zone check passed. Used as the rollback target on violation.
- **Tick cadence**: `intervals.forbidden_zone` (default `30` ticks ≈ 0.5 s). Each tick walks `state.joined_players` and runs the check per joined player.
- **Per-player check**:
  - Skip if the player isn't on the hive force (rejected players or never-joined are exempt; the check only runs for hive directors).
  - Read `player.position` and `player.surface`.
  - Build a chunk-aligned bounding box around the player extending `chunk_radius` chunks in each direction.
  - `find_entities_filtered{ area = box, force = "player" }` — count any non-vehicle entity. Vehicles (`type = "car"` / `"spider-vehicle"` / `"locomotive"` / `"cargo-wagon"` / `"fluid-wagon"` / `"artillery-wagon"`) are filtered out at the script side (they're "fair game" per the requirements). One scan per player per cadence — engine-side spatial filter, cheap.
  - If no player-force buildings in the box → permitted. Update `last_safe`.
  - If player-force buildings found, scan for hive-force entities within `scout_radius` of the player: `find_entities_filtered{ position = player.position, radius = scout_radius, force = hive_force }`. ANY hive-force entity counts — hive, node, lab, worker, biter, spitter spawner, worm turret. The intent of the rule is "you need a foothold in this area"; a hive IS a foothold. Without this broadening, a director who chose to plant their anchor inside the engineer's base during pre-hive scouting would get teleport-spammed every tick after construction completes (the hive itself is `type = "unit-spawner"`, no biters are around yet, so a `type = "unit"`-filtered scout check returns false). If any hive-force entity is in range → permitted. Update `last_safe`.
  - Otherwise → **violation**: teleport to the position of the nearest hive on the same surface, or `last_safe` if no hive entry exists. Print `{"message.hm-forbidden-zone"}` to the player.
- **Pre-hive exemption**: directors with no live hive AND no pending anchor construction are skipped by the tick entirely. They may scout anywhere — including across player territory — to pick a placement spot. The restriction activates the moment the player has a live hive or starts construction. The previous "everyone is restricted, even pre-hive" interpretation was wrong; the pre-hive director's loadout already contains only the Hive item so the inventory shape enforces "place a hive, do nothing else" without needing a movement gate on top.
- **Tunables** (runtime-global so they can be experimented with mid-save):
  - `forbidden_zone.chunk_radius` (default `2`, range 0–10).
  - `forbidden_zone.scout_radius` (default `32`, range 8–256 tiles).
- **Save compatibility**: `state.forbidden_zone` is initialised lazily by `State.get`'s backfill chain. Saves predating the feature load without issue; the table is created empty and populated on first tick.

## Pheromone unlock

The `hm-pheromones-on` recipe is locked at game start. It becomes craftable when the surface's enemy evolution crosses the first node-gate threshold (`shared.network.evolution_step`, default `0.05`).

- **State**: `state.pheromones_unlocked = false | true`. Persisted via `State.get`'s backfill.
- **Force enable list**: `Force.build_always_enabled` includes `hm-pheromones-on` only when `state.pheromones_unlocked` is true. On `Force.configure`, the recipe ends up enabled iff the unlock flag is set.
- **Check cadence**: `Pheromone.check_unlock` runs on the labels cadence (every `intervals.labels` ticks, default 30). The check is cheap: read evolution via `enemy_force:get_evolution_factor(surface)` for each surface where the hive force has any hives, take the max, compare against `evolution_step`. Once crossed, set the flag, call `Force.configure` to enable the recipe, broadcast `{"message.hm-pheromones-awaken"}` to every joined player.
- **One-shot message**: only the threshold-crossing tick prints the message. Saves loaded already past the threshold flip the unlock flag silently on the first check tick (no migrated-save spam).
- **Tunable**: `shared.pheromones.unlock_evolution` (default tracks `shared.network.evolution_step`).

## Save compatibility policy

From this release onward, every state-shape change must ship with a `State.get` backfill entry AND, when relevant, a one-shot `on_configuration_changed` migration. Older pre-policy saves (0.10.2 and below) may need one-time conversions but must not crash or leave state half-baked. Migrations land in `script/main.lua`'s `on_configuration_changed` block; the convention is one short comment per migration noting which version introduced it.

Current one-shot migrations executed on `on_configuration_changed`:

- **Storage invariant** (0.9.24): consolidate per-hive chests into per-network primaries.
- **Debug vent recipe** (0.10.1): disable on non-hive forces; strip leftover items from engineer inventories.
- **Pheromone v2** (0.10.0+): strip stranded `hm-pheromones` items in joined players' inventories (gated on `state.pheromone_v2_migrated`).
- **Legacy singleton burst** (0.10.x): clear any `state.active_pheromone` from before the per-player rewrite.
- **Mandatory anchor / evolution gates** (this version): nothing to migrate code-side — the prototype-disabled recipe + Force.configure pass already strip the legacy hm-hive recipe from saves where it was always-enabled. Legacy multi-hive networks stay (grandfathered).

## Recipes

- All player-facing recipes have zero ingredients and craft in ≤0.5s.
- Recipe enabling is gated on the matching technology.
- Trigger-flagged techs (`hm-hive-spawners`, `hm-hive-labs`) are flipped to researched by gameplay events; the same event explicitly enables the gated recipes (belt-and-braces).
- `Force.configure(force)` runs on `on_init`, `on_configuration_changed`, and any new hive force creation. It disables every recipe, then re-enables the always-available set plus anything whose tech is already researched. It also sets `tech.enabled = true` only for `hm-` techs and `false` for everything else, which hides the vanilla tree on the hive force (vanilla techs default to `visible_when_disabled = false`).

## Creep

- A single `hm-creep` tile (royal-purple sand-1 reskin) is placed by the script's `Creep.tick` loop.
- Growth is a deterministic Chebyshev ring fill: each hive/node walks rings outward from its centre, layer 0 (centre) → layer N (the 8N tiles at Chebyshev distance N). Layer order traces a prime-stride permutation (1009) so within-ring placement looks scattered rather than a clockwise sweep, but the bound is the exact axis-aligned box.
- Cursor (`creep_layer`, `creep_step`) lives on the hive's storage record and on each hive_node's record.
- Water and void terminate growth at that tile but do not stop the ring.
- Edge fuzzing: a deterministic per-tile hash (`tile_noise(tx, ty)` over world coordinates) gates placement on the outermost rings so the silhouette breaks free of a perfect square without producing fingers. Interior layers (layer ≤ max_radius − 2) always place. Layer max_radius − 1 places at ~90%, layer max_radius at ~65%, and a single extension ring at max_radius + 1 places at ~30%. The hash is pure over (tx, ty), so save/load reproduces the same edge pattern; growth stops one ring beyond max_radius.
- Once a hive or node's cursor passes the extension ring (`creep_layer > max_radius + 1`), `Creep.tick` short-circuits its iteration for that member — fully-grown rings cost nothing in the tick loop. Without this, the outer loop kept walking every hive on every 3-tick tick even though `place_organic_creep` itself returned immediately.

### Creep recede

When a `hm-hive` or `hm-hive-node` is removed (combat, mine-cancel, network collapse), the creep it placed must recede — otherwise orphaned creep keeps damaging the engineer's structures under Hive Supremacy, and visually misleads the player about where the hive's reach ends.

Recede is **queued and amortised**, not synchronous. A naive synchronous walk of the dying entity's bounding box would do ~10 600 `surface.get_tile` calls per hive death (52 ms+ in worst cases) and worse on cascading network collapse; the queue keeps per-tick work bounded regardless of how many hives die in the same tick.

`Creep.recede_at(surface, position, max_radius)` is the entry point. Called from `Death.on_removed` for both `hm-hive` and `hm-hive-node` branches after the dying entity has been untrack'd (so the eventual survivor walk sees the final set). The function does NOT walk tiles inline; it pushes a job onto `state.recede_queue`:

```lua
{
  surface_index = N,
  cx = ..., cy = ..., r = max_radius + 1,
  x0, x1, y0, y1,   -- bounding box in tile coords
  tx = x0, ty = y0  -- cursor for resume
}
```

`Creep.recede_tick()` runs on the creep cadence (`intervals.creep = 3` ticks). Each tick processes up to `shared.creep.recede_tiles_per_call` tiles (default 500) drained from the head of the queue. Survivors are gathered fresh at the start of each resume window: every `hm-hive` (via `Hive.all()`) and every `hm-hive-node` (via `state.hive_nodes`) on the same surface whose box could overlap the dying entity's. Each survivor entry carries its centre and its own `max_radius`. Re-gathering on resume keeps the survivor set live — a hive that died between job enqueue and a later resume window is no longer counted as covering, and any newly-placed hive is.

Per-tile gate: walk every tile in `[(tx, ty) ... (x1, y1)]` until the budget is exhausted. If the tile is `hm-creep`, ask whether any survivor covers it: `|dx| ≤ r_sv + 1` AND `|dy| ≤ r_sv + 1` AND `pass_edge_noise(layer, r_sv, tx, ty)` returns true (the same deterministic per-tile gate used during growth). A tile passes a survivor's gate if the survivor either has already placed creep there or will place it once its growth cursor reaches that ring. Either way the tile is "owned" by that survivor and stays.

For uncovered tiles, batch a revert into one `surface.set_tiles(reverts, true)` call per resume window. Each entry is `{name = hidden, position = {tx, ty}}` where `hidden = surface.get_hidden_tile(...)` if available, else `"grass-1"` (the engine's default substrate). Hidden-tile records survive save/load because `set_tiles` with `correct_tiles = true` stores the prior tile by default.

Cursor advances row-major within the box; the job is popped from the queue when `tx > x1`. The queue lives in `storage` so a save mid-recede resumes correctly on load. Invalid `surface_index` (surface deleted) pops the job.

Performance budget:

- Default budget 500 tiles per 3-tick window = ~167 tiles/tick = ~0.5–1 ms/tick at most.
- Hive box ≈ 10 600 tiles → ~21 windows × 3 ticks ≈ 1 s wall to fully recede.
- Cascading network collapse with N orphans queues N+1 jobs; total wall time scales linearly (~1 s + ~0.25 s per orphan).
- Engineer damage exposure during the recede window: Hive Supremacy damage is `max_health / (lifetime × 60)` per tick, so 1 s of exposure ≈ 1.7% of building HP for buildings, ~3.3% for trees. Trivial.

The recede is not gated on Hive Supremacy. Even without it, creep visually disappearing is what the player expects when a hive dies; the supremacy-damage fix is incidental.

Tunable: `shared.creep.recede_tiles_per_call` (default 500). Raise for faster visual recede at the cost of per-tick budget; lower if a perf log shows the creep tick getting heavy on cascading deaths.

## Hive Supremacy

When `hm-hive-supremacy` is researched, a damage tick inflicts damage on anything standing on the hive's creep tile that isn't an approved inhabitant.

- Tech is a single-shot manual research; recipe-style gating only — no in-progress effect, no infinite scaling.
- An entity is **immune** if any of these hold: `entity.force == hive force`, or `entity.type` is in `{"unit","unit-spawner","turret"}` AND its name is a vanilla biter / spitter / spawner / worm-turret, or the entity's prototype is a hive prototype (`shared.entities.*`).
- Damage cadence: `intervals.supremacy = 60` ticks. Candidate scan cadence: `supremacy.candidate_scan = 600` ticks per hive.
- Cache: `state.supremacy_candidates[hive_unit_number] = { [entity_unit_number] = { entity, lifetime_seconds, is_tree, pollution_burst } }`.
- **Damage tick** walks the cached set, drops `not entity.valid`, runs a chunk-bbox creep check (no per-entity `surface.get_tile`), and applies `entity.damage(amount, hive_force, "physical")`. Amount is tuned so a default tree dies in ~`shared.supremacy.tree_lifetime` seconds (≈30s) and a default building in ~`shared.supremacy.building_lifetime` seconds (≈60s). Lifetime → per-tick damage uses each prototype's `max_health` and the cadence: `damage_per_tick = max_health / (lifetime_seconds × calls_per_second)`.
- **Candidate scan** rebuilds the cache from `find_entities_filtered{ area, force = {player, neutral} }` over each hive's bbox — entities outside the recruit-box union never appear. Piggy-backs on the unified scan when cadences align (every 10th unified scan).
- Trees: when supremacy kills a tree we read its prototype's `emissions_per_second` / `pollution` field if present, otherwise fall back to `shared.supremacy.tree_pollution_default`, and call `surface.pollute(position, amount)` so the world's vanilla pollution map absorbs it. The hive's resource pool is **not** directly credited; the burst feeds recruitment via vanilla pollution-driven spawner activity.
- The tech itself: `hm-hive-supremacy` lives in `data/prototypes/technologies.lua`, costs `shared.supremacy.research_packs` Pollution Science Packs, prerequisite `hm-hive-labs`, single `nothing` effect with the localised description.

## Eligibility registry

- `remote.add_interface("hive_reboot", { register_creature_role, unregister_creature_role, join_hive })`.
- Default classifier: any entity with `type == "unit"` is eligible for `attract` and `store`.
- Modded callers can register or unregister specific entity names against the `attract`, `store`, `consume` roles independently.

## Lab supply

- `Lab.tick_supply` runs every `shared.intervals.supply` ticks (1s).
- For each `hm-hive-lab` below the science-pack threshold, find its serving network, charge `shared.science.pollution_per_pack` from the pool, insert one pack into the lab.

## Research tree

- Hive Spawners (auto-researched on first hive) unlocks Hive Nodes, Biter Spawners, and Spitter Spawners.
- Hive Labs (auto-researched on first creep spread) unlocks Hive Labs.
- Worm tier techs are researched manually, gated in order.
- `hm-attraction-reach` is infinite: each completed level adds `shared.attraction_reach_step` (10%) to the recruitment radius AND to the half-extents of the recruit-box union that `spawner_count` is measured over (see "Token bucket"), so a level both pulls biters from further out and adds every newly-covered nest to the trickle rate. The effect is applied at runtime in `script/creatures.lua` (`reach_factor` / `recruit_bbox`); the `nothing` effect on the prototype is purely for the GUI description. Creep radius, the construction zone, and the vent / burst arrival radii are deliberately not scaled.
- `hm-pheromone-vent` is a single-shot tech, prerequisite `hm-worms-small`, that unlocks the `hm-pheromone-vent` recipe.
- `hm-attack-group-size` is infinite, prerequisite `hm-pheromone-vent`. Each completed level adds `pheromone_vent.tech_increment` (default 2) to `pheromone_vent.base_size`. Read at dispatch time as `tech_adjusted_base = base_size + tech_increment × completed_levels`. The `nothing` effect on the prototype is purely for the GUI description.

## Performance — unified scan, work-spread

- Cadence target: `intervals.scan = 60` ticks (1s). Replaces today's `intervals.recruit = 120` and `intervals.absorb = 30` — recruit and absorb fire from the unified scan instead. Other intervals (`intervals.workers`, `intervals.creep`, `intervals.labels`, `intervals.loadout`, `intervals.supply`) are unchanged.
- Each tick processes a rotating slice of the network members (hives + hive-nodes), sorted deterministically by `unit_number`. N = total hives + hive-nodes. Per-tick scan count constant relative to network size — no moloch supertick.
- **Fractional work-spread (0.12.1).** The slice size is `floor` of a running accumulator that gains `N / T` each tick, not `ceil(N / T)`. The ceiling form returns 1 for every `N < T` while the cursor advances a whole member per tick, so the rotation completed in `N` ticks instead of `T` — a 20-member network scanned each member every 20 ticks, tripling its recruit/absorb throughput, and a nine-vent network scanned each vent every 9 ticks (6.7×; confirmed in a field log by consecutive scans of one vent exactly 9 ticks apart, and visible to the player as a readiness badge repainting seven times a second). Populations at or above `T` were always correct, which is why it hid. The accumulator lives in `state.scan_accum` / `state.vent_scan_accum` so the cadence survives save/load.
- Per processed member: one `find_entities_filtered` over its bbox; in-Lua dispatch to recruit / absorb / supremacy candidate registration / spawner counting (for the trickle rate of the member's network).
- Pheromone-vent arrival scan runs on the same cadence and the same fractional work-spreading (V = total pheromone vents, its own `state.vent_scan_accum`). Per processed vent: one `find_entities_filtered{ position = vent.position, radius = pheromone_vent.arrival_radius, force = hive_force, type = "unit" }`.

### Cross-hive aggregation

- Per-member `find_entities_filtered` over each member's bbox today. Engine-side spatial filter + Lua-side iteration over a small returned set; the work-spread dispatcher amortises tick cost.
- A combined-scan-per-surface variant was considered (one `find_entities_filtered` per surface, dispatch to hives in Lua). Discarded because it returns every unit on the surface, including those nowhere near a hive — Lua iteration over a heavily-polluted save would be larger than the per-member sum, not smaller.
- If overlap-redundancy ever shows up in a perf profile (heavy node chaining, many overlapping bboxes scanning the same zone), the right shape is **bbox-union scanning per network** (one scan over the recruit-box union, dispatch in Lua) — not per-surface. Scoped to one network at a time, bounded by the network's reach.

## Performance — node absorption

- `tick_absorption` iterates hives **and** hive nodes.
- Nodes have no chest of their own; absorbed creatures are inserted into the network's primary chest (smallest `unit_number` hive in the network).
- Reuse existing `is_for_role` filter.

## Performance — workers from nodes

- `Workers.tick()` spawn entity = closest in-network hive **or** hive node to the ghost.
- Shared `find_non_colliding_position` helper for hive + node spawn points.

## Performance — caching and lazy ticks

The mod runs a small set of module-local caches whose contents change only on rare hive-side topology events (hive built, hive destroyed, hive_node built, hive_node destroyed, hive promoted, hive_lab built, hive_lab destroyed). All caches share the same shape: lazily populated on first call, invalidated by event, and reconciled by a slow rotating watchdog (see "Performance — reconciler watchdog") as a safety net against missed invalidations.

The full set:

- **`Hive.all()`** — list of every valid hive across all surfaces. Populated lazily; world-scan rebuild (`find_entities_filtered{name = "hm-hive", force}` per surface) runs only on cache miss. On Space-Age multi-surface saves the rebuild costs ~20 ms; the function is invoked from many sites (Scan ×2 per tick, Creep, Workers, Labels, Cost, Death, Supremacy) — caching turns ~140 calls/sec into ~1 per topology change. Invalidated by `Hive.track`, `Hive.untrack`, `on_init`, `on_configuration_changed`. Promotion (`Promote.swap_node_for_hive`) invalidates indirectly via `Hive.track` on the new hive and `Hive.untrack_node` on the destroyed node. Cache-hit path filters for `entity.valid` so a hive that died via a path that didn't go through `untrack` is dropped silently. The world-scan in the rebuild is the safety net against any code path that creates a hive without calling `Hive.track`.
- **`Hive.labs()`** — list of every valid `hm-hive-lab` entity. Same pattern as `Hive.all()`. Replaces the per-tick `find_entities_filtered{name = "hm-hive-lab"}` per surface that `Lab.tick_supply` did every 60 ticks. State carries `s.hive_labs[unit_number] = {entity = lab}`. Invalidated by `Hive.track_lab` (called from `Build.on_built` for the lab) and `Hive.untrack_lab` (called from `Death.on_removed` for the lab); also by `on_init` / `on_configuration_changed`. Cache-hit path filters for `entity.valid`.
- **`Scan.members()`** — sorted list of `{entity, kind}` for every hive + hive_node, used by the unified scan dispatcher. Replaces the per-tick rebuild + sort in `scan.lua`'s old `all_members()`. New members append to the tail (their `unit_number` is always larger than every existing member's), so no re-sort is needed on add — just push. Removals filter in place. Invalidated by `Hive.track`, `Hive.untrack`, `Hive.track_node`, `Hive.untrack_node`, `Promote.swap_node_for_hive`, `on_init` / `on_configuration_changed`. Cache-hit path filters for `entity.valid`.
- **`Network.cached_for_member(member)`** — `member.unit_number → resolved network` map. The bucket-and-network resolver `bucket_for_member` calls this on every recruit per tick; current code re-walks the overlap graph each call. The cache key is the member's `unit_number`; value is the same `{key, hives, nodes, members, bbox}` table that `Network.resolve_at` returns. Note: enemy biter expansion landing inside the bbox does NOT invalidate the network cache — network identity is purely hive-side. Expansion only affects the recruit bucket's `spawner_count`, which is a different scalar refreshed via `find_entities_filtered{type = "unit-spawner"}` on the bbox during the anchor-pass tick. Invalidated by hive/node build/destroy/promote and `on_init` / `on_configuration_changed`. Cache-hit path filters for `entity.valid` on every member of the cached network table; if any are stale the entry is dropped and re-resolved.

A pollution-capacity cache was considered (`Cost.pollution_capacity(hives)` is hot in labels). After the storage invariant landed (one chest per network), capacity is a single-chest inventory read — `chest.get_item_count(pollution) + iterate stacks`. The per-call cost is O(stack types in one chest) which is a handful. The push-cache would add invalidation surface (every absorb/disgorge/consume/insert would have to bump it) for marginal save. Skipped; revisit only if a perf log shows otherwise.

Other lazy-skip rules:

- `Workers.tick()`: skip when `state.worker_jobs` is empty AND no hive-force ghosts exist on any surface.
- `Creep.tick`: short-circuits per member once `creep_layer > max_radius + 1`.
- `Anchor.tick`: scans `pending_anchor_constructions` table; almost always empty.
- `node_data.cached_nearest_hive`: existing per-node cache for nearest-hive lookup, invalidated on the cached hive's invalidation. Untouched by this round.

## Performance — reconciler watchdog

A single slow rotating reconciler runs every `intervals.reconcile = 600` ticks (10 s) as a safety net for the event-driven caches above. It is **not** the source of truth — invalidations are. The watchdog exists to catch missed invalidations (any code path that mutates state without firing the right event) and to dispose of stale entries in network-keyed caches whose key no longer corresponds to an extant network.

- One reconciler tick picks ONE registered cache via round-robin (`state.reconcile_cursor`). With N caches, each cache is verified every `N × 10` seconds — slow enough to be irrelevant to per-tick budget, fast enough that drift surfaces in test sessions.
- For each cache the reconciler runs a `compare_fn`: rebuild from scratch (the same logic the cold-cache path uses), diff against the cached value, count adds and drops. On any non-zero diff the cache is replaced with the rebuilt value AND telemetry emits a `[reconcile]` line (format documented below) so a developer notices and fixes the missed invalidation.
- Registered caches: `Hive.all`, `Hive.labs`, `Scan.members`, `Network.cached_for_member` (verified one member per pass to keep cost bounded). Storage-invariant audit ("each network has exactly one chest at its primary") is also a reconciler check; on mismatch the chest is moved or recreated.
- Telemetry log line on drift (gated on `hm-debug-telemetry`):
  - `[reconcile] tick=N cache=<name> add=A drop=D` — A entries appeared, D disappeared between cached and rebuilt values. Quiet log = caches in sync.
  - `[reconcile] tick=N cache=<name> error=<message>` — probe raised; cache state unchanged for that pass.
- Reconciler runs from the standard `on_tick` dispatcher under the same telemetry wrapper as the other timed jobs (`reconcile_ms`).
- Cost: O(rebuild) of one cache per 10 s. The rebuild walks surfaces / topology — same as a cold-cache miss. Amortised it's negligible.
- The reconciler is not authoritative for player-visible state. If it finds a missing chest in a network split, it creates an empty one — the player loses any stockpiled creatures that were "lost" between the split and the next reconcile pass (10 s × N caches), but only for that orphan-fragment case which is itself rare.

## Defensive wrappers

A handful of Factorio API calls have raised on past engine versions or
behave differently across controller types (e.g., `entity.minable`
write, `player.cursor_stack` access on the god controller, prototype
`max_health` on certain entity types). Today those calls are scattered
behind individual `pcall(function() ... end)` wrappers; the failures
disappear silently.

`script/safe.lua` centralises this with one helper:

```lua
safe.call(label, fn, ...) → fn's first return on success; nil on failure
```

On `pcall` failure it emits a `[safe] tick=N label=<label> error=<msg>`
line via `Telemetry.log_safe` (gated on `hm-debug-telemetry` like every
other telemetry line). `label` is a short stable string per call site
(`"anchor.minable_lock"`, `"director.restore_mined"`, etc.) so the log
points at the offending wrapper.

Existing `pcall` sites in `anchor.lua`, `promote.lua`, `labels.lua`,
`director.lua`, `hive.lua`, `pheromone.lua`, `supremacy.lua` route
through `safe.call`. Two sites stay raw: `build.lua`'s
`get_evolution_factor` call (it inspects both `ok` and `value` for
control-flow), and `reconcile.lua`'s probe dispatch (the reconciler IS
the failure handler).

## Network collapse

- Trigger: `Death.on_removed` for a `hm-hive`.
- Surviving-hive detection must use `Hive.all()`, not just `s.hives_by_player`. `Hive.all()` queries the surface and picks up a just-placed-but-untracked replacement hive. Using only player-bucket state would falsely collapse the network on every legitimate repositioning (the new hive is in the world but not yet `Hive.track`'d at the moment `Death.on_removed` runs).
- Connectivity walk starts from each surviving hive, not from the destroyed hive's neighbours. Orphan set = `(all hive-force buildings on surface) − (union of network components of surviving hives)`. New hive close enough → old neighbours stay reachable, no orphans. New hive too far → old neighbours genuinely orphaned. No replacement → all orphaned.
- Pheromone vents are matched into the orphan set by resolving each vent's `placer_player_index` → placer's current hive → that hive's network. Vents whose placer has no surviving hive (or whose placer's hive is in an orphaned component) are orphaned.
- Orphan scope is hive force only. Player-placed spawners / worms live on the enemy force after the build-time swap and survive the collapse as ordinary vanilla nests/turrets.
- For each orphaned entity (all on hive force):
  - Hive nodes, pheromone vents, hive labs, hive storage chests: `entity.destroy({ raise_destroy = true })` so removal flows through the existing pipeline. Hive storage: release creature contents as live units first.
  - Hive workers (in flight or idle) on the orphaned network: `entity.die()` so worker-death cleanup runs.
- Drop `state.recruit_buckets[orphan_key]` and `state.pheromone_vents[orphan_unit_number]` for orphaned members.
- Re-resolve any other network keys that share a `network_key` with the orphan, in case the collapse changed the smallest-unit_number anchor.

## Telemetry

Five log lines, all gated on the `hm-debug-telemetry` **runtime-global** setting (default **off**), written to `script-output/hm-debug.txt`. The setting is read via `shared.feature_enabled("hm-debug-telemetry")` at flush time. Runtime-global instead of startup so it can be toggled mid-session — useful for catching transient lag spikes without restarting the world. End users get a quiet save folder by default; flip it on in Mod settings → Runtime when tuning.

```
[recruit]   tick=N networks=K tokens=[t1,t2,...] R=[r1,r2,...] spawners=[s1,s2,...] group=G trickle=T own=O held=H settled=E deferred=D skipped=S ag_hit=A ag_miss=B ag_err=C
[perf]      tick=N scanned=M recruit_ms=… absorb_ms=… supremacy_ms=… workers_ms=… creep_ms=… total_ms=…
[supremacy] tick=N cache=K rebuilds=R added=A damages=D killed=Q off_creep=O no_unit_number=U
[reconcile] tick=N cache=<name> add=A drop=D                    (only on drift)
[safe]      tick=N label=<label> error=<message>                (only on safe.call failure)
```

`scanned` is how many network members (hives + hive-nodes) the unified scan processed this tick — work-spreading visibility. `[reconcile]` and `[safe]` are quiet-on-success — emit only when something needs attention.

## Tunables (shared.lua)

| Name | Default | Notes |
|---|---|---|
| `recruit.per_spawner_per_second` | 0.05 | trickle rate per spawner in network range |
| `recruit.bucket_cap_factor` | 10 | bucket cap = 10 × R, where R = spawner_count × per_spawner_per_second |
| `recruit.gate_attack_groups` | false | attack-group biters bypass bucket |
| `recruit.own_commands_per_pass` | 40 | max `set_command` calls per recruiter per pass on units the hive already owns; each is a pathfinder request |
| `intervals.scan` | 60 | unified scan cadence |
| `intervals.supremacy` | 60 | damage cadence |
| `intervals.reconcile` | 600 | reconciler watchdog cadence (per-cache, round-robin) |
| `supremacy.candidate_scan` | 600 | candidate rebuild cadence per hive |
| `supremacy.tree_lifetime` | 30 | tree death time on creep, in seconds |
| `supremacy.building_lifetime` | 60 | building death time on creep, in seconds |
| `supremacy.research_packs` | 200 | hm-hive-supremacy science cost |
| `pheromone_vent.base_size` | 5 | base attack-group size |
| `pheromone_vent.tech_increment` | 2 | per level |
| `pheromone_vent.mode_factor` | `{small=0.5, default=1.0, large=2.0}` | |
| `pheromone_vent.arrival_radius` | 8 | tiles — the gather ring. Must be >= the `go_to_location` radius used by `command_unit_to_entity` (5) or arrivals never register. 6 was too tight for a knot parked at its own edge; 16 was tried and reached far enough to scoop biters merely walking past toward a nearby hive |
| `pheromone_vent.release_surplus_factor` | 3 | standing crowd above this multiple of the batch size is walked home to be absorbed |
| `pheromone_vent.feed_timeout_ticks` | 3600 | 60 s — how long a vent waits for a storage request to arrive before writing it off and ordering again |
| `pheromone_vent.max_release_per_wave` | 50 | cap on surplus units walked home per cooldown — each is a pathfinder request |
| `soldier_ttl_ticks` | 54000 | 15 min — how long a dispatched biter is immune to absorption and recruit-home |
| `pheromone_vent.mode_search_radius` | 20 | tiles — target-vent search radius around the player when a mode marker is crafted |
| `pheromone_vent.dispatch_cooldown_ticks` | 300 | minimum ticks between dispatches per vent — half of the recount-churn fix |

## Player guidance

`script/guidance.lua` owns first-time milestone messages and the `/hm-help` console command.

- State at `state.guidance.seen[<key>] = true | nil`. Keys: `join`, `first_hive`, `first_creep`, `first_lab`, `first_research`. Save-stable; each milestone fires at most once per save.
- `Guidance.fire(key)` is the single emit primitive: returns early if `seen[key]` is set, otherwise sets it and prints the matching `message.hm-guidance-<key>` localised string to every player in `state.joined_players`. Idempotent under repeated invocation.
- Entry points (call sites in parens):
  - `Guidance.on_join(player)` — fires `join`. Called from `Director.join` at the end of the join flow.
  - `Guidance.on_hive_built(entity, player_index)` — fires `first_hive`. Called from `Anchor.tick`'s `complete` branch when construction completes and the hive actually starts recruiting. Firing on placement would arrive before the construction-started message has finished telling the player to wait. (Anchor binding is permanent, so the legacy "fire immediately on placement" path is gone.)
  - `Guidance.on_creep_first_tile(entity)` — fires `first_creep`. Called from `Creep.tick` when the same branch that auto-researches `hm-hive-labs` first fires (the existing "any tile was placed this call" gate is the cheapest hook).
  - `Guidance.on_lab_built(entity, player_index)` — fires `first_lab`. Called from `Build.on_built` after `Hive.track_lab`.
  - `Guidance.on_research_finished(event)` — fires `first_research` if `event.research.name` starts with `hm-` and the research belongs to the hive force. Wired via `script.on_event(defines.events.on_research_finished, ...)` in `main.lua`.
- `/hm-help` is registered alongside `/hm-telemetry` in `main.lua`. The handler builds an ordered list of localised line keys (`HELP_LINES`) and prints each through `player.print` (or `print` if no player). All lines are unconditional since anchor binding and the evolution gate became permanent. 0.12.0 added `hm-help-nests` (the nests-scale-income rule — the single most important fact the onboarding previously never stated), `hm-help-workers`, and `hm-help-forbidden`, and corrected `hm-help-evolution` to describe the exponential curve instead of the removed linear one.
- Tips and tricks (0.12.0): `data/prototypes/tips.lua` registers a `hive-mind-reworked` category with ten text-only `tips-and-tricks-item` entries — the persistent, re-readable manual complementing the one-shot chat milestones. Drip-fed via triggers: `hm-tips-joining` on time-elapsed (30 s — the join buttons are shown to everyone, so everyone gets the page), `hm-tips-anchor` on the first `hm-hive` build (mid-construction, escape hatch still open), `hm-tips-nodes` / `hm-tips-vents` on their entity builds with dependencies-met read-chain fallbacks, the rest (`hm-tips-nests`, `-workers`, `-promotion`, `-pheromones`, `-rules`) chained via `dependencies-met`. Text in locale `[tips-and-tricks-item-name]` / `[-description]`, hive voice but instructional. No simulations — text carries the load.
- Two warning messages sit outside the milestone system (0.12.0, complaint-driven):
  - `message.hm-hive-silent-land` — fired by `Anchor.tick`'s complete branch whenever a finished anchor has zero `unit-spawner`s in its recruit box. Attacks the "placed in empty land, nothing ever happens" stall at the moment relocation knowledge is still fresh. Fires per silent anchor, not once per save.
  - `message.hm-network-collapsed` — printed by the collapse re-grant loop in `death.lua` to each player who actually received a fresh seed (`Anchor.ensure_hive_available` returns the grant bit). The silent re-grant previously read as "I lost everything and the mod went dead".
- Message voice: all guidance text is written from the hive's perspective (third-person observation, never imperative tutorial prompts). Locale entries should be refreshed in the same voice when added or modified.
- State backfill: `State.get()` initialises `state.guidance = { seen = {} }` on missing-field paths, so saves predating this feature start fresh with no milestones fired. There is no migration that retroactively marks milestones as seen — a save that already has a hive will fire `first_hive` the next time anything triggers it (in practice never, since the trigger is `Build.on_built`; the message is a one-shot loss, harmless).

## Debug fixtures

- **Pollution Vent** (`hm-pollution-generator`): an iron-chest reskin that emits world pollution at ~1000 active drills' worth per tick. Gated behind the `hm-debug-vent` startup boolean (default `false`). Four layers stop a non-debug save from spawning the item anywhere it shouldn't be:
  - **Prototype layer**: the recipe prototype ships with `enabled = false`, matching every other hm- recipe. Every force inherits the disabled default, so no force can craft the recipe unless something explicitly enables it. Without this, the recipe leaked to the engineer's `player` force regardless of the setting — Force.configure only runs on the hive force, so the player force's recipe state was whatever the prototype said.
  - **Force layer**: `Force.configure`'s always-enabled list includes `hm-pollution-generator` only when `shared.feature_enabled("hm-debug-vent")` is true. On the hive force the recipe is re-enabled only when the setting is on; on any non-hive force it stays disabled.
  - **Loadout layer**: the loadout watchdog refills items only when their gating recipe is enabled AND strips items whose recipe is currently disabled. Toggling the setting off and reloading clears any director's lingering vent items within the watchdog's 60-tick cadence. **Externally-managed exception**: the strip MUST skip items whose lifecycle is owned by another mechanism. Today that is `hm-hive` under `hm-anchor-binding` — the recipe stays disabled the entire time, but the item is granted one-shot by `Anchor.ensure_hive_available` on join (and re-granted on network collapse) and consumed by placement. A naive disabled-recipe strip would erase the player's only Hive item on the first watchdog tick after join. The watchdog keeps the externally-managed item in the quickbar pin list if the player is currently holding it, so they can still see and place it.
  - **Migration**: `on_configuration_changed` walks every non-hive force and disables `hm-pollution-generator` explicitly. Saves created with the older `enabled = true` prototype had the recipe enabled on the player force; this pass closes that gap on first load of the fix.
  - Setting type is startup because it's a fixture, not a runtime toggle — flipping it mid-session would interleave with the loadout's refill watchdog awkwardly and a restart is cheap.
- **`script-output/hm-debug.txt`**: appended once per scan tick. Gated on the `hm-debug-telemetry` runtime-global setting; toggle via Mod settings → Runtime or the `/hm-telemetry on|off|status` console command. Off by default — end-user save folders stay quiet.
