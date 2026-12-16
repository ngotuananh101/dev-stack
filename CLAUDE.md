# Project Instructions

## Clean Architecture for new features

Follow the approved [pragmatic Clean Architecture roadmap](docs/superpowers/specs/2026-12-11-pragmatic-clean-architecture-design.md) for all new features. For changes to existing features, apply the same rules to new code and avoid adding legacy dependency violations; migrate old edges in their assigned slices.

- **Domain:** keep models, policies, and necessary ports in plain Dart. No Flutter, Riverpod, SQLite, host I/O, or dependencies on outer layers.
- **Application:** put multi-step or reused workflows here, with explicit injected dependencies. Keep simple CRUD/read flows thin; do not add a use-case class or duplicate DTO for every action.
- **Data:** keep SQLite, file, process, platform, and network implementations behind typed boundaries. Do not expose rows, concrete adapters, or infrastructure details to widgets.
- **Presentation:** widgets render state and send intent to a controller. Keep business and cross-feature orchestration out of widgets; callbacks may handle UI prompts without passing `BuildContext` to inner layers.
- **Composition:** wire concrete adapters and their lifetimes through Riverpod. Do not import another feature's private data or wiring. Stable public domain types may be shared without creating cycles; use a narrow caller-owned port for cross-feature effects.
- **Verification:** cover changed behavior with focused tests and run the architecture check when available. Use fakes, temporary files, or in-memory SQLite. Never change host services or shared databases during verification without explicit authorization in the current request.
