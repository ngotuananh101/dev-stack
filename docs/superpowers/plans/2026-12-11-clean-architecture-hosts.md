# Hosts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete phase 3a by routing Hosts editor loads and saves through a controller and separating managed blocks from privileged file access.

**Architecture:** Keep the shared editor presentation and give it an optional load callback parallel to its save callback. Hosts owns the controller, plain Dart managed-block policy, and typed file boundary; root composition binds the native adapter. Sites benefits from a capability for managed blocks without receiving the file adapter.

**Tech Stack:** Dart, Flutter, Riverpod, native file/process adapters.

**Spec:** `docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md`, phase 3a.

## Global Constraints

- Keep the current Flutter, Riverpod, and SQLite stack and use the checked-in lockfile. No schema, packaging, profile defaults, paths, or copy changes.
- No commit, push, GitHub dispatch, or release without separate user authorization. Create an implementation branch before committing if authorized; each task is a checkpoint, not automatic commit permission.
- Use only temp hosts files, fakes, and stub privilege runners; never touch the real hosts file in verification. Do not change actual services, registry, certificates, privileges, or system configuration.
- Do not modify privilege commands or file encodings. Preserve managed-block formatting (including existing trim behavior when appending), document order, duplicate/out-of-order marker handling, and false-on-denial semantics.

## Review Focus

- Manual editor path/byte size/syntax and read errors remain correct, including missing files, system encoding fallback, and large files. No `File` read fallback for a failed injected load.
- An overlapping load finishing out of order, or a save finishing after widget disposal, does not corrupt editor state; a keystroke during a save remains dirty.
- Save denial leaves edits available and shows the existing error. A managed update must not overwrite valid unrelated document content.
- Reload uses the same source as the initial load; maintain the visible Reload behavior and route the existing Ctrl+E reload binding through it rather than invalidating an unobserved dependency.
- Native adapter preserves direct write then elevated fallback, temporary-file cleanup, and Linux mode narrowing. Tests never perform those operations on the real hosts target.

---

### Task 1: Expose Hosts controller and managed-block capability

**Files:** `lib/features/hosts/{application,data,domain,presentation}/`, `lib/shared/widgets/code_editor/config_code_editor.dart`, `lib/app/providers/hosts_bindings.dart`, root ready-scope wiring, `tool/architecture_legacy_edges.json`, and tests for Hosts and `ConfigCodeEditor`.

**Interfaces:** Plain Dart text and byte-size load result; editor callback receives no `BuildContext` and returns a typed result or actionable load error, preserving the current log/display strings. Hosts controller exposes path, `load()` and `save(String content)`; the native adapter owns access path and system encoding. Keep shared editor disk-backed defaults for Sites' legacy callers. Expose a plain managed-block operation with injected read/write; preserve Sites' lenient `readHostsRaw` fallback independently of the manual editor's surfaced read errors. If necessary retain a thin legacy compatibility method for Sites' concrete import; Sites integration and removal of its two existing legacy edges belong to 3b.

- [ ] Add fake-driven tests for custom editor load, stale load ordering, reload, save denial/disposal, and manual adapter read/decode/missing-file behavior using temp files.
- [ ] Characterize managed-block formatting with existing tests and assert the managed write receives exactly the intended text and returns the delegated success value.
- [ ] Extract the controller/document boundary, native app binding, and managed-block policy. Use the existing controller injection pattern and keep legacy unmanaged callers' loading behavior.
- [ ] Remove the two legacy 3a imports, enable strict Hosts, and verify Hosts/editor/architecture tests and analyzer. Do not widen checker exemptions. Hand off a review snapshot; no commit.
