import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:dev_stack/features/tunnels/domain/tunnel_model.dart';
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

  test('upgrades v1 tunnels without changing existing routes or transport', () {
    final old = sqlite3.open(file.path);
    old.execute('''
      CREATE TABLE tunnels (
        id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
        provider TEXT NOT NULL, target_type TEXT NOT NULL, target_site_domain TEXT,
        target_port INTEGER NOT NULL DEFAULT 80, auth_token TEXT, custom_domain TEXT,
        auto_start INTEGER NOT NULL DEFAULT 0, created_at INTEGER, last_active_at INTEGER
      );
      INSERT INTO tunnels (name, provider, target_type, target_port, auto_start)
        VALUES ('dev', 'cloudflare', 'port', 8020, 1);
      PRAGMA user_version = 1;
    ''');
    old.close();
    final upgraded = open();
    addTearDown(upgraded.close);
    expect(upgraded.select('PRAGMA user_version').single.values.single, 2);
    expect(
      upgraded
          .select(
            'SELECT name, target_port, auto_start, force_http2 FROM tunnels',
          )
          .single
          .values,
      ['dev', 8020, 1, 0],
    );
  });

  test('HTTP/2 survives reopen and can be disabled for auto-start', () {
    final first = open();
    try {
      SqliteTunnelsStore(first)
          .save(TunnelModel(name: 'cf', autoStart: true, forceHttp2: true));
    } finally {
      first.close();
    }
    final second = open();
    addTearDown(second.close);
    final store = SqliteTunnelsStore(second);
    final tunnel = store.listAutoStart().single;
    expect(tunnel.forceHttp2, isTrue);
    store.save(tunnel..forceHttp2 = false);
    expect(store.get(tunnel.id)!.forceHttp2, isFalse);
    store.save(tunnel..forceHttp2 = true);
    expect(store.list().single.forceHttp2, isTrue);
  });

  test('creates version two and preserves new settings on reopen', () {
    final first = open();
    try {
      final db = first.connection;
      expect(db.select('PRAGMA user_version').single.values.single, 2);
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
    db.execute('PRAGMA user_version = 3');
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
