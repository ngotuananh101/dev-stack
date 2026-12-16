import '../../../shared/utils/batch_models.dart';
import 'app_model.dart';

/// Progress reports emitted while a version is downloaded and prepared.
typedef InstallationProgressCallback =
    void Function(
      double progress,
      String status, {
      int? downloadedBytes,
      int? totalBytes,
    });

/// Informational lines emitted by the installer.
typedef InstallationLogCallback = void Function(String message);

/// Thrown when the user cancels an installation in progress. Callers treat it
/// as a deliberate stop, not a failure, and must not surface an error.
class InstallationCancelledException implements Exception {
  final String message;

  InstallationCancelledException([this.message = 'Installation cancelled']);

  @override
  String toString() => 'InstallationCancelledException: $message';
}

/// Persistence for the installed-app metadata an installation changes.
///
/// The workflow decides when to save or delete; the adapter owns SQLite.
abstract interface class AppInstallationStore {
  /// Resolves the persistence the operation will use.
  ///
  /// The workflow awaits this before its guard, its catch boundaries and any
  /// effect, matching the predecessor's `await appsRepositoryProvider.future`
  /// placed ahead of both try blocks. A pending or failed store therefore
  /// throws to the caller without mutating the row, touching a process,
  /// downloading, changing PATH or publishing an error.
  Future<void> ready();

  Future<void> save(AppModel app);

  Future<void> setDefaultPhp(String appId);

  Future<void> delete(String appId);
}

/// Version download, data carry-over and cleanup effects.
///
/// Download, archive/manifest/checksum validation, binary resolution and SDK
/// environment edits stay inside the adapter; the workflow only orders the
/// calls and interprets their outcomes. The cooperative [CancelToken] is
/// bridged to the adapter's own download cancellation source there.
abstract interface class AppInstallationInstaller {
  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    CancelToken? cancelToken,
  });

  Future<void> delete(
    String path,
    String appId,
    String? version, {
    bool deleteData = true,
  });

  Future<bool> carryOverDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  );

  Future<void> rollbackCarriedDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  );

  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    void Function(String)? onLog,
  });

  Future<void> cleanupPyenv(String installPath, void Function(String) logInfo);

  Future<void> cleanupSdkRuntime({
    required String appId,
    required String installPath,
    required void Function(String) logInfo,
  });

  Future<void> uninstallComposer();
}

/// Service lifecycle and process cleanup an install, update or uninstall needs.
abstract interface class AppInstallationServices {
  bool isRunning(String appId);

  Future<void> stop(AppModel app);

  Future<void> forceKillPid(String appId, int pid);

  Future<void> forceKillByNames(List<String> names);
}

/// The neutral PATH fields Apps assembles from its own row.
///
/// It mirrors the fields the core service reads (`appId`, `name`, `cliFile`,
/// `cliFilePath`) without exposing [AppModel] to the core layer. The data
/// adapter translates this to the core request.
class AppPathRegistration {
  const AppPathRegistration({
    required this.appId,
    required this.name,
    this.cliFileName,
    this.cliFilePath,
  });

  factory AppPathRegistration.fromApp(AppModel app) => AppPathRegistration(
    appId: app.appId,
    name: app.name,
    cliFileName: app.cliFile,
    cliFilePath: app.cliFilePath,
  );

  final String appId;
  final String name;
  final String? cliFileName;
  final String? cliFilePath;
}

/// PATH shim registration for the app's CLI.
abstract interface class AppInstallationPath {
  Future<void> addAppToPath(AppPathRegistration request);

  Future<void> removeAppFromPath(AppPathRegistration request);
}

/// Filesystem checks for the stale version-keyed data directory.
abstract interface class AppInstallationFiles {
  bool directoryExists(String path);

  Future<void> deleteDirectory(String path);

  /// The version-keyed data directory an upgrade can leave behind, or null when
  /// this app keeps no version-keyed data at all.
  String? versionedDataDirPath(String appId, String version);
}

/// Host facts the installation policy branches on.
abstract interface class AppInstallationEnvironment {
  bool get isWindows;
}

/// Information and error lines the workflow writes to the application log.
abstract interface class AppInstallationLogSink {
  void info(String message);

  void error(String message);
}

/// The keep-alive Apps owner's publication and error surface.
///
/// The workflow mutates the shared [AppModel] rows in place; this capability
/// asks the owner to publish them (forced or throttled) and to surface a
/// user-visible failure. It never reads a notifier or a provider itself.
abstract interface class AppInstallationObserver {
  /// The list currently published. Missing while the initial load is running,
  /// matching the predecessor's `state.value ?? []`.
  List<AppModel> currentApps();

  /// Republishes the shared rows. [force] bypasses the owner's 100 ms throttle,
  /// exactly like the migrated `notifyUpdate(force: ...)` calls.
  void publish({bool force = false});

  void reportError(String message);
}

/// The owner's in-flight install registry.
///
/// Composition binds this to the one keep-alive Apps owner, so cancellation
/// still targets the same map and lifetime as before the extraction.
abstract interface class AppInstallationRegistry {
  void register(String appId, CancelToken token);

  void unregister(String appId);
}

/// Default-PHP selection effect (repository write, config sync, webserver
/// restarts) that stays on the Apps owner until Task 3.
typedef AppInstallationDefaultPhp =
    Future<void> Function(String appId);

/// PATH registration after a first install, still routed through the Apps
/// owner's existing toggle/save/notify effect until Task 3.
typedef AppInstallationPathToggle = Future<void> Function(AppModel app);

/// Clock and delay capabilities, injected so tests never wait for real time.
abstract interface class AppInstallationClock {
  DateTime now();

  Future<void> delay(Duration duration);
}
