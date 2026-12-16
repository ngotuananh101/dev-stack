import 'dart:io';

import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/security/local_secret_vault.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/databases/application/database_workflow.dart';
import 'package:dev_stack/features/databases/data/database_engine_cli.dart';
import 'package:dev_stack/features/databases/data/database_records_adapter.dart';
import 'package:dev_stack/features/databases/data/sqlite_database_records_store.dart';
import 'package:dev_stack/features/databases/domain/database_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DatabaseRecordsAdapter records;
  late SqliteDatabaseRecordsStore store;
  final now = DateTime.utc(2026, 12, 15);
  final paths = <String>[];
  final calls = <List<String>>[];
  late DatabaseWorkflow workflow;
  late ProcessResult Function(List<String>) reply;
  ProcessResult ok([String output = '']) => ProcessResult(1, 0, output, '');
  ProcessResult failure() => ProcessResult(1, 1, '', '');
  AppModel app(String id) => AppModel(
    appId: id,
    name: id,
    categories: ['database'],
    cliFilePath: '/fixture/cli',
  );
  Future<DatabaseRecord> seed() async {
    await records.insert(
      DatabaseRecord()
        ..engineAppId = 'mysql'
        ..name = 'shop'
        ..username = 'owner'
        ..password = 'old'
        ..createdAt = now,
    );
    return (await records.list('mysql')).single;
  }

  setUp(() {
    paths.clear();
    calls.clear();
    final db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    store = SqliteDatabaseRecordsStore(db);
    records = DatabaseRecordsAdapter(
      store,
      () async => LocalSecretVault.withKey('fixture'),
    );
    reply = (_) => ok();
    workflow = DatabaseWorkflow(
      records,
      DatabaseEngineCli(
        exists: (_) => true,
        postgresPassword: (_, _) async => 'fixture',
        run: (exe, args, {environment}) async {
          paths.add(exe);
          calls.add(args);
          return reply(args);
        },
      ),
      () => now,
    );
  });
  test('a record for another engine cannot be deleted or edited', () async {
    final row = await seed();
    final other = app('postgresql');
    await expectLater(workflow.deleteDatabase(other, row), throwsStateError);
    await expectLater(
      workflow.updateDatabase(
        app: other,
        record: row,
        newUser: 'renamed',
        newPassword: '',
      ),
      throwsStateError,
    );
    expect(calls, isEmpty);
    expect(records.names('mysql'), {'shop'});
  });
  test(
    'rename and password update use the same CLI despite an Apps refresh',
    () async {
      final engine = app('mysql');
      final row = await seed();
      reply = (_) {
        engine.cliFilePath = '/replacement/cli';
        return ok();
      };
      await workflow.updateDatabase(
        app: engine,
        record: row,
        newUser: 'renamed',
        newPassword: 'new',
      );
      expect(paths, ['/fixture/cli', '/fixture/cli']);
    },
  );
  test(
    'rename commits with old password before the password command fails',
    () async {
      final row = await seed();
      final events = <String>[];
      reply = (args) {
        if (args.last.startsWith('RENAME USER')) {
          events.add('rename');
          return ok();
        }
        events.add('persist:${store.listByEngine('mysql').single.username}');
        if (args.last.startsWith('ALTER USER')) events.add('password');
        return failure();
      };
      await expectLater(
        workflow.updateDatabase(
          app: app('mysql'),
          record: row,
          newUser: 'renamed',
          newPassword: 'new',
        ),
        throwsException,
      );
      expect(events, ['rename', 'persist:renamed', 'password']);
      expect((await records.list('mysql')).single.password, 'old');
    },
  );
  test(
    'failed drop with empty stderr keeps metadata and stops cleanup',
    () async {
      final row = await seed();
      reply = (_) => failure();
      await expectLater(
        workflow.deleteDatabase(app('mysql'), row),
        throwsException,
      );
      expect(calls, hasLength(1));
      expect(records.names('mysql'), {'shop'});
    },
  );
  test(
    'note-only edit never writes the displayed password to the server',
    () async {
      final row = await seed();
      await workflow.updateDatabase(
        app: app('mysql'),
        record: row,
        newUser: row.username,
        newPassword: row.password,
        newNote: 'updated',
      );
      expect(calls, isEmpty);
      final stored = (await records.list('mysql')).single;
      expect(stored.note, 'updated');
      expect(stored.password, 'old');
    },
  );
  for (final grants in [
    '',
    'GRANT USAGE ON *.* TO owner',
    'GRANT ALL ON `shop`.* TO owner',
  ]) {
    test(
      'user cleanup requires positive exclusive grant evidence: "$grants"',
      () async {
        final row = await seed();
        reply = (_) => ok(grants);
        await workflow.deleteDatabase(app('mysql'), row);
        expect(calls[1].last, startsWith('SHOW GRANTS'));
        expect(calls.length, grants.contains('`shop`') ? 3 : 2);
        if (calls.length == 3) expect(calls.last.last, startsWith('DROP USER'));
      },
    );
  }
  test('shared user survives dropping one database', () async {
    final row = await seed();
    reply = (_) => ok(
      'GRANT ALL ON `shop`.* TO owner\nGRANT ALL ON `shop_archive`.* TO owner',
    );
    await workflow.deleteDatabase(app('mysql'), row);
    expect(calls, hasLength(2));
    expect(calls.last.last, startsWith('SHOW GRANTS'));
    expect(records.names('mysql'), isEmpty);
  });
  for (final id in ['mysql', 'postgresql']) {
    test(
      '$id grant or ownership failure attempts rollback without inserting',
      () async {
        reply = (_) => calls.length == 1 ? ok() : failure();
        await expectLater(
          workflow.addDatabase(
            app: app(id),
            name: 'shop',
            user: 'owner',
            password: 'fixture',
          ),
          throwsException,
        );
        expect(calls, hasLength(3));
        expect(
          calls[1].last,
          contains(id == 'mysql' ? 'GRANT ALL' : 'OWNER TO "owner"'),
        );
        expect(calls.last.last, startsWith('DROP DATABASE IF EXISTS'));
        expect(records.names(id), isEmpty);
      },
    );
  }
  for (final id in ['mysql', 'mariadb']) {
    test(
      '$id discovery deduplicates records and filters system schemas',
      () async {
        reply = (_) => ok('Database\nmysql\nsys\nshop\nshop\n');
        await workflow.syncDatabases(app(id));
        await workflow.syncDatabases(app(id));
        final row = (await records.list(id)).single;
        expect(row.name, 'shop');
        expect(row.createdAt.toUtc(), now);
      },
    );
  }
  test('Mongo discovery preserves its offline defaults', () async {
    await workflow.syncDatabases(app('mongodb'));
    expect(records.names('mongodb'), {'admin', 'config', 'local'});
    expect(calls, isEmpty);
  });
  test(
    'Redis discovery includes all 16 indices and rejects an invalid flush',
    () async {
      await workflow.syncDatabases(app('redis'));
      final rows = await records.list('redis');
      expect(rows, hasLength(16));
      expect(rows.last.name, 'db15');
      await expectLater(
        workflow.deleteDatabase(app('redis'), rows.last..name = 'db16'),
        throwsException,
      );
      expect(calls.single, ['INFO', 'keyspace']);
      expect(records.names('redis'), hasLength(16));
    },
  );
}
