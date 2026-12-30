import 'dart:io';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/config/app_config.dart';
import '../../../core/services/log_service.dart';
import '../../../core/services/path_service.dart';
import '../../../shared/utils/batch_models.dart';
import '../application/app_installation_workflow.dart';
import '../application/rust_workflow.dart';
import '../domain/app_installation.dart';
import '../domain/app_model.dart';
import 'app_installer_service.dart';
import 'app_service_manager.dart';
import 'apps_repository.dart';

/// Typed slot for the installation workflow.
///
/// The Apps notifier reads this slot, so the keep-alive owner keeps its one
/// cancellation registry and publication path. Composition
/// (`appsOverrides` in `lib/app/providers/apps_bindings.dart`) builds the
/// workflow from the typed dependencies and the captured ready repository, and
/// tests bind scripted effects there too. This module therefore never imports
/// the Apps owner or a presentation module: the two owner effects the workflow
/// still needs (default-PHP selection and the PATH toggle) are injected as
/// callbacks by composition.
final appInstallationWorkflowProvider = Provider<AppInstallationWorkflow>((
  ref,
) {
  throw StateError(
    'appInstallationWorkflowProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// Bridges the shared cooperative token the application contract exposes to the
/// Dio download token the installer cancels.
///
/// The owner's registry holds the cooperative token, so [Apps.cancelInstall] and
/// the existing installer tests keep cancelling the same running download; the
/// bridge forwards the cancel into the Dio token the download is waiting on.
dio.CancelToken? dioTokenFor(CancelToken cooperative) {
  if (cooperative.isCancelled) return null;
  final token = dio.CancelToken();
  cooperative.whenCancelled.then((_) {
    if (!token.isCancelled) token.cancel('Installation cancelled by user');
  });
  return token;
}

/// Repository-backed store.
///
/// Composition captures the repository future once, so [ready] resolves the
/// same persistence every later save/delete uses and never reads a provider
/// that may have been disposed.
class RepositoryInstallationStore implements AppInstallationStore {
  RepositoryInstallationStore(this._repository);

  final Future<AppsRepository> _repository;

  @override
  Future<void> ready() async {
    await _repository;
  }

  @override
  Future<void> save(AppModel app) async => (await _repository).save(app);

  @override
  Future<void> setDefaultPhp(String appId) async =>
      (await _repository).setDefaultPhp(appId);

  @override
  Future<void> delete(String appId) async => (await _repository).delete(appId);
}

class InstallerAdapter implements AppInstallationInstaller {
  InstallerAdapter(this._installer);

  final AppInstallerService _installer;

  @override
  Future<String> install(
    AppModel app,
    String version, {
    InstallationProgressCallback? onProgress,
    InstallationLogCallback? onLog,
    CancelToken? cancelToken,
  }) {
    return _installer.install(
      app,
      version,
      onProgress: onProgress,
      onLog: onLog,
      cancelToken: cancelToken == null ? null : dioTokenFor(cancelToken),
    );
  }

  @override
  Future<void> delete(
    String path,
    String appId,
    String? version, {
    bool deleteData = true,
  }) => _installer.delete(path, appId, version, deleteData: deleteData);

  @override
  Future<bool> carryOverDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  ) => _installer.carryOverDataDir(appId, oldVersion, newVersion, logInfo);

  @override
  Future<void> rollbackCarriedDataDir(
    String appId,
    String? oldVersion,
    String newVersion,
    void Function(String) logInfo,
  ) =>
      _installer.rollbackCarriedDataDir(appId, oldVersion, newVersion, logInfo);

  @override
  Future<bool> syncInterAppConfigs(
    AppModel currentApp,
    List<AppModel> allApps, {
    void Function(String)? onLog,
  }) => _installer.syncInterAppConfigs(currentApp, allApps, onLog: onLog);

  @override
  Future<void> cleanupPyenv(
    String installPath,
    void Function(String) logInfo,
  ) => _installer.cleanupPyenv(installPath, logInfo);

  @override
  Future<void> cleanupSdkRuntime({
    required String appId,
    required String installPath,
    required void Function(String) logInfo,
  }) => _installer.cleanupSdkRuntime(
    appId: appId,
    installPath: installPath,
    logInfo: logInfo,
  );

  @override
  Future<void> uninstallComposer() => _installer.uninstallComposer();
}

class ServiceAdapter implements AppInstallationServices {
  ServiceAdapter(this._manager);

  final AppServiceManager _manager;

  @override
  bool isRunning(String appId) => _manager.isRunning(appId);

  @override
  Future<void> stop(AppModel app) => _manager.stop(app);

  @override
  Future<void> forceKillPid(String appId, int pid) =>
      _manager.forceKillPid(appId, pid);

  @override
  Future<void> forceKillByNames(List<String> names) =>
      _manager.forceKillByNames(names);
}

class PathAdapter implements AppInstallationPath {
  PathAdapter(this._path);

  final PathService _path;

  static PathRegistrationRequest _request(AppPathRegistration request) =>
      PathRegistrationRequest(
        appId: request.appId,
        name: request.name,
        cliFileName: request.cliFileName,
        cliFilePath: request.cliFilePath,
      );

  @override
  Future<void> addAppToPath(AppPathRegistration request) =>
      _path.addAppToPath(_request(request));

  @override
  Future<void> removeAppFromPath(AppPathRegistration request) =>
      _path.removeAppFromPath(_request(request));
}

class FilesAdapter implements AppInstallationFiles {
  const FilesAdapter();

  @override
  bool directoryExists(String path) => Directory(path).existsSync();

  @override
  Future<void> deleteDirectory(String path) =>
      Directory(path).delete(recursive: true);

  @override
  String? versionedDataDirPath(String appId, String version) {
    if (!AppInstallerService.hasVersionedDataDir(appId)) return null;
    return p.join(AppConfig.dataDir, '$appId-$version');
  }
}

class EnvironmentAdapter implements AppInstallationEnvironment {
  const EnvironmentAdapter();

  @override
  bool get isWindows => Platform.isWindows;
}

class LogAdapter implements AppInstallationLogSink {
  const LogAdapter();

  @override
  void info(String message) => AppLogger.info(message);

  @override
  void error(String message) => AppLogger.error(message);
}

class ClockAdapter implements AppInstallationClock {
  const ClockAdapter();

  @override
  DateTime now() => DateTime.now();

  @override
  Future<void> delay(Duration duration) => Future<void>.delayed(duration);
}

final rustWorkflowProvider = Provider<RustWorkflow>((ref) {
  throw StateError('Bind rustWorkflowProvider through appsOverrides.');
});
