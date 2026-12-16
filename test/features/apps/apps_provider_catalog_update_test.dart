import 'dart:io';

import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/apps/data/app_launcher.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:dev_stack/shared/providers/error_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _catalogUrl = 'https://example.test/catalog.json';

class _CatalogRepository implements AppsRepository {
  List<AppModel> apps;
  List<AppModel>? downloadedApps;
  Object? downloadError;
  Object? loadError;

  _CatalogRepository(this.apps);

  @override
  Future<List<AppModel>> getAll() async {
    if (loadError != null) throw loadError!;
    return apps;
  }

  @override
  Future<void> updateAppListFromUrl(String url) async {
    if (url != _catalogUrl) throw StateError('Unexpected catalog URL: $url');
    if (downloadError != null) throw downloadError!;
    if (downloadedApps != null) apps = downloadedApps!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services extends AppServiceManager {
  _Services() : super(LogService());

  @override
  void syncAppState(AppModel app) {}
}

/// Keeps the acceptance rules in one place: the real controller over the real
/// composition adapter, with only the repository and service manager faked.
ProviderContainer _container(_CatalogRepository repository) =>
    ProviderContainer.test(
      retry: (retryCount, error) => null,
      overrides: [
        ...appsOverrides(catalogUrl: _catalogUrl, logInfo: (_) {}),
        appsRepositoryProvider.overrideWith((ref) async => repository),
        appServiceManagerProvider.overrideWithValue(_Services()),
      ],
    );

void main() {
  late _CatalogRepository repository;
  late ProviderContainer container;

  setUp(() {
    repository = _CatalogRepository([
      AppModel(appId: 'nginx', name: 'Nginx', categories: const ['webserver']),
    ]);
    container = _container(repository);
    addTearDown(container.dispose);
  });

  test(
    'failed catalog download rethrows and preserves the current apps',
    () async {
      final previous = await container.read(appsProvider.future);
      const failure = FormatException('Missing catalog name');
      repository.downloadError = failure;

      await expectLater(
        container.read(appCatalogControllerProvider).updateCatalog(),
        throwsA(same(failure)),
      );

      final state = container.read(appsProvider);
      expect(state, isA<AsyncData<List<AppModel>>>());
      expect(state.requireValue, same(previous));
      expect(state.requireValue.single.name, 'Nginx');
    },
  );

  test('failed reload rethrows and preserves the current apps', () async {
    final previous = await container.read(appsProvider.future);
    const failure = FormatException('Invalid cached catalog');
    repository.loadError = failure;

    await expectLater(
      container.read(appCatalogControllerProvider).updateCatalog(),
      throwsA(same(failure)),
    );

    expect(container.read(appsProvider), isA<AsyncData<List<AppModel>>>());
    expect(container.read(appsProvider).requireValue, same(previous));
  });

  test('successful catalog update replaces the app list', () async {
    await container.read(appsProvider.future);
    repository.downloadedApps = [
      AppModel(appId: 'redis', name: 'Redis', categories: const ['database']),
    ];

    await container.read(appCatalogControllerProvider).updateCatalog();

    final state = container.read(appsProvider);
    expect(state, isA<AsyncData<List<AppModel>>>());
    expect(state.requireValue.single.appId, 'redis');
    expect(state.requireValue.single.name, 'Redis');
  });

  test(
    'update failure without a previous list retains an error state',
    () async {
      repository.loadError = const FormatException(
        'Initial catalog is invalid',
      );
      await expectLater(
        container.read(appsProvider.future),
        throwsFormatException,
      );
      const failure = FormatException('Downloaded catalog is invalid');
      repository.downloadError = failure;

      await expectLater(
        container.read(appCatalogControllerProvider).updateCatalog(),
        throwsA(same(failure)),
      );

      expect(container.read(appsProvider), isA<AsyncError<List<AppModel>>>());
      expect(container.read(appsProvider).error, same(failure));
    },
  );

  test(
    'opening Compass routes process failures to the app error state',
    () async {
      final root = Directory.systemTemp.createTempSync('compass_open_');
      addTearDown(() => root.deleteSync(recursive: true));
      final executable = File(p.join(root.path, 'MongoDB Compass'))
        ..createSync();
      final app = AppModel(
        appId: 'mongodb-compass',
        name: 'MongoDB Compass',
        categories: const ['tool'],
        isInstalled: true,
        execFilePath: executable.path,
      );
      repository.apps = [app];
      final attempts = <String>[];
      final openContainer = ProviderContainer.test(
        overrides: [
          ...appsOverrides(catalogUrl: _catalogUrl, logInfo: (_) {}),
          appsRepositoryProvider.overrideWith((ref) async => repository),
          appServiceManagerProvider.overrideWithValue(_Services()),
          appLauncherProvider.overrideWithValue(
            AppLauncher(
              isLinux: true,
              startDetached: (path, _, _) async {
                attempts.add(path);
                throw ProcessException(path, [], 'permission denied');
              },
            ),
          ),
        ],
      );
      addTearDown(openContainer.dispose);
      final installed = (await openContainer.read(appsProvider.future)).single;
      await openContainer
          .read(appCatalogControllerProvider)
          .openApp(installed);

      expect(attempts, [executable.absolute.path]);
      expect(
        openContainer.read(appErrorProvider),
        allOf(
          startsWith('Failed to open MongoDB Compass:'),
          contains('permission denied'),
        ),
      );
    },
  );

  test('a valid update recovers from an initial catalog error', () async {
    repository.loadError = const FormatException('Initial catalog is invalid');
    await expectLater(
      container.read(appsProvider.future),
      throwsFormatException,
    );
    repository.loadError = null;
    repository.downloadedApps = [
      AppModel(appId: 'redis', name: 'Redis', categories: const ['database']),
    ];

    await container.read(appCatalogControllerProvider).updateCatalog();

    expect(container.read(appsProvider).requireValue.single.name, 'Redis');
  });

  test('the silent startup refresh uses the same owner list', () async {
    final previous = await container.read(appsProvider.future);
    repository.downloadedApps = [
      AppModel(appId: 'redis', name: 'Redis', categories: const ['database']),
    ];

    final controller = container.read(appCatalogControllerProvider);
    await controller.autoUpdateCatalog();
    await controller.autoUpdateCatalog();

    // One download per owner, and the fresh list lands on the one owner.
    expect(container.read(appsProvider).requireValue.single.name, 'Redis');
    expect(previous.single.name, 'Nginx');
  });
}
