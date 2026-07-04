-- Player guidance: first-time milestone messages + /hm-help command.
--
-- Each milestone fires at most once per save. State at
-- `state.guidance.seen[<key>] = true`. Keys: join, first_hive, first_creep,
-- first_lab, first_research.
--
-- `Guidance.fire(key)` is the single emit primitive: returns early if the
-- flag is set, otherwise sets it and prints the matching localised line to
-- every joined player. Idempotent.
--
-- /hm-help is registered in main.lua alongside /hm-telemetry. The command
-- prints a sequence of localised lines (header + flow + pollution +
-- pheromones + vents + promote + anchor + supremacy) — translators have
-- per-line keys to land on.

local shared = require("shared")
local State  = require("script.state")

local M = {}

-- Diagnostic logger — flips on with the hm-debug-telemetry runtime setting.
-- Useful when checking whether a milestone is firing as expected without
-- needing to watch the chat log.
local function log_guidance(msg)
  if not shared.feature_enabled("hm-debug-telemetry") then return end
  log("[hm-guidance] tick=" .. tostring(game.tick) .. " " .. msg)
end

-- Print `localised` to every joined player. Used by milestone fires and
-- by /hm-help (where the caller iterates the help lines).
local function print_to_joined(localised)
  local s = State.get()
  for player_index in pairs(s.joined_players or {}) do
    local player = game.get_player(player_index)
    if player and player.valid then
      player.print(localised)
    end
  end
end

-- Emit the milestone message and set the seen flag. No-op on subsequent
-- calls for the same key. Returns true on the first fire, false otherwise
-- (useful for callers that want to chain behaviour).
function M.fire(key)
  if not key then return false end
  local s = State.get()
  s.guidance = s.guidance or { seen = {} }
  s.guidance.seen = s.guidance.seen or {}
  if s.guidance.seen[key] then return false end
  s.guidance.seen[key] = true
  log_guidance("fire key=" .. tostring(key))
  print_to_joined({"message.hm-guidance-" .. key})
  return true
end

-- ── Milestone hooks ─────────────────────────────────────────────────────────

function M.on_join(player)
  if not (player and player.valid) then return end
  M.fire("join")
end

function M.on_hive_built(entity, player_index)
  if not (entity and entity.valid) then return end
  M.fire("first-hive")
end

function M.on_creep_first_tile(entity)
  -- Called from Creep.tick on the same branch that auto-researches
  -- hm-hive-labs. Cheap: the check inside fire() short-circuits after the
  -- first hit.
  M.fire("first-creep")
end

function M.on_lab_built(entity, player_index)
  if not (entity and entity.valid) then return end
  M.fire("first-lab")
end

function M.on_research_finished(event)
  -- Only fire for hive-side tech completions on the hive force; other mods'
  -- research events arrive here too.
  if not (event and event.research and event.research.valid) then return end
  local name = event.research.name
  if type(name) ~= "string" or name:sub(1, 3) ~= "hm-" then return end
  if event.research.force.name ~= shared.force_name then return end
  M.fire("first-research")
end

-- ── /hm-help ─────────────────────────────────────────────────────────────────

-- Help lines, in print order. Anchor binding and evolution gate are
-- permanent in this version, so their explanations are always shown —
-- the previous conditional-by-setting logic was removed alongside the
-- startup booleans.
local HELP_LINES =
{
  "hm-help-header",
  "hm-help-flow",
  "hm-help-pollution",
  "hm-help-nests",
  "hm-help-workers",
  "hm-help-pheromones",
  "hm-help-vents",
  "hm-help-promote",
  "hm-help-anchor",
  "hm-help-evolution",
  "hm-help-forbidden",
  "hm-help-supremacy"
}

-- Console command body. Prints the help summary to the invoking player
-- (single-player or MP) or to stdout if invoked from a server console with
-- no associated player.
function M.command_hm_help(event)
  local player = event and event.player_index and game.get_player(event.player_index) or nil
  local function reply(line)
    local msg = {"message." .. line}
    if player and player.valid then player.print(msg) else print(msg) end
  end
  log_guidance("hm-help player=" .. tostring(event and event.player_index))
  for _, key in ipairs(HELP_LINES) do reply(key) end
end

return M
