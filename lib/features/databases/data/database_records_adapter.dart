import '../../../core/security/local_secret_vault.dart';
import '../domain/database_record.dart';
import '../domain/database_records.dart';
import 'sqlite_database_records_store.dart';

final class DatabaseRecordsAdapter implements DatabaseRecords {
  DatabaseRecordsAdapter(this._store, this._vault);
  final SqliteDatabaseRecordsStore _store;
  final Future<LocalSecretVault> Function() _vault;

  static DatabaseRecord _copy(DatabaseRecord record, String password) =>
      DatabaseRecord()
        ..id = record.id
        ..name = record.name
        ..username = record.username
        ..password = password
        ..engineAppId = record.engineAppId
        ..note = record.note
        ..createdAt = record.createdAt;

  @override
  Future<List<DatabaseRecord>> list(String engineId) async {
    final rows = _store.listByEngine(engineId);
    final vault = await _vault();
    return [for (final row in rows) _copy(row, vault.decrypt(row.password))];
  }

  @override
  Set<String> names(String engineId) => {
    for (final row in _store.listByEngine(engineId)) row.name,
  };

  @override
  Future<void> insert(DatabaseRecord record) async {
    final vault = await _vault();
    _store.insert(_copy(record, vault.encrypt(record.password)));
  }

  @override
  Future<void> update(DatabaseRecord record) async {
    final vault = await _vault();
    _store.update(_copy(record, vault.encrypt(record.password)));
  }

  @override
  void insertAll(List<DatabaseRecord> records) {
    if (records.any((row) => row.password.isNotEmpty)) {
      throw ArgumentError('Discovered databases cannot include credentials');
    }
    _store.insertAll(records);
  }

  @override
  void delete(int id) => _store.delete(id);
}
