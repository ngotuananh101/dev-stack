# Go tools PATH Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Add the effective `go install` destination to the user's PATH.

**Architecture:** Query Go inside the existing SDK installer. Keep shared tools separate from SDK-owned directories; persist via PathService.

**Tech Stack:** Dart, Flutter test, package:path.

**Spec:** docs/superpowers/specs/2026-12-22-go-tools-path-design.md

## Global Constraints

Linux and Windows. Fake processes and temporary profiles only. No commits without request.

## Review Focus

- Custom `GOBIN` supersedes GOPATH.
- Multiple GOPATH roots use the first, including Windows drive letters.
- Old GOROOT must not override the new SDK.
- Failed or malformed output must not add unsafe paths.
- Repeated profile loading must preserve precedence and avoid duplicates.

---

### Task 1: Resolve and register Go tools

- [x] In `test/features/apps/installer_sdk_runtime_test.dart` fake `go env -json GOBIN GOPATH`. Assert `pathDirs.last` equals `/custom tools` for a custom GOBIN or `C:\first\bin` for `C:\first;D:\second`. Check child `GOROOT`, invalid output and failure cases.
- [x] Run `flutter test --no-pub test/features/apps/installer_sdk_runtime_test.dart`; expect missing tools path.
- [x] In `lib/features/apps/data/app_installer_service.dart` query the installed launcher directly with local toolchain and new GOROOT. Parse a single absolute tools directory with platform separators; warn on failures. Supply an append callback distinct from SDK registration.

### Task 2: Persist safely

- [x] Test temporary profiles in `test/core/services/path_service_linux_test.dart` and mocked Windows PATH in `test/core/services/path_service_test.dart`. Assert duplicate writes leave content unchanged and literal shell characters are quoted.
- [x] Run `flutter test --no-pub test/core/services/path_service_linux_test.dart test/core/services/path_service_test.dart`; expect missing append support.
- [x] Add append support to `lib/core/services/path_service.dart`, guarding Linux shell exports at runtime. Use the existing Windows user PATH writer. Wire the installer callback.
- [x] Run both test commands, SDK cleanup tests, `dart analyze`, `dart run tool/check_architecture.dart` and `git diff --check`; expect success.
