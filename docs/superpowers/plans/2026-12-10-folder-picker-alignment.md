# Folder Picker Alignment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Align the four standalone folder picker buttons with their adjacent inputs.

**Architecture:** Give `AppButton` an optional height override; preserve its existing size presets and padding. Opt in only on the four directory rows and top-align each row.

**Tech Stack:** Flutter, Dart, Flutter widget tests.

**Spec:** `docs/superpowers/specs/2026-12-10-folder-picker-alignment-design.md`

## Global Constraints

Keep the existing icons, labels, horizontal gaps, validators, and picker callbacks. Do not change other button sizes or the inline Browse action in Settings. No new dependencies, native picker runs, or host service changes are needed to verify the layout.

## Review Focus

- Validation errors must not move or stretch the adjacent button; exercise the affected rows before and after validation.
- Icon-only and labeled buttons must both align; exercise the four real forms without opening a native picker, and confirm their callbacks did not change.
- Callers that do not opt in retain the existing size presets; run the shared button tests.

### Task 1: Match the Folder Button Height

**Files:**
- Modify: `lib/shared/widgets/app_button.dart`
- Modify: `lib/features/sites/presentation/widgets/add_site_modal.dart`
- Modify: `lib/features/sites/presentation/widgets/edit_site_modal.dart`
- Modify: `lib/features/cron/presentation/widgets/cron_form_modal.dart`
- Modify: `lib/features/supervisor/presentation/widgets/program_form_modal.dart`
- Test: `test/shared/layouts/modal_width_sweep_test.dart`

**Interfaces:** Add `double? height` to `AppButton`'s const constructor. Default to its existing preset height when omitted; do not use the override to select padding.

- [x] **Write the layout regression test.** Exercise the four real forms under the app theme. Assert that the button and input share their height and top edge. For Add Site, Edit Site, and Supervisor, trigger a validation error and assert that the field grows but the button's rectangle stays unchanged.
- [x] **Run the red test.** Run `flutter test --no-pub test/shared/layouts/modal_width_sweep_test.dart --plain-name 'folder button aligns'` before the fix. All four cases report 32 logical pixels instead of the input's 48.
- [x] **Implement the override and opt in.** Make `AppButton` use `height ?? _height` in its outer `SizedBox`. Set `height: kMinInteractiveDimension` only on the four folder buttons whose callbacks are `_pickDirectory`. Set just those four rows to `CrossAxisAlignment.start` so the error text stays below the input.
- [x] **Verify.** `flutter test --no-pub` passed with 1,334 tests and 3 opt-in SDK tests skipped. `flutter analyze --no-pub` and `git diff --check` passed. The four call sites retain their callbacks and horizontal spacing. Changes remain uncommitted.
