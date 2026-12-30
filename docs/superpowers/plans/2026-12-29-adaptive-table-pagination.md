# Adaptive table pagination Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fit whole rows to each of seven table viewports without vertical scrolling.

**Architecture:** Measure below the natural header in a shared presentation widget. Keep one-based page state local; feature widgets own the full filtered list, action plan and row rendering.

**Tech Stack:** Flutter, Dart, material_ui, flutter_test, existing Riverpod fixtures.

**Spec:** [Adaptive table pagination](../specs/2026-12-29-adaptive-table-pagination-design.md)

## Global Constraints

- No changes to data fetching, storage, horizontal tab strips, log viewers or editors.
- Use offline fakes and in-memory or temporary data only. No commits without authorization.

## Review Focus

- Exact fit without footer should not force an extra page.
- Wrapped header must reduce available height immediately.
- A deleted last page must not return when items are added.
- Rebuilt status lists must not reset the page.
- Narrow Redis tables must keep both action buttons visible.

---

### Task 1: Shared table frame

**Files:** Create `lib/shared/widgets/adaptive_table.dart` and `test/shared/widgets/adaptive_table_test.dart`. Reuse `lib/shared/widgets/compact_pagination.dart`.

**Interfaces:** `AdaptiveTable<T>({Key? key, required Widget header, required List<T> items, required double rowHeight, required Widget Function(T, bool) rowBuilder, Widget? emptyState})`. The boolean marks the last visible row.

- [x] Write tests for 15 items, exact fit, changing header height, navigation, resize, shrink/regrow and key reset. Assert `expect(find.text('Showing 13-15 of 15 items'), findsOneWidget)` on page 3 of 6-row pages and `expect(find.byType(Scrollable), findsNothing)`.
- [x] Run `flutter test --no-pub test/shared/widgets/adaptive_table_test.dart`; expect missing widget.
- [x] Implement the frame with a measured body, conditional 16 gap + 28 pager, row extents shared between layout and capacity, and a clamped page retained across updates.
- [x] Rerun the same test; expect all pass.

### Task 2: Use the frame for all tables

**Files:** Under `lib/features/`, modify `apps/presentation/{apps_page.dart,widgets/compact_apps_table.dart}`, `databases/presentation/{databases_page.dart,widgets/database_table.dart,widgets/redis_explorer.dart}`, `sites/presentation/{sites_page.dart,widgets/site_table.dart}`, `cron/presentation/widgets/cron_table.dart`, `supervisor/presentation/widgets/supervisor_table.dart`, `tunnels/presentation/widgets/tunnel_table.dart`. Test in `test/shared/layouts/table_width_sweep_test.dart` and `test/features/databases/presentation/widgets/redis_explorer_test.dart`.

**Interfaces:** Consume Task 1's `AdaptiveTable<T>` using the full list and existing row callbacks. No new feature APIs.

- [x] Add populated fixtures at two heights. Assert `expect(find.byType(CompactPagination), findsOneWidget)`, larger capacity after resize, `expect(tester.takeException(), isNull)` and visible Redis actions. Check page retention across rebuilt lists.
- [x] Run `flutter test --no-pub test/shared/layouts/table_width_sweep_test.dart test/features/databases/presentation/widgets/redis_explorer_test.dart`; expect missing pagers.
- [x] Replace vertical lists with the frame, retaining action widths, Sites select-all, empty states and Redis tabs. Remove both old paginators and use `ValueKey` for category, query, engine and Redis DB changes.
- [x] Rerun focused tests, then `dart run tool/check_architecture.dart`, `flutter analyze --no-pub`, `flutter test --no-pub --reporter expanded`, `node --test test/assets/*.test.js` and `git diff --check`; expect no failures.
