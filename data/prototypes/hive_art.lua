-- Own art (free CC BY models rendered by ingo; credits in credits.md) that
-- replaces the copied Space Age art for the hive node, the pheromone vent and
-- the hive crawler (worker). Sizes are set by the two factors below, applied
-- on top of the scale in each sheet's .lua.
local util = require("util")

local art = {}

local prefix = "__Hive_Mind_Reworked__/graphics/"

-- On-screen size factors. Node: 1.0 = ~3 tiles across. Crawler: 1.9 = about
-- the old wriggler's length (~2.2 tiles).
art.NODE_SCALE = 1.0
art.CRAWLER_SCALE = 1.9

art.node_icon = prefix .. "icons/hive-node.png"
art.crawler_icon = prefix .. "icons/hive-crawler.png"
art.icon_size = 64

-- util.sprite_load copies only size, shift and files from the metadata; the
-- frame and direction counts and the scale are passed in here.
local function load(path, factor, extra)
  local meta = require(prefix .. path)
  local o = {
    frame_count = meta.frame_count or 1,
    direction_count = meta.direction_count or 1,
    scale = (meta.scale or 0.5) * factor,
  }
  for k, v in pairs(extra or {}) do o[k] = v end
  local layer = util.sprite_load(prefix .. path, o)
  layer.shift = {layer.shift[1] * factor, layer.shift[2] * factor}
  return layer
end

function art.node_animation()
  return {
    layers = {
      load("entity/hive-node/hive-node", art.NODE_SCALE,
        {animation_speed = 0.1, run_mode = "forward-then-backward"}),
      load("entity/hive-node/hive-node-shadow", art.NODE_SCALE,
        {animation_speed = 0.1, run_mode = "forward-then-backward", draw_as_shadow = true}),
    }
  }
end

function art.crawler_run_animation()
  return {
    layers = {
      load("entity/hive-crawler/hive-crawler", art.CRAWLER_SCALE),
      load("entity/hive-crawler/hive-crawler-shadow", art.CRAWLER_SCALE, {draw_as_shadow = true}),
    }
  }
end

-- The worker keeps the wriggler's sounds and behaviour; only its look changes.
function art.apply_crawler(unit)
  local run = art.crawler_run_animation()
  unit.run_animation = run
  unit.icon = art.crawler_icon
  unit.icon_size = art.icon_size
  unit.icons = nil
  if unit.attack_parameters then
    unit.attack_parameters.animation = table.deepcopy(run)
  end
end

return art
