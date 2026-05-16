# Prompt preferences

Project-specific deltas only. Style, info-sourcing, tool use, runner handoffs, feature workflow, and maintenance rules live in the `ai-herding:session-primer` skill's Rules section (re-injected at the start and end of every prompt). This file carries only what is specific to the Factorio mod and not covered there.

## Versioning

- Version changes require explicit MCP AQ approval (already in the global Rules).
- **Project-specific reason**: releases are pushed manually to mods.factorio.com. Autonomous version bumps cause inconsistent updates between the repo and the portal.

## Maintenance

- When the user states a project-specific rule, add it here.
- When the user states a methodology-wide rule, it belongs in the session-primer Rules section, not here.
