# Hive Mind Reworked — Requirements

You play a hive mind, not an engineer. You direct biters instead of crafting circuits.

## Player flow

1. Press **Join the Hive** to commit, or **Reject the Hive** to opt out permanently. Either choice removes both buttons from the GUI; rejection prints a one-line obituary and leaves you alone.
2. After joining you become a director with no physical body — the only items you carry are the buildings the hive has unlocked. Those items are pinned to your quickbar and refilled on a watchdog tick.
3. Place a **Hive**. This is your foothold; recruitment and the construction network are anchored here.
4. The hive draws biters in. They walk in and get absorbed. The director's screen shows the network's available pollution as a small read-out at the top of the GUI; it's per-player and refreshes a couple of times a second.
5. Place buildings directly (the cursor refills after each placement) or ghost-place them. Either way the hive turns the placement into a ghost and dispatches a **hive worker** — a ground-bound wiggler-shaped unit — to walk from the nearest hive or hive node and materialise it on arrival. The hive is the one exception: it is built directly by the player because no workers exist before the first hive lands.
6. Place **Hive Labs** to research. They consume creatures to make Pollution Science Packs.
7. Research worm tiers, the infinite Attraction Reach, and other upgrades. Vanilla research is hidden — only the hive tree is visible.
8. When **Pheromones** are active, hives disgorge stored creatures back into the world and send them toward the pheromone carrier instead of absorbing them.

## Rules

- Joining the hive is permanent for the session. Rejecting is also permanent — buttons never return.
- **Anchor Binding** is the only model. Each player gets exactly one Hive item on join, places it once, and the hive cannot be mined after construction. There is no recipe to craft another. Additional hives only exist via the Promote Node action (see "Promotion"). (The previous "legacy mode" toggle is gone — anchor binding was promoted to a permanent design rule in this version because the rest of the balance assumes it.)
- A destroyed Hive releases all its stored creatures back into the world as living units. If all your hives are destroyed the network collapses and you receive a fresh Hive item — the hive force is endless (see "Anchor placement").
- All hive creatures, recruited biters, and vanilla biters are friendly to each other.
- The director can place hive buildings, place ghosts of any buildable hive item, and craft pheromones. Nothing else.
- Placements on top of trees, rocks, or cliffs are refused — the hive does not deconstruct terrain.
- Ghosts that can't be fulfilled (missing tech, obstruction, insufficient pollution) are destroyed rather than left lingering.

## Anchor placement

Anchor binding is permanent — this section always applies.

- On join you receive a single Hive item. Scout the map outside human territory (you're on the god controller — fly anywhere the **Forbidden zone** rules don't block you, no time pressure) and pick your spot carefully.
- Placing the Hive starts a **30-second construction**. A chat message warns you: "Hive construction started. It is extremely hard to move and will permanently bind your hive to this position." During those 30 seconds you may mine the in-progress hive to refund the Hive item and pick a different spot — this is the one escape hatch, and it closes the moment construction completes. The warning + the 30-second window exist together: enough time to read the message, look at the placement, and decide whether to back out before the position is locked.
- Once the 30 seconds elapse the hive becomes live: recruitment starts, creep starts spreading, the storage chest activates, and the hive can no longer be mined. The placement is permanent.
- The network only collapses when **every** hive in it is destroyed. Losing one hive (anchor or promoted) while another survives keeps the network alive: the dead hive's storage merges into the surviving hives' shared pool, the network continues operating from whoever remains. Storage is shared across every hive in the network — there is one effective resource pool, not one per hive.
- The hive is endless: if all your hives are destroyed, the network collapses (existing rule) and you receive a fresh Hive item to plant a new anchor wherever you choose. Losing the network is painful — pollution and creature stockpile are gone, the standing creep is now useless terrain, and the new anchor's 30-second construction restarts the commitment cycle — but it is not run-ending.

## Buildings

- **Hive** — your anchor, rendered as a Gleba egg raft even when Space Age is not loaded. One per player, given on join, placed once, non-minable after construction. See "Anchor placement".
- **Hive Node** — extends the network. Unlocks when the first Hive is placed. Rendered as a small Gleba egg raft. Subject to the **evolution-gated node count** (see "Network").
- **Biter Spawner** — produces biters. Unlocks when the first Hive is placed.
- **Spitter Spawner** — produces spitters. Unlocks when the first Hive is placed.
- **Hive Lab** — research. Unlocks when creep first spreads. Rendered as a Biolab.
- **Worm turrets** (small → behemoth) — defenses. Each tier unlocks via research.
- **Pheromone Vent** — diverts the network's incoming biter stream and dispatches it as an autonomous attack group. Buildable anywhere, free to place. Unlocks via research after Small Worms. Rendered as a recoloured Hive Node (deep red).
- **Promote Node** — a single-use marker recipe. Crafting it converts the closest Hive Node within range of the player into a second (or third, etc.) Hive in place. Costs significant pollution. See "Promotion".

Each placeable item lists its pollution cost in its tooltip.

## Crafting menu

These rules describe **recipe** placement (where the recipe shows in the crafting menu) — distinct from the item subgroup, which the director never browses because their quickbar is fixed and refilled by the loadout watchdog.

- Hive building recipes, including Pheromone Vent — intermediate products tab.
- Release Pheromones, Promote Node, and Pheromone Vent mode markers (small / default / large) — production tab.

## Pheromones

- One recipe: **Release Pheromones**. Crafting it triggers a single-shot pheromone burst at the player's position at craft completion. No item to carry around, no withdraw recipe — the burst is bounded.
- **Pheromones are locked at game start.** The recipe is not craftable until the surface's enemy evolution crosses the first node-gate threshold (default 0.05). At that moment the hive's hunting instinct "wakes" — a chat message announces the unlock and the recipe becomes craftable from then on. The threshold matches the evolution required for the network's second hive node so the hunting instinct arrives in step with the first non-trivial expansion gate.
- **Per-player, network-scoped.** Each player on the hive force can have at most one live burst. A player's burst only diverts the recruitment / disgorge of their own network — other players' networks are untouched. Disgorge releases only creatures stored in the caster's network; other networks' chests are never drained by another player's burst.
- The burst behaves like a temporary, building-less Pheromone Vent. The caster's network's incoming biter stream (recruited and disgorged) is diverted to the burst position. Biters arriving at the spot attack engineer-aligned stuff there (vehicles, structures within the immediate area).
- The disgorge releases enough stored creatures to feed the burst — a small multiple of X — not the whole stockpile. Triggering pheromones on a network with thousands of stored creatures does not dump them all in one freeze; the rest stay in storage for future bursts.
- Once **X biters** have arrived (X = the same `attack_group_size` a default-mode Pheromone Vent uses, scaled by Attack Group Size tech), they form an attack group and disperse — dispatched at the nearest engineer presence the engine can find, fighting whatever they meet on the way.
- Re-crafting **Release Pheromones** while the same caster's burst is gathering cancels their previous gather (no group is dispatched). Re-crafting after the caster's group has dispatched is fine — the new gather starts; the dispersed group runs its course independently. Other players' bursts are not affected by either case.
- A 30-second safety timeout clears each burst independently when it never reaches X — so a burst placed somewhere with no biters in attack range eventually releases the caster's recruitment back to normal instead of permanently diverting it.

## Pheromone Vent

- Buildable anywhere. No network range requirement. No pollution cost.
- Belongs to the network of the placing player's hive. If the player has no hive when placing, the vent dies on placement. If the player's hive is later destroyed without replacement, the vent dies with the network.
- No recruitment range of its own, and it does **not** feed off wild spawners. When a vent is short of a batch the **nearest hive of its network** disgorges stored creatures: they spawn at that hive and walk to the vent. Nearest, so the creatures take the shortest road and the player can see which hive is paying.
- **One request at a time.** A vent that has asked for creatures will not ask again until that batch has arrived, died, or timed out. Otherwise a vent re-orders on every scan while the first batch is still walking and drains the whole chest for a single dispatch. The swarm visibly pours out of the hive, and every attack is paid for out of the same stock that pays for building — an empty pool means no attacks. (Before 0.12.1 vents intercepted freshly recruited wild biters instead, so war was free, the creatures came from nests rather than the hive, and a handful of vents swallowed nearly the whole recruitment stream before it could be absorbed.)
- Gathers biters until the vent's `attack_group_size` are standing at it, then dispatches them as an attack group at the nearest engineer presence the engine can find. The hive does not aim — the engine picks the destination, and the group fights whatever it meets on the way. Distance does not matter — the hive smells the engineer anywhere on the surface. Only when the surface has no engineer presence at all does the vent hold its full batch (red counter) until there is a war to feed.
- **Nothing gets stuck at a vent.** The gathered count is whatever is actually standing in the vent's ring and not already marching, so a biter that idles at a vent for any reason is part of the next dispatch. Each dispatch sends exactly one batch; leftovers wait for the next wave, and a crowd that grows past three batches is walked home to be absorbed. A vent holding for want of a target keeps one batch on standby and releases the rest the same way.
- **Biters sent to war are spent.** Once a vent or a burst dispatches a biter it is a soldier: no hive or node will absorb it or walk it home, even after the engine disbands its attack group (which happens within seconds). A soldier left standing at a vent is simply part of the next batch. The only way back into the food pool is the surplus release above.
- Trade-off is direct cost: every batch is drawn from stored creatures, which are the same stock that pays for buildings and science. Place too many vents and the pool drains into the war instead of the base.
- Per-vent mode: `small` / `default` / `large`. Multiplies `attack_group_size` by `0.5×` / `1×` / `2×`. Set via marker-item recipe (same UX as Pheromones).

### Pheromone Vent — non-goals

- Custom targeting in any form. No pings, no markers, no per-vent aim.
- Group composition control.
- Group recall.

## Promotion

- The anchor is permanent and cannot be relocated. To gain a second recruit pole — to push the network's centre of mass toward a far cluster, for example — you craft **Promote Node** and apply it to an existing Hive Node in your network.
- The targeted node is destroyed and replaced by a Hive entity at the same position. The new hive participates in the same shared storage as every other hive in the network. Like the anchor, it is non-minable — promotion is a one-way action.
- Promotion costs significant pollution (initial value 1000, tunable). The source must be a Hive Node in the network. Promoted hives do not count toward the evolution-gated node limit.
- Promoted hives can themselves be the source for further node chains, so the network grows organically — anchor → nodes → promoted hive → more nodes → etc. — as evolution allows.

## Network

- Each Hive recruits creatures inside its 100×100 box. Each Hive Node also recruits, inside its own 50×50 box. Both are scaled by the infinite **Attraction Reach** tech (+10% per level), and the nests counted for the trickle rate are the nests inside that scaled reach — so a Reach level both pulls biters from further out and raises income wherever nests sit just beyond the box. Dropping nodes is still the way to spread recruitment outward across the map; Reach is the way to thicken it in place.
- Units recruited from a hive walk to that hive. Units recruited from a node walk to the nearest hive on the same surface (nodes have no storage of their own). Pheromone vents on the network divert nearby recruited units to themselves instead.
- Each Hive and Hive Node has a 100×100 / 50×50 construction zone where it builds. Connected zones extend the network.
- Connected hives and nodes share one resource pool.
- Loading a save must preserve or recover hive/node connections; existing hives and nodes in the world remain connected to the construction, recruitment, and storage network.
- **Node placement exception**: a Hive Node can be placed as long as it would connect to the network — i.e., the new node's own 50×50 box would overlap an existing hive or node — even if the placement position itself sits just outside the current network's build zone. All other buildings still require the placement position to be inside the network's build zone. Pheromone Vents are exempt — they are buildable anywhere.
- **Evolution-gated node count** is permanent and the threshold grows **exponentially** rather than linearly. The first node is free. The second node demands evolution ≥ 0.05. By the 50th node, the demand has climbed to ~0.90 evolution. The engineer's pollution and nest kills drive evolution, so node growth self-paces against engineer progress — you can't node-spam at minute zero, and a runaway engineer unlocks a runaway hive. **Hives do not count toward the node limit** — only Hive Node entities do. A promoted hive removes a node from the count and adds an unlimited hive in its place; you can keep growing nodes around it.
- **Uncap at high evolution.** Once the surface's enemy evolution crosses ~0.90, the cap lifts entirely — the hive is "unbounded" and node count is no longer paced against evolution. The exponential curve is asymptotic; this rule prevents the late-game threshold from running away into impossible territory.
- A single purple **creep** tile fills the same box outward in Chebyshev rings. Biters move faster on creep. The outermost ~2 rings are progressively patchy, and a single sparse ring extends just past the box, so the silhouette has a slightly irregular, organic edge instead of a perfect square. The fuzzed pattern is stable across save/load.

## Recruitment

- Without pollution: a steady trickle of biters wanders into the network. Trickle rate scales with the number of spawners (any `unit-spawner`, hive-placed or wild) inside the network's combined recruit range. Default 0.05 biters per second per spawner. More spawners in range → more biters available; no spawners → no trickle.
- The trickle pool is shared across all hives, hive nodes, and pheromone vents in the network.
- With pollution: any biter the engine attached to an attack group is recruited immediately, no quota, on top of the trickle.
- Biters the hive already owns never cost a second token. A hive-force biter inside a recruit box is redirected for free (toward a vent, a burst, or home).
- **Dispatched groups are left alone.** Biters marching in an attack group the hive itself sent out (from a Pheromone Vent or a Release Pheromones burst) are neither re-recruited nor absorbed by any hive or node along their path. Only after the engine releases them from their group do they become ordinary hive biters again and drift home when they cross a recruit box.
- Pheromones still override.

## Network collapse

- When the last hive in a network is destroyed, every other hive-side building in that network is destroyed too: hive nodes, pheromone vents, hive labs, hive storage chests.
- Hive workers belonging to the collapsed network die.
- Existing per-hive death rule still applies: storage chests release stored creatures as live units before destruction.
- Player-placed biter/spitter spawners and worm turrets are **not** destroyed. They live on the enemy force after the build-time swap and stay where they were. The hive can re-claim them by building a new hive within recruitment range — same as any wild nest.
- **Creep recedes.** When a hive or hive node is destroyed, the creep it placed reverts to the underlying terrain unless another surviving hive or node's range still covers it. With Hive Supremacy active, this means the engineer's structures stop being damaged the moment a source dies; without Supremacy the visual effect is the same. Creep covered by multiple sources stays until the last covering source dies.

## Forbidden zone

The hive director can fly anywhere the world isn't already claimed by humans. To stop the director from using god-mode flight as free reconnaissance over the engineer's base, the hive force is **physically blocked** from entering any chunk within `chunk_radius` chunks of a player-force entity — unless a hive-force unit is already in scout range of the director.

- **Buildings count broadly.** Any player-force entity that is *not* a vehicle is treated as base infrastructure — walls, turrets, assemblers, pipes, belts, the lot. (A single pipe is fragile; if a player drops one in the wilderness as bait it won't live long, and the hive needs no special handling for that case.) Vehicles (cars, tanks, spider-vehicles, etc.) are explicitly NOT triggers — they're fair game for the director to investigate.
- **Hive-presence exception.** If any hive-force entity (biter, hive worker, hive, hive node, lab, worm, spawner — any presence the hive owns) is within `scout_radius` tiles of the director when they enter a forbidden chunk, the zone opens. The intent is "you have a foothold in this area"; a hive counts as much as a biter does. A director who plants their anchor inside the engineer's base during pre-hive scouting is therefore not trapped the moment construction completes — their own hive is the foothold.
- **Pre-hive exemption.** A hive director who has no hives (and no in-progress anchor construction) is exempt from the forbidden-zone check entirely. They have only the Hive item in their loadout, so the only action they can take is placing a hive — but they may fly freely anywhere on the map, including over player territory, to pick a spot. The restriction kicks in the moment they have a live hive (or an anchor in construction).
- **Violation response.** Crossing into a forbidden chunk teleports the director back toward the nearest hive on their surface, or — if they have no hive yet — back toward the last permitted position. A chat message explains what happened: *"The hive recoils. Send a creature ahead to scout."*
- **Tunables are runtime-adjustable.** `chunk_radius` (default 2) and `scout_radius` (default 32 tiles, ~1 chunk) live in runtime-global Mod settings so players can experiment with the boundary mid-game.

## Hive Supremacy

Once **Hive Supremacy** is researched, anything on creep that isn't part of the hive ecosystem withers and dies.

- Hive structures, hive workers, recruited creatures, and vanilla biters / spitters / spawners / worm turrets are unaffected — they belong on creep.
- Trees on creep wither slowly (~30 seconds end-to-end). When a tree dies it releases its full vanilla pollution burst into the air, feeding back into recruitment pressure.
- Player-built structures, vehicles, and any other non-hive non-biter entity on creep take continuous damage and are destroyed in roughly 60 seconds.
- The effect only applies on hive-created creep, not on natural terrain.
- Hive Supremacy is a single-shot tech (no tier list, no infinite scaling).

## Cost

- Every absorbed creature is worth some pollution.
- Every build and every science pack costs pollution.
- The network's capacity is pre-checked before any spend: if the pool is short, the build is refused outright and no biters are consumed. The error message reports the gap as `Insufficient pollution: 30 / 100 (have / need).`
- Successful placements auto-refund the cursor, so a long row of buildings doesn't end with the cursor empty.
- The hive spends creatures to pay. The player never handles pollution items directly.

## Research

- All research uses **Pollution Science Packs**.
- Hive Spawners and Hive Labs unlock from gameplay events (placing a hive, spreading creep) rather than manual research.
- Worm tiers are researched manually in order.
- Attraction Reach is infinite (+10% per level, cost ramps with level).
- Hive Supremacy is a manual single-shot tech that turns creep hostile to non-hive entities.
- Pheromone Vent is a single-shot tech, prerequisite Small Worms, that unlocks the Pheromone Vent recipe.
- Attack Group Size is an infinite tech (+2 per level, cost ramps), prerequisite Pheromone Vent, that increases the dispatch threshold of every Pheromone Vent.
- The vanilla tech tree is hidden on the hive force.

## Player guidance

The mod ships just-in-time onboarding signals at first-time milestones and a re-readable help command, so a new player can pick up the core flow without leaving the game.

- **First-time milestones.** Each of these prints a one-line chat message the first time it happens in the save and never again:
  - Joining the hive.
  - First Hive placed (legacy) / Hive construction completed (anchor binding) — fires when the hive becomes live, so the message lands when the player can actually act on it. With anchor binding off this is the moment of placement; with anchor binding on it is the moment the 30-second construction window closes.
  - First creep tile spread — confirms Hive Labs are now unlocked.
  - First Hive Lab placed.
  - First hive research finished.
- **`/hm-help` console command.** Prints a structured summary of the core mechanics: join → place hive → watch pollution → place nodes → build labs → research → expand. Re-readable on demand. Works in single-player and multiplayer.
- Tooltips on items, entities, and techs lean toward "what does the player do with this" rather than pure description.
- Voice is the hive's, not a tutorial system's: messages read as observations from the hive about itself, never as imperative tutorial prompts.

## Debug fixtures

- **Pollution Vent** (debug) — a free-to-place emitter that injects ~1000 active drills' worth of pollution per tick into the world. Hidden behind a startup setting **Hive Mind Reworked — Debug pollution vent** (default **off**). When off the recipe, the loadout entry, and the item are all unavailable; flipping the setting on and restarting the world makes the recipe appear in the director's loadout. Intended for testing creep growth, recruitment pressure, and supremacy on hive-only sandbox saves; ordinary playthroughs should leave it off.

## Non-goals

- No converting vanilla nests.
- No replacing vanilla spawners.
- No population cap.
- No leaving the hive.

## Save compatibility

From this version onward, saves made on any released version must load without problems on later versions. Migration paths in `on_configuration_changed` are mandatory whenever a state shape, prototype default, or balance number changes. Older pre-policy saves (0.10.2 and below) may need one-shot conversions on first load but must not leave the runtime in a broken state.

---

Implementation choices, internal entity names, and engine-level details live in [design.md](design.md).
