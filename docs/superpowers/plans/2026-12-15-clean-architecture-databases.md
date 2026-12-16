# Databases and Redis Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove the seven Phase 5 edges without changing engine, metadata or explorer behavior.

**Architecture:** Keep one root scope and the existing Apps and SQLite owners. Databases and Redis have separate presentation controllers, plain Dart workflows and typed ports. Select process, vault, SQLite and Apps bindings only in composition.

**Tech Stack:** Flutter 3.50.2, Dart 3.14.2, Riverpod, SQLite, existing lockfile.

**Spec:** [Approved roadmap, Phase 5](../specs/2026-12-11-pragmatic-clean-architecture-design.md)

## Global Constraints

- Preserve schema, transaction boundaries, vault format, engine defaults, logging, user messages, UI, launch behavior and side-effect order. No package or packaging changes.
- No host services, real DB/Redis, profile writes or privilege requests. Use injected runners, test vault, temporary files and in-memory SQLite only.
- Paths below are relative to `lib/features/databases/` and `test/features/databases/` unless rooted at `lib/`, `test/` or `tool/`.
- At each checkpoint run `flutter test --no-pub test/features/databases test/architecture` and `dart run tool/check_architecture.dart`; require all green and no new edges. Snapshot only that task's delta without committing; rollback only that delta, not earlier changes. Regenerate moved annotated providers with `dart run build_runner build --delete-conflicting-outputs` and check generated diffs.

## Review Focus

- Apps owner invalidated after opening page: next service action must reach current owner.
- Note-only updates: detached display record must never replace encrypted storage.
- Rename succeeds, password change fails: store new username with old password.
- Failed drop with empty stderr or nonexclusive grants: no metadata deletion on failed drop, no shared-user deletion.
- Switching Redis index during pending probes: no stale results or further stale commands.

---

### Task 1: Apps capability and engine selection

**Files:** `domain/database_runtime.dart`, `presentation/providers/database_runtime.dart`, `lib/app/providers/databases_bindings.dart`, `lib/main.dart`, `data/databases_provider.dart`, `presentation/databases_page.dart`, `presentation/databases_page_actions_test.dart`, `test/shared/layouts/toolbar_search_alignment_test.dart`, `tool/{check_architecture.dart,architecture_legacy_edges.json}`, `test/architecture/dependency_rules_test.dart`.

**Interfaces:** `DatabaseRuntime` exposes `Future<void> openApp(AppModel app)`, `startService`, `stopService`, `restartService` (same signature) and `void clearError()`. Composition supplies a reactive Apps list and error projection, resolving actions at invocation. Preserve `installedDatabaseEnginesProvider` and move it to presentation. Keep the existing public `AppModel` for identity, not an Apps notifier.

- [ ] Add failing widget tests using only Databases overrides for installed-engine filtering, stopped/running controls, launcher and one-shot error handling. In a binding test invalidate Apps between actions; `expect(calls, ['first:start', 'second:stop'])`. Run `flutter test --no-pub test/features/databases/presentation/databases_page_actions_test.dart` and verify missing binding.
- [ ] Wire `databasesOverrides()` alongside `appsOverrides()`; keep the existing real launcher seam in one composition test. Move filtering and action dispatch out of the page; preserve helper app visibility, navigation and selection. Remove the two Apps imports/edges, register presentation entry points and run checkpoint (five Phase 5 edges left).

### Task 2: Metadata and vault

**Files:** `domain/database_records.dart`, `data/database_records_adapter.dart`, `data/sqlite_database_records_store.dart`, `data/databases_provider.dart`, `lib/app/providers/databases_bindings.dart`, `database_credential_encryption_test.dart`, `databases_save_multiple_test.dart`.

**Interfaces:** `DatabaseRecords` provides `Future<List<DatabaseRecord>> list(String engineId)`, `Future<void> insert(DatabaseRecord record)`, `Future<void> update(DatabaseRecord record)`, `void insertAll(List<DatabaseRecord> records)` for discovered names with empty passwords, and `void delete(int id)`. `DatabaseRecordsAdapter` wraps the existing store and lazy vault loader.

- [ ] Test a real round trip in memory with a test vault. Update only the note on a display copy; `expect(stored.password, isNot('fixture'))`, `expect(display.password, 'fixture')`, `expect(reloaded.note, 'changed')`. Verify no double encryption, ID reuse or mutation of storage by reads. Run `flutter test --no-pub test/features/databases/database_credential_encryption_test.dart` against the missing adapter.
- [ ] Move copy/encryption policy into the adapter; inject it into the current provider, retaining one bulk insert for sync. Verify checkpoint plus `flutter test --no-pub test/core/database/sqlite_feature_stores_test.dart`. No edges retired here.

### Task 3: Engine workflows and registered database controller

**Files:** `domain/database_engine.dart`, `domain/database_policy.dart`, `data/database_engine_cli.dart`, `application/database_workflow.dart`, `presentation/providers/databases_controller.dart`, `lib/app/providers/databases_bindings.dart`, `presentation/{databases_page.dart,widgets/add_database_modal.dart}`, `database_workflow_test.dart`, existing SQL, rename, delete, grant, save and page fixtures, `test/shared/layouts/toolbar_search_alignment_test.dart`, `tool/{check_architecture.dart,architecture_legacy_edges.json}`. Retire `data/databases_provider{,.g}.dart`.

**Interfaces:** `DatabaseWorkflow(DatabaseRecords records, DatabaseEngine engine, DateTime Function() now)` retains the existing public `Future<void>` sync/add/update/delete signatures. `DatabaseEngine` provides typed discovery, create, rename, password change and drop actions; the adapter owns process results, CLI argument building, PostgreSQL setup and best-effort cleanup. Controller retains `databasesProvider`, `fetchByEngine(String engineAppId)` and refresh after successful writes.

- [ ] Add fake-runner tests in `database_workflow_test.dart`; run `flutter test --no-pub test/features/databases/database_workflow_test.dart` and verify missing workflow. Assert `expect(events, ['rename', 'persist:renamed', 'password'])` on password failure and re-read old password. Failed nonzero drop with empty stderr keeps row; multi-database grants keep user. Failed owner/grant operation attempts rollback and stores nothing. Verify PostgreSQL ownership, MySQL/MariaDB system filtering, Mongo discovery, Redis index range and deduplicated bulk sync.
- [ ] Move pure validation and matching to policy; move process/file calls behind engine port. Preserve error propagation, rename checkpoint, defaults, and existing SQL/escaping fixtures. Wire controller, migrate consumers and tests. Retire two registered-database presentation edges; verify checkpoint (three left).

### Task 4: Redis explorer

**Files:** `domain/redis_gateway.dart`, `data/redis_cli.dart`, `application/redis_workflow.dart`, `presentation/providers/redis_controller.dart`, `lib/app/providers/databases_bindings.dart`, `presentation/{databases_page.dart,widgets/redis_explorer.dart,widgets/add_redis_key_modal.dart}`, `redis_provider_test.dart`, `presentation/widgets/redis_explorer_test.dart`, `tool/{check_architecture.dart,architecture_legacy_edges.json}`, `test/architecture/dependency_rules_test.dart`. Retire `data/redis_provider{,.g}.dart`.

**Interfaces:** `RedisWorkflow(RedisGateway gateway)` exposes `Future<List<RedisKey>> fetch(String cliPath, int index, String query, CancelToken cancel)` and mutation operations. `RedisGateway` supplies typed scan pages, key metadata, stats and writes. `redisProvider` owns the active token, public intents and refresh; retain `redisDbStatsProvider(app)` lifetime.

- [x] Characterize positive and zero TTL, nonzero index, best-effort snapshot, delete and hash metadata via fake runner in `redis_provider_test.dart`.
- [ ] Add delayed probe test switching index 7 to 12; `expect(keys.single.key, 'new')`, `expect(staleCommands, isEmpty)`. Exercise disposal with pending SCAN. Replace global runner with per-container injection; run `flutter test --no-pub test/features/databases/redis_provider_test.dart` to confirm missing gateway.
- [ ] Preserve SCAN count 500, 20 rounds, 50 unique keys, eight concurrent probes, TTL sentinels, explicit cancellation, persistence and reload order. Move CLI into adapter and bind controller. Remove three Redis edges and enable strict `databases` with a rejecting fixture. Run checkpoint, `flutter analyze --no-pub`, `flutter test --no-pub -r expanded` and `git diff --check`; require zero failures and no schema, asset, dependency or packaging diff.
