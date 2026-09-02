# Hive Mind Reworked

A Factorio 2.0 mod where you leave your engineer life behind and direct a biter hive.

## How it works

1. Press **Join the Hive** to become the hive director, or **Reject the Hive** to opt out. Both are permanent, so both buttons are two-step: click once to arm, click the red confirm to commit. Joining dissolves your body — you become a directing presence with no inventory of your own.
2. You receive one **Hive** seed. Fly anywhere and pick your ground — but pick it well: **the hive feeds on biters born at wild nests inside its 100×100 box**. More nests in reach means a faster trickle of recruits; ground with no nests earns nothing. Placement starts a 30-second binding — mine the hive during those seconds to take the seed back. After that the anchor is permanent.
3. Biters drift in, walk onto the hive, and are absorbed into the network's shared pool. The read-out at the top of the screen shows the pool's pollution value; hover it to see how many nests feed you and how fast.
4. Build by placing items (the cursor auto-refills) or ghosts. Either way a **hive worker** — a ground-bound wriggler — walks from the nearest hive or node and grows the structure on arrival. Every build costs pollution from the pool; tooltips show costs, and a build the pool can't pay for is refused without consuming biters.
5. Place **Hive Nodes** to extend construction, recruitment, and creep outward. Node count is evolution-gated: each new node demands richer enemy evolution (gently at first, steeply later; the gate lifts entirely past 0.90). The engineer's pollution drives evolution, so your expansion paces against theirs.
6. Place a **Hive Lab** (unlocked when creep first spreads) — it feeds itself Pollution Science Packs from the pool and researches the hive-only tech tree.
7. Take the fight to the engineer:
   - **Release Pheromones** — a single-shot lure at your position; recruits converge and dispatch as an autonomous attack group.
   - **Pheromone Vents** — a standing lure, buildable anywhere, free; gathers the network's incoming biters and dispatches them as autonomous attack groups. Retune the batch size with the small / default / large mode marker recipes.
   - **Hive Supremacy** (research) — anything standing on your creep that isn't hive withers and dies.
8. **Promote Node** converts a node into a second Hive — shared storage, a second recruit pole, real redundancy. The network only collapses when *every* hive in it dies; if that happens you receive a fresh seed and start again.

`/hm-help` re-prints the hive's summary of all of this at any time, and the in-game **Tips and tricks** window carries a Hive Mind Reworked section whose pages unlock as your directorate grows.

## Buildings

| Item | Built entity | Cost (pollution) | Notes |
|---|---|---|---|
| Hive | `hm-hive` | free | One seed per player, permanent after its 30-second binding. 100×100 build/recruit box. |
| Hive Node | `hm-hive-node` | 100 | Extends the network; 50×50 box; evolution-gated count. |
| Hive Lab | `hm-hive-lab` | 150 | Self-feeds Pollution Science Packs (25 pollution each). |
| Biter Spawner | vanilla `biter-spawner` | 500 | Real enemy-force spawner after the build-time swap. |
| Spitter Spawner | vanilla `spitter-spawner` | 500 | Same swap mechanic. |
| Small / Medium / Big / Behemoth Worm | vanilla worm turrets | 200 / 350 / 600 / 1000 | Tier-gated defences. |
| Pheromone Vent | `hm-pheromone-vent` | free | Buildable anywhere; diverts and dispatches the biter stream. |
| Promote Node | marker recipe | 1000 | Converts the closest node in range to a Hive. |

Connected hives and nodes share one resource pool held at the network's primary hive — clicking any hive or node opens the same storage.

## Creep

A single purple creep tile fills each hive's and node's box outward in rings with a fuzzed, organic edge. Biters move faster on creep. When a hive or node dies, the creep it placed recedes unless another surviving source still covers it.

## The forbidden zone

Human territory repels the director: chunks near engineer structures are closed to you unless something of the hive — a biter, a worker, a building — already stands near you. Before your first hive exists you may scout freely. Violations teleport you back and the hive tells you why.

## Research

All hive research runs on Pollution Science Packs. Hive Spawners (auto: first hive) and Hive Labs (auto: first creep) unlock from gameplay; worm tiers, Hive Supremacy, Pheromone Vent, Attack Group Size (infinite, +2 per level), and Attraction Reach (infinite, +10% reach per level for every hive and node, pulling more nests into the trickle) are researched in the lab. The vanilla tree is hidden.

## Multiplayer

Pheromone bursts are per-player and only divert the caster's own network. Networks (and their recruit buckets and storage) are shared by all players whose hives overlap.

## Dev workflow

See [DEVELOPMENT.md](DEVELOPMENT.md) for helper scripts and the isolated dev profile setup.

## Spec

- [requirements.md](requirements.md) — player-facing intent.
- [design.md](design.md) — implementation choices and engine details.
