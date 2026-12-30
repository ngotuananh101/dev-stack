import 'dart:async';
import 'dart:io';

import 'package:dev_stack/core/config/app_config.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/database_bootstrap.dart';
import 'package:dev_stack/core/security/app_http_overrides.dart';
import 'package:dev_stack/features/cron/data/sqlite_cron_store.dart';
import 'package:dev_stack/features/settings/data/sqlite_settings_store.dart';
import 'package:dev_stack/features/sites/data/sqlite_sites_store.dart';
import 'package:dev_stack/features/supervisor/data/sqlite_supervisor_store.dart';
import 'package:dev_stack/features/tunnels/data/sqlite_tunnels_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Production profile application, mirroring composition: read the persisted
/// settings and apply the base directory and insecure-SSL override.
void _applyStoredProfile(AppDatabase db) {
  final settings = SqliteSettingsStore(db).read();
  AppConfig.initialize(baseDir: settings.baseDir);
  AppHttpOverrides.install(allowInsecureSsl: settings.allowInsecureSsl);
}

void main() {
  late Directory support;
  late String previousBaseDir;
  late bool previousSsl;
  late HttpOverrides? previousOverrides;

  setUp(() {
    support = Directory.systemTemp.createTempSync('devstack-bootstrap-');
    previousBaseDir = AppConfig.baseDir;
    previousSsl = AppHttpOverrides.allowInsecureSsl;
    previousOverrides = HttpOverrides.current;
  });
  tearDown(() {
    AppConfig.initialize(baseDir: previousBaseDir);
    AppHttpOverrides.setAllowInsecureSsl(previousSsl);
    HttpOverrides.global = previousOverrides;
    support.deleteSync(recursive: true);
  });

  test(
    'fresh launches leave legacy files untouched and load only SQLite',
    () async {
      final fixtures = [
        for (final name in [
          'default.isar',
          'default.isar.lock',
          'default.isar.bak.fixture',
        ])
          File(p.join(support.path, name))..writeAsBytesSync([3, 1, 4]),
      ];
      final marker = File(p.join(support.path, 'old-custom', 'marker'));
      marker.parent.createSync();
      marker.writeAsStringSync('project file');
      final defaultDir = p.join(support.path, 'fresh');
      final customDir = p.join(support.path, 'new-custom');
      DatabaseBootstrap createSession() => DatabaseBootstrap(
        supportDirectory: () async => support,
        defaultBaseDir: defaultDir,
        initializeProfile: _applyStoredProfile,
      );
      final first = createSession();
      addTearDown(first.close);
      final db = await first.open();
      expect(AppConfig.baseDir, defaultDir);
      expect(AppHttpOverrides.allowInsecureSsl, isFalse);
      expect(SqliteTunnelsStore(db).listAutoStart(), isEmpty);
      expect(SqliteSitesStore(db).listAutoStartCli(), isEmpty);
      expect(SqliteSupervisorStore(db).listAutoStartEnabled(), isEmpty);
      expect(SqliteCronStore(db).list(), isEmpty);
      SqliteSettingsStore(db).patch(
        (row) => row
          ..baseDir = customDir
          ..allowInsecureSsl = true,
      );
      first.close();
      final second = createSession();
      addTearDown(second.close);
      await second.open();
      expect(AppConfig.baseDir, customDir);
      expect(AppHttpOverrides.allowInsecureSsl, isTrue);
      for (final file in fixtures) {
        expect(file.readAsBytesSync(), [3, 1, 4]);
      }
      expect(marker.readAsStringSync(), 'project file');
    },
  );

  test(
    'open is single-flight and can retry after a database failure',
    () async {
      final blocked = Directory(p.join(support.path, AppDatabase.filename))
        ..createSync();
      var calls = 0;
      final session = DatabaseBootstrap(
        defaultBaseDir: p.join(support.path, 'base'),
        supportDirectory: () async {
          calls++;
          return support;
        },
        initializeProfile: _applyStoredProfile,
      );
      addTearDown(session.close);
      final failed = session.open();
      expect(session.open(), same(failed));
      await expectLater(failed, throwsA(isA<DatabaseOpenException>()));
      expect(AppConfig.baseDir, previousBaseDir);
      expect(calls, 1);
      blocked.deleteSync();
      final retry = session.open();
      expect(session.open(), same(retry));
      expect(await session.open(), same(await retry));
      expect(calls, 2);
    },
  );

  test(
    'a profile-initialization failure closes the connection and retries',
    () async {
      var attempts = 0;
      var failProfile = true;
      AppDatabase? firstConnection;

      // The failing session must close the connection SQLite already opened,
      // so a retry opens a fresh one instead of leaking the failed handle.
      final failing = DatabaseBootstrap(
        supportDirectory: () async => support,
        defaultBaseDir: p.join(support.path, 'base'),
        initializeProfile: (db) {
          attempts++;
          firstConnection ??= db;
          if (failProfile) throw StateError('profile initialization failed');
          _applyStoredProfile(db);
        },
      );
      addTearDown(failing.close);
      await expectLater(failing.open(), throwsA(isA<StateError>()));
      expect(attempts, 1);
      expect(
        () => firstConnection!.connection.select('SELECT 1'),
        throwsA(anything),
      );

      // A second complete success is required before any consumer mounts.
      failProfile = false;
      final db = await failing.open();
      expect(attempts, 2);
      expect(AppConfig.baseDir, p.join(support.path, 'base'));
      expect(
        db.select('SELECT count(*) AS n FROM app_settings').single['n'],
        1,
      );
    },
  );

  test(
    'closing during async profile setup never publishes the connection',
    () async {
      final started = Completer<AppDatabase>();
      final ready = Completer<void>();
      final session = DatabaseBootstrap(
        supportDirectory: () async => support,
        defaultBaseDir: support.path,
        initializeProfile: (db) async {
          started.complete(db);
          await ready.future;
        },
      );
      final opening = session.open();
      final db = await started.future;
      session.close();
      ready.complete();
      await expectLater(opening, throwsStateError);
      expect(() => db.select('SELECT 1'), throwsA(anything));
    },
  );

  test('a closed session refuses to open', () async {
    final session = DatabaseBootstrap(
      supportDirectory: () async => support,
      defaultBaseDir: p.join(support.path, 'base'),
      initializeProfile: _applyStoredProfile,
    );
    session.close();
    await expectLater(
      session.open(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Database session is closed',
        ),
      ),
    );
  });
}
