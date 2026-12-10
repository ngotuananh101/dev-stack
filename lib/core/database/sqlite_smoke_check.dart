import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_database.dart';

/// Used only by the explicit packaged verification entrypoint, before startup.
/// Refuses existing content so a mistaken path cannot overwrite a real profile.
void runSqliteSmokeCheck(Directory root) {
  if (root.existsSync() && root.listSync().isNotEmpty) {
    throw StateError('Smoke verification requires an empty directory');
  }
  root.createSync(recursive: true);
  for (final profile in ['fresh', 'legacy']) {
    final support = Directory(p.join(root.path, profile))..createSync();
    final legacy = File(p.join(support.path, 'default.isar'));
    if (profile == 'legacy') legacy.writeAsBytesSync([3, 1, 4]);
    final db = AppDatabase.open(
      supportDirectory: support,
      defaultBaseDir: 'smoke-default',
    );
    try {
      for (final table in [
        'installed_apps',
        'sites',
        'database_records',
        'tunnels',
        'cron_jobs',
        'supervisor_programs',
      ]) {
        if (db.select('SELECT count(*) AS n FROM $table').single['n'] != 0) {
          throw StateError('Fresh profile is not empty');
        }
      }
      db.write(
        () => db.execute('UPDATE app_settings SET base_dir = ? WHERE id = 0', [
          'smoke-persisted',
        ]),
      );
    } finally {
      db.close();
    }
    final reopened = AppDatabase.open(
      supportDirectory: support,
      defaultBaseDir: 'ignored',
    );
    try {
      if (reopened
              .select('SELECT base_dir FROM app_settings')
              .single['base_dir'] !=
          'smoke-persisted') {
        throw StateError('SQLite persistence verification failed');
      }
    } finally {
      reopened.close();
    }
    if (profile == 'legacy' && legacy.readAsBytesSync().join(',') != '3,1,4') {
      throw StateError('Legacy sentinel changed');
    }
  }
  File(p.join(root.path, 'sqlite-smoke-ok')).writeAsStringSync('ok');
}
