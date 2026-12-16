# Apps and Marketplace Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete phase 4 in independently verifiable checkpoints: catalog/read, installation, runtime lifecycle/PATH, and runtime editors.

**Architecture:** One Apps controller projects catalog/runtime and transient progress, and invokes injected operations. Preserve existing repository/adapters and root runtime ownership. Use typed caller-owned capabilities for app-specific behavior consumed by Settings, Sites, Databases, Logs and desktop wiring, not a cross-feature notifier dependency.

**Tech Stack:** Dart, Flutter, Riverpod, SQLite.

**Spec:** `docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md`, phase 4 and sequencing rules.

## Global Constraints

- Keep Flutter/Riverpod/SQLite and the checked-in lockfile. Preserve schema, cached catalog and bundle formats, paths, public copy, auth/safety policy and packaging.
- No commit, push, GitHub dispatch, or release without separate user authorization. Create an implementation branch before committing if authorized; each task is a checkpoint, not automatic commit permission.
- Use fake effects, fixtures, temporary profiles and in-memory SQLite; no real downloads, host startup/PATH/config changes, or real service lifecycle in verification.
- Follow exact dependency ratchet. Do not move still-used provider paths if it would replace an existing legacy edge with a fresh one; migrate the consumer through a narrow seam or keep its old compatibility entry point until the owner slice. Remove compatibility entry points when their last production caller migrates.

## Review Focus

- Cache refresh/validation failure must preserve last-good catalog; silent refresh is triggered by the Marketplace's post-frame callback, once per existing Apps owner rather than once per screen mount. Preserve that trigger (no new eager network call at desktop startup). Pin existing provider invalidation behavior separately from a screen remount.
- First install and update cancellation restore the right state and file ownership; update must never delete the old install before committing the new metadata or kill by image name.
- Service start persists auto-start only after success; quiet shutdown preserves flags and awaits a single runtime owner. Restart failure propagation must remain distinct for Sites.
- Default PHP and PATH switching retain preference write, shim/config order and any existing rollback behavior. Running webservers only are restarted by the applicable workflows.
- Runtime editor actions (PHP/Composer, webservers, DB runtimes, Python/pyenv) expose typed configurations and report existing errors without selecting concrete adapters inside widgets.

---

### Task 1: Catalog and runtime read

**Files:** `lib/features/apps/{application,domain,data,presentation}/`, app provider bindings, `tool/architecture_legacy_edges.json`, Apps repository/catalog and Marketplace tests.

**Interfaces:** Keep `AppModel` and the single keep-alive `appsProvider` identity while introducing the catalog/controller seam. Pending Databases, Logs and runtime-editor imports of `data/apps_provider.dart` must not be moved to new private-provider edges. Use a typed controller over the existing list publication and action capabilities bound in composition; do not create a second notifier that owns the catalog or mirrors mutable progress. App composition owns adapters. Extract catalog loading/update and version lookup policies above typed effects; keep platform feed URL selection, remote I/O, cache files and bundled assets in data or composition. `AppVersionInfo` is a typed result, not a repository or transport handle.

- [ ] Lock existing local/bundled/remote fallback, invalid entries and offline refresh behavior with catalog fixtures. `updateCatalog` publishes loading, then restores the last good list on failure and rethrows (error state only if no previous list); `autoUpdateCatalog` awaits initial data, keeps the current list visible, handles failure silently, and suppresses repeated attempts on the same root Apps owner. Cover the distinct paths plus first Marketplace mount/remount with fake catalog and service ports.
- [ ] Preserve the existing first-list-load sequence of repository load, `syncAppState`, and detached startup pass for installed services whose auto-start flag is set; observing the new projection must not add a second list load/service pass. Move service policy only in the runtime checkpoint. Keep exact platform catalog file names `apps-linux-v2.json` and `apps.json` and test URL selection without fetching them.
- [ ] Migrate Marketplace/catalog and version view wiring onto the controller. Keep the version family's auto-dispose, explicit refresh, and current-app fallback in the modal. Preserve Node LTS resolution order: schedule and its 24-hour `node_schedule.json` cache, release index filtered against supported majors, then catalog `lts_labels`/`lts` fallback. When there is no schedule, retain the existing newest-major rule for release-index data only. Keep current time and network/cache effects injectable for tests without downloading metadata. Keep install/cancel, launcher and service action delegates bound to their current owner until Tasks 2–3, rather than new widget-to-data imports. Resolve current Apps owner per intent where existing code can invalidate the provider. Retire the three removed widget edges (`apps_page.dart` to Apps, `app_version_modal.dart` to Apps and App Versions); leave runtime editors and strict Apps for Task 3. Verify focused repo/widget, architecture, analyzer; snapshot.

### Task 2: Installation, update, cancellation and uninstall

**Files:** `lib/features/apps/{application,domain,data,presentation}/`, app bindings, focused installer/controller tests.

**Interfaces:** Application owns installation sequencing through typed repository, installer, service-control, PATH, filesystem and delay/log/progress capabilities. Do not expose `Dio`, `File`, UI types or `Ref` to application; bridge the existing cancel source to the download adapter. Controller owns presentation refresh/error and feeds progress/log state from operations. Existing cleanup and installer internals stay in adapters.

- [ ] Characterize first-install cancellation, update failure/cancellation rollback (version, location, binary paths, flags), prerequisite failures, uninstallation and persistence-before-cleanup. Preserve manifest/checksum checks and existing guards.
- [ ] Extract operation(s), use the controller for version selection/cancel, and keep temporary typed adapters for the existing service/PATH/config effects until Task 3 replaces them. Compose the workflow in the root scope. Resolve the repository before the legacy guard/catch boundaries and any operation effects; keep that repository for the workflow's own persistence. Test failed or pending readiness with no installer, file, service or publication effects. Preserve the distinct direct-uninstall entry point. Keep one in-flight registry and the existing progress publication path, including forced phase-change updates and throttled log updates. Verify Apps focused tests, architecture and analyzer; snapshot.

### Task 3a: Service lifecycle, launcher and PATH

**Files:** `lib/features/apps/{application,domain,data,presentation/providers}/`, `lib/core/services/path_service.dart`, `lib/app/providers/{apps_bindings,desktop_bindings,sites_bindings}.dart`, focused Apps/PATH tests, and `tool/architecture_legacy_edges.json`.

**Interfaces:** Application owns service start/stop/restart/shutdown, launch and default/PATH sequencing above typed ports. Keep `appsProvider` identity and path for pending consumers, `AppModel` compatibility, and one live service manager/publication; compatibility methods delegate to the same workflows. Bind concrete runtime, store, config, and environment capabilities in app composition. Replace Task 2 temporary delegates with the same runtime operations, not additional policies.

- [ ] Characterize config-before-start, restart only for already running webservers with changed config during Start, auto-start flag persistence only after success, stop flag restore on failure, and quiet shutdown without changing flags. Keep tray Stop All concurrent, with per-app failure isolation. Keep default-PHP order (persist preference, update flags, sync config, restart only running installed webservers, publish).
- [ ] Extract runtime operations, keeping existing public page/startup/tray/Sites/Settings behavior. Sites restart must still propagate errors on `rethrowOnError: true`; default UI restart logs and swallows as before. LAN global/site rewrites remain ordered before a single running-webserver restart pass. Launcher uses typed config and executable/url effects, preserving RustFS and Meilisearch defaults and loopback normalization. No eager download or duplicate service startup pass.
- [ ] Decouple `PathService` from `AppModel`: use a neutral typed request with app id/name, optional CLI filename and CLI path (the fields currently read). App-specific request assembly belongs to Apps; keep Linux symlink and Windows shim behavior, command arguments and cleanup policy unchanged. Preserve existing metadata-save and log ordering. Retire only the core PATH → Apps model edge; runtime-editor edges stay until Task 3b. Verify focused Apps, PATH, root/Sites/Settings tests, architecture and analyzer; snapshot without committing.

### Task 3b: Runtime editors and installer settings binding

**Files:** `lib/features/apps/{application,domain,data,presentation}/`, `lib/app/providers/apps_bindings.dart`, relevant modal/layout tests, and `tool/architecture_legacy_edges.json`.

**Interfaces:** Consume Task 3a runtime intents and the existing Apps list owner. Expose typed editor dependencies in composition, with I/O and platform decisions in adapters. `AppSettingsModal` and `PyenvManageModal` may render state, collect values, ask permission and show progress/errors; they must not select concrete adapters or run workflow or host I/O directly. Keep state lifetime and shared editor behavior.

- [ ] Extract config path/read/write from `AppSettingsModal` via a typed editor effect. Preserve existing per-app path fallback, unavailable-path copy, file encoding/size behavior, and verbatim elevated-write results without changing privilege policy. Use temporary files/fake writer in tests; keep save bound to the file presented for editing. Keep extension load/toggle actions, optional notes and existing prompts; refresh only while mounted. Bind PHP bind-address/port saves to persist then invalidate the existing list owner; preserve UI error copy and no automatic service restart for these edits.
- [ ] Move pyenv list and version operations behind the controller. Preserve the existing distinction between declining optional system libraries (record the decline, run no elevated command, and allow the Python build to proceed while the dialog is active) and a failed build-dependency gate (do not start the Python build). Forward typed prompts/progress to the UI. Do not start a new prompt or Python install after dialog disposal; do not interrupt an already-started operation or change the privilege adapter's decline persistence. Test fake install, gate failure, optional-library decline and disposal without calling a package manager or running pyenv.
- [ ] Inject the installer's existing `allowLanAccess` read through app composition: preserve PostgreSQL fallback-to-false and logging on read failure, while a webserver configuration read failure still propagates. Keep SSL, privilege and runtime config behavior unchanged. No duplicate adapter or scope.
- [ ] Retire the five remaining Phase 4 edges: installer → Settings provider, settings modal → Apps/PHP/webserver provider, pyenv modal → pyenv provider. Enable strict Apps only after last Apps source exception is gone. Preserve deferred Databases and Logs cross-feature compatibility until their own slices. Verify Apps, root/desktop, Sites/Settings, modal/layout tests, architecture and analyzer; snapshot without committing.
