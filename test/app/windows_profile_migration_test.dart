import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/windows_profile_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory legacy;
  late Directory target;

  setUp(() {
    final root = Directory.systemTemp.createTempSync('devstack-profile-');
    addTearDown(() => root.deleteSync(recursive: true));
    legacy = Directory(p.join(root.path, 'dev_stack'));
    target = Directory(p.join(root.path, 'DevStack'))..createSync();
  });

  AppDatabase open(Directory directory) => AppDatabase.open(
    supportDirectory: directory,
    defaultBaseDir: '/fixture-default',
  );

  File file(Directory directory, String name) =>
      File(p.join(directory.path, name));

  test('publishes a snapshot including WAL changes, key and caches', () async {
    final old = open(legacy);
    addTearDown(old.close);
    old.connection.execute('PRAGMA journal_mode = WAL');
    old.execute("UPDATE app_settings SET base_dir = '/fixture-custom'");
    expect(file(legacy, 'devstack.sqlite3-wal').existsSync(), isTrue);
    file(legacy, '.devstack_vault.key').writeAsStringSync('fixture-key');
    file(legacy, 'apps.json').writeAsStringSync('{"apps":[]}');
    file(legacy, 'node_schedule.json').writeAsStringSync('[]');
    file(legacy, 'default.isar').writeAsStringSync('do not import');

    expect(await migrateWindowsProfile(target), isTrue);
    final migrated = open(target);
    addTearDown(migrated.close);
    expect(
      migrated.select('SELECT base_dir FROM app_settings').single['base_dir'],
      '/fixture-custom',
    );
    for (final name in [
      '.devstack_vault.key',
      'apps.json',
      'node_schedule.json',
    ]) {
      expect(
        file(target, name).readAsBytesSync(),
        file(legacy, name).readAsBytesSync(),
      );
    }
    expect(file(target, 'default.isar').existsSync(), isFalse);
    expect(file(legacy, 'default.isar').readAsStringSync(), 'do not import');
    expect(file(legacy, 'devstack.sqlite3').existsSync(), isTrue);
  });

  test(
    'never replaces a populated destination, including after restart',
    () async {
      open(legacy).close();
      expect(await migrateWindowsProfile(target), isTrue);
      final current = open(target);
      current.execute("UPDATE app_settings SET base_dir = '/current'");
      current.close();
      expect(await migrateWindowsProfile(target), isFalse);
      final reopened = open(target);
      addTearDown(reopened.close);
      expect(
        reopened.select('SELECT base_dir FROM app_settings').single['base_dir'],
        '/current',
      );
    },
  );

  test('a fresh profile or Isar-only predecessor does not restart', () async {
    expect(await migrateWindowsProfile(target), isFalse);
    legacy.createSync();
    file(legacy, 'default.isar').writeAsStringSync('legacy');
    expect(await migrateWindowsProfile(target), isFalse);
    expect(target.listSync(), isEmpty);
  });

  test('keeps a nonempty destination even without a database', () async {
    open(legacy).close();
    file(target, 'apps.json').writeAsStringSync('current cache');

    expect(await migrateWindowsProfile(target), isFalse);
    expect(file(target, 'apps.json').readAsStringSync(), 'current cache');
    expect(file(target, 'devstack.sqlite3').existsSync(), isFalse);
  });

  test('will not publish encrypted credentials without their key', () async {
    final old = open(legacy);
    try {
      old.execute('''
        INSERT INTO database_records (name, username, password, engine_app_id, created_at)
        VALUES ('fixture', 'fixture', 'ENC:fixture', 'fixture', 0)
      ''');
    } finally {
      old.close();
    }

    await expectLater(migrateWindowsProfile(target), throwsA(isA<Exception>()));
    expect(target.listSync(), isEmpty);
  });

  test('a corrupt database never publishes a partial profile', () async {
    legacy.createSync();
    file(legacy, 'devstack.sqlite3').writeAsStringSync('invalid SQLite');
    file(legacy, '.devstack_vault.key').writeAsStringSync('fixture-key');

    await expectLater(migrateWindowsProfile(target), throwsA(isA<Exception>()));
    expect(target.listSync(), isEmpty);
    expect(
      file(legacy, 'devstack.sqlite3').readAsStringSync(),
      'invalid SQLite',
    );
    expect(
      legacy.parent.listSync().map((entry) => p.basename(entry.path)),
      unorderedEquals(['dev_stack', 'DevStack']),
    );
  });
}
