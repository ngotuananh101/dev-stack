import 'dart:io';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/database/app_database_provider.dart';
import '../../../core/services/log_service.dart';
import '../../../shared/utils/batch_models.dart';
import '../domain/app_model.dart';
import '../domain/app_installation.dart';
import '../domain/app_runtime.dart';
import '../domain/rust.dart';
import 'apps_repository.dart';
import 'app_installation_bindings.dart';
import 'app_service_manager.dart';
import 'app_runtime_bindings.dart';

import '../../../shared/providers/error_provider.dart';

part 'apps_provider.g.dart';

@Riverpod(keepAlive: true)
Future<AppsRepository> appsRepository(Ref ref) async {
  final database = ref.watch(appDatabaseProvider);
  return AppsRepository(database);
}

@Riverpod(keepAlive: true)
class Apps extends _$Apps {
  /// The versioned Linux feed is for clients that can safely manage Compass.
  /// The local catalog filenames are independent of these remote endpoints.
  static const String _catalogBaseUrl =
      'https://gist.githubusercontent.com/ngotuananh101/'
      'd2e69956bc2030b0bcf27707aef9e9cd/raw';

  static String get catalogUrl => catalogUrlFor(isLinux: Platform.isLinux);

  static String catalogUrlFor({required bool isLinux}) =>
      '$_catalogBaseUrl/${isLinux ? 'apps-linux-v2.json' : 'apps.json'}';

  @override
  Future<List<AppModel>> build() async {
    // Track this build's lifetime so the detached startup pass can stop before
    // touching a disposed owner. The flag resets on every rebuild.
    _disposed = false;
    ref.onDispose(() => _disposed = true);

    final repository = await ref.watch(appsRepositoryProvider.future);

    final apps = await repository.getAll();
    final serviceManager = ref.read(appServiceManagerProvider);
    for (final app in apps) {
      serviceManager.syncAppState(app);
    }

    // Auto start services after initial load
    Future.microtask(() {
      if (_disposed) return;
      for (final app in apps) {
        // An invalidation may dispose this build before the detached pass
        // runs; the workflow must not publish or write through a dead owner.
        if (_disposed) return;
        if (app.isInstalled && app.isService && app.autoStartService) {
          AppLogger.info('Auto-starting service: ${app.name}');
          startService(app);
        }
      }
    });

    return apps;
  }

  @override
  bool updateShouldNotify(
    AsyncValue<List<AppModel>> previous,
    AsyncValue<List<AppModel>> next,
  ) {
    return true;
  }

  Future<void> refresh() async {
    final repository = await ref.read(appsRepositoryProvider.future);
    final list = await repository.getAll();
    final serviceManager = ref.read(appServiceManagerProvider);
    for (final app in list) {
      serviceManager.syncAppState(app);
    }
    state = AsyncValue.data(list);
  }

  // --- Publication surface for the typed catalog controller ---
  //
  // The catalog policy in `application/app_catalog_policy.dart` drives this
  // owner through the `AppCatalogPublication` adapter bound by composition. It
  // keeps the single keep-alive list: the owner still owns loading/error and
  // the reload path, so there is no second notifier or mirrored list.

  void publishLoading() => state = const AsyncValue.loading();

  void publishApps(List<AppModel> apps) => state = AsyncValue.data(apps);

  void publishError(Object error, StackTrace stackTrace) =>
      state = AsyncValue.error(error, stackTrace);

  DateTime? _lastUpdate;

  /// Cancel tokens for installs/updates still in flight, keyed by app id.
  ///
  /// This is the one operation registry: the extracted installation workflow
  /// registers through [registerInstallToken], so [cancelInstall] still targets
  /// the same map and lifetime as before the extraction. The data adapter
  /// bridges the shared cooperative token to the installer's download token.
  final Map<String, CancelToken> _installCancelTokens = {};

  /// Cancels an in-flight install or update for [appId].
  ///
  /// Returns `true` when a running install was signalled to stop, `false` when
  /// nothing was installing. The install future settles the app back to its
  /// previous state and does not surface an error.
  bool cancelInstall(String appId) {
    final token = _installCancelTokens[appId];
    if (token == null || token.isCancelled) return false;
    token.cancel();
    return true;
  }

  /// Registry capability for the installation workflow.
  void registerInstallToken(String appId, CancelToken token) {
    _installCancelTokens[appId] = token;
  }

  /// Registry capability for the installation workflow.
  void unregisterInstallToken(String appId) {
    _installCancelTokens.remove(appId);
  }

  /// Error capability for the installation workflow (one error provider).
  void reportInstallationError(String message) {
    ref.read(appErrorProvider.notifier).setError(message);
  }

  /// Updates the state without setting it to loading, used for progress updates
  void notifyUpdate({bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        _lastUpdate != null &&
        now.difference(_lastUpdate!).inMilliseconds < 100) {
      return; // Throttle to 10fps for log/progress updates
    }
    _lastUpdate = now;

    final currentData = state.value;
    if (currentData != null) {
      state = AsyncValue.data([...currentData]);
    }
  }

  /// The rows currently published, or empty while loading/failed.
  List<AppModel> readPublishedApps() => state.value ?? [];

  /// Set by the build's dispose hook; reset when a new build starts.
  ///
  /// A detached startup pass may run after an invalidation disposed this
  /// build; the runtime observer checks this before touching the owner.
  bool _disposed = false;

  Future<void> toggleInstallation(
    AppModel app, {
    String? version,
    Future<bool> Function(String command)? askPermission,
  }) async {
    // The predecessor resolved the repository here, outside the guard and both
    // catch blocks: a pending or failed repository must reach the caller before
    // any effect, publication or error banner. The same readiness gate protects
    // a direct [uninstall], which the workflow also awaits before its effects.
    await ref.read(appsRepositoryProvider.future);

    if (app.appId == 'rust') {
      if (_installCancelTokens.containsKey(app.appId)) return;
      final rust = ref.read(rustWorkflowProvider);
      if (app.isInstalled) {
        if (version == null) return rust.uninstall(app);
        return rust.change(app, RustAction.update, version);
      }
      final token = CancelToken();
      registerInstallToken(app.appId, token);
      try {
        await rust.install(app, token, ask: askPermission);
      } on InstallationCancelledException {
        // The workflow has rolled back. Cancellation is not an error banner.
      } finally {
        unregisterInstallToken(app.appId);
      }
      return;
    }

    // The explicit picked version is the intent. Falling back to the row's
    // `selectedVersion` keeps the documented legacy entry point on the same
    // implementation instead of starting a second policy.
    final intentVersion = version ?? app.selectedVersion;
    await ref
        .read(appInstallationWorkflowProvider)
        .run(
          app,
          version: intentVersion,
          observer: _AppsInstallationObserver(this),
          registry: _AppsInstallationRegistry(this),
        );
  }

  Future<void> uninstall(AppModel app) async {
    await ref.read(appsRepositoryProvider.future);
    if (app.appId == 'rust') {
      return ref.read(rustWorkflowProvider).uninstall(app);
    }
    await ref
        .read(appInstallationWorkflowProvider)
        .uninstall(app, observer: _AppsInstallationObserver(this));
  }

  Future<void> togglePath(AppModel app) => app.appId == 'rust'
      ? ref.read(rustWorkflowProvider).togglePath(app)
      : ref
            .read(appRuntimeWorkflowProvider)
            .togglePath(app, _AppsRuntimeObserver(this));

  Future<void> startService(AppModel app) => ref
      .read(appRuntimeWorkflowProvider)
      .startService(app, _AppsRuntimeObserver(this));

  Future<void> stopService(AppModel app) => ref
      .read(appRuntimeWorkflowProvider)
      .stopService(app, _AppsRuntimeObserver(this));

  Future<void> stopAllServicesQuietly() => ref
      .read(appRuntimeWorkflowProvider)
      .stopAllQuietly(_AppsRuntimeObserver(this));

  Future<void> reconfigureWebservers({bool restartRunning = true}) => ref
      .read(appRuntimeWorkflowProvider)
      .reconfigureWebservers(
        _AppsRuntimeObserver(this),
        restartRunning: restartRunning,
      );

  Future<void> restartRunningWebservers() => ref
      .read(appRuntimeWorkflowProvider)
      .restartRunningWebservers(_AppsRuntimeObserver(this));

  Future<void> restartService(AppModel app, {bool rethrowOnError = false}) =>
      ref
          .read(appRuntimeWorkflowProvider)
          .restartService(
            app,
            _AppsRuntimeObserver(this),
            rethrowOnError: rethrowOnError,
          );

  Future<void> changeDefaultPhp(String appId) => ref
      .read(appRuntimeWorkflowProvider)
      .changeDefaultPhp(appId, _AppsRuntimeObserver(this));

  /// Persists one PHP startup setting on the shared row and republishes.
  ///
  /// The modal updates `extraInfo` on the row it renders; this writes that same
  /// row through the root repository, so the settings tab keeps one list owner
  /// and no second repository. The invalidate publishes the saved row to every
  /// observer of the keep-alive list.
  Future<void> savePhpStartupSetting(
    AppModel app,
    String key,
    String value,
  ) async {
    final newInfo = Map<String, dynamic>.from(app.extraInfo);
    newInfo[key] = value;
    app.extraInfo = newInfo;
    final repo = await ref.read(appsRepositoryProvider.future);
    await repo.save(app);
    ref.invalidateSelf();
  }

  Future<void> openApp(AppModel app) => ref
      .read(appRuntimeWorkflowProvider)
      .openApp(app, _AppsRuntimeObserver(this));

  Future<void> stopAllServices() => ref
      .read(appRuntimeWorkflowProvider)
      .stopAllServices(_AppsRuntimeObserver(this));
}

/// The runtime workflow's publication/error surface over this owner.
///
/// A new lightweight adapter per call: it only resolves the current notifier's
/// shared rows, so the extraction adds no second list or notification path and
/// no captured notifier can go stale.
class _AppsRuntimeObserver implements AppRuntimeObserver {
  _AppsRuntimeObserver(this._apps);

  final Apps _apps;

  @override
  bool get isActive => !_apps._disposed;

  @override
  List<AppModel> currentApps() => _apps.readPublishedApps();

  @override
  void publish({bool force = false}) => _apps.notifyUpdate(force: force);

  @override
  void reportError(String message) => _apps.reportInstallationError(message);
}

/// Publication and error surface the installation workflow receives from the
/// one keep-alive owner.
///
/// It reads the shared rows and forces/throttles exactly like the owner's own
/// `notifyUpdate`, so the extraction adds no second list or notification path.
class _AppsInstallationObserver implements AppInstallationObserver {
  _AppsInstallationObserver(this._apps);

  final Apps _apps;

  @override
  List<AppModel> currentApps() => _apps.readPublishedApps();

  @override
  void publish({bool force = false}) => _apps.notifyUpdate(force: force);

  @override
  void reportError(String message) => _apps.reportInstallationError(message);
}

/// The owner's single in-flight install registry.
class _AppsInstallationRegistry implements AppInstallationRegistry {
  _AppsInstallationRegistry(this._apps);

  final Apps _apps;

  @override
  void register(String appId, CancelToken token) =>
      _apps.registerInstallToken(appId, token);

  @override
  void unregister(String appId) => _apps.unregisterInstallToken(appId);
}
