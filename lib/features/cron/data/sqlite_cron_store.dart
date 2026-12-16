import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/cron_job.dart';
import '../domain/cron_job_store.dart';

final class SqliteCronStore implements CronJobStore {
  final AppDatabase _db;

  SqliteCronStore(this._db);

  @override
  List<CronJob> list() =>
      _db.select('SELECT * FROM cron_jobs ORDER BY id').map(_decode).toList();

  @override
  Stream<List<CronJob>> watch() => _db.watch('cron_jobs', list);

  CronJob? get(int id) => _db
      .select('SELECT * FROM cron_jobs WHERE id = ?', [id])
      .map(_decode)
      .firstOrNull;

  @override
  CronJob save(CronJob job) => _db.write(() {
    final config = [
      job.name,
      job.schedule,
      job.command,
      job.workingDir,
      sqliteBool(job.enabled),
      sqliteTime(job.createdAt),
    ];
    final rows = job.id == 0
        ? _db.select(
            '''
INSERT INTO cron_jobs (name, schedule, command, working_dir, enabled, created_at,
  last_run_at, last_status, last_exit_code)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *
''',
            [
              ...config,
              sqliteTime(job.lastRunAt),
              job.lastStatus,
              job.lastExitCode,
            ],
          )
        : _db.select(
            '''
UPDATE cron_jobs SET name = ?, schedule = ?, command = ?, working_dir = ?,
  enabled = ?, created_at = ? WHERE id = ? RETURNING *
''',
            [...config, job.id],
          );
    if (rows.isEmpty) throw StateError('Cron job no longer exists');
    return _decode(rows.single);
  });

  @override
  bool updateRunSummary(
    int id, {
    required DateTime at,
    required String status,
    int? exitCode,
  }) => _db.write(
    () =>
        _db.execute(
          '''
UPDATE cron_jobs SET last_run_at = ?, last_status = ?, last_exit_code = ? WHERE id = ?
''',
          [sqliteTime(at), status, exitCode, id],
        ) !=
        0,
  );

  @override
  void delete(int id) => _db.write(() {
    _db.execute('DELETE FROM cron_jobs WHERE id = ?', [id]);
  });

  static CronJob _decode(Row row) => CronJob(
    id: row['id'] as int,
    name: row['name'] as String,
    schedule: row['schedule'] as String,
    command: row['command'] as String,
    workingDir: row['working_dir'] as String,
    enabled: row['enabled'] == 1,
    lastRunAt: modelTime(row['last_run_at'] as int?),
    lastStatus: row['last_status'] as String?,
    lastExitCode: row['last_exit_code'] as int?,
    createdAt: modelTime(row['created_at'] as int?),
  );
}
