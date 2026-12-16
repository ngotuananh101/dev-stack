import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_controller.dart';
import 'package:dev_stack/features/apps/presentation/providers/apps_dependencies.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Serves a fixed list and records catalog downloads; nothing is persisted.
class _RecordingRepository implements AppsRepository {
  _RecordingRepository(this.apps);

  List<AppModel> apps;
  final List<String> updatedUrls = [];

  @override
  Future<List<AppModel>> getAll() async => apps;

  @override
  Future<void> updateAppListFromUrl(String url) async {
    updatedUrls.add(url);
  }

  @override
  Future<void> save(AppModel app) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records the ordered calls the root Apps owner makes on first build.
final class _RecordingServices extends AppServiceManager {
  _RecordingServices(this.events) : super(LogService());

  final List<String> events;

  @override
  void syncAppState(AppModel app) {
    events.add('sync:${app.appId}');
  }

  @override
  bool isRunning(String appId) => false;

  @override
  Future<void> start(AppModel app, {VoidCallback? onStatusChange}) async {
    events.add('start:${app.appId}');
  }
}

/// Never schedules a real process or reads a package.
final class _NoopInstaller implements AppInstallerService {
  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    Function(String)? onLog,
  }) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

AppModel _serviceApp({
  required String appId,
  bool installed = true,
  bool autoStart = true,
}) {
  final app = AppModel(
    appId: appId,
    name: appId,
    categories: const ['webserver'],
    isInstalled: installed,
    status: installed ? 'installed' : null,
  );
  app.autoStartService = autoStart;
  return app;
}

void main() {
  late AppDatabase db;
  late _RecordingRepository repository;
  late List<String> events;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase.openInMemory(defaultBaseDir: '/fixture');
    addTearDown(db.close);
    events = [];
    repository = _RecordingRepository([
      _serviceApp(appId: 'nginx'),
      _serviceApp(appId: 'apache', autoStart: false),
      _serviceApp(appId: 'caddy', installed: false),
    ]);
    container = ProviderContainer.test(
      retry: (retryCount, error) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ...appsOverrides(logInfo: (_) {}),
        appsRepositoryProvider.overrideWith((ref) async => repository),
        appServiceManagerProvider.overrideWithValue(_RecordingServices(events)),
        appInstallerServiceProvider.overrideWithValue(_NoopInstaller()),
      ],
    );
    addTearDown(container.dispose);
  });

  test(
    'first load syncs every app, then starts only auto-start services',
    () async {
      final list = await container.read(appsProvider.future);

      expect(list.map((app) => app.appId), ['nginx', 'apache', 'caddy']);
      expect(events, ['sync:nginx', 'sync:apache', 'sync:caddy']);

      // The startup pass is detached: it runs after the list is published.
      await Future<void>.delayed(Duration.zero);
      expect(events, [
        'sync:nginx',
        'sync:apache',
        'sync:caddy',
        'start:nginx',
      ]);
    },
  );

  test('observing the projection adds no load, sync or startup pass', () async {
    await container.read(appsProvider.future);
    final list = container.read(appsListProvider).requireValue;
    await Future<void>.delayed(Duration.zero);
    final firstPass = List<String>.from(events);

    // The Marketplace page keeps watching the projection while mounted.
    final subscription = container.listen(appsListProvider, (_, _) {});
    addTearDown(subscription.close);
    await container.read(appsProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(list.length, 3);
    expect(events, firstPass);
    expect(events.where((event) => event == 'start:nginx').length, 1);
  });

  test('the projection is the one keep-alive owner list', () async {
    final ownerState = await container.read(appsProvider.future);
    final projected = container.read(appsListProvider).requireValue;

    expect(identical(projected, ownerState), isTrue);
    // One identity per owner; reading twice does not recreate the notifier.
    expect(
      identical(
        container.read(appsProvider.notifier),
        container.read(appsProvider.notifier),
      ),
      isTrue,
    );
    // Let the detached startup pass finish before the container tears down.
    await Future<void>.delayed(Duration.zero);
  });

  test(
    'a silent startup refresh downloads once without a second startup pass',
    () async {
      await container.read(appsProvider.future);
      await Future<void>.delayed(Duration.zero);
      final beforeRefresh = List<String>.from(events);
      expect(beforeRefresh, contains('start:nginx'));

      // The real controller and composition adapter over the one owner; only
      // the repository below it is a fake.
      final controller = container.read(appCatalogControllerProvider);
      await controller.autoUpdateCatalog();
      await Future<void>.delayed(Duration.zero);

      // refresh() re-reads the list through the owner's own `refresh()`,
      // which syncs but never re-runs build()'s detached startup pass.
      expect(repository.updatedUrls, [Apps.catalogUrlFor(isLinux: true)]);
      expect(events.take(3), ['sync:nginx', 'sync:apache', 'sync:caddy']);
      expect(
        events.where((event) => event == 'start:nginx').length,
        1,
        reason: 'the startup pass must not repeat on a silent refresh',
      );
      expect(events.skip(beforeRefresh.length), isNot(contains('start:nginx')));
    },
  );

  test('a remount of the projection requests no second refresh', () async {
    final controller = container.read(appCatalogControllerProvider);

    await container.read(appsProvider.future);
    final firstMount = container.listen(appsListProvider, (_, _) {});
    await controller.autoUpdateCatalog();
    firstMount.close();

    // Marketplace remounts: the post-frame callback requests it again.
    final remount = container.listen(appsListProvider, (_, _) {});
    addTearDown(remount.close);
    await controller.autoUpdateCatalog();

    expect(repository.updatedUrls.length, 1);
  });

  test('remounting the page after invalidation keeps the guard', () async {
    final controller = container.read(appCatalogControllerProvider);
    await container.read(appsProvider.future);
    await controller.autoUpdateCatalog();
    expect(repository.updatedUrls.length, 1);

    // Invalidation rebuilds the provider but keeps the same keep-alive
    // notifier instance, exactly like the old per-instance guard. The silent
    // refresh therefore stays suppressed on the next Marketplace mount, and
    // the controller keeps addressing the live owner through the adapter.
    final publication = container.read(appCatalogPublicationProvider);
    final before = publication.ownerIdentity;
    container.invalidate(appsProvider);
    await publication.awaitInitial();
    final after = container.read(appCatalogPublicationProvider).ownerIdentity;
    expect(identical(before, after), isTrue);

    final remount = container.listen(appsListProvider, (_, _) {});
    addTearDown(remount.close);
    await controller.autoUpdateCatalog();

    expect(repository.updatedUrls.length, 1);
  });
}
