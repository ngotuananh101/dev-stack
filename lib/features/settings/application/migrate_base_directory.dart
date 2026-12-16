/// The base-directory migration workflow.
///
/// Plain Dart on purpose: the filesystem operations, the one-transaction
/// metadata rewrite, and the process-environment rewrite are injected. The
/// page still owns the confirmation and restart dialogs; this workflow owns
/// the order, the failure distinctions, and the explicit source-existence
/// result the page needs to decide whether migration is required at all.
library;

import '../domain/base_directory_migration.dart';
import 'base_directory_ports.dart';

/// Coordinates one attempt to move the data tree to [newDir].
final class MigrateBaseDirectory {
  const MigrateBaseDirectory({
    required this.files,
    required this.environment,
    required this.rewriteStoredPaths,
    required this.logInfo,
    required this.logError,
  });

  /// Filesystem copy and configuration rewrite.
  final BaseDirectoryFiles files;

  /// Process-environment rewrite (Windows user PATH and PYENV).
  final BaseDirectoryEnvironment environment;

  /// Rewrites stored metadata paths. Production binds this to one SQLite
  /// transaction spanning both metadata stores.
  final void Function(String oldDir, String newDir) rewriteStoredPaths;

  final void Function(String message) logInfo;
  final void Function(String message) logError;

  /// Runs the migration in the original order and with the original messages.
  ///
  /// A failing copy, rewrite, transaction or environment stage is reported as
  /// [BaseDirectoryMigrationStatus.failed]; the page keeps the old preference
  /// in that case. The environment adapter itself treats an unsupported or
  /// failing shell as non-fatal, matching the previous behavior.
  Future<BaseDirectoryMigrationStatus> call(
    String oldDir,
    String newDir,
  ) async {
    if (!files.sourceExists(oldDir)) {
      logInfo('Source directory does not exist: $oldDir');
      return BaseDirectoryMigrationStatus.sourceMissing;
    }

    try {
      logInfo('Migration Step 1/4: Copying files...');
      await files.copy(oldDir, newDir);

      logInfo('Migration Step 2/4: Rewriting config file paths...');
      await files.rewriteConfigs(oldDir, newDir);

      logInfo('Migration Step 3/4: Updating database records...');
      rewriteStoredPaths(oldDir, newDir);

      logInfo('Migration Step 4/4: Updating Windows PATH...');
      await environment.rewrite(oldDir, newDir);

      logInfo('Migration completed successfully.');
      return BaseDirectoryMigrationStatus.migrated;
    } catch (error) {
      logError('Migration failed: $error');
      return BaseDirectoryMigrationStatus.failed;
    }
  }
}
