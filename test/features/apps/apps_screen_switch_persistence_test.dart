import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/data/sqlite_installed_apps_store.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late AppDatabase db;
  late AppsRepository repository;

  setUp(() {
    final tempDir = Directory.systemTemp.createTempSync(
      'devstack_screen_switch_test_',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));

    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    repository = AppsRepository(db);
  });

  ProviderContainer createContainer() => ProviderContainer.test(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      ...appsOverrides(logInfo: (_) {}),
      appsRepositoryProvider.overrideWith((ref) async => repository),
    ],
  );

  test(
    'installed apps persist across refresh and repeated silent refreshes',
    () async {
      // 1. Pre-populate repository with 2 installed apps
      final app1 = AppModel(
        appId: 'nginx',
        name: 'Nginx',
        description: 'Web server',
        categories: const ['webserver'],
        versions: const ['1.24.0'],
        isInstalled: true,
        status: 'installed',
        installedVersion: '1.24.0',
        location: 'C:\\test\\nginx',
        installedAt: DateTime.now(),
      );
      final app2 = AppModel(
        appId: 'php82',
        name: 'PHP 8.2',
        description: 'PHP interpreter',
        categories: const ['runtime'],
        groupName: 'php',
        versions: const ['8.2.0'],
        isInstalled: true,
        status: 'installed',
        installedVersion: '8.2.0',
        location: 'C:\\test\\php82',
        installedAt: DateTime.now(),
      );

      await repository.save(app1);
      await repository.save(app2);

      // Verify SQLite has both records with distinct IDs
      final installedApps = SqliteInstalledAppsStore(db).list();
      expect(installedApps.length, equals(2));
      expect(
        installedApps.map((a) => a.appId).toSet(),
        equals({'nginx', 'php82'}),
      );

      final container = createContainer();
      addTearDown(container.dispose);

      // 2. Simulate screen switch: first visit. The silent refresh is offline
      // here (the fixture feed cannot reach the network), which must not drop
      // the installed list.
      final controller = container.read(appCatalogControllerProvider);
      await controller.autoUpdateCatalog();

      // 3. Simulate second screen switch (user navigates away and back).
      await controller.autoUpdateCatalog();

      // Verify that the database still retains both installed apps
      final installedAppsAfter = SqliteInstalledAppsStore(db).list();
      expect(installedAppsAfter.length, equals(2));
      expect(
        installedAppsAfter.map((a) => a.appId).toSet(),
        equals({'nginx', 'php82'}),
      );
    },
  );
}
