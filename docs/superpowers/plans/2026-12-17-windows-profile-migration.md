# Windows profile migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Change Windows product metadata without losing the existing DevStack profile.

**Architecture:** Resolve profile storage at the existing desktop bootstrap seam. Stage the migration in a filesystem/SQLite adapter, then use a small application workflow to restart before normal startup; preserve the SQLite session owner and the native single-instance lock.

**Tech Stack:** Dart, SQLite, Flutter, Win32, Inno Setup.

**Spec:** `docs/superpowers/specs/2026-12-17-windows-profile-migration-design.md`.

## Global Constraints

- Keep the original profile and do not touch the configured service root. Linux is unchanged.
- Never use a partly copied profile or overwrite an existing profile. Do not import Isar.
- Verify with temporary profiles and fake restart calls. No linked worktree, real profile, service, or registry changes during verification. Commit and push the branch after verification; no merge or release.

## Review Focus

Legacy SQLite WAL, corrupt or missing durable data, existing destination, interrupted migration/restart, installer identity and native single-instance handoff.

### Task 1: Prepare the Windows profile

- [x] Add temporary-profile tests in `test/app/windows_profile_migration_test.dart` for WAL data, vault and caches, existing profiles, first launch, and invalid source. Run the tests before implementing, expecting failures at the missing migration behavior.
- [x] Implement `Future<bool> migrateWindowsProfile(Directory target)` in `lib/core/database/windows_profile_migration.dart`. Resolve the old directory as the target's sibling, snapshot SQLite read-only into a staging directory, copy known side files, verify SQLite integrity and schema, and rename staging into place without replacing existing content. Return true only when published.
- [x] Run the temporary-profile tests. Expect all pass.

### Task 2: Wire bootstrap and Windows metadata

- [x] Add tests for the restart gate and failed-copy/restart paths. Update the metadata regression to expect `com.ponta/DevStack` with `InternalName=dev_stack`. Watch the new expectations fail.
- [x] Add `WindowsProfileStartup` in `lib/app/application/windows_profile_startup.dart`, with injected directory lookup, migrate, and restart callbacks. Use it only on Windows before `AppDatabase.open`; failure continues to existing startup recovery. Restart using the original arguments plus `--wait-for-instance`, and make the native runner wait for the existing mutex in that mode. Preserve the login registration ID, and prompt separately for the current and legacy AppData directories on uninstall.
- [x] Run focused and full Flutter tests, Node tests, analysis and architecture checks. Review the staged diff, then commit and push the rename and migration together. Record Windows runtime verification limits explicitly.
