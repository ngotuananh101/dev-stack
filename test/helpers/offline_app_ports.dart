import 'package:dev_stack/app/providers/apps_bindings.dart';
import 'package:dev_stack/core/services/log_service.dart';
import 'package:dev_stack/core/database/app_database.dart';
import 'package:dev_stack/core/database/app_database_provider.dart';
import 'package:dev_stack/features/apps/data/app_installer_service.dart';
import 'package:dev_stack/features/apps/data/app_launcher.dart';
import 'package:dev_stack/features/apps/data/app_service_manager.dart';
import 'package:dev_stack/features/apps/data/apps_provider.dart';
import 'package:dev_stack/features/apps/data/apps_repository.dart';
import 'package:dev_stack/features/apps/domain/app_effects.dart';
import 'package:dev_stack/features/apps/domain/app_model.dart';
import 'package:flutter_riverpod/misc.dart' show Override;


/// An offline catalog feed: records the attempt and fails like a dead network.
///
/// Widget fixtures use this instead of the real download adapter, so a layout
/// test never opens a socket even when the Marketplace post-frame refresh runs.
class RecordingOfflineCatalogFeed implements AppCatalogFeed {
  RecordingOfflineCatalogFeed({this.requestedUrls});

  /// Shared across a fixture when the test wants to count attempts.
  final List<String>? requestedUrls;

  @override
  Future<void> update(String url) async {
    requestedUrls?.add(url);
    throw const OfflineCatalogException();
  }
}

/// The stand-in network failure; its message is never shown to the user.
class OfflineCatalogException implements Exception {
  const OfflineCatalogException();

  @override
  String toString() => 'offline catalog';
}

/// A repository with a fixed list that never downloads.
class StaticAppsRepository implements AppsRepository {
  StaticAppsRepository(this.apps);

  final List<AppModel> apps;

  @override
  Future<List<AppModel>> getAll() async => apps;

  @override
  Future<void> updateAppListFromUrl(String url) async {
    throw const OfflineCatalogException();
  }

  @override
  Future<void> save(AppModel app) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A service manager that records nothing and starts no process.
class StaticAppServiceManager extends AppServiceManager {
  StaticAppServiceManager() : super(LogService());

  @override
  void syncAppState(AppModel app) {}

  @override
  bool isRunning(String appId) => false;

  @override
  Future<void> start(AppModel app, {void Function()? onStatusChange}) async {}
}

/// An installer that never touches a package, download or file.
class StaticAppInstaller implements AppInstallerService {
  const StaticAppInstaller();

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    Function(String)? onLog,
  }) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The apps composition plus offline stand-ins for the ports a page touches.
///
/// Layout fixtures mount real pages, including Marketplace, whose post-frame
/// callback requests the silent catalog refresh. Binding a fake offline feed
/// keeps that request from reaching the network, and the other ports keep the
/// page away from a real process, package or launcher. `catalogUrl` and the
/// feed can be inspected or swapped by the caller.
List<Override> offlineAppsOverrides({
  required AppDatabase db,
  required List<AppModel> apps,
  RecordingOfflineCatalogFeed? feed,
  String? catalogUrl,
  void Function(String executable)? onOpen,
}) => [
  appDatabaseProvider.overrideWithValue(db),
  ...appsOverrides(
    feed: feed ?? RecordingOfflineCatalogFeed(),
    catalogUrl: catalogUrl,
    logInfo: (_) {},
  ),
  appsRepositoryProvider.overrideWith(
    (ref) async => StaticAppsRepository(apps),
  ),
  appServiceManagerProvider.overrideWithValue(StaticAppServiceManager()),
  appInstallerServiceProvider.overrideWithValue(
    const StaticAppInstaller(),
  ),
  appLauncherProvider.overrideWithValue(
    AppLauncher(
      isLinux: true,
      startDetached: (executable, _, _) async => onOpen?.call(executable),
      runWindows: (executable, _) async => onOpen?.call(executable),
    ),
  ),
];
