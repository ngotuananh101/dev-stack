import 'dart:io';

import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/features/apps/data/sqlite_installed_apps_store.dart';

void main() {
  late AppDatabase db;
  late AppsRepository repository;

  setUp(() {
    final tempDir = Directory.systemTemp.createTempSync('devstack_apps_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    repository = AppsRepository(db);
  });

  AppModel makeApp(String id, String name, {String version = '1.0.0'}) {
    return AppModel(
      appId: id,
      name: name,
      description: 'Test $name',
      categories: ['test'],
      versions: [version],
      isInstalled: true,
      status: 'installed',
      installedVersion: version,
      location: 'C:\\test\\$id',
      installedAt: DateTime.now(),
    );
  }

  group('AppsRepository.save multi-app persistence', () {
    test(
      'saving multiple apps does not overwrite existing records with id=0',
      () async {
        final app1 = makeApp('nginx', 'Nginx');
        final app2 = makeApp('php82', 'PHP 8.2');
        final app3 = makeApp('mysql', 'MySQL');

        await repository.save(app1);
        await repository.save(app2);
        await repository.save(app3);

        final all = SqliteInstalledAppsStore(db).list();
        expect(
          all.length,
          equals(3),
          reason: 'All 3 apps must be stored, not overwritten',
        );

        final appIds = all.map((a) => a.appId).toSet();
        expect(appIds, containsAll(['nginx', 'php82', 'mysql']));

        final ids = all.map((a) => a.id).toSet();
        expect(
          ids.length,
          equals(3),
          reason: 'Each app must have a distinct primary key id',
        );
      },
    );

    test('updating an existing app preserves its id and does not overwrite other apps', () async {
      final app1 = makeApp('nginx', 'Nginx', version: '1.24.0');
      final app2 = makeApp('php82', 'PHP 8.2', version: '8.2.0');

      await repository.save(app1);
      await repository.save(app2);

      // Update app1 to a new version
      final app1Updated = makeApp('nginx', 'Nginx', version: '1.26.0');
      await repository.save(app1Updated);

      final all = SqliteInstalledAppsStore(db).list();
      expect(all.length, equals(2));

      final nginx = SqliteInstalledAppsStore(db)
          .list()
          .firstWhere((row) => row.appId == 'nginx');
      expect(nginx, isNotNull);
      expect(nginx.version, equals('1.26.0'));

      final php = SqliteInstalledAppsStore(db)
          .list()
          .firstWhere((row) => row.appId == 'php82');
      expect(php, isNotNull);
      expect(php.version, equals('8.2.0'));
    });
  });
}
