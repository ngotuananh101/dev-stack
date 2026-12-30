import 'dart:io' show FileSystemException, Platform, exit, stderr;

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/desktop_lifecycle.dart';
import '../application/ssl_transition_effect.dart';
import '../../core/config/app_config.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_provider.dart';
import '../../core/security/app_http_overrides.dart';
import '../../core/services/log_service.dart';
import '../../core/services/ssl_service.dart';
import '../../core/services/ssl_preference.dart';
import '../../core/services/window_service.dart';
import '../../features/apps/domain/app_model.dart';
import '../../features/apps/data/app_service_manager.dart';
import '../../features/apps/data/apps_provider.dart';
import '../../features/apps/data/php_cli_interpreter.dart';
import '../../features/apps/data/sqlite_installed_apps_store.dart';
import '../../features/cron/presentation/providers/cron_dependencies.dart';
import '../../features/settings/application/lan_rewrite.dart';
import '../../features/settings/application/settings_log.dart';
import '../../features/settings/data/file_base_directory_migrator.dart';
import '../../features/settings/data/process_base_directory_environment.dart';
import '../../features/settings/data/settings_provider.dart';
import '../../features/settings/data/sqlite_settings_store.dart';
import '../../features/settings/domain/app_settings.dart';
import '../../features/settings/domain/settings_gateway.dart';
import '../../features/settings/presentation/providers/settings_dependencies.dart';
import '../../features/sites/data/cli_process_manager.dart';
import '../../features/sites/data/sqlite_sites_store.dart';
import '../../features/sites/presentation/providers/sites_controller.dart';
import '../../features/sites/presentation/providers/sites_dependencies.dart';
import '../../features/supervisor/presentation/providers/supervisor_dependencies.dart';
import '../../features/tunnels/presentation/providers/tunnels_dependencies.dart';
import 'apps_bindings.dart';
import 'ssl_bindings.dart';

/// The root composition for the desktop lifecycle.
///
/// This is the single place that names the feature adapters the startup and
/// shutdown coordinators need. The coordinators themselves
/// (`lib/app/application/desktop_lifecycle.dart`) only receive operations, so
/// neither the window service nor the database bootstrap has to import a
/// feature type.
final desktopBindingsProvider = Provider<DesktopBindings>((ref) {
  final apps = ref.watch(appsProvider.notifier);
  final cli = ref.watch(cliProcessManagerProvider);
  final supervisor = ref.watch(supervisorManagerProvider);
  final cron = ref.watch(cronSchedulerProvider);
  final tunnels = ref.watch(tunnelRuntimeProvider);

  return DesktopBindings(
    startAutoStartTunnels: tunnels.startAutoStart,
    startAutoStartCliSites: () =>
        ref.read(siteCliStartupProvider).startAutoStartSites(),
    startAutoStartSupervisor: () => supervisor.startAutoStart(),
    startCron: cron.start,
    stopAppsQuietly: apps.stopAllServicesQuietly,
    stopCliSites: cli.stopAll,
    stopCliSitesSync: cli.stopAllSync,
    stopSupervisor: supervisor.stopAll,
    stopSupervisorSync: supervisor.shutdown,
    stopCron: cron.stop,
  );
});

/// Concrete startup/shutdown capabilities bound once by composition.
///
/// Every field is a thin wrapper over the existing manager instance, so the
/// lifecycle addresses the same runtime objects the UI observes.
class DesktopBindings {
  const DesktopBindings({
    required this.startAutoStartTunnels,
    required this.startAutoStartCliSites,
    required this.startAutoStartSupervisor,
    required this.startCron,
    required this.stopAppsQuietly,
    required this.stopCliSites,
    required this.stopCliSitesSync,
    required this.stopSupervisor,
    required this.stopSupervisorSync,
    required this.stopCron,
  });

  /// Dispatches every persisted auto-start tunnel without waiting for startup.
  final void Function() startAutoStartTunnels;

  /// Spawns every persisted auto-start CLI site.
  final Future<void> Function() startAutoStartCliSites;

  /// Starts the Supervisor programs flagged for auto-start.
  final Future<void> Function() startAutoStartSupervisor;

  /// Starts the in-app Cron scheduler.
  final void Function() startCron;

  /// Stops managed app services without persisting their auto-start flags.
  final Future<void> Function() stopAppsQuietly;

  /// Graceful CLI site stop.
  final Future<void> Function() stopCliSites;

  /// Synchronous CLI site kill, for the final teardown.
  final void Function() stopCliSitesSync;

  /// Graceful supervised-program stop.
  final Future<void> Function() stopSupervisor;

  /// Synchronous supervised-program reap, for the final teardown.
  final void Function() stopSupervisorSync;

  /// Stops the in-app Cron scheduler.
  final void Function() stopCron;

  /// Graceful teardown followed by synchronous final cleanup.
  ///
  /// The ordering lives in [DesktopShutdown], so the window adapter and this
  /// wiring share one definition of it. The final two stages run after the
  /// awaited ones, and the window is already being destroyed by then, so they
  /// must not await.
  Future<void> shutdown() => DesktopShutdown(
    stopApps: stopAppsQuietly,
    stopCliSites: stopCliSites,
    stopSupervisor: stopSupervisor,
    stopCron: stopCron,
    stopCliSitesSync: stopCliSitesSync,
    stopSupervisorSync: stopSupervisorSync,
  ).run();
}

/// Binds the window adapter's commands over the live feature providers.
///
/// This is the only place that knows which manager answers a window command;
/// [WindowService] only orders window, tray and login behavior.
final windowCommandsProvider = Provider<WindowCommands>((ref) {
  final apps = ref.watch(appsProvider.notifier);
  final serviceManager = ref.watch(appServiceManagerProvider);
  final bindings = ref.watch(desktopBindingsProvider);

  List<WindowServiceEntry>? entries() {
    final list = ref.read(appsProvider).value;
    if (list == null) return null;
    return [
      for (final app in list)
        WindowServiceEntry(
          appId: app.appId,
          name: app.name,
          isInstalled: app.isInstalled,
          isService: app.isService,
        ),
    ];
  }

  return WindowCommands(
    services: entries,
    listenServices: (listener) {
      final subscription = ref.listen(appsProvider, (previous, next) {
        final nextEntries = entries();
        if (nextEntries != null) listener(nextEntries);
      });
      return subscription.close;
    },
    isRunning: serviceManager.isRunning,
    restartService: (appId) async {
      final app = ref
          .read(appsProvider)
          .value
          ?.where((app) => app.appId == appId)
          .firstOrNull;
      if (app != null) await apps.restartService(app);
    },
    stopService: (appId) async {
      final app = ref
          .read(appsProvider)
          .value
          ?.where((app) => app.appId == appId)
          .firstOrNull;
      if (app != null) await apps.stopService(app);
    },
    stopAllServices: apps.stopAllServices,
    minimizesToTray: () async =>
        (await ref.read(settingsProvider.future)).minimizeToTray,
    autoStartWithWindows: () =>
        ref.read(settingsProvider).value?.autoStartWithWindows,
    listenAutoStart: (listener) {
      final subscription = ref.listen<bool?>(
        settingsProvider.select((state) => state.value?.autoStartWithWindows),
        (previous, enabled) => listener(previous, enabled),
        fireImmediately: true,
      );
      return subscription.close;
    },
    shutdown: bindings.shutdown,
  );
});

/// The one window/tray adapter for this root scope.
///
/// A plain class owned by composition: the provider is the single owner of its
/// lifetime, and it is created only after the database is ready, so retries
/// never install tray listeners.
final windowServiceProvider = Provider<WindowService>((ref) {
  final service = WindowService(commands: ref.watch(windowCommandsProvider));
  // Registered before initialization so a throw part-way through initialize()
  // still disposes whatever tray or listener it had already created.
  ref.onDispose(service.dispose);
  service.initialize();
  return service;
});

/// Applies the stored profile to a freshly opened database.
///
/// The generic bootstrap stays feature-free: composition injects this
/// callback so the settings store and the process-wide globals are applied in
/// exactly one place, and only after a complete open.
Future<void> initializeDesktopProfile(AppDatabase db) async {
  final settings = SqliteSettingsStore(db).read();
  AppConfig.initialize(baseDir: settings.baseDir);
  AppHttpOverrides.install(allowInsecureSsl: settings.allowInsecureSsl);
  if (Platform.isLinux) {
    await PhpCliInterpreter.repairInstalled(
      SqliteInstalledAppsStore(db).list(),
      AppConfig.baseDir,
      onError: (message) async {
        // The same unavailable base directory may also prevent file logging.
        try {
          await AppLogger.warning(message);
        } on FileSystemException {
          stderr.writeln(message);
        }
      },
    );
  }
}

/// Binds the Settings feature's dependency slots to their concrete adapters.
///
/// Every seam reads the same published Settings source (`settingsProvider`),
/// the same root database and the same Apps/Sites managers the UI observes, so
/// the page projection, the SSL adapter and the migration all act on one
/// instance. Returns [Override]s for the production root scope and for tests
/// that mount a Settings consumer without the whole app.
/// Tests may supply a fake [sslPreference] or scripted [sslActions].
List<Override> settingsOverrides({
  SslActions? sslActions,
  SslCertificatePreference? sslPreference,
}) => [
  settingsSourceProvider.overrideWith((ref) => ref.watch(settingsProvider)),
  phpVersionsProvider.overrideWith((ref) {
    final apps = ref.watch(appsProvider).value ?? const <AppModel>[];
    return [
      for (final app in apps)
        if (app.isInstalled && app.groupName == 'php')
          PhpVersionOption(appId: app.appId, isDefault: app.isDefault),
    ];
  }),
  settingsGatewayProvider.overrideWith((ref) => _SettingsSourceGateway(ref)),
  settingsPathRewriterProvider.overrideWith((ref) {
    final db = ref.watch(appDatabaseProvider);
    return (oldDir, newDir) async {
      if (Platform.isLinux) {
        await PhpCliInterpreter.repairInstalled(
          SqliteInstalledAppsStore(db).list(),
          oldDir,
          destination: newDir,
        );
      }
      String rewrite(String value) =>
          FileBaseDirectoryMigrator.replacePathPrefix(value, oldDir, newDir);
      // One transaction for both metadata stores: a failure rewriting the
      // second must not commit the first.
      db.write(() {
        SqliteInstalledAppsStore(db).rewritePaths(rewrite);
        SqliteSitesStore(db).rewritePaths(rewrite);
      });
    };
  }),
  baseDirectoryFilesProvider.overrideWithValue(
    const FileBaseDirectoryMigrator(),
  ),
  baseDirectoryEnvironmentProvider.overrideWithValue(
    const ProcessBaseDirectoryEnvironment(),
  ),
  lanWebserverRewriteProvider.overrideWith(
    (ref) => LanWebserverRewrite(
      rewriteGlobalConfigs: () => ref
          .read(appsProvider.notifier)
          .reconfigureWebservers(restartRunning: false),
      rewriteSiteConfigs: () => ref
          .read(sitesProvider.notifier)
          .regenerateAllVhosts(restartWebserver: false),
      restartRunningWebservers: () =>
          ref.read(appsProvider.notifier).restartRunningWebservers(),
      changeDefaultPhp: (appId) =>
          ref.read(appsProvider.notifier).changeDefaultPhp(appId),
    ),
  ),
  settingsLogProvider.overrideWith(
    (ref) => SettingsLog(
      info: (message) => ref.read(logServiceProvider).info(message),
      error: (message) => ref.read(logServiceProvider).error(message),
    ),
  ),
  settingsAppRestartProvider.overrideWith(
    (ref) => SettingsAppRestart(
      stopServices: () =>
          ref.read(appsProvider.notifier).stopAllServicesQuietly(),
      exit: exit,
    ),
  ),
  sslActionsProvider.overrideWith(
    (ref) => sslActions ?? sslActionsFor(ref.watch(sslServiceProvider)),
  ),
  sslCertificateStatusProvider.overrideWith(
    (ref) => ref.watch(sslRuntimeStatusProvider),
  ),
  sslCertificatePreferenceProvider.overrideWith(
    (ref) => sslPreference ?? _SettingsSslPreference(ref),
  ),
];

/// The Settings-facing SSL actions over one certificate adapter.
///
/// Split out so a test can script an adapter without binding the whole
/// composition, while production always goes through the root `SslService`.
SslActions sslActionsFor(SslService ssl) => SslActions(
  install: ssl.initializeRootCA,
  uninstall: ssl.uninstallRootCA,
  hasError: () => ssl.hasError,
  begin: ssl.beginAction,
);

/// The [SettingsGateway] over the one published Settings notifier.
///
/// It keeps the notifier's own publication (`state = AsyncData(updated)`, the
/// HTTP override and the base-directory globals) as the single write path, so
/// every existing Settings consumer keeps observing it unchanged.
final class _SettingsSourceGateway implements SettingsGateway {
  const _SettingsSourceGateway(this._ref);

  final Ref _ref;

  @override
  AppSettings? get current => _ref.read(settingsProvider).value;

  @override
  Future<void> update({
    String? baseDir,
    String? siteTemplate,
    bool? autoCreateSite,
    bool? minimizeToTray,
    bool? autoStartWithWindows,
    bool? isSslInstalled,
    bool? allowLanAccess,
    bool? allowInsecureSsl,
  }) {
    return _ref
        .read(settingsProvider.notifier)
        .updateField(
          baseDir: baseDir,
          siteTemplate: siteTemplate,
          autoCreateSite: autoCreateSite,
          minimizeToTray: minimizeToTray,
          autoStartWithWindows: autoStartWithWindows,
          isSslInstalled: isSslInstalled,
          allowLanAccess: allowLanAccess,
          allowInsecureSsl: allowInsecureSsl,
        );
  }
}

/// The [SslCertificatePreference] over the same Settings source.
///
/// A null read means the first Settings load is still pending. The listener
/// forwards every later value, so the plain `SslService` state follows the
/// stored flag exactly like the previous `ref.listen` in the notifier did.
final class _SettingsSslPreference implements SslCertificatePreference {
  const _SettingsSslPreference(this._ref);

  final Ref _ref;

  @override
  bool? read() => _ref.read(settingsSourceProvider).value?.isSslInstalled;

  @override
  void Function() listen(void Function(bool? installed) listener) {
    final subscription = _ref.listen<AsyncValue<AppSettings>>(
      settingsSourceProvider,
      (previous, next) {
        final value = next.value;
        // Loading and error frames carry no decision; a null keeps the previous
        // known value rather than resetting it.
        if (value != null) {
          listener(value.isSslInstalled);
        } else if (next.hasError) {
          listener(null);
        }
      },
      fireImmediately: true,
    );
    return subscription.close;
  }

  @override
  Future<void> write(bool installed) =>
      _ref.read(settingsGatewayProvider).update(isSslInstalled: installed);
}

/// Mounts the SSL-to-webserver effect once for the root scope.
///
/// Initial load, loading/error frames and repeated emission of the same bool
/// never reconfigure; one change between two known different bools runs the
/// existing installer pass through Apps, exactly as the old MainScreen
/// listener did.
final sslTransitionEffectProvider = Provider<SslTransitionEffect>((ref) {
  final effect = SslTransitionEffect(
    reconfigure: () async {
      final apps = await ref.read(appsProvider.future);
      final installer = ref.read(appInstallerServiceProvider);
      await installer.reconfigureWebservers(
        apps,
        (message) => AppLogger.info('SSL Sync: $message'),
      );
    },
  );
  final ssl = ref.watch(sslServiceProvider);
  final stopListening = ssl.addStatusListener(effect.update);
  ref.onDispose(stopListening);
  return effect;
});
