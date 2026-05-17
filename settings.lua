-- Settings.
--
-- The hm-anchor-binding and hm-evolution-gate startup booleans were
-- removed: those mechanics are now permanent. The mod assumes both in its
-- balance.
--
-- Debug telemetry stays a runtime-global toggle so it can be flipped
-- mid-session for tuning sessions. Debug pollution vent is a startup
-- toggle because it's a fixture, not a runtime knob. Forbidden-zone
-- tunables are runtime-global so players can experiment with the
-- boundary mid-save.

data:extend(
{
  -- Debug fixture: free-placement pollution emitter used for sandbox tuning.
  -- Off by default so ordinary playthroughs never see it.
  {
    type          = "bool-setting",
    name          = "hm-debug-vent",
    setting_type  = "startup",
    default_value = false,
    order         = "c"
  },
  -- Forbidden-zone rule: chunk radius around player-force entities the
  -- hive director cannot cross unless a hive-force unit is in scout range.
  {
    type          = "int-setting",
    name          = "hm-forbidden-zone-chunk-radius",
    setting_type  = "runtime-global",
    default_value = 2,
    minimum_value = 0,
    maximum_value = 10,
    order         = "fa"
  },
  -- Forbidden-zone rule: tile radius around the director within which a
  -- hive-force unit counts as "scout present" and lifts the block.
  {
    type          = "int-setting",
    name          = "hm-forbidden-zone-scout-radius",
    setting_type  = "runtime-global",
    default_value = 32,
    minimum_value = 8,
    maximum_value = 256,
    order         = "fb"
  },
  -- Debug telemetry. When off, Telemetry.flush_* is a no-op and the
  -- script-output/hm-debug.txt file stays untouched. Default off so end
  -- users get a quiet save folder; turn on for tuning sessions.
  --
  -- Runtime-global so the toggle takes effect mid-session.
  {
    type          = "bool-setting",
    name          = "hm-debug-telemetry",
    setting_type  = "runtime-global",
    default_value = false,
    order         = "z"
  }
})
