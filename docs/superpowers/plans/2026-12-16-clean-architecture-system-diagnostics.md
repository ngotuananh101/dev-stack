# System Diagnostics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the final legacy dependency while preserving the desktop Diagnostics report and its actions.

**Architecture:** `system` owns the public dialog, an auto-disposed read provider, a plain Dart snapshot, and a desktop probe. App composition binds the probe to a narrow SQLite version callback backed by the existing connection. Presentation formats the report; Settings only opens the dialog.

**Tech Stack:** Dart, Flutter, Riverpod, SQLite, `package_info_plus`, `path_provider`.

**Spec:** `docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md`, Phase 8b.

## Global Constraints

- Work directly on `refactor/clean-architecture-cron-pilot`; no linked worktrees, commit, push, or `main` changes in this slice.
- No schema change, metadata migration, re-import of Isar, or changes to the Application Support database path, persisted values, vault format, or profile defaults.
- Preserve modal layout, report bytes, existing labels, probe commands, and SQLite ownership. No second connection or scope, framework rewrite, or application class for one read action.
- Do not run, start, stop, or alter host services, DB/Redis instances, startup registration, or system settings during verification. Use fake probes and in-memory SQLite; no normal desktop launch or actual profile reads. Native runner and packaging checks belong to the separately authorized acceptance gate.
- No Phase 9 or deferred Tunnels changes. Keep dependency and packaging files unchanged.

## Review Focus

- Windows command output retains its original line breaks; Linux keeps its structured block. Report goldens exercise both (Task 1).
- Missing build defines and failed package metadata retain honest development and `unknown` labels (Tasks 1–2).
- AppImage reports its containing directory, not the temporary mount; Windows paths use Windows separators (Task 2).
- A slow superseded read or a read completed after dialog disposal cannot overwrite the current report or publish into a disposed provider (Task 2).
- The modal renders and copies the same report, and a read failure still presents the existing error and Refresh recovery (Task 2).

## Task 1: Move formatting to presentation

**Files:** Create `lib/features/system/presentation/system_info_report.dart` and `test/features/system/system_info_report_test.dart`. Modify `lib/features/system/domain/system_info.dart`, legacy `lib/features/system/data/system_info_provider.dart`, legacy `lib/features/settings/presentation/widgets/system_info_modal.dart`, and `test/features/system/build_info_test.dart`.

**Interfaces:** `String formatSystemInfoReport(SystemInfo info)` renders the existing exact string. `SystemInfo` stores raw `String operatingSystem` and `String sqliteVersion` instead of derived framework/engine labels and the prefixed database label; keep `BuildInfo`, paths, timestamp, and other raw fields.

- [ ] Write byte-for-byte expected reports for a packaged Windows snapshot (`systeminfo` with CRLF), and a development Linux snapshot. Assert build and runtime fields, both paths, exact spaces, and final newline.
- [ ] Run `flutter test --no-pub test/features/system/system_info_report_test.dart` and confirm failure on the missing formatter/snapshot fields.
- [ ] Move the formatter without changing output. Keep the legacy fetch path working with the new snapshot. Keep pure `BuildInfo` metadata parsing and existing label methods. Render and copy through the same formatter.
- [ ] Run `flutter test --no-pub test/features/system`. Expected: all pass. Defer the modal width sweep until its Diagnostics fixture binds a fake in Task 2.

## Task 2: Bind the probe and cut over the dialog

**Files:** Create `lib/features/system/data/desktop_system_probe.dart`, `lib/features/system/presentation/providers/{system_info_controller,system_info_dependencies}.dart`, `lib/app/providers/system_bindings.dart`, `test/app/providers/system_bindings_test.dart`, and `test/features/system/presentation/system_info_modal_test.dart`. Move `SystemInfoModal` to `lib/features/system/presentation/widgets/system_info_modal.dart`, update `lib/features/settings/presentation/settings_page.dart`, `lib/main.dart`, `test/features/system/{build_info,system_info_os_label}_test.dart`, and `test/shared/layouts/modal_width_sweep_test.dart`. Retire `system_info_provider.dart` and its tracked `.g.dart` together; leave `linux_system_probe.dart` unchanged.

**Interfaces:** `DesktopSystemProbe.read(String Function() readDatabaseVersion)` returns `Future<SystemInfo>`; constructor named callbacks `readPlatformInfo`, `readBuildInfo`, `readAppVersion`, `readDartVersion`, `readAppPath`, `readUserDataPath`, and `clock` can replace platform inputs in tests. Move `collectRawOutput`, `collectPlatformInfo`, and `resolveAppPath` to the adapter. `systemInfoReaderProvider` takes `Future<SystemInfo> Function()`; `systemInfoProvider` exposes `AsyncValue<SystemInfo>` via `FutureProvider.autoDispose`. `List<Override> systemOverrides({DesktopSystemProbe? probe})` binds the reader lazily; use it once in `DatabaseStartup`.

- [ ] Test fake Linux and Windows inputs with in-memory SQLite: version equals `SELECT sqlite_version()` on the bootstrapped connection, paths/metadata are preserved, and closing the provider scope does not close that connection. Pin the existing `unknown` fallback when package metadata throws. Test the real modal with a fake reader and clipboard: copy equals displayed text, no stale report is copied during loading or after an error, Refresh recovers, and out-of-order reads or a completion after close do not replace the current report. Use a fake reader in the width sweep; do not let it probe the host.
- [ ] Run `flutter test --no-pub test/app/providers/system_bindings_test.dart test/features/system/presentation/system_info_modal_test.dart` and confirm failure on missing boundaries.
- [ ] Extract the desktop probe, keeping read order, fallback behavior, and existing Linux/Windows probe parameters. Pass only the version callback from composition; the probe does not import SQLite or Riverpod. Use provider invalidation for Refresh, set `skipLoadingOnRefresh: false` on the modal's `when`, and guard Copy against `isLoading` or `hasError` even if Riverpod retains a previous value. Riverpod ignores superseded futures. Retain default initial-read retry; refresh errors must remain actionable without scheduling a new retry. Move the dialog intact and keep Settings unaware of system providers. Delete the retired annotated provider and its generated part (no replacement annotation or generated output).
- [ ] Run `flutter test --no-pub test/features/system test/app/providers/system_bindings_test.dart test/shared/layouts/modal_width_sweep_test.dart`. Expected: all pass. Verify no import still names the retired provider.

## Task 3: Enforce the cutover and verify

**Files:** Modify `tool/check_architecture.dart`, `tool/architecture_legacy_edges.json`, and `test/architecture/dependency_rules_test.dart`.

- [ ] Add a fixture proving composition may use probe, database, and slot; Settings may import only the public dialog, not the system provider wiring or data; system presentation cannot use SQLite, platform libraries or plugin probes directly; the adapter cannot import the concrete database. Confirm strict mode rejects reintroduced legacy edges.
- [ ] Run `flutter test --no-pub test/architecture/dependency_rules_test.dart`. Expected: test fails on the newly forbidden edges.
- [ ] Register the exact system slots and controller; add narrow system boundary checks, add `system` and `settings` to `strictFeatures`, and delete the single legacy entry. Do not broaden cross-feature provider access.
- [ ] Run `dart run tool/check_architecture.dart`, `flutter analyze --no-pub`, `flutter test --no-pub -r expanded`, `node --test test/assets/*.test.js`, and `git diff --check`. Expected: zero legacy edges, ten strict features, no analyzer errors and no test failures; record SDK archive skips and any untested native behavior. Run one independent review of the completed slice without creating a worktree. Record findings and check the final diff stays within Phase 8b scope.
