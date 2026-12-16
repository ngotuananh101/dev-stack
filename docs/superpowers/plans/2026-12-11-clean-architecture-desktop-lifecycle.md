# Desktop Lifecycle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete phase 2a by removing feature knowledge from window and database infrastructure while preserving desktop startup and quit behavior.

**Architecture:** Plain Dart coordinators order startup and shutdown through injected callbacks. Root Riverpod composition owns wiring to existing managers; window, tray, login registration, and permission UI stay at the outer boundary. The database session closes a failed open before retry, including when injected profile initialization fails.

**Tech Stack:** Dart, Flutter desktop, Riverpod, nativeapi, SQLite.

**Spec:** `docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md`, phase 2a and lifecycle gates.

## Global Constraints

- Keep the current Flutter, Riverpod, and SQLite stack and use the checked-in lockfile. No schema, packaging, profile defaults, paths, or copy changes.
- No commit, push, GitHub dispatch, or release without separate user authorization. Create an implementation branch before committing if authorized; each task is a checkpoint, not automatic commit permission.
- Use fakes, temporary files, or in-memory SQLite. Do not launch desktop integration, real managed services, real tunnel exposure, or modify host registry, startup files, certificates, or databases.
- Keep phase 2b settings/SSL behavior and later feature internals in place. The SSL-to-webserver reconfiguration listener can move into app composition as a compatibility binding; extract its workflow in 2b.

## Review Focus

- Retry when SQLite opened but initializing the profile threw: close the failed connection and mount no consumers until a later complete success.
- A pending SSL prompt must not delay tunnel, CLI, Supervisor, or Cron startup; its late progress callback must not reach a disposed widget.
- Disposing MainScreen during CLI or Supervisor startup must keep the later stages from starting.
- Hiding to tray must not stop services; actual quit awaits graceful teardown before synchronous child cleanup.
- Start and stop must address the same root runtime instances; no additional root container or work on failed database attempts.

---

### Task 1: Extract desktop startup and shutdown

**Files:** `lib/main.dart`, `lib/core/database/database_bootstrap.dart`, `lib/core/services/window_service.dart`, `lib/app/application/desktop_lifecycle.dart`, `lib/app/providers/desktop_bindings.dart`, `tool/check_architecture.dart`, `tool/architecture_legacy_edges.json`, and focused tests under `test/app/`, `test/core/database/`, `test/core/services/`, or `test/widget_test.dart`.

**Interfaces:** The lifecycle coordinator accepts operations rather than importing feature types. Startup receives an SSL initiation callback and an `isActive` predicate; shutdown receives distinct graceful stop and final synchronous cleanup operations. Inject `void Function(AppDatabase)` profile initialization into `DatabaseBootstrap` to preserve session ownership and close-on-error without importing settings or applying globals there. Put profile initialization and desktop-provider binding in `lib/app/providers/desktop_bindings.dart`. For window commands, use a typed window-owned dependency seam with a small service menu snapshot/read/action API and login/tray preference reads, or make the native adapter a plain injected class while the provider lives in composition. The debounce must derive running services using the then-current runtime and the source list for that update, as before.

- [ ] Write fake-driven lifecycle tests for pending SSL with ordered `tunnels → CLI → Supervisor → Cron`, inactive checks after awaited stages, and `Apps → CLI → Supervisor → Cron → CLI sync → Supervisor sync` shutdown. Extend bootstrap tests with a profile-init error and retry; retain busy, corrupt, unsupported schema and hidden-window widget recovery assertions.
- [ ] Run the focused tests before implementation and capture the missing seam or behavioral failure.
- [ ] Implement typed startup/quit and root-only bindings; retain first-frame trigger, unawaited SSL and per-tunnel starts, eager Apps/tray initialization, on-demand latest login preference, current native listener/close behavior, log text, and manager lifetimes. `MainScreen` retains prompt/progress rendering only. Keep `--sqlite-smoke-test` bypass before regular startup.
- [ ] Retire the seven `2a` legacy edges and the precise core window-to-Cron allowance. Do not replace them with an exemption or another private feature import outside composition.
- [ ] Verify focused lifecycle, window, recovery, database and architecture tests, the architecture checker, and analyzer. Hand off a review snapshot; no commit.
