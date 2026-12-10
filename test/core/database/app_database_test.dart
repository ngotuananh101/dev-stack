import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory support;
  late File file;

  setUp(() {
    support = Directory.systemTemp.createTempSync('devstack-sqlite-test-');
    file = File(p.join(support.path, 'devstack.sqlite3'));
  });
  tearDown(() => support.deleteSync(recursive: true));

  AppDatabase open() => AppDatabase.open(
    supportDirectory: support,
    defaultBaseDir: '/fixture/default',
  );

  test('creates version one and preserves new settings on reopen', () {
    final first = open();
    try {
      final db = first.connection;
      expect(db.select('PRAGMA user_version').single.values.single, 1);
      expect(db.select('SELECT id, base_dir FROM app_settings').single.values, [
        0,
        '/fixture/default',
      ]);
      for (final table in [
        'installed_apps',
        'sites',
        'database_records',
        'tunnels',
        'cron_jobs',
        'supervisor_programs',
      ]) {
        expect(
          db.select('SELECT COUNT(*) FROM $table').single.values.single,
          0,
        );
      }
      first.write(() {
        db.execute('UPDATE app_settings SET base_dir = ?', ['/fixture/custom']);
      });
    } finally {
      first.close();
    }
    final second = open();
    addTearDown(second.close);
    expect(
      second.connection
          .select('SELECT base_dir FROM app_settings')
          .single
          .values
          .single,
      '/fixture/custom',
    );
  });

  test('rolls back writes when the transaction throws', () {
    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture/default');
    addTearDown(db.close);
    expect(
      () => db.write<void>(() {
        db.connection.execute('UPDATE app_settings SET base_dir = ?', [
          '/fixture/failed',
        ]);
        throw StateError('Abort');
      }),
      throwsStateError,
    );
    expect(
      db.connection
          .select('SELECT base_dir FROM app_settings')
          .single
          .values
          .single,
      '/fixture/default',
    );
  });

  test('does not change a database from a newer application version', () {
    final db = sqlite3.open(file.path);
    db.execute('PRAGMA user_version = 2');
    db.close();
    final original = file.readAsBytesSync();
    expect(open, throwsA(isA<DatabaseOpenException>()));
    expect(file.readAsBytesSync(), original);
    expect(support.listSync().map((entry) => entry.path), [file.path]);
  });

  test('rejects a corrupt file without replacing it', () {
    file.writeAsStringSync('not a database');
    expect(open, throwsA(isA<DatabaseOpenException>()));
    expect(file.readAsStringSync(), 'not a database');
    expect(support.listSync().map((entry) => entry.path), [file.path]);
  });

  test('rejects an inaccessible database path without replacing it', () {
    Directory(file.path).createSync();
    expect(open, throwsA(isA<DatabaseOpenException>()));
    expect(Directory(file.path).existsSync(), isTrue);
  });

  test('fails on a competing write lock and can open after release', () {
    open().close();
    final original = file.readAsBytesSync();
    final lock = sqlite3.open(file.path);
    try {
      lock.execute('BEGIN EXCLUSIVE');
      expect(open, throwsA(isA<DatabaseOpenException>()));
    } finally {
      lock.execute('ROLLBACK');
      lock.close();
    }
    expect(file.readAsBytesSync(), original);
    final reopened = open();
    addTearDown(reopened.close);
  });
}
