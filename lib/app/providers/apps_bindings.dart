import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../../core/config/app_config.dart';
import '../../core/services/log_service.dart';
import '../../core/services/path_service.dart';
import '../../core/services/pyenv_build_deps.dart';
import '../../features/apps/application/app_installation_workflow.dart';
import '../../features/apps/application/app_runtime_workflow.dart';
import '../../features/apps/application/pyenv_workflow.dart';
import '../../features/apps/application/rust_workflow.dart';
import '../../features/apps/data/rust_host.dart';
import '../../features/apps/data/rust_runtime.dart';
import '../../features/apps/data/app_editor_files_adapter.dart';
import '../../features/apps/data/app_installation_bindings.dart';
import '../../features/apps/data/app_installer_service.dart';
import '../../features/apps/data/app_launcher.dart';
import '../../features/apps/data/app_php_extensions_adapter.dart';
import '../../features/apps/data/app_runtime_bindings.dart';
import '../../features/apps/data/app_service_manager.dart';
import '../../features/apps/data/apps_catalog_feed.dart';
import '../../features/apps/data/apps_provider.dart';
import '../../features/apps/data/node_version_metadata.dart';
import '../../features/apps/data/pyenv_adapter.dart';
import '../../features/apps/domain/app_editor_files.dart';
import '../../features/apps/domain/app_effects.dart';
import '../../features/apps/domain/app_model.dart';
import '../../features/apps/domain/app_php_extensions.dart';
import '../../features/apps/domain/pyenv.dart';
import '../../features/settings/data/settings_provider.dart';
import '../../features/apps/presentation/providers/apps_controller.dart';
import '../../features/apps/presentation/providers/apps_dependencies.dart';
import 'ssl_bindings.dart';

final pathServiceProvider = Provider<PathService>(
  (ref) => PathService(ref.read(logServiceProvider)),
  name: 'pathServiceProvider',
);

final appInstallerLanAccessProvider = Provider<Future<bool> Function()>((ref) {
  throw StateError(
    'appInstallerLanAccessProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

final appInstallerServiceProvider = Provider<AppInstallerService>((ref) {
  return AppInstallerService(
    ref.read(logServiceProvider),
    readPathService: () => ref.read(pathServiceProvider),
    readSslService: () => ref.read(sslServiceProvider),
    // Read at config time so initial construction cannot re-enter Apps and
    // later rewrites pick up the current owner snapshot.
    readApps: () => ref.read(appsProvider).value,
    allowLanAccess: ref.watch(appInstallerLanAccessProvider),
  );
}, name: 'appInstallerServiceProvider');

/// Binds the Apps dependency slots to the existing infrastructure.
///
/// The catalog feed writes through the one root repository, the publication
/// adapter drives the one keep-alive [Apps] owner, and the version catalog reads
/// the same owner's future. Composition resolves the owner per call, so an
/// invalidation from the runtime settings modal never leaves a stale notifier
/// behind. Mounting these overrides creates no catalog fetch of its own; only
/// the Marketplace page's silent refresh or a manual update reads the feed.
///
/// The silent-refresh log lines are written through [logInfo], which defaults
/// to the app logger exactly as the old catalog method did. Tests may pass fake
/// [feed], [publication], [catalogUrl], [versionCatalog], [versionMetadata] and
/// [logInfo] to script outcomes without a database, network or support
/// directory. Production leaves them null.
List<Override> appsOverrides({
  AppCatalogFeed? feed,
  AppCatalogPublication? publication,
  String? catalogUrl,
  AppVersionCatalog? versionCatalog,
  AppVersionMetadata? versionMetadata,
  void Function(String message)? logInfo,
  AppEditorFiles? editorFiles,
  AppPhpExtensions? phpExtensions,
  RustWorkflow Function(Ref)? rustWorkflow,
  AppPyenv? pyenv,
  AppPyenvWorkflow Function({required bool Function() canAsk})? pyenvWorkflow,
  Future<bool> Function()? allowLanAccess,
}) => [
  appCatalogFeedProvider.overrideWith((ref) {
    return feed ??
        AppsCatalogFeed((url) async {
          final repository = await ref.read(appsRepositoryProvider.future);
          await repository.updateAppListFromUrl(url);
        });
  }),
  appCatalogPublicationProvider.overrideWith(
    (ref) => publication ?? _AppsCatalogPublication(ref),
  ),
  appCatalogListProvider.overrideWith((ref) => ref.watch(appsProvider)),
  appCatalogUrlProvider.overrideWith((ref) => catalogUrl ?? Apps.catalogUrl),
  appVersionCatalogProvider.overrideWith(
    (ref) => versionCatalog ?? _AppsVersionCatalog(ref),
  ),
  appVersionMetadataProvider.overrideWith(
    (ref) => versionMetadata ?? NodeVersionMetadata(),
  ),
  appCatalogLogInfoProvider.overrideWithValue(
    logInfo ?? (message) => unawaited(AppLogger.info(message)),
  ),
  rustWorkflowProvider.overrideWith(rustWorkflow ?? _buildRustWorkflow),
  appRustControllerProvider.overrideWith(
    (ref) => ref.watch(rustWorkflowProvider),
  ),
  appInstallationWorkflowProvider.overrideWith(_buildInstallationWorkflow),
  appRuntimeWorkflowProvider.overrideWith(_buildRuntimeWorkflow),
  // Settings stay a composition concern: the installer reads LAN access
  // through this lazy callback and never imports the Settings feature. The
  // read stays lazy (webserver config and PostgreSQL only), so mounting the
  // overrides does not touch the Settings store.
  appInstallerLanAccessProvider.overrideWith(
    (ref) =>
        allowLanAccess ??
        () async {
          final settings = await ref.read(settingsProvider.future);
          return settings.allowLanAccess;
        },
  ),
  // The editor adapter is const and touches nothing until read: mounting the
  // composition never resolves a path, reads a file or writes one.
  appEditorFilesProvider.overrideWithValue(
    editorFiles ?? const AppEditorFilesAdapter(),
  ),
  // Resolved per call, so an invalidation of the PHP settings notifier never
  // leaves a stale handle in the modal.
  appPhpExtensionsProvider.overrideWith(
    (ref) => phpExtensions ?? AppPhpExtensionsAdapter(ref),
  ),
  appPyenvProvider.overrideWith((ref) => pyenv ?? AppPyenvAdapter(ref)),
  // The build-library gate is built per modal lifetime: only that modal knows
  // whether its dialog is still able to ask.
  appPyenvWorkflowProvider.overrideWith((ref) {
    return pyenvWorkflow ??
        ({required bool Function() canAsk}) => AppPyenvWorkflow(
          gate: AppPyenvBuildGateAdapter(
            canAsk: canAsk,
            buildDeps: PyenvBuildDeps.new,
          ),
          pyenv: ref.read(appPyenvProvider),
        );
  }),
];

/// Builds the one runtime workflow from the same adapters the installation
/// workflow uses.
///
/// The store is the same captured repository future, so both workflows save
/// through one persistence. Every effect resolves the root provider at call
/// time; mounting this override reads no config file, launches no process and
/// downloads nothing. The owner passes its own observer to each operation.
AppRuntimeWorkflow _buildRuntimeWorkflow(Ref ref) {
  return AppRuntimeWorkflow(
    services: RuntimeServiceAdapter(ref.read(appServiceManagerProvider)),
    config: RuntimeConfigAdapter(ref.read(appInstallerServiceProvider)),
    store: RepositoryInstallationStore(ref.read(appsRepositoryProvider.future)),
    path: PathAdapter(ref.read(pathServiceProvider)),
    files: const RuntimeFilesAdapter(),
    executables: RuntimeExecutableAdapter(ref.read(appLauncherProvider)),
    dashboardConfig: RuntimeDashboardConfigAdapter(ref),
    dashboardLauncher: const RuntimeDashboardLauncherAdapter(),
    log: const RuntimeLogAdapter(),
  );
}

/// Builds the one installation workflow from the typed dependencies.
///
/// The repository future is captured once: the store's readiness gate awaits it
/// before the workflow's guard and catch boundaries, and every later save or
/// delete resolves that same captured future instead of reading a provider that
/// may have been disposed. The two effects that stay on the keep-alive owner
/// (default-PHP selection and the PATH toggle) are explicit runtime delegates
/// resolved per call, so the data layer never imports the Apps owner.
AppInstallationWorkflow _buildInstallationWorkflow(Ref ref) {
  return AppInstallationWorkflow(
    store: RepositoryInstallationStore(ref.read(appsRepositoryProvider.future)),
    installer: InstallerAdapter(ref.read(appInstallerServiceProvider)),
    services: ServiceAdapter(ref.read(appServiceManagerProvider)),
    path: PathAdapter(ref.read(pathServiceProvider)),
    files: const FilesAdapter(),
    environment: const EnvironmentAdapter(),
    log: const LogAdapter(),
    clock: const ClockAdapter(),
    changeDefaultPhp: (appId) =>
        ref.read(appsProvider.notifier).changeDefaultPhp(appId),
    togglePath: (app) => ref.read(appsProvider.notifier).togglePath(app),
  );
}

/// Adapts the keep-alive [Apps] owner to the publication contract.
///
/// Every member resolves the current notifier, so the adapter survives a
/// provider invalidation: the controller's actions and the owner-identity
/// guard then address the owner that exists at call time.
class _AppsCatalogPublication implements AppCatalogPublication {
  _AppsCatalogPublication(this._ref);

  final Ref _ref;

  Apps get _owner => _ref.read(appsProvider.notifier);

  @override
  List<AppModel>? get currentApps => _ref.read(appsProvider).value;

  @override
  Object get ownerIdentity => _owner;

  @override
  AppCatalogOwner get owner => _AppsCatalogOwner(_owner);

  @override
  Future<void> awaitInitial() => _ref.read(appsProvider.future);

  @override
  void publishLoading() => _owner.publishLoading();

  @override
  void publishApps(List<AppModel> apps) => _owner.publishApps(apps);

  @override
  void publishError(Object error, StackTrace stackTrace) =>
      _owner.publishError(error, stackTrace);

  @override
  Future<void> reload() => _owner.refresh();
}

/// The action capabilities that stay on the keep-alive owner until Tasks 2–3.
class _AppsCatalogOwner implements AppCatalogOwner {
  const _AppsCatalogOwner(this._apps);

  final Apps _apps;

  @override
  Future<void> toggleInstallation(
    AppModel app,
    String? version, {
    Future<bool> Function(String command)? askPermission,
  }) => _apps.toggleInstallation(
    app,
    version: version,
    askPermission: askPermission,
  );

  @override
  Future<void> togglePath(AppModel app) => _apps.togglePath(app);

  @override
  bool cancelInstall(String appId) => _apps.cancelInstall(appId);

  @override
  Future<void> startService(AppModel app) => _apps.startService(app);

  @override
  Future<void> stopService(AppModel app) => _apps.stopService(app);

  @override
  Future<void> restartService(AppModel app) => _apps.restartService(app);

  @override
  Future<void> changeDefaultPhp(String appId) => _apps.changeDefaultPhp(appId);

  @override
  Future<void> openApp(AppModel app) => _apps.openApp(app);

  @override
  Future<void> savePhpStartupSetting(AppModel app, String key, String value) =>
      _apps.savePhpStartupSetting(app, key, value);
}

/// Resolves a version lookup against the catalog the owner publishes.
class _AppsVersionCatalog implements AppVersionCatalog {
  _AppsVersionCatalog(this._ref);

  final Ref _ref;

  @override
  Future<AppModel> findApp(String appId) async {
    final apps = await _ref.read(appsProvider.future);
    return apps.firstWhere(
      (app) => app.appId == appId,
      orElse: () => throw Exception('App not found'),
    );
  }
}

RustWorkflow _buildRustWorkflow(Ref ref) {
  final host = RustHost.current();
  final prerequisites = RustPrerequisites(host);
  return RustWorkflow(
    runtime: RustRuntime(
      root: p.join(AppConfig.appsDir, 'rust'),
      host: host,
      environment: Platform.environment,
    ),
    store: RepositoryInstallationStore(ref.read(appsRepositoryProvider.future)),
    prerequisite: prerequisites.check,
    installPrerequisite: prerequisites.install,
    publish: (_) => ref.read(appsProvider.notifier).notifyUpdate(force: true),
  );
}
