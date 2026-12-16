/// Filesystem side of the base-directory migration.
///
/// Plain Dart port: the application workflow depends on this, and the concrete
/// implementation lives in `data/` beside the other file adapters.
abstract interface class BaseDirectoryFiles {
  bool sourceExists(String directory);

  /// Copies the source tree into the target, creating the target when needed.
  Future<void> copy(String oldDir, String newDir);

  /// Rewrites path references inside the copied configuration files.
  Future<void> rewriteConfigs(String oldDir, String newDir);
}

/// Process-environment side of the base-directory migration.
///
/// A failure is non-fatal and handled by the adapter, so the workflow sees a
/// completed future in both cases.
abstract interface class BaseDirectoryEnvironment {
  Future<void> rewrite(String oldDir, String newDir);
}
