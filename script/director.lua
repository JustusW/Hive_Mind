-- Player ↔ hive director state.
--
-- A "hive player" is a player that has joined the hive. They are switched to
-- the god controller, assigned to the hivemind force, and locked into a
-- permission group that blocks mining, dropping, and inventory transfers.
--
-- This module also owns the join button GUI and the mining/decon interception
-- handlers that keep the director from manipulating the world by hand.

local shared    = require("shared")
local State     = require("script.state")
local Force     = require("script.force")
local Hive      = require("script.hive")
local Creatures = require("script.creatures")
local Anchor    = require("script.anchor")
local Network   = require("script.network")
local Safe      = require("script.safe")
local Guidance  = require("script.guidance")

local M = {}

-- ── Player state ─────────────────────────────────────────────────────────────

function M.is_player(player)
  if not (player and player.valid) then return false end
  return State.get().joined_players[player.index] == true
end

function M.is_rejected(player)
  if not (player and player.valid) then return false end
  return State.get().rejected_players[player.index] == true
end

-- ── Hive buttons ─────────────────────────────────────────────────────────────
--
-- Two sibling buttons — "Join the Hive" and "Reject the Hive" — live inside
-- a private horizontal flow under `player.gui.top`. We avoid mod-gui's shared
-- frame so that once the player commits either way and we tear the buttons
-- down, the entire container goes with them and no empty bordered box is
-- left behind. Rejection is persisted in `rejected_players` and survives
-- save/load.

local FLOW_NAME = "hm-button-flow"

local function get_flow(player, create)
  local existing = player.gui.top[FLOW_NAME]
  if existing then return existing end
  if not create then return nil end
  return player.gui.top.add{
    type      = "flow",
    name      = FLOW_NAME,
    direction = "horizontal"
  }
end

-- Recursively destroy any element whose name matches one of the hive
-- buttons. Used to evict leftover buttons that older versions parked in
-- mod_gui's shared frame, so a config-change cleanup doesn't double-show.
local function purge_legacy_buttons(element)
  if not (element and element.valid) then return end
  if element.name == shared.gui.join_button
     or element.name == shared.gui.reject_button then
    element.destroy()
    return
  end
  if element.children then
    for _, child in pairs(element.children) do purge_legacy_buttons(child) end
  end
end

function M.update_hive_buttons(player)
  if not (player and player.valid) then return end
  -- Remove any stray buttons sitting outside our owned flow (e.g. ones
  -- placed by an older version of this mod into mod_gui's frame).
  for _, root_name in pairs({"top", "left", "screen"}) do
    local root = player.gui[root_name]
    if root and root.valid then
      for _, child in pairs(root.children) do
        if child.name ~= FLOW_NAME then purge_legacy_buttons(child) end
      end
    end
  end
  if M.is_player(player) or M.is_rejected(player) then
    local existing = get_flow(player, false)
    if existing then existing.destroy() end
    return
  end
  local flow = get_flow(player, true)
  if not flow[shared.gui.join_button] then
    flow.add{
      type    = "button",
      name    = shared.gui.join_button,
      caption = {"gui.hm-join-hive"},
      tooltip = {"gui.hm-join-hive-tooltip"}
    }
  end
  if not flow[shared.gui.reject_button] then
    flow.add{
      type    = "button",
      name    = shared.gui.reject_button,
      caption = {"gui.hm-reject-hive"},
      tooltip = {"gui.hm-reject-hive-tooltip"}
    }
  end
end

function M.update_all_hive_buttons()
  for _, player in pairs(game.players) do M.update_hive_buttons(player) end
end

-- ── Director state ───────────────────────────────────────────────────────────

-- Move `player` onto the hive force as a god-controller and clear their
-- inventory + cursor. Idempotent.
function M.apply(player)
  local force = Force.get_hive()
  Force.configure(force)
  player.force = force
  player.permission_group = Force.get_permission_group()
  -- "The body is gone" (requirements → Player flow) — literally. The god
  -- controller detaches the character but leaves the entity standing in
  -- the world as a player-force husk: a military target that skews
  -- dispatch routing, a forbidden-zone trigger around spawn, and a
  -- fiction break. Capture it before the controller swap and destroy it.
  local body = player.character
  if player.controller_type ~= defines.controllers.god then
    player.set_controller({type = defines.controllers.god})
  end
  if body and body.valid then body.destroy() end
  local inv = player.get_main_inventory()
  if inv then inv.clear() end
  player.clear_cursor()
end

-- ── Director loadout ────────────────────────────────────────────────────────
--
-- The director can never carry vanilla items: the only way they interact with
-- the world is by placing hive structures. We keep one of every currently-
-- buildable item in their inventory at all times and pin the same items to
-- the quickbar in a stable order so the player can pick them with hotkeys
-- without having to rummage through the inventory window.
--
-- "Currently buildable" means the gating recipe is enabled on the hive force.
-- A new building unlocked by research therefore appears in the loadout on
-- the next watchdog tick (or immediately on join / respawn).

local buildable_items =
{
  {item = shared.items.hive,                 recipe = shared.recipes.hive},
  {item = shared.items.hive_node,            recipe = shared.recipes.hive_node},
  {item = shared.items.hive_lab,             recipe = shared.recipes.hive_lab},
  {item = shared.items.hive_spawner,         recipe = shared.recipes.hive_spawner},
  {item = shared.items.hive_spitter_spawner, recipe = shared.recipes.hive_spitter_spawner},
  {item = shared.items.pollution_generator,  recipe = shared.recipes.pollution_generator}
}
for _, tier in pairs(shared.worm_tiers) do
  buildable_items[#buildable_items + 1] =
    {item = shared.worm[tier].item, recipe = shared.worm[tier].recipe}
end

-- Count how many of `item_name` the player is currently holding in either
-- their main inventory or the cursor. Auto-refund-on-place puts the item
-- into the cursor, so checking only the main inventory makes the watchdog
-- think the player has none and re-issue another copy on every tick.
local function holding_count(player, item_name)
  local count = 0
  local cursor = player.cursor_stack
  if cursor and cursor.valid_for_read and cursor.name == item_name then
    count = count + cursor.count
  end
  local inv = player.get_main_inventory()
  if inv then count = count + inv.get_item_count(item_name) end
  return count
end

local function refill_loadout(player)
  if not (player and player.valid and M.is_player(player)) then return end
  local inv = player.get_main_inventory()
  if not inv then return end
  local force = player.force

  -- Items whose lifecycle is managed outside the watchdog and must not be
  -- stripped even when their gating recipe is disabled. The hm-hive item
  -- is one-shot: handed out by Anchor.ensure_hive_available, consumed by
  -- placement, re-granted on network collapse. Its recipe stays disabled
  -- the entire time (anchor binding is permanent), so a naive strip on
  -- disabled-recipe would erase the player's only Hive item the first
  -- watchdog tick after join.

  local quickbar = {}
  for _, entry in ipairs(buildable_items) do
    local recipe = force.recipes[entry.recipe]
    if recipe and recipe.enabled then
      if holding_count(player, entry.item) < 1 then
        inv.insert{name = entry.item, count = 1}
      end
      quickbar[#quickbar + 1] = entry.item
    else
      -- Recipe is currently disabled (tech not yet researched, etc.).
      -- Strip the matching item from the director's inventory + cursor so
      -- the loadout reflects only currently-buildable items.
      local externally_managed = entry.item == shared.items.hive
      if not externally_managed then
        local held = holding_count(player, entry.item)
        if held > 0 then
          local cursor = player.cursor_stack
          if cursor and cursor.valid_for_read and cursor.name == entry.item then
            cursor.clear()
          end
          inv.remove{name = entry.item, count = held}
        end
      else
        -- The externally-managed item still belongs in the quickbar so the
        -- player can see and place it. Add it to the pinned slots even
        -- though the watchdog isn't responsible for refilling it.
        if holding_count(player, entry.item) > 0 then
          quickbar[#quickbar + 1] = entry.item
        end
      end
    end
  end

  -- 2.1: quick bar slots are addressed by page and slot (10 per page), and
  -- the read returns a QuickBarSlot table ({type, filter = {name}}).
  for slot, item_name in ipairs(quickbar) do
    local page = math.floor((slot - 1) / 10) + 1
    local index = (slot - 1) % 10 + 1
    local current = player.get_quick_bar_slot(page, index)
    local current_name = current and current.filter and current.filter.name
    if current_name ~= item_name then
      player.set_quick_bar_slot(item_name, page, index)
    end
  end
end

function M.refill_all_loadouts()
  for _, player in pairs(game.players) do refill_loadout(player) end
end

-- Mark `player` as joined and apply the director state. No-op if already joined.
function M.join(player)
  if M.is_player(player) then return end
  State.get().joined_players[player.index] = true
  M.apply(player)
  refill_loadout(player)
  M.update_hive_buttons(player)
  -- Anchor binding is permanent. Every joining player gets their one
  -- starter hive via ensure_hive_available (idempotent — re-joins or
  -- transient states cannot produce a duplicate item).
  Anchor.ensure_hive_available(player)
  player.print({"gui.hm-hive-joined"})
  Guidance.on_join(player)
end

-- Mark `player` as having permanently refused the hive. Idempotent. Hides the
-- buttons and prints the obituary line. The player keeps their normal body
-- and force; the only effect is that the GUI never offers them the hive again.
function M.reject(player)
  if not (player and player.valid) then return end
  if M.is_player(player) or M.is_rejected(player) then return end
  State.get().rejected_players[player.index] = true
  M.update_hive_buttons(player)
  player.print({"gui.hm-hive-rejected"})
end

-- ── Inventory lockdown ───────────────────────────────────────────────────────

-- Clear `inventory_id` on a hive player. Used as the gun/ammo/armor inventory
-- handler — directors can never have any of that gear.
function M.clear_forbidden_inventory(player, inventory_id)
  if not M.is_player(player) then return end
  local inv = player.get_inventory(inventory_id)
  if inv then inv.clear() end
end

-- ── Mining lockdown ──────────────────────────────────────────────────────────
--
-- The permission group blocks mining at the input layer, but a few engine
-- paths can still slip through (script-driven mining, etc.). When a hive
-- player does mine an entity, queue it for re-creation on the next tick
-- and clear the produced item from their inventory.

local queued_restorations = {}

-- Per-player same-tick flag set by on_player_mined_entity when the mined
-- entity is an in-progress anchor (the one mining exception — see anchor.lua
-- docstring + design.md "Cancellation path"). on_player_mined_item consults
-- it to preserve the refunded hm-hive item instead of stripping it.
local anchor_cancel_pending = {}

-- Diagnostic logger — flips on with the hm-debug-telemetry runtime setting.
local function log_anchor(msg)
  if not shared.feature_enabled("hm-debug-telemetry") then return end
  log("[hm-anchor] tick=" .. tostring(game.tick) .. " " .. msg)
end

function M.on_player_mined_entity(event)
  local player = game.get_player(event.player_index)
  if not M.is_player(player) then return end

  local entity = event.entity
  if entity and entity.valid and entity.name == shared.entities.hive then
    -- Anchor-cancel escape hatch: an in-progress anchor (still inside its
    -- 30-second construction window) is the one entity a hive director may
    -- actually keep mined. Refund the hm-hive item by leaving event.buffer
    -- alone; flag the player so on_player_mined_item skips its strip.
    local s = State.get()
    local pending = s.pending_anchor_constructions[entity.unit_number]
    if pending and pending.deadline_tick and game.tick < pending.deadline_tick then
      -- on_player_mined_entity does NOT fire the on_entity_died family, so
      -- Death.on_removed won't run for this entity. Clean up the chest and
      -- the in-memory tracking records here. The chest is empty: recruitment
      -- skips in-construction hives (Scan.tick checks Anchor.is_building),
      -- so no creatures or pollution accumulate during the 30s window.
      Anchor.cancel(entity.unit_number)
      local chest = Hive.get_chest(entity)
      if chest and chest.valid then chest.destroy() end
      Hive.untrack(entity)

      anchor_cancel_pending[event.player_index] = game.tick
      log_anchor("cancel player=" .. tostring(event.player_index)
                 .. " unit=" .. tostring(entity.unit_number))
      player.print({"message.hm-anchor-construction-cancelled"})
      return
    end
  end

  -- Default path: the director can't keep what they mined. Clear the buffer
  -- (item never reaches inventory) and queue the entity for re-creation on
  -- the next tick so the world reverts.
  if event.buffer then event.buffer.clear() end
  if entity and entity.valid then
    queued_restorations[#queued_restorations + 1] =
    {
      name          = entity.name,
      position      = {x = entity.position.x, y = entity.position.y},
      direction     = entity.direction,
      surface_index = entity.surface.index,
      force_name    = entity.force and entity.force.name
    }
  end
  player.print({"message.hm-no-mining"})
end

function M.on_player_mined_item(event)
  local player = game.get_player(event.player_index)
  if not M.is_player(player) then return end

  -- Anchor-cancel path: leave the hm-hive item in inventory as the refund.
  -- Flag is set in on_player_mined_entity the same tick and consumed here.
  if anchor_cancel_pending[event.player_index] == game.tick then
    anchor_cancel_pending[event.player_index] = nil
    log_anchor("refund_preserved player=" .. tostring(event.player_index))
    return
  end

  local inv = player.get_main_inventory()
  if inv and event.item_stack then
    inv.remove{name = event.item_stack.name, count = event.item_stack.count}
  end
end

-- Drain the restoration queue. Called from on_tick.
function M.restore_mined_entities()
  if #queued_restorations == 0 then return end
  local pending = queued_restorations
  queued_restorations = {}
  for _, r in pairs(pending) do
    local surface = game.surfaces[r.surface_index]
    if surface then
      Safe.call("director.restore_mined", function()
        -- raise_built so the script-built path in Build.on_built re-tracks
        -- the restored entity (hive / node / lab / vent / generator, proxy
        -- swap included). Without it a restored hive_node came back
        -- untracked — and nodes have no world-scan safety net, so it was
        -- permanently inert. Non-hive-force restores are unaffected:
        -- on_built early-returns on the force check.
        surface.create_entity{
          name        = r.name,
          position    = r.position,
          direction   = r.direction,
          force       = r.force_name,
          raise_built = true
        }
      end)
    end
  end
end

-- Deconstruction lockdown is handled at the prototype level via the
-- "not-deconstructable" flag on every hive-side entity (see
-- data/prototypes/entities.lua → lock_decon). The engine refuses the mark
-- up front, so no on_marked_for_deconstruction handler is needed.

-- ── Player lifecycle ─────────────────────────────────────────────────────────

function M.on_player_created(event)
  local player = game.get_player(event.player_index)
  if player then M.update_hive_buttons(player) end
end

function M.on_player_respawned(event)
  local player = game.get_player(event.player_index)
  if not M.is_player(player) then return end
  M.apply(player)
  -- apply() always assigns the default (mining-blocked) permission group.
  -- If this player has a pending anchor construction, swap them back into
  -- the unlocked group so the 30-second cancel window keeps working.
  Anchor.reconcile_permission_groups()
  refill_loadout(player)
end

-- ── GUI events ───────────────────────────────────────────────────────────────

-- Two-step commitment (0.12.0, complaint-driven). Both buttons are
-- PERMANENT actions, so a single curious click must not commit. The first
-- click "arms" the button — caption flips to an explicit confirm line and
-- the style turns red — and only a second click executes. Arming one
-- button disarms the other. No expiry timer: the armed state is itself
-- the warning, and update_hive_buttons rebuilds pristine buttons on
-- player-created / config-changed anyway.

local function set_armed(element, confirm_caption)
  if not (element and element.valid) then return end
  element.caption = {confirm_caption}
  element.tags    = {armed = true}
  Safe.call("director.button_style", function() element.style = "red_button" end)
end

local function reset_armed(element, caption)
  if not (element and element.valid) then return end
  if element.tags and element.tags.armed then
    element.caption = {caption}
    element.tags    = {}
    Safe.call("director.button_style", function() element.style = "button" end)
  end
end

function M.on_gui_click(event)
  local element = event.element
  if not (element and element.valid) then return end
  local name = element.name
  if name ~= shared.gui.join_button and name ~= shared.gui.reject_button then return end
  local player = game.get_player(event.player_index)
  if not player then return end

  local armed = element.tags and element.tags.armed
  if not armed then
    local flow = get_flow(player, false)
    if name == shared.gui.join_button then
      set_armed(element, "gui.hm-join-hive-confirm")
      reset_armed(flow and flow[shared.gui.reject_button], "gui.hm-reject-hive")
    else
      set_armed(element, "gui.hm-reject-hive-confirm")
      reset_armed(flow and flow[shared.gui.join_button], "gui.hm-join-hive")
    end
    return
  end

  if name == shared.gui.join_button then
    M.join(player)
  else
    M.reject(player)
  end
end

local allowed_entity_gui =
{
  [shared.entities.hive]         = true,
  [shared.entities.hive_node]    = true,
  [shared.entities.hive_lab]     = true,
  [shared.entities.hive_storage] = true
}

-- Block hive directors from opening any GUI that isn't whitelisted, and
-- redirect the click on a hive to its hidden storage chest so the player
-- doesn't see the empty roboport interface.
function M.on_gui_opened(event)
  local player = game.get_player(event.player_index)
  if not M.is_player(player) then return end
  if event.gui_type == defines.gui_type.controller then return end
  if event.gui_type == defines.gui_type.crafting   then return end
  if event.gui_type == defines.gui_type.none       then return end
  if event.gui_type == defines.gui_type.entity
     and event.entity and event.entity.valid then
    -- Both hives and hive nodes route to the network's PRIMARY chest. The
    -- network has one shared inventory; clicking any hive or node always
    -- shows the same content, so the player never has to wonder which
    -- chest holds what.
    if event.entity.name == shared.entities.hive
       or event.entity.name == shared.entities.hive_node then
      local chest
      if event.entity.name == shared.entities.hive then
        chest = Network.primary_chest(event.entity)
      else
        local hive = Creatures.cached_nearest_hive(event.entity, Hive.all())
        if hive and hive.valid then chest = Network.primary_chest(hive) end
      end
      if chest and chest.valid then
        player.opened = chest
        return
      end
    end
    if allowed_entity_gui[event.entity.name] then return end
  end
  player.opened = nil
end

return M
