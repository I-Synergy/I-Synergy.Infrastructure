# Session Context - 2027-01-01

**Written By:** Claude Code

## Current State

- Shared Bicep module library (14 modules), published as
  `ghcr.io/<owner>/bicep/<module>:<version>`, date versions only (`yyyy.1MMdd.1HHmm`, UTC). The optional step to an
  Azure registry is off: `BICEP_REGISTRY` and the Azure sign-in were removed.
- Shared workflows for publishing apps (Android, iOS and macOS) and for the GitHub release, described in README under
  "Publishing apps". Other targets follow: Windows, app service, job, static web app.
- CI and release run on GitHub Actions (`.github/workflows/`). Publishing to Azure uses OIDC.
- SonarQube Cloud (`I-Synergy_I-Synergy.Infrastructure2`) analyses only the module library (`.sonarcloud.properties`).
- `front-door-firewall` stops scanners (since 2027-01-01). Its patterns are tested by `scripts/test-firewall-rules.py` in CI.
- The AI template is on release 2026.11226.10657 (`.ai/ai.json`). The solution scaffold
  (`.ai/reference/templates/solution/`) is left out: this repository has no application.

## Constraints

- Bicep CLI is pinned to 0.49.2: another build pruned existing registry tags on publish.
- Module quirks (traffic, probes, ephemeralStorage BCP073, sql-database scope BCP165, secure
  params, opt-in environment, hoisted for-expressions) are load-bearing. Do not "clean them up".
- This repository is meant to be public. Never add names, ids, domains or secrets of an organization or a
  project: they belong in parameters, repository variables or the consuming project.
- Registries outside Azure need the experimental Bicep feature `ociEnabled`; check it when raising the Bicep version.
