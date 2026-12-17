# Clean Architecture Final Convergence

**Goal:** Finish the local Phase 9 boundary cleanup without changing runtime behavior.

**Spec:** [Pragmatic Clean Architecture Refactor](../specs/2026-12-11-pragmatic-clean-architecture-design.md), Phase 9.

**Constraints:** Work in the existing refactor checkout. Preserve the SQLite schema and startup scope, generated configuration, process and permission behavior, dependencies, and packaging. No normal desktop launch, host service or settings changes, real profile reads, or release dispatch. Native and distribution acceptance are separate gates.

## 1. Close the remaining wiring seams

- Keep `PathService` and `SslService` behavior intact. Move the PATH provider to Apps composition and the root SSL provider and status projection to app composition. Keep both providers lazy and keep-alive.
- Build `AppInstallerService` in Apps composition. Inject lazy readers for PATH, SSL and the current Apps snapshot; preserve the LAN reader's settings, override and error behavior. Remove the installer's `Ref`, not the reusable process adapters.
- Have the Settings controller consume a typed certificate status slot alongside its action slot. Compose both from the same SSL adapter used by startup and Sites. Verify that observing status initializes one preference listener, forwards preference updates, and releases the listener when the root scope is disposed.
- Keep the existing fake SDK cleanup and Settings widget coverage. Add a config test that exercises the production installer binding with scripted SSL and Apps state in a temporary directory, checking that a later config reads current PHP state and does not create another SSL adapter.

## 2. Retire compatibility imports and guard public UI

- Remove installer and PHP settings domain re-exports; have consumers import the domain contracts directly. Retire the test-only installer `Ref` helper once unused.
- Move `CompactPagination` unchanged into shared UI because Apps and Databases use it. Keep shared batch contracts and runner, log tail reader, terminal view and circular buffer with their existing neutral owners. Keep the site batch input and live process/log state feature-owned.
- Add checker fixtures before restricting cross-feature presentation imports to the public System dialog and Sites tunnel modals. Preserve the existing inner-layer and provider rules and an empty legacy baseline.

## 3. Verify and record

- Update the README and roadmap status against the live dependency graph. Check pinned dependencies, focused tests, full Flutter analysis and tests, Node asset tests, SQLite smoke unit tests, and the architecture checker. Check the diff for unrelated database, configuration, dependency, asset, or packaging changes.
- Review the local diff directly. Record gated checks separately: native Windows lifecycle, login registration, User PATH and Hosts parity, and Linux/Windows Build Assets packaged SQLite smoke with release creation disabled. Do not dispatch or substitute a host service for a gated check.
