# Session Context - 2026-12-26

**Written By:** Claude Code

## Current State

- Shared Bicep module library (12 modules), published as
  `br:<registry>.azurecr.io/bicep/<module>:<version>`, date versions only (`yyyy.1MMdd.1HHmm`, UTC).
- CI and release run on GitHub Actions (`.github/workflows/`). Release uses Azure OIDC.
- SonarQube Cloud (`I-Synergy_I-Synergy.Infrastructure`) analyses only the module library (`.sonarcloud.properties`).
- The AI template is on release 2026.11226.10657 (`.ai/ai.json`). The solution scaffold
  (`.ai/reference/templates/solution/`) is left out: this repository has no application.

## Constraints

- Bicep CLI is pinned to 0.49.2: another build pruned existing registry tags on publish.
- Module quirks (traffic, probes, ephemeralStorage BCP073, sql-database scope BCP165, secure
  params, opt-in environment, hoisted for-expressions) are load-bearing. Do not "clean them up".
- This repository is meant to be public. Never add names, ids, domains or secrets of an organization or a
  project: they belong in parameters, repository variables or the consuming project.
- The release needs the repository variable `BICEP_REGISTRY`.
