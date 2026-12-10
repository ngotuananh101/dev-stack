import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/data/sqlite_installed_apps_store.dart';
import 'package:dev_stack/features/apps/domain/installed_app.dart';
import 'package:dev_stack/features/databases/data/sqlite_database_records_store.dart';
import 'package:dev_stack/features/databases/domain/database_record.dart';
import 'package:dev_stack/features/settings/data/sqlite_settings_store.dart';
import 'package:dev_stack/features/sites/data/sqlite_sites_store.dart';
import 'package:dev_stack/features/sites/domain/site_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.openInMemory(defaultBaseDir: '/default'));
  tearDown(() => db.close());

  test('settings patches compose without overwriting other fields', () {
    final store = SqliteSettingsStore(db);
    store.patch((row) => row..allowInsecureSsl = true);
    store.patch((row) => row..ngrokDefaultToken = 'fixture-token');
    expect(store.read().allowInsecureSsl, isTrue);
    expect(store.read().ngrokDefaultToken, 'fixture-token');
    expect(store.read().baseDir, '/default');
  });

  test(
    'installed app upserts preserve identity and set defaults within a group',
    () {
      final store = SqliteInstalledAppsStore(db);
      InstalledApp app(String id, String group) => InstalledApp(
        appId: id,
        appName: id,
        location: '/old',
        status: 'stopped',
        groupName: group,
        isDefault: true,
        installedAt: DateTime.utc(2026, 12, 10, 1, 2, 3, 4, 5),
      );
      final first = store.save(app('php8', 'PHP'));
      final second = store.save(app('php9', 'PHP'));
      store.save(app('redis', 'Redis'));
      expect(first.id, isNot(second.id));
      expect(store.save(app('php8', 'PHP')).id, first.id);
      store.setDefaultPhp('php9');
      expect(store.list().where((a) => a.isDefault).map((a) => a.appId), [
        'php9',
        'redis',
      ]);
      expect(
        store.list().first.installedAt!.toUtc(),
        first.installedAt!.toUtc(),
      );
    },
  );

  test(
    'site inserts bind text and roll back the whole batch on a duplicate',
    () {
      final store = SqliteSitesStore(db);
      final saved = store.insert(
        SiteModel(domain: "o'café.test", rootDir: '/one'),
      );
      expect(store.get(saved.id)?.domain, "o'café.test");
      expect(
        () => store.insertAll([
          SiteModel(domain: 'two.test', rootDir: '/two'),
          SiteModel(domain: saved.domain, rootDir: '/duplicate'),
        ]),
        throwsException,
      );
      final newer = store.insert(
        SiteModel(
          domain: 'new.test',
          rootDir: '/new',
          createdAt: DateTime(2026),
        ),
      );
      expect(store.list().map((site) => site.id), [newer.id, saved.id]);
    },
  );

  test(
    'database name stays unique across engines and errors redact passwords',
    () {
      final store = SqliteDatabaseRecordsStore(db);
      DatabaseRecord record(String engine) => DatabaseRecord()
        ..name = 'demo'
        ..engineAppId = engine
        ..username = 'user'
        ..password = 'sensitive-ciphertext'
        ..createdAt = DateTime(2026);
      final saved = store.insert(record('postgresql'));
      expect(store.listByEngine('mysql'), isEmpty);
      expect(
        () => store.insert(record('mysql')),
        throwsA(
          predicate<Object>(
            (error) => !error.toString().contains('sensitive-ciphertext'),
          ),
        ),
      );
      final detached = store.listByEngine('postgresql').single
        ..password = 'for display';
      expect(detached.id, saved.id);
      expect(
        store.listByEngine('postgresql').single.password,
        'sensitive-ciphertext',
      );
    },
  );

  test('path rewrites in both tables share the same rollback boundary', () {
    final apps = SqliteInstalledAppsStore(db);
    final sites = SqliteSitesStore(db);
    apps.save(
      InstalledApp(
        appId: 'a',
        appName: 'A',
        location: '/old/a',
        status: 'stopped',
        cliFilePath: '/older/a',
      ),
    );
    sites.insert(SiteModel(domain: 'one.test', rootDir: '/old/site'));
    String rewrite(String path) =>
        path.startsWith('/old/') ? '/new/${path.substring(5)}' : path;
    expect(
      () => db.write<void>(() {
        apps.rewritePaths(rewrite);
        sites.rewritePaths((_) => throw StateError('Abort'));
      }),
      throwsStateError,
    );
    expect(apps.list().single.location, '/old/a');
    db.write(() {
      apps.rewritePaths(rewrite);
      sites.rewritePaths(rewrite);
    });
    expect(apps.list().single.location, '/new/a');
    expect(apps.list().single.cliFilePath, '/older/a');
    expect(sites.list().single.rootDir, '/new/site');
  });
}
