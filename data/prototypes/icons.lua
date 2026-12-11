-- Final icon pass (runs last in data.lua): ingo's own technology and item
-- icons replace the borrowed vanilla ones. Files are named after the
-- prototype: graphics/technology/<tech>.png (256) and graphics/icons/<item>.png
-- (64). Recipes and entities that show the same thing get the same icon.
local shared = require("shared")

local prefix = "__Hive_Mind_Reworked__/graphics/"

local function set(type_name, name, file, size)
  local p = data.raw[type_name] and data.raw[type_name][name]
  if not p then return end
  p.icon = file
  p.icon_size = size
  p.icons = nil
end

for _, tech in pairs(shared.technologies) do
  set("technology", tech, prefix .. "technology/" .. tech .. ".png", 256)
end

local item_icons = {
  [shared.items.pollution_science_pack] = "hm-pollution-science-pack",
  [shared.items.pollution] = "hm-pollution",
  [shared.items.pheromones] = "hm-pheromones",
  [shared.items.promote_node] = "hm-promote-node",
  [shared.items.pollution_generator] = "hm-pollution-generator",
}
for name, file in pairs(item_icons) do
  local path = prefix .. "icons/" .. file .. ".png"
  for _, type_name in pairs({"item", "tool", "capsule", "item-with-entity-data"}) do
    set(type_name, name, path, 64)
  end
  set("recipe", name, path, 64)
end

-- Recipes and entities named differently from their item.
set("recipe", shared.recipes.pheromones_on, prefix .. "icons/hm-pheromones.png", 64)
set("recipe", shared.recipes.promote_node, prefix .. "icons/hm-promote-node.png", 64)
set("recipe", shared.recipes.pollution_generator, prefix .. "icons/hm-pollution-generator.png", 64)
for _, type_name in pairs({"electric-energy-interface", "assembling-machine", "container", "simple-entity-with-owner"}) do
  set(type_name, shared.entities.pollution_generator, prefix .. "icons/hm-pollution-generator.png", 64)
end
