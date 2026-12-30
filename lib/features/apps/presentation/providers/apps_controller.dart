import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/app_catalog_policy.dart';
import '../../application/app_version_lookup.dart';
import '../../application/pyenv_workflow.dart';
import '../../application/rust_workflow.dart';
import '../../domain/app_editor_files.dart';
import '../../domain/app_effects.dart';
import '../../domain/app_model.dart';
import '../../domain/app_php_extensions.dart';
import '../../domain/app_version_info.dart';
import '../../domain/pyenv.dart';
import '../../domain/rust.dart';
import 'apps_dependencies.dart';

/// Presentation-facing state and actions for the Apps feature.
///
/// Widgets import this module only. It publishes the existing keep-alive Apps
/// list as a read-only projection, declares the typed editor, PHP-extension and
/// pyenv slots the settings and Python modals consume, exposes the catalog
/// refresh intents and the version family, and delegates install/cancel,
/// launcher and service actions to the same root Apps owner that owns them
/// today. The feed, publication, catalog URL, metadata and adapter
/// implementations are bound once by the app composition (`appsOverrides`);
/// none of the wiring is re-exported.

/// The typed per-app config editor boundary the settings modal renders.
///
/// Declared here, like `SiteEditorFiles` in `sites_controller.dart`, because
/// the modal may import this module only: the adapter itself stays in data and
/// is bound once by `appsOverrides`.
final appEditorFilesProvider = Provider<AppEditorFiles>((ref) {
  throw StateError(
    'appEditorFilesProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// The typed PHP-extension boundary the settings modal renders.
///
/// Bound over the existing PHP settings notifier; the modal never imports that
/// data provider.
final appPhpExtensionsProvider = Provider<AppPhpExtensions>((ref) {
  throw StateError(
    'appPhpExtensionsProvider must be bound by the app composition '
    '(appsOverrides).',
  );
});

/// The typed pyenv version-management boundary the Python modal renders.
final appPyenvProvider = Provider<AppPyenv>((ref) {
  throw StateError(
    'appPyenvProvider must be bound by the app composition (appsOverrides).',
  );
});

/// Builds the build-library gate and its ordering workflow for one modal
/// lifetime.
///
/// The factory receives the modal's `canAsk` check: when the dialog is gone the
/// gate abandons — no prompt, no persistent decline, no install. Composition
/// binds it over the Linux package gate; tests may supply a fake workflow.
final appPyenvWorkflowProvider =
    Provider<AppPyenvWorkflow Function({required bool Function() canAsk})>((
      ref,
    ) {
      throw StateError(
        'appPyenvWorkflowProvider must be bound by the app composition '
        '(appsOverrides).',
      );
    });

/// Installed and active pyenv versions, auto-disposed with the Python modal.
///
/// It reads the bound `AppPyenv` port, so the modal watches one projection and
/// never the data notifier. Refreshing re-runs the port read, which is exactly
/// the invalidation the old notifier family performed after each mutation.
final appPyenvStateProvider = FutureProvider.autoDispose<AppPyenvState>((ref) {
  return ref.watch(appPyenvProvider).readState();
});

/// The single Apps list, exactly the one the keep-alive owner publishes.
///
/// Observing this projection neither creates a second notifier nor triggers a
/// second repository load, state sync or auto-start pass: it only watches the
/// existing `appsProvider`.
final appsListProvider = Provider<AsyncValue<List<AppModel>>>(
  (ref) => ref.watch(appCatalogListProvider),
);

/// Catalog refresh intents for the Marketplace page.
///
/// Each intent resolves the current Apps owner when it runs, so a provider
/// invalidation elsewhere (for example the runtime settings modal) cannot leave
/// this controller holding a stale notifier. The once-per-owner silent startup
/// guard lives in [AppCatalogPolicy], which compares the published owner
/// identity rather than a controller-instance flag.
final appCatalogControllerProvider = Provider<AppCatalogController>((ref) {
  return AppCatalogController(
    ref.watch(appCatalogPublicationProvider),
    ref.watch(appCatalogFeedProvider),
    ref.watch(appCatalogUrlProvider),
    pyenv: ref.watch(appPyenvProvider),
    pyenvWorkflow: ref.watch(appPyenvWorkflowProvider),
    refreshPyenv: () => ref.invalidate(appPyenvStateProvider),
    logInfo: ref.watch(appCatalogLogInfoProvider),
  );
});

class AppCatalogController {
  AppCatalogController(
    this._publication,
    AppCatalogFeed feed,
    String catalogUrl, {
    this._pyenv,
    this._pyenvWorkflow,
    this._refreshPyenv,
    void Function(String message)? logInfo,
  }) : _policy = AppCatalogPolicy(
         feed: feed,
         publication: _publication,
         catalogUrl: catalogUrl,
         logInfo: logInfo,
       );

  final AppCatalogPublication _publication;
  final AppCatalogPolicy _policy;

  /// The bound pyenv port; only the Python modal's intents read it.
  final AppPyenv? _pyenv;
  final AppPyenvWorkflow Function({required bool Function() canAsk})?
  _pyenvWorkflow;

  /// Re-reads the bound port after a mutation, the invalidation the old pyenv
  /// notifier performed on itself.
  final void Function()? _refreshPyenv;

  AppPyenv get _pyenvPort =>
      _pyenv ??
      (throw StateError(
        'appPyenvProvider must be bound by the app composition (appsOverrides).',
      ));

  /// The owner's action capabilities, resolved per call by the publication.
  AppCatalogOwner get _owner => _publication.owner;

  /// Downloads the platform catalog, publishing loading first and restoring
  /// the last good list on failure before rethrowing to the caller's dialog.
  Future<void> updateCatalog() => _policy.updateCatalog();

  /// Silent startup refresh: awaits the initial list, keeps it visible and
  /// swallows offline failures. At most once per root Apps owner.
  Future<void> autoUpdateCatalog() => _policy.autoUpdateCatalog();

  // --- Actions still owned by the keep-alive Apps notifier ---

  Future<void> toggleInstallation(
    AppModel app,
    String? version, {
    Future<bool> Function(String command)? askPermission,
  }) => _owner.toggleInstallation(app, version, askPermission: askPermission);

  Future<void> togglePath(AppModel app) => _owner.togglePath(app);

  bool cancelInstall(String appId) => _owner.cancelInstall(appId);

  Future<void> startService(AppModel app) => _owner.startService(app);

  Future<void> stopService(AppModel app) => _owner.stopService(app);

  Future<void> restartService(AppModel app) => _owner.restartService(app);

  Future<void> changeDefaultPhp(String appId) => _owner.changeDefaultPhp(appId);

  Future<void> openApp(AppModel app) => _owner.openApp(app);

  /// Lists the Python versions the bound pyenv can install.
  Future<List<String>> getInstallablePyenvVersions() =>
      _pyenvPort.getInstallableVersions();

  /// Installs one Python version, first clearing the optional Linux build
  /// libraries through the bound gate.
  ///
  /// Returns `null` when the modal was disposed before it could ask: the gate
  /// abandons without prompting or recording a persistent decline, and no
  /// Python install starts. A `false` value means the user declined the build
  /// libraries, so that install does not proceed either; `true` means the
  /// install already ran (or its gate passed).
  Future<bool?> installPyenvVersion(
    String version, {
    required Future<bool> Function(AppPyenvInstallPrompt prompt) askPermission,
    void Function(AppPyenvInstallProgress progress)? onProgress,
    required bool Function() canAsk,
  }) async {
    final workflow = _pyenvWorkflow;
    if (workflow == null) {
      throw StateError(
        'appPyenvWorkflowProvider must be bound by the app composition '
        '(appsOverrides).',
      );
    }
    final result = await workflow(canAsk: canAsk).installVersion(
      version,
      askPermission: askPermission,
      onProgress: onProgress,
    );
    if (result != null) _refreshPyenv?.call();
    return result;
  }

  Future<void> uninstallPyenvVersion(String version) async {
    await _pyenvPort.uninstallVersion(version);
    _refreshPyenv?.call();
  }

  Future<void> setGlobalPyenvVersion(String version) async {
    await _pyenvPort.globalVersion(version);
    _refreshPyenv?.call();
  }

  /// Persists one PHP startup setting (`bind_address` or `port`) and
  /// republishes the one keep-alive list.
  Future<void> savePhpStartupSetting(AppModel app, String key, String value) =>
      _owner.savePhpStartupSetting(app, key, value);
}

/// Available versions for one app, auto-disposed with the modal.
///
/// The family keeps its previous lifetime, explicit [AppVersionsController
/// .refresh] and current-app fallback: a lookup failure surfaces as the
/// provider's error, which the modal renders with its Retry action.
final appVersionsProvider = AsyncNotifierProvider.autoDispose
    .family<AppVersionsController, AppVersionInfo, String>(
      AppVersionsController.new,
    );

class AppVersionsController extends AsyncNotifier<AppVersionInfo> {
  AppVersionsController(this.appId);

  final String appId;

  @override
  Future<AppVersionInfo> build() {
    final lookup = AppVersionLookup(
      catalog: ref.read(appVersionCatalogProvider),
      metadata: ref.read(appVersionMetadataProvider),
    );
    return lookup.lookup(appId);
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(build);
  }
}

// Lazily bound to the same single-flight workflow as the Apps owner.
final appRustControllerProvider = Provider<RustWorkflow>((ref) {
  throw StateError('Bind appRustControllerProvider through appsOverrides.');
});
final appRustStateProvider = FutureProvider.autoDispose
    .family<RustState, AppModel>(
      (ref, app) => ref.watch(appRustControllerProvider).inspect(app),
    );
