import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/security/local_secret_vault.dart';
import 'package:dev_stack/features/databases/data/database_records_adapter.dart';
import 'package:dev_stack/features/databases/domain/database_record.dart';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/databases/data/sqlite_database_records_store.dart';

void main() {
  final vault = LocalSecretVault.withKey('test-key-32-chars-for-testing!!');
  late SqliteDatabaseRecordsStore store;
  late DatabaseRecordsAdapter records;
  setUp(() {
    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    store = SqliteDatabaseRecordsStore(db);
    records = DatabaseRecordsAdapter(store, () async => vault);
  });
  DatabaseRecord fixture(String password) => DatabaseRecord()
    ..name = 'test_db'
    ..username = 'test_user'
    ..password = password
    ..engineAppId = 'mysql'
    ..createdAt = DateTime.utc(2026);
  DatabaseRecord stored() => store.listByEngine('mysql').single;
  Future<DatabaseRecord> display() async =>
      (await records.list('mysql')).single;

  test(
    'insert encrypts even literal ENC: input without changing the caller',
    () async {
      final input = fixture('ENC:fixture');
      await records.insert(input);
      expect(input.password, 'ENC:fixture');
      expect(stored().password, startsWith('ENC:'));
      expect(stored().password, isNot(contains('fixture')));
      expect((await display()).password, 'ENC:fixture');
    },
  );
  test(
    'an edited password with a literal ENC: prefix is still plaintext input',
    () async {
      await records.insert(fixture('previous'));
      final row = await display();
      row.password = 'ENC:fixture';
      await records.update(row);
      expect(stored().password, isNot('ENC:fixture'));
      expect((await display()).password, 'ENC:fixture');
    },
  );
  test('empty passwords stay empty', () async {
    await records.insert(fixture(''));
    expect(stored().password, '');
    expect((await display()).password, '');
  });
  test('legacy plaintext is still readable', () async {
    store.insert(fixture('legacy'));
    expect((await display()).password, 'legacy');
  });
  test('a note edit preserves the ID and encrypts exactly once', () async {
    await records.insert(fixture('fixture'));
    final initial = stored();
    final row = await display();
    expect(row.password, 'fixture');
    expect(stored().password, initial.password);
    row.note = 'changed';
    await records.update(row);
    expect(row.password, 'fixture');
    expect(stored().id, initial.id);
    expect(stored().password, isNot('fixture'));
    expect(vault.decrypt(stored().password), 'fixture');
    expect((await display()).note, 'changed');
  });
  test('discovery rejects nonempty credentials before bulk persistence', () {
    expect(
      () => records.insertAll([fixture(''), fixture('fixture')]),
      throwsArgumentError,
    );
    expect(store.listByEngine('mysql'), isEmpty);
  });
}
