import 'dart:io';

import '../../features/settings/data/sqlite_settings_store.dart';
import '../config/app_config.dart';
import '../security/app_http_overrides.dart';
import 'app_database.dart';

/// Owns the database for one application session, including failed-open retries.
final class DatabaseBootstrap {
  final Future<Directory> Function() supportDirectory;
  final String defaultBaseDir;
  AppDatabase? _database;
  Future<AppDatabase>? _opening;
  bool _closed = false;

  DatabaseBootstrap({
    required this.supportDirectory,
    required this.defaultBaseDir,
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
      final settings = SqliteSettingsStore(db).read();
      AppConfig.initialize(baseDir: settings.baseDir);
      AppHttpOverrides.install(allowInsecureSsl: settings.allowInsecureSsl);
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
