import 'app_installation.dart';
import 'app_model.dart';

/// Process lifecycle for start/stop/restart and running checks.
///
/// The adapter forwards to the one [AppServiceManager] the app composition
/// owns, so the workflow never creates a second manager.
abstract interface class AppRuntimeServices {
  bool isRunning(String appId);

  Future<void> start(AppModel app, {void Function()? onStatusChange});

  Future<void> stop(AppModel app);

  Future<void> restart(AppModel app, {void Function()? onStatusChange});
}

/// Inter-app config writes the runtime actions trigger.
///
/// Adapter owns the installer: webserver config sync for a start, the global
/// reconfigure pass for a LAN change. The workflow only orders them.
abstract interface class AppRuntimeConfig {
  Future<bool> syncInterAppConfigs(AppModel currentApp, List<AppModel> allApps);

  Future<void> reconfigureWebservers(
    List<AppModel> apps,
    void Function(String message) logInfo,
  );
}

/// Metadata persistence the runtime actions write.
///
/// Reuses the installation store so composition captures one repository
/// future: [ready] resolves it outside a caller's catch boundary, matching the
/// predecessor's `await appsRepositoryProvider.future` placed before
/// start/stop's try blocks and inside default-PHP's.
typedef AppRuntimeStore = AppInstallationStore;

/// Executable existence check for the ordinary "open app" branch.
abstract interface class AppRuntimeFiles {
  Future<bool> exists(String path);
}

/// Launch of an already-verified executable path.
abstract interface class AppExecutableLauncher {
  Future<void> open(String path);
}

/// Typed dashboard settings the launcher reads.
///
/// A missing or unreadable file is reported as a null address; the workflow
/// applies the legacy defaults (`:9001`, `127.0.0.1:7700`), preserving the
/// original normalization.
abstract interface class AppDashboardConfig {
  /// RustFS `console_address`, or null when absent.
  Future<String?> rustfsConsoleAddress();

  /// Meilisearch `http_addr`, or null when absent.
  Future<String?> meilisearchHttpAddr(AppModel app);
}

/// Browser launch effects for a dashboard URL.
///
/// The adapter owns `canLaunchUrlString`/`launchUrlString`; the workflow keeps
/// the legacy "check before launch, then throw the exact message" order.
abstract interface class AppDashboardLauncher {
  Future<bool> canLaunch(String url);

  Future<void> launch(String url);
}

/// The keep-alive owner's publication and error surface for runtime actions.
///
/// Reuses the installation observer: it reads the shared rows and
/// forces/throttles exactly like the owner's own `notifyUpdate`, so the
/// extraction adds no second list or notification path. [isActive] is false
/// once the owner is disposed, so a detached startup pass can stop before
/// touching it.
abstract interface class AppRuntimeObserver {
  List<AppModel> currentApps();

  void publish({bool force = false});

  void reportError(String message);

  bool get isActive;
}

/// PATH registration for the runtime toggle.
///
/// Reuses the installation boundary so one adapter translates the neutral
/// request to the core `PathService`, with no Apps model leaving the feature.
typedef AppRuntimePath = AppInstallationPath;

/// Information and error lines the runtime actions write.
///
/// The same sink the installation workflow uses, so runtime logging keeps one
/// adapter and the same log service.
typedef AppRuntimeLogSink = AppInstallationLogSink;
