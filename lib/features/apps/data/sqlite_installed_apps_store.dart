import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/installed_app.dart';

final class SqliteInstalledAppsStore {
  final AppDatabase _db;

  SqliteInstalledAppsStore(this._db);

  List<InstalledApp> list() => _db
      .select('SELECT * FROM installed_apps ORDER BY id')
      .map(_decode)
      .toList();

  InstalledApp save(InstalledApp app) => _db.write(() {
    final rows = _db.select(
      '''
INSERT INTO installed_apps (app_id, app_name, location, status, version, installed_at,
  exec_file_path, cli_file_path, added_to_path, auto_start_service, group_name,
  is_default, extra_info_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(app_id) DO UPDATE SET app_name = excluded.app_name,
  location = excluded.location, status = excluded.status, version = excluded.version,
  installed_at = excluded.installed_at, exec_file_path = excluded.exec_file_path,
  cli_file_path = excluded.cli_file_path, added_to_path = excluded.added_to_path,
  auto_start_service = excluded.auto_start_service, group_name = excluded.group_name,
  is_default = excluded.is_default, extra_info_json = excluded.extra_info_json
RETURNING *
''',
      [
        app.appId,
        app.appName,
        app.location,
        app.status,
        app.version,
        sqliteTime(app.installedAt),
        app.execFilePath,
        app.cliFilePath,
        sqliteBool(app.addedToPath),
        sqliteBool(app.autoStartService),
        app.groupName,
        sqliteBool(app.isDefault),
        app.extraInfoJson,
      ],
    );
    return _decode(rows.single);
  });

  void setDefaultPhp(String appId) => _db.write(() {
    final rows = _db.select(
      'SELECT group_name FROM installed_apps WHERE app_id = ?',
      [appId],
    );
    if (rows.isEmpty) return;
    final group = rows.single['group_name'];
    if (group != null) {
      _db.execute(
        'UPDATE installed_apps SET is_default = 0 WHERE group_name = ?',
        [group],
      );
    }
    _db.execute('UPDATE installed_apps SET is_default = 1 WHERE app_id = ?', [
      appId,
    ]);
  });

  void delete(String appId) => _db.write(() {
    _db.execute('DELETE FROM installed_apps WHERE app_id = ?', [appId]);
  });

  /// Run inside the same transaction as the corresponding site-path rewrite.
  void rewritePaths(String Function(String) rewrite) {
    for (final app in list()) {
      final location = rewrite(app.location);
      final execPath = app.execFilePath == null
          ? null
          : rewrite(app.execFilePath!);
      final cliPath = app.cliFilePath == null
          ? null
          : rewrite(app.cliFilePath!);
      if (location == app.location &&
          execPath == app.execFilePath &&
          cliPath == app.cliFilePath) {
        continue;
      }
      _db.execute(
        'UPDATE installed_apps SET location = ?, exec_file_path = ?, cli_file_path = ? WHERE id = ?',
        [location, execPath, cliPath, app.id],
      );
    }
  }

  static InstalledApp _decode(Row row) => InstalledApp(
    appId: row['app_id'] as String,
    appName: row['app_name'] as String,
    location: row['location'] as String,
    status: row['status'] as String,
    version: row['version'] as String?,
    installedAt: modelTime(row['installed_at']),
    execFilePath: row['exec_file_path'] as String?,
    cliFilePath: row['cli_file_path'] as String?,
    addedToPath: row['added_to_path'] == 1,
    autoStartService: row['auto_start_service'] == 1,
    groupName: row['group_name'] as String?,
    isDefault: row['is_default'] == 1,
    extraInfoJson: row['extra_info_json'] as String?,
  )..id = row['id'] as int;
}
