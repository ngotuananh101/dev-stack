# Settings and SSL Orchestration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete phase 2b: Settings renders state and prompts, while use cases order LAN, migration, and SSL effects through injected capabilities.

**Architecture:** Settings presentation exposes controller/state providers. Root composition binds existing Settings persistence, Apps and Sites behavior to those seams. Generic SSL installation requests only a typed certificate preference capability; configuration effects remain outside the privileged adapter.

**Tech Stack:** Dart, Flutter desktop, Riverpod, SQLite.

**Spec:** `docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md`, phase 2b.

## Global Constraints

- Keep the current Flutter, Riverpod, and SQLite stack and use the checked-in lockfile. No schema, packaging, profile defaults, paths, or copy changes.
- No commit, push, GitHub dispatch, or release without separate user authorization. Create an implementation branch before committing if authorized; each task is a checkpoint, not automatic commit permission.
- Use fakes, temporary files, or in-memory SQLite. Do not launch real managed services, open host ports, or modify host registry, certificates, hosts files, or databases.
- Preserve existing error messages, command arguments, privilege decisions, remembered prompts, settings publication, file/config policy and snapshot timing. Existing Apps/Sites consumers can keep the old settings read projection until their assigned slices.

## Review Focus

- If the page unmounts while one LAN stage is running, skip all following stages; if a stage throws, do not restart. A per-site rebuild failure is logged within the delegated Sites stage and permits later sites and restart.
- A base directory source that does not exist skips migration; a failed migration while active leaves the preference unchanged. Keep the current distinction between UI disposal and data operation completion; never call setState after disposal.
- One transaction covers both metadata stores; a failure in the second write must not commit the first. Keep file failure, best-effort config/env rewrite, and SQLite failure behavior distinct.
- Initial SSL load, loading/error transitions, and repeated bool emissions do not trigger reconfiguration. A change between two known different bools triggers one existing installer pass.
- Install/reinstall/uninstall and boot prompts retain the same prior approval and persistence semantics; no duplicated certificate state or controller lifetime.

---

### Task 1: Extract Settings orchestration and SSL capability

**Files:** `lib/features/settings/{application,data,domain,presentation}/`, `lib/app/providers/` (settings bindings and lifecycle integration), `lib/core/services/ssl_service.dart`, `tool/check_architecture.dart`, `tool/architecture_legacy_edges.json`, `test/features/settings/`, and focused SSL/app tests or helper overrides where needed.

**Interfaces:** Plain Dart `SetLanAccess` or equivalent takes `(bool enabled, {required bool Function() isActive})` and awaits persist, global rewrite without restart, site rewrite without restart, and one restart pass, checking `isActive` after each of the first three awaits. Plain Dart `MigrateBaseDirectory` coordinates injected filesystem, atomic metadata rewrite, and process environment operations; use an explicit source-existence result to preserve page decisions. Bind the combined SQLite rewrite in app composition to the same root database. Separate read/update settings from filesystem/process code; introduce only the persistence and UI state seams needed. Extract SSL status projection in core over an injected bool preference read/listen/write seam, adapted from the same Settings source in composition. Prefer an exact widget-facing settings controller API to a re-export of infrastructure. Move webserver reconfiguration on real SSL transition to a fake-testable app effect without changing installer behavior.

- [ ] Add failing fake-driven tests for LAN ordering, disposal at each boundary, aborting error, and SSL transition filtering; add temp/in-memory migration tests for copy/rewrite, write failure and transaction rollback (both stores).
- [ ] Extract application workflows; keep restart-now confirmation/dialog in UI and move service-stop/exit implementation behind the controller's outer capability. Keep the original order, best-effort stop, dialog dismissal, then exit.
- [ ] Inject SSL settings dependency outside core; bind install/uninstall and progress through Settings controller; retain launch/tray settings and latest-preference reads from phase 2a. Update fake overrides without changing generated code by hand.
- [ ] Retire the six phase 2b legacy edges. Defer enabling Settings strict mode until phase 8b removes its diagnostics-modal edge, unless that edge is already retired. No new legacy edges. Fix only dependency seams needed by this phase, not later workflows.
- [ ] Verify Settings, SSL, relevant Sites/error-sequencing and architecture tests plus analyzer; report focused counts and any Windows-only paths not executed. Hand off a review snapshot; no commit.
