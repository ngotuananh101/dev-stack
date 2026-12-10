# SQLite Cutover — Breaking Upgrade

Status: unreleased. No data migration is provided.

## What changes

Internal registrations and preferences now use `package:sqlite3` and a versioned SQL schema. `devstack.sqlite3` lives in the platform Application Support directory, independently of the runtime base directory. Isar packages, native plugins, model bindings and the pinned build-runner constraint have been removed. Riverpod remains the only application code generator.

## Before upgrading

- The first SQLite launch creates **default Settings and empty registrations** for installed applications, sites, database records, tunnels, cron jobs and supervisor programs.
- A customized base directory in the old metadata is not recovered. The first SQLite launch uses the platform default: `~/.ponta` on Linux or `C:\Ponta` on Windows. Set your intended directory explicitly before re-registering resources.
- Legacy metadata files and vault keys are left untouched. Project files, installed runtimes, certificates and external database contents are not deleted or moved. Empty lists describe the new metadata, not deletion of external resources.
- Reconfigure preferences and explicitly re-register resources as needed. There is no automatic scanning, compatibility helper, export/import, or recovery feature.
- Downgrading returns to the old metadata snapshot. Changes made in SQLite are not written back to the old database.

A busy, corrupt, inaccessible or newer-schema SQLite database is not reset. Startup blocks normal consumers and offers a retry rather than silently opening an empty store.

## Verification and distribution gate

Local Linux evidence on 2026-12-10: full Flutter unit/widget suite and static analysis, native Linux release build including `lib/libsqlite3.so`. The packaged smoke mode `--sqlite-smoke-test <empty-directory>` bypasses normal Dart startup and managed services; it checks fresh/legacy-sentinel profiles and durable writes via the same database owner used by the app. CI now runs it on the release bundles before packaging, and checks for the SQLite asset and absence of Isar native assets.

This is **not a distribution-ready claim**. Windows release/portable/Inno Setup execution and installed/extracted AppImage, `.deb`, `.rpm`, and archive functional checks remain required in disposable runners or VMs. Do not install packages or start services on a developer's machine for this gate. Existing package recipes recursively copy the release bundle, but source inspection alone does not prove the resulting installed formats work. No workflow was dispatched and no release was published as part of this change.
