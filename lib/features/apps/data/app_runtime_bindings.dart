import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../../core/services/log_service.dart';
import '../application/app_runtime_workflow.dart';
import '../domain/app_model.dart';
import '../domain/app_runtime.dart';
import 'app_installer_service.dart';
import 'app_launcher.dart';
import 'app_service_manager.dart';
import 'meilisearch_settings_provider.dart';
import 'rustfs_settings_provider.dart';

/// Typed slot for the runtime workflow.
///
/// The keep-alive Apps owner reads this slot and delegates its service,
/// launcher, PATH and default-PHP operations here, so the owner keeps its one
/// publication path and consumers see no API change. Composition
/// (`appsOverrides` in `lib/app/providers/apps_bindings.dart`) binds the
/// concrete adapters and the exposed owner observer; tests may override this
/// slot directly. This module never builds the workflow on its own, so
/// mounting the overrides performs no process, file or network read.
final appRuntimeWorkflowProvider = Provider<AppRuntimeWorkflow>((ref) {
  throw StateError(
    'appRuntimeWorkflowProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// Forwards to the one [AppServiceManager] the app composition owns.
class RuntimeServiceAdapter implements AppRuntimeServices {
  RuntimeServiceAdapter(this._manager);

  final AppServiceManager _manager;

  @override
  bool isRunning(String appId) => _manager.isRunning(appId);

  @override
  Future<void> start(AppModel app, {void Function()? onStatusChange}) =>
      _manager.start(app, onStatusChange: onStatusChange);

  @override
  Future<void> stop(AppModel app) => _manager.stop(app);

  @override
  Future<void> restart(AppModel app, {void Function()? onStatusChange}) =>
      _manager.restart(app, onStatusChange: onStatusChange);
}

/// Forwards to the one [AppInstallerService] the app composition owns.
class RuntimeConfigAdapter implements AppRuntimeConfig {
  RuntimeConfigAdapter(this._installer);

  final AppInstallerService _installer;

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps,
  ) => _installer.syncInterAppConfigs(currentApp, allApps);

  @override
  Future<void> reconfigureWebservers(
    List<AppModel> apps,
    void Function(String message) logInfo,
  ) => _installer.reconfigureWebservers(apps, logInfo);
}

/// Filesystem existence check over `dart:io`.
class RuntimeFilesAdapter implements AppRuntimeFiles {
  const RuntimeFilesAdapter();

  @override
  Future<bool> exists(String path) => File(path).exists();
}

/// Executable launch over the one app launcher.
class RuntimeExecutableAdapter implements AppExecutableLauncher {
  RuntimeExecutableAdapter(this._launcher);

  final AppLauncher _launcher;

  @override
  Future<void> open(String path) => _launcher.open(path);
}

/// Dashboard addresses read from the typed RustFS/Meilisearch settings.
///
/// A missing entry maps to null so the workflow applies the legacy defaults.
class RuntimeDashboardConfigAdapter implements AppDashboardConfig {
  RuntimeDashboardConfigAdapter(this._ref);

  final Ref _ref;

  @override
  Future<String?> rustfsConsoleAddress() async {
    final settings = await _ref
        .read(rustFSSettingsProvider.notifier)
        .readConfig();
    return settings['console_address'] as String?;
  }

  @override
  Future<String?> meilisearchHttpAddr(AppModel app) async {
    final settings = await _ref
        .read(meilisearchSettingsProvider.notifier)
        .readConfig(app);
    return settings['http_addr'] as String?;
  }
}

/// Browser launch effects over `url_launcher_string`.
///
/// The workflow checks [canLaunch] before [launch], preserving the legacy
/// "check, then launch, else throw the exact message" order.
class RuntimeDashboardLauncherAdapter implements AppDashboardLauncher {
  const RuntimeDashboardLauncherAdapter();

  @override
  Future<bool> canLaunch(String url) => canLaunchUrlString(url);

  @override
  Future<void> launch(String url) async {
    await launchUrlString(url);
  }
}

/// Runtime log lines through the app logger.
class RuntimeLogAdapter implements AppRuntimeLogSink {
  const RuntimeLogAdapter();

  @override
  void info(String message) => AppLogger.info(message);

  @override
  void error(String message) => AppLogger.error(message);
}
