import 'dart:io';

import 'package:dev_stack/app/providers/databases_bindings.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/databases/presentation/providers/databases_controller.dart';
import 'package:dev_stack/features/databases/domain/database_record.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/databases/data/sqlite_database_records_store.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    final tempDir = Directory.systemTemp.createTempSync('devstack_db_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
  });

  test(
    'addDatabase makes the new PostgreSQL role the database owner',
    () async {
      final supportDir = await Directory.systemTemp.createTemp('db_vault_');
      addTearDown(() => supportDir.delete(recursive: true));
      final messenger =
          TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      const pathProviderChannel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      messenger.setMockMethodCallHandler(pathProviderChannel, (call) async {
        expect(call.method, 'getApplicationSupportDirectory');
        return supportDir.path;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(pathProviderChannel, null),
      );

      // Capture the real provisioning commands without connecting to any DB.
      final cli = File('${supportDir.path}/psql')
        ..writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$@" >> "$0.calls"
''');
      final chmod = await Process.run('chmod', ['700', cli.path]);
      expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
      final container = ProviderContainer.test(
        overrides: [
          ...databasesOverrides(),
          appDatabaseProvider.overrideWithValue(db),
        ],
      );
      final subscription = container.listen(databasesProvider, (_, _) {});
      addTearDown(subscription.close);

      await container
          .read(databasesProvider.notifier)
          .addDatabase(
            app: AppModel(
              appId: 'postgresql',
              name: 'PostgreSQL',
              categories: ['database'],
              cliFilePath: cli.path,
            ),
            name: 'ProjectDb',
            user: 'ProjectOwner',
            password: 'test-password',
          );

      final sql = File('${cli.path}.calls')
          .readAsLinesSync()
          .where((line) => line.startsWith('CREATE '));
      expect(sql, [
        'CREATE DATABASE "ProjectDb";',
        'CREATE USER "ProjectOwner" WITH PASSWORD \'test-password\'; '
            'ALTER DATABASE "ProjectDb" OWNER TO "ProjectOwner";',
      ]);
      expect(
        SqliteDatabaseRecordsStore(db)
            .listByEngine('postgresql')
            .single
            .username,
        'ProjectOwner',
      );
    },
    skip: !Platform.isLinux ? 'Requires Linux' : false,
  );

  group('DatabaseRecord auto-increment persistence', () {
    test('creating multiple database records with autoIncrement assigns unique IDs', () {
      final rec1 = DatabaseRecord()
        ..name = 'db1'
        ..username = 'root'
        ..password = ''
        ..engineAppId = 'mysql'
        ..createdAt = DateTime.now();

      final rec2 = DatabaseRecord()
        ..name = 'db2'
        ..username = 'root'
        ..password = ''
        ..engineAppId = 'mysql'
        ..createdAt = DateTime.now();

      SqliteDatabaseRecordsStore(db).insert(rec1);
      SqliteDatabaseRecordsStore(db).insert(rec2);

      final all = SqliteDatabaseRecordsStore(db).listByEngine('mysql');
      expect(all.length, equals(2));
      expect(all.map((d) => d.name).toSet(), containsAll(['db1', 'db2']));
      expect(all.map((d) => d.id).toSet().length, equals(2));
    });
  });
}
