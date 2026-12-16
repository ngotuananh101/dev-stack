import 'database_record.dart';

abstract interface class DatabaseRecords {
  Future<List<DatabaseRecord>> list(String engineId);
  Set<String> names(String engineId);
  Future<void> insert(DatabaseRecord record);
  Future<void> update(DatabaseRecord record);

  /// Only for engine discovery, which never imports passwords.
  void insertAll(List<DatabaseRecord> records);
  void delete(int id);
}
