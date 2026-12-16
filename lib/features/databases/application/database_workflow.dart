import '../../apps/domain/app_model.dart';
import '../domain/database_engine.dart';
import '../domain/database_records.dart';
import '../domain/database_record.dart';

final class DatabaseWorkflow {
  DatabaseWorkflow(this._records, this._engine, this._now);
  final DatabaseRecords _records;
  final DatabaseEngine _engine;
  final DateTime Function() _now;

  Future<void> syncDatabases(AppModel app) async {
    final actualNames = await _engine.discover(DatabaseTarget(app));
    final existingNames = _records.names(app.appId);
    final defaultUser = app.appId.contains('postgresql') ? 'postgres' : 'root';
    _records.insertAll([
      for (final name in actualNames)
        if (existingNames.add(name))
          DatabaseRecord()
            ..name = name
            ..username = defaultUser
            ..password = ''
            ..engineAppId = app.appId
            ..note = 'Synced from system'
            ..createdAt = _now(),
    ]);
  }

  Future<void> addDatabase({
    required AppModel app,
    required String name,
    required String user,
    required String password,
    String? note,
  }) async {
    await _engine.create(DatabaseTarget(app), name, user, password);
    final record = DatabaseRecord()
      ..name = name
      ..username = user
      ..password = password
      ..engineAppId = app.appId
      ..note = note
      ..createdAt = _now();

    await _records.insert(record);
  }

  void _requireOwner(AppModel app, DatabaseRecord record) {
    if (record.engineAppId != app.appId) {
      throw StateError(
        'Database record does not belong to the selected engine',
      );
    }
  }

  Future<void> updateDatabase({
    required AppModel app,
    required DatabaseRecord record,
    required String newUser,
    required String newPassword,
    String? newNote,
  }) async {
    _requireOwner(app, record);
    final target = DatabaseTarget(app);
    final usernameChanged = await _engine.rename(
      target,
      record.username,
      newUser,
    );
    if (usernameChanged) {
      // The rename committed server-side. Persist the new username to SQLite
      // immediately so that, if the password step below fails, the record
      // still matches what the server actually has (renamed user + old
      // password). A rename preserves the password, so the existing stored
      // password stays correct.
      record.username = newUser;
      await _records.update(record);
    }
    if (newPassword.isNotEmpty &&
        (newPassword != record.password || usernameChanged)) {
      await _engine.changePassword(target, newUser, newPassword);
      record.password = newPassword;
    }
    record.note = newNote;
    await _records.update(record);
  }

  Future<void> deleteDatabase(AppModel app, DatabaseRecord record) async {
    _requireOwner(app, record);
    await _engine.drop(DatabaseTarget(app), record);
    _records.delete(record.id);
  }
}
