import 'package:sqlite3/sqlite3.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/sqlite_values.dart';
import '../domain/database_record.dart';

/// Accepts passwords in storage form, never decrypted UI values.
final class SqliteDatabaseRecordsStore {
  final AppDatabase _db;

  SqliteDatabaseRecordsStore(this._db);

  List<DatabaseRecord> listByEngine(String engineAppId) => _db
      .select(
        'SELECT * FROM database_records WHERE engine_app_id = ? ORDER BY id',
        [engineAppId],
      )
      .map(_decode)
      .toList();

  DatabaseRecord insert(DatabaseRecord record) =>
      _db.write(() => _insert(record));

  void insertAll(List<DatabaseRecord> records) => _db.write(() {
    for (final record in records) {
      _insert(record);
    }
  });

  DatabaseRecord _insert(DatabaseRecord record) => _decode(
    _db.select('''
INSERT INTO database_records (name, username, password, engine_app_id, note, created_at)
VALUES (?, ?, ?, ?, ?, ?) RETURNING *
''', _values(record)).single,
  );

  void update(DatabaseRecord record) => _db.write(() {
    _db.execute(
      '''
UPDATE database_records SET name = ?, username = ?, password = ?,
  engine_app_id = ?, note = ?, created_at = ? WHERE id = ?
''',
      [..._values(record), record.id],
    );
  });

  void delete(int id) => _db.write(() {
    _db.execute('DELETE FROM database_records WHERE id = ?', [id]);
  });

  static List<Object?> _values(DatabaseRecord record) => [
    record.name,
    record.username,
    record.password,
    record.engineAppId,
    record.note,
    sqliteTime(record.createdAt),
  ];

  static DatabaseRecord _decode(Row row) => DatabaseRecord()
    ..id = row['id'] as int
    ..name = row['name'] as String
    ..username = row['username'] as String
    ..password = row['password'] as String
    ..engineAppId = row['engine_app_id'] as String
    ..note = row['note'] as String?
    ..createdAt = modelTime(row['created_at'])!;
}
