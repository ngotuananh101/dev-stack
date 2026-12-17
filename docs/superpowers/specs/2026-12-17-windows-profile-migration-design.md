# Windows profile migration

Approved behavior: publish `ProductName=DevStack` with `InternalName=dev_stack`. On Windows, copy the legacy AppData profile before opening the new profile, then restart DevStack once. The portable and installed executables use the same flow.

- Migrate from `com.ponta/dev_stack` to the `com.ponta/DevStack` support directory resolved by `path_provider`. Keep the original profile and do not touch the configured service root. Linux is unchanged.
- Treat a nonempty destination as authoritative. Stage a consistent SQLite snapshot, its existing vault key, and known profile caches in a temporary sibling directory. Check the snapshot before publishing it with a directory rename. Never use a partly copied profile or overwrite an existing profile. Do not import Isar.
- Report migration failures in the existing startup recovery view. Do not open a blank database on failure. Restart only after publication; a failed process launch can be retried without copying again.
- The restarted executable preserves launch arguments and waits for its predecessor to release the existing Windows single-instance mutex. Its first startup sees the published profile and does not request another restart.
- Keep the Windows login registration key `dev_stack`, independent of `ProductName`. Uninstall prompts must identify both current and legacy profiles separately.

Verify with temporary profiles and fake restart calls. Do not run normal desktop startup or touch actual profiles or services during testing.
