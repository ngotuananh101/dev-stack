import 'dart:async';
import 'dart:io';

import 'app_database.dart';

/// Applies the profile a freshly opened connection carries: the base directory
/// and the HTTP overrides derived from the stored settings.
///
/// Owned by composition (`lib/app/providers/desktop_bindings.dart`) so this
/// generic bootstrap does not import a feature store or write globals itself.
typedef ProfileInitializer = FutureOr<void> Function(AppDatabase database);

/// Owns the database for one application session, including failed-open retries.
///
/// The session is the only owner of the connection. A failed open — including
/// one where [ProfileInitializer] throws after SQLite succeeded — closes the
/// connection and clears the single-flight future, so a later [open] is a
/// complete retry and no consumer ever mounts on a partial session.
final class DatabaseBootstrap {
  final Future<Directory> Function() supportDirectory;
  final String defaultBaseDir;
  final ProfileInitializer initializeProfile;
  AppDatabase? _database;
  Future<AppDatabase>? _opening;
  bool _closed = false;

  DatabaseBootstrap({
    required this.supportDirectory,
    required this.defaultBaseDir,
    required this.initializeProfile,
  });

  Future<AppDatabase> open() {
    if (_closed) return Future.error(StateError('Database session is closed'));
    return _opening ??= _initialize();
  }

  Future<AppDatabase> _initialize() async {
    AppDatabase? db;
    try {
      final directory = await Future.sync(supportDirectory);
      if (_closed) throw StateError('Database session is closed');
      db = AppDatabase.open(
        supportDirectory: directory,
        defaultBaseDir: defaultBaseDir,
      );
      await initializeProfile(db);
      if (_closed) throw StateError('Database session is closed');
      return _database = db;
    } catch (_) {
      db?.close();
      _opening = null;
      rethrow;
    }
  }

  void close() {
    _closed = true;
    _database?.close();
    _database = null;
    _opening = null;
  }
}
