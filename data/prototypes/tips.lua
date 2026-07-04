-- Tips-and-tricks entries (0.12.0) — the engine-native onboarding surface.
--
-- Chat guidance is one-shot and scrolls away; tooltips teach only at the
-- point of hover. These entries are the re-readable manual, living in the
-- standard Tips and tricks window every player already knows. Entries are
-- drip-fed: each carries a trigger that suggests it (flashing notification)
-- at the moment it becomes relevant — the vanilla pattern.
--
-- Text lives in locale [tips-and-tricks-item-name] / [-description], written
-- in the hive's voice but instructional (see requirements → Player guidance).
-- No simulations — text-only entries are cheap and carry the load; clips can
-- be added later if ever worth the authoring cost.

local shared = require("shared")

local CATEGORY = "hive-mind-reworked"

local function tip(def)
  return
  {
    type            = "tips-and-tricks-item",
    name            = def.name,
    category        = CATEGORY,
    order           = def.order,
    indent          = def.indent or 1,
    is_title        = def.is_title or false,
    starting_status = def.starting_status or "locked",
    dependencies    = def.dependencies,
    trigger         = def.trigger
  }
end

data:extend(
{
  {
    type  = "tips-and-tricks-item-category",
    name  = CATEGORY,
    order = "z[hive-mind-reworked]"
  },

  -- Section header. Always visible so the section exists in the list even
  -- before anything unlocks.
  tip{
    name            = "hm-tips-title",
    order           = "a",
    indent          = 0,
    is_title        = true,
    starting_status = "unlocked"
  },

  -- Joining: suggested to everyone shortly after game start — the join /
  -- reject buttons are shown to everyone, so everyone deserves the page
  -- that explains them.
  tip{
    name    = "hm-tips-joining",
    order   = "b",
    trigger = {type = "time-elapsed", ticks = 60 * 30}
  },

  -- The anchor: fires the moment the seed is planted — mid-construction,
  -- while the 30-second escape hatch is still open.
  tip{
    name    = "hm-tips-anchor",
    order   = "c",
    trigger = {type = "build-entity", entity = shared.entities.hive, count = 1}
  },

  -- The economy rule. Chained off the anchor page so the reading flow leads
  -- straight from "you planted it" to "here is why the ground matters".
  tip{
    name         = "hm-tips-nests",
    order        = "d",
    dependencies = {"hm-tips-anchor"},
    trigger      = {type = "dependencies-met"}
  },

  tip{
    name         = "hm-tips-workers",
    order        = "e",
    dependencies = {"hm-tips-nests"},
    trigger      = {type = "dependencies-met"}
  },

  -- Nodes: fires on the first node placement; the read-chain from the
  -- workers page is the fallback for players who ghost-place (the built
  -- entity is swapped out fast enough that the engine may not count it).
  tip{
    name         = "hm-tips-nodes",
    order        = "f",
    dependencies = {"hm-tips-workers"},
    trigger =
    {
      type = "or",
      triggers =
      {
        {type = "build-entity", entity = shared.entities.hive_node, count = 1},
        {type = "dependencies-met"}
      }
    }
  },

  -- Promotion: chained off the nodes page — it is the nodes mechanic's
  -- natural continuation (a node slot becomes a second hive).
  tip{
    name         = "hm-tips-promotion",
    order        = "g",
    dependencies = {"hm-tips-nodes"},
    trigger      = {type = "dependencies-met"}
  },

  -- Pheromones: chained off the nodes page (the unlock threshold matches
  -- the second node's evolution gate, so the timing lines up in play).
  tip{
    name         = "hm-tips-pheromones",
    order        = "h",
    dependencies = {"hm-tips-nodes"},
    trigger      = {type = "dependencies-met"}
  },

  -- Vents: vent placement is the natural moment, with the read-chain off
  -- the pheromones page as fallback (mode markers are taught here).
  tip{
    name         = "hm-tips-vents",
    order        = "i",
    dependencies = {"hm-tips-pheromones"},
    trigger =
    {
      type = "or",
      triggers =
      {
        {type = "build-entity", entity = shared.entities.pheromone_vent, count = 1},
        {type = "dependencies-met"}
      }
    }
  },

  tip{
    name         = "hm-tips-rules",
    order        = "j",
    dependencies = {"hm-tips-anchor"},
    trigger      = {type = "dependencies-met"}
  }
})
