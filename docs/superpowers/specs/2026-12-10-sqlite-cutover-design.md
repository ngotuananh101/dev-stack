# SQLite Storage Cutover

## Decision

Replace DevStack's internal Isar store with SQLite. Start with a fresh SQLite store on the first launch of the new release, including for existing installations. Do not import, export, read, or delete Isar data. Ship no Isar dependency, native library, schema binding, compatibility helper, or fallback path. The goal is to remove the Isar constraints that pin the app's build toolchain, not to rewrite the UI or manage users' external databases differently.

## Approaches considered

- **Fresh SQLite via `package:sqlite3` and handwritten SQL (selected).** A small set of typed repositories owns the SQL. There is no new code generator or ORM; existing Riverpod generation stays. This removes Isar from the shipped application and avoids a migration path the user does not want.
- **Drift on SQLite.** Generated mappings and query streams could save handwritten code, but add a new build-time dependency surface. The seven tables and limited reactive queries do not require it.
- **Retain a reader or export/import bridge.** Would preserve app metadata at the cost of maintaining a legacy schema, a data-transfer path, or an extra binary. The first SQLite release intentionally does none of these.

## Upgrade contract

- Use `devstack.sqlite3` under `getApplicationSupportDirectory()`, independent of `baseDir`. If absent, create schema v1 with one platform-default Settings row; the other six tables start empty. On later launches, open the same file and preserve its rows. No legacy-file detection is needed: new and upgraded installations take the same path when SQLite is absent.
- Persisted preferences (including a custom `baseDir`), installed-app registrations, site entries, database records and saved credentials, tunnel entries/tokens, cron definitions and run summaries, and supervisor programs do not carry forward. Catalog entries remain available, but old installations are not registered automatically. Do not treat missing registrations as evidence that old files can be removed, overwritten, or safely reinstalled over.
- Leave existing Isar files and backups, the vault key, application binaries, project folders, service data, configs, certificates, and logs untouched by the cutover. Do not scan or re-register them, rewrite hosts/vhosts, reinstall software, or start/stop managed services as a consequence of the storage change. Keep existing user-initiated management operations separate with their existing confirmations. This does not remove existing OS-level settings, such as a login entry already registered outside the application.
- Publish the breaking storage change in user-facing release notes, before users upgrade. Explain that they should record their custom settings and paths, and must reconfigure or explicitly re-register entries in the new app. Warn against reinstalling into an occupied directory without checking the existing data. A downgrade can only see the old Isar state if it is still present and compatible; SQLite changes do not sync back.

## Storage and data access

- Use `package:sqlite3` with its bundled native asset on supported Linux x64 and Windows x64 release builds. Do not require a host SQLite installation, a SQLite daemon, or a new generator. Resolver and packaged runtime smoke tests gate the final dependency version and toolchain upgrade.
- The database owner has one connection per app process. Bootstrap opens it once, applies schema changes before exposing repositories, and passes that same handle into Riverpod. Keep operations short and synchronous inside SQLite transactions; no await, external process, or filesystem workflow inside a transaction. Use a bound busy timeout and propagate failures; no automatic clear, delete, rename, or recreate on error. Close the handle via the owning lifecycle, including error paths and tests.
- Apply schema changes in a transaction and set `PRAGMA user_version` in that transaction. Reject versions newer than supported without mutating the database. On bootstrap failure, show a recoverable error with no managed autostarts; distinguish a failed open from a successful first run. Retry only after releasing any failed connection. Do not leak SQL parameters, tokens, passwords, or commands through diagnostics.
- Repository writes use bound parameters and map to detached domain objects. Use generated positive integer IDs (reserve `0` as the application's unsaved sentinel), preserve IDs on updates, and do not recycle deleted committed IDs. Use the singleton key `0` for Settings only. Store timestamps as nullable UTC epoch microseconds where the model allows null, converting at the model boundary so existing local-time presentation and scheduling retain their behavior. Store booleans as `0`/`1`; keep the existing nullability, defaults, and JSON text fields. Keep IDs and relationships the application already uses; do not add cascades that change external effects.

| Table | Existing behavior to preserve |
| --- | --- |
| `app_settings` | Singleton at ID `0`; platform-default `baseDir`; field-level updates preserve unrelated fields; a failed update neither emits new settings nor changes the runtime SSL policy. |
| `installed_apps` | Unique `app_id`; saving the same app retains its ID; setting a default PHP version updates its group atomically; catalog/cache and runtime status behavior remain unchanged. |
| `sites` | Unique `domain`; list by `created_at` descending, with a stable tie-breaker; batch insert/delete operations stay transactional; keep the existing compensation around external writes. |
| `database_records` | Retain current global unique `name` behavior and engine-scoped lookups. Keep vault-encrypted passwords on write and decrypt only detached display values. Do not change external database discovery, provisioning, or deletion semantics. |
| `tunnels` | Provider lookup, persisted autostart flag, and token resolution remain intact. Do not broaden what is logged or change token storage policy in this cutover. |
| `cron_jobs` | Unique `name`; running a job updates only its run summary and never re-inserts a deleted job or overwrites user edits. Leave separate run-history files alone. |
| `supervisor_programs` | Unique `name`; autostart honors `enabled` and `auto_start`; restarts consult the latest saved policy and do not revive a deleted program. |

## Boot, reactivity, and operational boundaries

Initialize `AppConfig` and the HTTP SSL policy from a successful SQLite Settings read before constructing consumers. Keep installed-app, tunnel, CLI site, supervisor and cron startup behavior independent of whether a tab is opened. Start from saved SQLite rows only; a fresh store has no managed resources to autostart. Keep editable lists live via repository change signals or Riverpod invalidation after commit; subscribers get a current snapshot and are not notified of rolled-back changes. Keep changes to status-only streams out of the persistence rewrite.

Keep the existing user-initiated `baseDir` migration feature: rewrite stored Installed App and Site path prefixes in a single SQLite transaction and leave the database file in Application Support. Do not pretend database transactions can roll back filesystem writes or server-side operations; preserve or test the existing compensation and error paths at those boundaries.

## Acceptance

- A first run with legacy files present behaves like a fresh install, does not open the legacy store, and leaves legacy bytes and unrelated files unchanged. A second SQLite run preserves new rows. Unreadable, corrupt, busy, and newer-schema SQLite files fail visibly instead of triggering a reset or default startup.
- All seven stores round-trip their data; updates, constraints, batch rollback, and live list refresh behave as above. Bootstrap and failure paths are tested with fakes for any process or privileged effect.
- Linux and Windows packaged builds can open and reopen a temporary database and ship no Isar native asset. The main resolver no longer sees Isar or its pin; generated bindings, diagnostics, and active developer docs reflect SQLite. Historical design docs may still mention Isar.
- Verification never alters host services or shared databases. Use widget/unit tests with temporary paths and injected fakes, or disposable CI/VM environments for packaged smoke tests. Do not publish, merge, or push as part of this plan without a separate request.
