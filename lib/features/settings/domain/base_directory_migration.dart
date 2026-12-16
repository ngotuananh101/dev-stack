/// The outcome of one base-directory migration attempt.
///
/// Plain Dart domain value: the page and the migration workflow share it
/// without either importing a filesystem or database adapter.
enum BaseDirectoryMigrationStatus {
  /// The old directory does not exist, so there is nothing to migrate. The
  /// page still persists the new directory, exactly as before.
  sourceMissing,

  /// Files were copied, configuration and metadata were rewritten, and the
  /// process environment was updated.
  migrated,

  /// A stage threw. The preference must not change.
  failed,
}
