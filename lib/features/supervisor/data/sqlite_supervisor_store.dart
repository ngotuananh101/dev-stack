import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/supervisor_program.dart';
import '../domain/supervisor_program_store.dart';

final class SqliteSupervisorStore implements SupervisorProgramStore {
  final AppDatabase _db;

  SqliteSupervisorStore(this._db);

  @override
  List<SupervisorProgram> list() => _db
      .select('SELECT * FROM supervisor_programs ORDER BY id')
      .map(_decode)
      .toList();

  @override
  Stream<List<SupervisorProgram>> watch() =>
      _db.watch('supervisor_programs', list);

  @override
  List<SupervisorProgram> listAutoStartEnabled() => _db
      .select(
        'SELECT * FROM supervisor_programs WHERE auto_start = 1 AND enabled = 1 ORDER BY id',
      )
      .map(_decode)
      .toList();

  @override
  SupervisorProgram? get(int id) => _db
      .select('SELECT * FROM supervisor_programs WHERE id = ?', [id])
      .map(_decode)
      .firstOrNull;

  @override
  SupervisorProgram save(SupervisorProgram program) => _db.write(() {
    final values = [
      program.name,
      program.command,
      program.workingDir,
      program.environmentJson,
      sqliteBool(program.autoStart),
      sqliteBool(program.autoRestart),
      program.maxRestarts,
      program.restartWindowSeconds,
      program.restartDelaySeconds,
      sqliteBool(program.enabled),
      sqliteTime(program.createdAt),
    ];
    final rows = program.id == 0
        ? _db.select('''
INSERT INTO supervisor_programs (name, command, working_dir, environment_json,
  auto_start, auto_restart, max_restarts, restart_window_seconds,
  restart_delay_seconds, enabled, created_at)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING *
''', values)
        : _db.select(
            '''
UPDATE supervisor_programs SET name = ?, command = ?, working_dir = ?,
  environment_json = ?, auto_start = ?, auto_restart = ?, max_restarts = ?,
  restart_window_seconds = ?, restart_delay_seconds = ?, enabled = ?,
  created_at = ? WHERE id = ? RETURNING *
''',
            [...values, program.id],
          );
    if (rows.isEmpty) throw StateError('Supervisor program no longer exists');
    return _decode(rows.single);
  });

  @override
  void delete(int id) => _db.write(() {
    _db.execute('DELETE FROM supervisor_programs WHERE id = ?', [id]);
  });

  static SupervisorProgram _decode(Row row) => SupervisorProgram(
    id: row['id'] as int,
    name: row['name'] as String,
    command: row['command'] as String,
    workingDir: row['working_dir'] as String,
    environmentJson: row['environment_json'] as String,
    autoStart: row['auto_start'] == 1,
    autoRestart: row['auto_restart'] == 1,
    maxRestarts: row['max_restarts'] as int,
    restartWindowSeconds: row['restart_window_seconds'] as int,
    restartDelaySeconds: row['restart_delay_seconds'] as int,
    enabled: row['enabled'] == 1,
    createdAt: modelTime(row['created_at'] as int?),
  );
}
