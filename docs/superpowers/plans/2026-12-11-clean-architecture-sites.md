# Sites Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete phase 3b by isolating site mutation policy from persistence/configuration/CLI effects and exposing a controller to Sites presentation.

**Architecture:** Application owns the order and error semantics of site CRUD and batch commands, consuming typed store, configuration, certificate, managed hosts, CLI and webserver capabilities. Root composition binds those capabilities to existing infrastructure; compute paths and read/write files at adapter boundaries. Preserve the root CLI manager instance from desktop lifecycle.

**Tech Stack:** Dart, Flutter, Riverpod, SQLite.

**Spec:** `docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md`, phase 3b and sequencing rules.

## Global Constraints

- Keep Flutter/Riverpod/SQLite and the checked-in lockfile. Keep the existing schema, paths, validators, output, UI copy, action behavior and packaging.
- No commit, push, GitHub dispatch, or release without separate user authorization. Create an implementation branch before committing if authorized; each task is a checkpoint, not automatic commit permission.
- Use fakes, temp files and in-memory databases; never write hosts/certs, reload a real webserver, or launch a dev server for verification.
- Bind thin Apps, Settings and Hosts adapters from composition; do not move later features' policies to finish this slice. No new legacy edges.

## Review Focus

- Single create rolls back its row on config failure; batch create removes exactly unstarted rows on cancellation and preserves attempted failures; finalization happens once even on cancel.
- Single delete removes the row despite file failure; batch delete commits only successful removals. Preserve the distinct update, rename, and certificate fallback paths.
- Failed hosts write logs and does not skip refresh/restart; overlapping restarts coalesce under the original error contract; a per-site LAN rebuild failure does not skip later sites.
- Runtime and generated config for CLI, proxy, static, PHP and HTTPS agree with existing output and cleanup order. No starts from the auto-disposed Sites UI watcher.
- Logs and tunnel actions render real runtime state through controller APIs, never concrete managers; pending log subscriptions and batch UI dispose safely.

---

### Task 1: Extract mutation and batch decisions

**Files:** `lib/features/sites/{application,domain,data}/`, `lib/shared/utils/bounded_runner.dart`, neutral batch types under `lib/shared/`, `lib/app/providers/`, affected batch type consumers, `test/features/sites/`, and `tool/architecture_legacy_edges.json`.

**Interfaces:** `SiteStore` exposes existing typed SQL operations (`list`, `get`, `insert`, `insertAll`, `update`, `deleteAll`, `listAutoStartCli` as needed). A single site workflow accepts this store plus typed effect callbacks for vhost/file/cert actions, `Future<bool> Function(List<String>)` managed hosts update, state refresh, restart and CLI lifecycle; keep signatures of external mutation actions and progress/cancellation values. Move `CancelToken` and generic batch runner types out of Sites; leave site-specific inputs with Sites. Registrations are not coupled to provider lifetime. Put config/SSL effects behind a typed implementation which can reuse existing file logic before Task 2.

- [ ] Add fail-first tests for row rollback, batch cancellation/partial failure and finalization; use fake ports to assert effect order for add, update and both deletion paths.
- [ ] Extract decisions without changing existing error strings, validation, batching/concurrency cap, ordering, or state visibility. Keep one execution path when binding existing presenter entry points to new workflow.
- [ ] Retire workflow cross-feature implementation imports and neutralize `bounded_runner.dart`. Verify focused site, Redis batch consumer, architecture tests and analyzer before snapshot.

### Task 2: Isolate config, certificate and webserver log I/O

**Files:** `lib/features/sites/data/{sites_provider,site_dependencies,site_paths,site_file_adapter}.dart`, a dedicated Sites editor-files adapter and its typed port in `lib/features/sites/domain/`, `lib/app/providers/sites_bindings.dart`, `test/features/sites/`, and `test/app/providers/sites_bindings_test.dart`.

**Interfaces:** A `SiteEditorFiles` port exposes `configPath(String type, String domain)`, `getConfigs(SiteModel)`, `readConfig(SiteModel, String type)`, `writeConfig(SiteModel, String type, String content)`, `getSslFiles(SiteModel)`, `writeSslFile(SiteModel, String type, String content)` and `getLogContent(SiteModel, String logId, {int lines = 100})`. `readConfig` is asynchronous, returning text and original byte count through a plain Dart value; its missing-file and decoding semantics must match `ConfigCodeEditor`'s existing Sites disk load. Other reads retain existing map/string results. Bind `siteEditorFilesProvider` in `sitesOverrides` over the same SSL service and path helpers. Task 4 consumes this port; keep existing `Sites` methods as thin delegates at this checkpoint. Do not read files or obtain the SSL service during provider build.

- [ ] Pin existing config and certificate paths, missing versus empty log output, log tail limit, domain validation before disk access, and write-before-restart order with temp files or fake ports. Reuse Task 1's test of a failed LAN rebuild followed by a successful site and one restart.
- [ ] Move file work out of `sites_provider.dart`. Keep restart after successful writes through the same `SiteMutationWorkflow.restartWebserversCoalesced`, with error propagation unchanged. Consolidate the duplicate `editableWebserverTypes` and site log directory expressions. Keep widgets, CLI, and Hosts unchanged here.
- [ ] Run focused Sites and root bindings tests, analyzer and architecture checker. Snapshot without committing; do not retire untouched edges.

### Task 3: Isolate CLI lifecycle and native site actions

**Files:** `lib/features/sites/{application,domain,data}/`, `lib/app/providers/{sites_bindings,desktop_bindings}.dart`, CLI runtime imports in `site_table.dart` and `site_logs_modal.dart`, corresponding Sites widgets/tests and exact checker registrations.

**Interfaces:** Keep one root `CliProcessManager`; expose a Sites-owned runtime API for running site IDs, start/stop/restart, current and streamed logs, clear logs, and native log/terminal opening. Startup consumes `SiteStore.listAutoStartCli` and `SiteCliLifecycle` through an injected workflow, with the same logger messages and per-site skip/resume behavior. Compose terminal launch from the site's PHP selection plus the existing platform command builder. Preserve CLI and legacy non-CLI site state APIs for Task 4.

- [ ] Keep startup on the existing root manager and do not start a process when a UI observer mounts. Cover identity, skip-on-empty command, continue-after-failure, and start/stop result using fake effects.
- [ ] Move terminal and log opening I/O to adapters. Preserve exact terminal argv, working directory, fallback order and error UI; keep CLI logs and cancellation safe on modal disposal. Update terminal fixtures to target the moved helpers without compatibility exports.
- [ ] Migrate runtime-only imports in `site_table.dart` and `site_logs_modal.dart`. Leave the Supervisor log-buffer edge for phase 6. Retire only edges removed in this diff. Run focused CLI/desktop/widget tests, analyzer and architecture checker; snapshot without committing.

### Task 4: Prepare editor loading and retire the Hosts compatibility wrapper

**Files:** `lib/shared/widgets/code_editor/config_code_editor.dart`, `lib/features/sites/data/site_editor_files_adapter.dart`, `lib/features/hosts/data/hosts_repository.dart`, and focused Hosts, Sites editor adapter/binding, and shared editor tests.

**Interfaces:** Keep `ConfigCodeEditor.onLoad`, `CodeEditorLoadResult`, `CodeEditorLoadException`, and `ConfigCodeEditorState.reload()`. Keep `SiteEditorFiles.readConfig(SiteModel, String)` and its text/byte-count result unchanged. Use `HostsManagedBlockPolicy` and `HostsFileAdapter` directly in tests after confirming the wrapper has no callers outside its test.

- [ ] Test a failed injected load followed by recovery using Reload and Ctrl+E in the Hosts editor. A successful active load clears the stale load error without clearing a newer save/load result. Keep existing generation, save-revision and unmount guards. Preserve editor copy, layout, and default disk loading.
- [ ] Restore `Isolate.run` for malformed-tolerant UTF-8 decoding above 1 MiB in `readConfig`; preserve strict UTF-8 then char-code fallback for smaller files, original byte count, and create-on-open for a missing file. Pin the log tail byte budget with an oversized temp log and fail on eager SSL resolution in the binding test. No Sites widget migration in this task.
- [ ] Carry wrapper-only assertions to policy/adapter tests and delete the unused wrapper and its redundant tests. Pin Linux elevated argv order and temp cleanup with fake runners; never invoke elevation or edit real hosts.
- [ ] Run focused editor/Hosts/Sites adapter and binding tests, analyzer and checker; snapshot without committing. No baseline changes in this task.

### Task 5: Move Sites list, forms, batch commands and editor to presentation APIs

**Files:** `lib/features/sites/presentation/`, Sites controller and dependency modules, composition, a Sites-owned folder adapter, affected tests and `tool/architecture_legacy_edges.json`.

**Interfaces:** Move the single Sites list/controller to `lib/features/sites/presentation/providers/sites_controller.dart`; preserve its auto-dispose behavior and publication from the bound mutation workflow. Place typed dependency slots it uses in `presentation/providers/sites_dependencies.dart` and register this exact module, not a directory exemption. Expose existing list, mutation, and config/cert/log actions over the earlier ports. Apps form choices and Settings template values come from caller-owned capabilities; folder listing and existence checks stay behind an adapter. Move calls to validators to their domain owner. Preserve one store, published list, restart path, and CLI manager. Bind a Tunnels-owned site-domain read projection to the same Sites list in composition so the create modal does not reach into Sites wiring. This one read edge can land before Task 6's tunnel action migration; keep any standalone create modal tests on a fake projection.

- [ ] Migrate page, add/edit modals and table with a single source of list publication. Keep the Apps projection's loading/error behavior in forms. Site forms need only installed PHP ID/name/default; the Logs tab needs installed webserver availability with the existing case-insensitive ID matching. Keep the add form's synchronous validation contract and `Directory does not exist` copy by invoking a typed directory check, not importing `dart:io` from UI.
- [ ] Capture the template before the directory picker and resolve PHP choices when confirmed. Keep installed default PHP, installed PHP, then `static` priority; cover empty catalog and preserve `siteType: 'php'` and `useSsl: true`. Test folder enumeration with temp paths (direct subfolders only, same iteration order). Guard the confirmation callback and directory-picker completion if the page was disposed. On completion/failure, clean up progress without calling `setState` on a disposed page or popping an unrelated route. Preserve explicit user cancellation and the workflow's existing result counts; do not invent rollback or cancel already-started file work.
- [ ] Bind Sites config editor actions to the typed API, using `readConfig` only when an editor opens. Preserve byte count, layout, validation, clipboard, tab switching, and error copy. Capture the selected config type for both load and save callbacks of each editor instance. Add a regression test for lazy editor loading and preserve existing write-before-restart coverage.
- [ ] Retire the eight Sites controller/forms edges and any tunnel picker read edge actually removed; leave tunnel actions for Task 6. Keep the incoming Supervisor edge assigned to phase 6. Add focused coverage for default CLI binding and PHP directory compatibility if touching that wiring. Run focused widget/SQLite/config tests, checker and analyzer; snapshot without committing.

### Task 6: Close the Sites–Tunnels presentation boundary

**Files:** Sites tunnel dialog, Tunnels create modal, narrow public Sites read and Tunnels UI contracts, root bindings, focused widget/controller tests and `tool/architecture_legacy_edges.json`.

**Interfaces:** Expose minimal read and action APIs without exporting infrastructure or importing another feature's private `presentation/providers/` modules. Keep one Sites list, one tunnel manager, and its existing session projection. Bind the existing list and session providers in composition; do not create a second subscription or session registry for the Sites dialog. Tunnels' main page and its broader lifecycle conversion remain phase 7.

- [ ] Move the Sites dialog and Tunnels create modal off concrete managers/providers. Keep the reactive tunnel list and initial `currentSessions` projection. Keep start, stop and cancel distinct; do not add another manager or session map. The create modal needs only the available site domains, not the Sites controller or mutation APIs.
- [ ] Cover quick tunnel save → refresh → start with the persisted model returned by `saveTunnel`, then close only while mounted. Keep provider `cloudflare`, site target and HTTP port `80` (not PHP FastCGI). Save failure does not start. Preserve how thrown start failures differ from manager-reported `TunnelStatus.error`: a thrown error does not reach the close callback; a returned future does not mean a running session, and existing `TunnelStatus.error` stays visible through the session projection. Do not add a success toast or change the manager's thrown-versus-reported contract. Keep configure-modal submission distinct: await save and pop the submitted draft while mounted. Preserve active sessions, cancellation, and site picker updates. Resolve action dependencies before the first await so dialog disposal cannot invalidate a subsequent widget `ref` read; check mounting before navigation. Test through fakes without running a tunnel.
- [ ] Retire only the phase 7 edges removed here. Enable strict Sites once all source-side exceptions are gone; keep Supervisor's incoming edge. Verify focused Sites and Tunnels widgets, checker and analyzer; snapshot without committing.
